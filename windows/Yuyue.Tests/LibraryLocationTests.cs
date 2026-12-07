using Xunit;
using Yuyue.Core;
using Yuyue.Reader;

namespace Yuyue.Tests;

public sealed class LibraryLocationTests : IDisposable
{
    private readonly string _root;
    private readonly string _appDir;
    private readonly string _localAppData;

    public LibraryLocationTests()
    {
        _root = Path.Combine(Path.GetTempPath(), $"yuyue-loc-test-{Guid.NewGuid():N}");
        _appDir = Path.Combine(_root, "app");
        _localAppData = Path.Combine(_root, "localappdata");
        Directory.CreateDirectory(_appDir);
        Directory.CreateDirectory(_localAppData);
    }

    public void Dispose()
    {
        try { if (Directory.Exists(_root)) Directory.Delete(_root, recursive: true); } catch { }
    }

    [Fact]
    public void Resolve_FollowsStrictPriorityOrder()
    {
        // 5. Default fallback
        var def = LibraryLocation.Resolve(args: [], baseDir: _appDir, localAppData: _localAppData);
        Assert.Equal(LibraryLocationKind.Default, def.Kind);
        Assert.Equal(Path.GetFullPath(Path.Combine(_localAppData, "Yuyue")), def.DataDir);

        // 4. Custom location.json overrides default
        string customDir = Path.Combine(_root, "D_YuyueLib");
        Directory.CreateDirectory(LibraryLocation.DefaultDataDir(_localAppData));
        File.WriteAllText(
            LibraryLocation.LocationConfigPath(_localAppData),
            $$"""{"dataDir":"{{customDir.Replace("\\", "\\\\")}}"}""");
        var custom = LibraryLocation.Resolve(args: [], baseDir: _appDir, localAppData: _localAppData);
        Assert.Equal(LibraryLocationKind.CustomLocation, custom.Kind);
        Assert.Equal(Path.GetFullPath(customDir), custom.DataDir);

        // 3. Portable data/ directory next to exe overrides location.json
        string portableData = Path.Combine(_appDir, "data");
        Directory.CreateDirectory(portableData);
        var pDir = LibraryLocation.Resolve(args: [], baseDir: _appDir, localAppData: _localAppData);
        Assert.Equal(LibraryLocationKind.PortableDataDir, pDir.Kind);
        Assert.Equal(Path.GetFullPath(portableData), pDir.DataDir);

        // 2. Portable yuyue-data.path supports relative paths anchored to appDir and overrides data/
        File.WriteAllText(Path.Combine(_appDir, LibraryLocation.PortablePathFileName), "# comment\n..\\SharedYuyueData\n");
        var pFile = LibraryLocation.Resolve(args: [], baseDir: _appDir, localAppData: _localAppData);
        Assert.Equal(LibraryLocationKind.PortablePathFile, pFile.Kind);
        Assert.Equal(Path.GetFullPath(Path.Combine(_root, "SharedYuyueData")), pFile.DataDir);
        Assert.Equal("..\\SharedYuyueData", pFile.ConfiguredRawPath);

        // 1. CLI --library overrides everything
        string cliDir = Path.Combine(_root, "cli-lib");
        var cli = LibraryLocation.Resolve(args: ["Yuyue.exe", "--library", cliDir], baseDir: _appDir, localAppData: _localAppData);
        Assert.Equal(LibraryLocationKind.CommandLine, cli.Kind);
        Assert.Equal(Path.GetFullPath(cliDir), cli.DataDir);
    }

    [Fact]
    public void ResolveWebView2UserDataDir_SeparatesPortableRuntimeCacheDeterministically()
    {
        string temp = Path.Combine(_root, "tmp");
        var portable = new LibraryLocationInfo(Path.Combine(_appDir, "data"), LibraryLocationKind.PortableDataDir, @".\data");
        string wv1 = LibraryLocation.ResolveWebView2UserDataDir(portable, temp);
        string wv2 = LibraryLocation.ResolveWebView2UserDataDir(portable, temp);

        Assert.Equal(wv1, wv2);
        Assert.StartsWith(Path.GetFullPath(temp), Path.GetFullPath(wv1), StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain(portable.DataDir, wv1, StringComparison.OrdinalIgnoreCase);

        var normal = new LibraryLocationInfo(Path.Combine(_root, "D_Lib"), LibraryLocationKind.CustomLocation, null);
        Assert.Equal(Path.Combine(normal.DataDir, "webview2"), LibraryLocation.ResolveWebView2UserDataDir(normal, temp));

        ReaderWebViewHost.RegisterUserDataDir(portable.DataDir, wv1);
        Assert.Equal(wv1, ReaderWebViewHost.ResolvePrimaryUserDataDir(portable.DataDir));
    }

    [Fact]
    public void ValidateTarget_RejectsSelfChildParentAndFlagsExistingAndCloud()
    {
        string current = Path.Combine(_root, "current-lib");
        Directory.CreateDirectory(current);

        Assert.False(LibraryLocation.ValidateTarget(current, false, current, _appDir).IsValid);
        Assert.False(LibraryLocation.ValidateTarget(Path.Combine(current, "sub"), false, current, _appDir).IsValid);
        Assert.False(LibraryLocation.ValidateTarget(_root, false, current, _appDir).IsValid);
        Assert.False(LibraryLocation.ValidateTarget(".", true, current, _appDir).IsValid);
        Assert.False(LibraryLocation.ValidateTarget("..", true, current, _appDir).IsValid);
        Assert.False(LibraryLocation.ValidateTarget(Path.GetPathRoot(_root)!, false, current, _appDir).IsValid);

        // Non-empty unrelated directory without library.db must be rejected to prevent later cleanup wipe.
        string unrelatedDir = Path.Combine(_root, "MyDocuments");
        Directory.CreateDirectory(unrelatedDir);
        File.WriteAllText(Path.Combine(unrelatedDir, "resume.docx"), "important");
        Assert.False(LibraryLocation.ValidateTarget(unrelatedDir, false, current, _appDir).IsValid);

        string existingTarget = Path.Combine(_root, "existing");
        Directory.CreateDirectory(existingTarget);
        File.WriteAllText(Path.Combine(existingTarget, "library.db"), "stub");
        var existingRes = LibraryLocation.ValidateTarget(existingTarget, false, current, _appDir);
        Assert.True(existingRes.IsValid);
        Assert.True(existingRes.TargetHasExistingLibrary);
        Assert.Null(existingRes.WarningMessage);

        string cloudTarget = Path.Combine(_root, "OneDrive", "YuyueData");
        var cloudRes = LibraryLocation.ValidateTarget(cloudTarget, false, current, _appDir);
        Assert.True(cloudRes.IsValid);
        Assert.False(cloudRes.TargetHasExistingLibrary);
        Assert.NotNull(cloudRes.WarningMessage);
        Assert.False(Directory.Exists(cloudTarget)); // ValidateTarget must not create directories on disk
    }

    [Fact]
    public void ExecutePendingMigration_MovesDataSkipsRuntimeCachesAndSwitchesBackCleanly()
    {
        string defaultDir = LibraryLocation.DefaultDataDir(_localAppData);
        Directory.CreateDirectory(Path.Combine(defaultDir, "books", "abc"));
        Directory.CreateDirectory(Path.Combine(defaultDir, "webview2"));
        Directory.CreateDirectory(Path.Combine(defaultDir, "cache"));
        File.WriteAllText(Path.Combine(defaultDir, "library.db"), "sqlite-bytes-12345");
        File.WriteAllText(Path.Combine(defaultDir, "books", "abc", "book.json"), "{}");
        File.WriteAllText(Path.Combine(defaultDir, "webview2", "junk.bin"), "runtime-cache");
        File.WriteAllText(Path.Combine(defaultDir, "cache", "tmp.bin"), "temp-cache");

        // Move default -> portable relative path (..\PortableLib)
        string portableTarget = Path.GetFullPath(Path.Combine(_appDir, "..", "PortableLib"));
        LibraryLocation.ScheduleChange(new PendingLibraryMigration(
            SourceDir: defaultDir,
            TargetDir: portableTarget,
            Mode: "portable_path",
            RawPath: @"..\PortableLib",
            MoveData: true), _localAppData);

        var outcome = LibraryLocation.ExecutePendingMigrationIfAny(_appDir, _localAppData);
        Assert.NotNull(outcome);
        Assert.True(outcome!.Succeeded);
        Assert.Equal("sqlite-bytes-12345", File.ReadAllText(Path.Combine(portableTarget, "library.db")));
        Assert.True(File.Exists(Path.Combine(portableTarget, "books", "abc", "book.json")));
        Assert.False(Directory.Exists(Path.Combine(portableTarget, "webview2")));
        Assert.False(Directory.Exists(Path.Combine(portableTarget, "cache")));
        Assert.False(File.Exists(LibraryLocation.PendingMigrationPath(_localAppData)));

        var resolved = LibraryLocation.Resolve(args: [], baseDir: _appDir, localAppData: _localAppData);
        Assert.Equal(LibraryLocationKind.PortablePathFile, resolved.Kind);
        Assert.Equal(portableTarget, resolved.DataDir);

        // Now test switching from portable data/ to a custom dir without moving preserves backup & disables trigger
        string exeData = Path.Combine(_appDir, "data");
        Directory.CreateDirectory(exeData);
        File.WriteAllText(Path.Combine(exeData, "library.db"), "old-portable");
        string customTarget = Path.Combine(_root, "CustomLib");
        Directory.CreateDirectory(customTarget);
        File.WriteAllText(Path.Combine(customTarget, "library.db"), "existing-custom");

        LibraryLocation.ScheduleChange(new PendingLibraryMigration(
            SourceDir: exeData,
            TargetDir: customTarget,
            Mode: "custom",
            RawPath: null,
            MoveData: false), _localAppData);

        var switchOutcome = LibraryLocation.ExecutePendingMigrationIfAny(_appDir, _localAppData);
        Assert.NotNull(switchOutcome);
        Assert.True(switchOutcome!.Succeeded);
        Assert.False(Directory.Exists(exeData));
        Assert.Contains(Directory.GetDirectories(_appDir), d => Path.GetFileName(d).StartsWith("data.backup-"));
        var resolvedCustom = LibraryLocation.Resolve(args: [], baseDir: _appDir, localAppData: _localAppData);
        Assert.Equal(LibraryLocationKind.CustomLocation, resolvedCustom.Kind);
        Assert.Equal(Path.GetFullPath(customTarget), resolvedCustom.DataDir);
    }

    [Fact]
    public void ExecutePendingMigration_CleansStaleTargetWalAndRefreshesRelativeLocalSources()
    {
        string defaultDir = LibraryLocation.DefaultDataDir(_localAppData);
        string bookDir = Path.Combine(defaultDir, "books", "0123456789abcdef0123456789abcdef");
        Directory.CreateDirectory(bookDir);
        string linkedNovel = Path.Combine(_root, "MyBooks", "novel.txt");
        Directory.CreateDirectory(Path.GetDirectoryName(linkedNovel)!);
        File.WriteAllText(linkedNovel, "hello");

        File.WriteAllText(Path.Combine(defaultDir, "library.db"), "clean-db");
        File.WriteAllText(
            Path.Combine(bookDir, ".local-source"),
            $$"""{"kind":"file","path":"{{linkedNovel.Replace("\\", "\\\\")}}","relative":"../../old/relative/novel.txt"}""");

        string targetDir = Path.Combine(_root, "PortableData");
        Directory.CreateDirectory(targetDir);
        // Pre-existing stale WAL/SHM in target must be removed so it cannot corrupt the copied clean DB.
        File.WriteAllText(Path.Combine(targetDir, "library.db-wal"), "stale-wal");
        File.WriteAllText(Path.Combine(targetDir, "library.db-shm"), "stale-shm");

        LibraryLocation.ScheduleChange(new PendingLibraryMigration(
            SourceDir: defaultDir,
            TargetDir: targetDir,
            Mode: "custom",
            RawPath: null,
            MoveData: true), _localAppData);

        var outcome = LibraryLocation.ExecutePendingMigrationIfAny(_appDir, _localAppData);
        Assert.NotNull(outcome);
        Assert.True(outcome!.Succeeded);
        Assert.False(File.Exists(Path.Combine(targetDir, "library.db-wal")));
        Assert.False(File.Exists(Path.Combine(targetDir, "library.db-shm")));

        string migratedMarkerPath = Path.Combine(targetDir, "books", "0123456789abcdef0123456789abcdef", ".local-source");
        byte[] rawBytes = File.ReadAllBytes(migratedMarkerPath);
        // Must NEVER emit UTF-8 BOM (EF BB BF), which breaks Rust serde_json::from_slice.
        Assert.False(rawBytes.Length >= 3 && rawBytes[0] == 0xEF && rawBytes[1] == 0xBB && rawBytes[2] == 0xBF);
        string migratedMarker = System.Text.Encoding.UTF8.GetString(rawBytes);
        Assert.Contains("../MyBooks/novel.txt", migratedMarker);
    }
}
