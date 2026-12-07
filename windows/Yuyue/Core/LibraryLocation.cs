using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Yuyue.Core;

public enum LibraryLocationKind
{
    CommandLine,
    PortablePathFile,
    PortableDataDir,
    CustomLocation,
    Default,
}

public sealed record LibraryLocationInfo(
    string DataDir,
    LibraryLocationKind Kind,
    string? ConfiguredRawPath);

public sealed record LibraryTargetValidation(
    bool IsValid,
    string? ErrorMessage,
    string? WarningMessage,
    bool TargetHasExistingLibrary,
    string ResolvedPath);

public sealed record PendingLibraryMigration(
    string SourceDir,
    string TargetDir,
    string Mode,
    string? RawPath,
    bool MoveData);

public sealed record LibraryMigrationOutcome(
    bool Succeeded,
    string? ErrorMessage,
    string TargetDir,
    bool MovedData);

/// <summary>
/// Resolves Yuyue's Windows library directory with portable-mode detection, custom location
/// persistence, WebView2 runtime cache separation, and startup-time safe data migration
/// (executed before SQLite <c>library.db</c> is opened).
/// </summary>
public static class LibraryLocation
{
    public const string PortablePathFileName = "yuyue-data.path";
    public const string PortableDataDirName = "data";
    public const string PortableMarkerFileName = "portable";
    public const string LocationConfigFileName = "location.json";
    public const string PendingMigrationFileName = "pending-migration.json";

    // Rust `serde_json::from_slice` rejects UTF-8 BOM (EF BB BF), so every file written by C#
    // that may be read by core (especially `.local-source`) MUST be UTF-8 without BOM.
    private static readonly UTF8Encoding s_utf8NoBom = new(encoderShouldEmitUTF8Identifier: false);

    private static readonly JsonSerializerOptions s_jsonOptions = new()
    {
        WriteIndented = true,
        PropertyNameCaseInsensitive = true,
    };

    private static readonly HashSet<string> s_migrationSkipTopLevel = new(StringComparer.OrdinalIgnoreCase)
    {
        "webview2",
        "cache",
        "library.db-shm",
        LocationConfigFileName,
        PendingMigrationFileName,
        "yuyue.log",
        "yuyue.log.1",
    };

    private static readonly string[] s_cloudFolderNames =
    [
        "OneDrive",
        "Dropbox",
        "Nutstore",
        "坚果云",
        "我的坚果云",
        "iCloudDrive",
        "iCloud Drive",
        "Google Drive",
        "My Drive",
        "BaiduNetdisk",
        "百度网盘",
        "Syncthing",
        "Nextcloud",
        "ownCloud",
        "WPS云盘",
        "阿里云盘",
    ];

    private sealed class LocationConfigDto
    {
        public string? DataDir { get; set; }
    }

    public static string DefaultDataDir(string? localAppData = null)
    {
        string root = !string.IsNullOrWhiteSpace(localAppData)
            ? localAppData
            : Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        return Path.GetFullPath(Path.Combine(root, "Yuyue"));
    }

    public static string LocationConfigPath(string? localAppData = null) =>
        Path.Combine(DefaultDataDir(localAppData), LocationConfigFileName);

    public static string PendingMigrationPath(string? localAppData = null) =>
        Path.Combine(DefaultDataDir(localAppData), PendingMigrationFileName);

    public static bool IsPortable(LibraryLocationKind kind) =>
        kind is LibraryLocationKind.PortablePathFile or LibraryLocationKind.PortableDataDir;

    public static bool HasCommandLineLibraryOverride(string[]? args = null)
    {
        string[] effectiveArgs = args ?? Environment.GetCommandLineArgs();
        for (int i = 0; i < effectiveArgs.Length - 1; i++)
        {
            if (effectiveArgs[i] == "--library" && !string.IsNullOrWhiteSpace(effectiveArgs[i + 1]))
                return true;
        }
        return false;
    }

    public static string ShortDirHash(string dirPath)
    {
        string normalized = NormalizeDirForCompare(dirPath).ToLowerInvariant();
        byte[] hash = SHA256.HashData(s_utf8NoBom.GetBytes(normalized));
        return Convert.ToHexString(hash)[..12].ToLowerInvariant();
    }

    private static string ResolveBaseDir(string? baseDir) =>
        !string.IsNullOrWhiteSpace(baseDir) ? Path.GetFullPath(baseDir) : Path.GetFullPath(AppContext.BaseDirectory);

    /// <summary>
    /// Resolution priority:
    /// 1. Command-line <c>--library &lt;path&gt;</c>
    /// 2. Portable pointer file <c>&lt;exeDir&gt;\yuyue-data.path</c> (supports relative paths anchored to <c>exeDir</c>)
    /// 3. Portable folder <c>&lt;exeDir&gt;\data\</c> (or <c>&lt;exeDir&gt;\portable</c> marker file)
    /// 4. Custom directory stored in <c>%LocalAppData%\Yuyue\location.json</c>
    /// 5. Default <c>%LocalAppData%\Yuyue</c>
    /// </summary>
    public static LibraryLocationInfo Resolve(
        string[]? args = null,
        string? baseDir = null,
        string? localAppData = null)
    {
        string[] effectiveArgs = args ?? Environment.GetCommandLineArgs();
        for (int i = 0; i < effectiveArgs.Length - 1; i++)
        {
            if (effectiveArgs[i] == "--library" && !string.IsNullOrWhiteSpace(effectiveArgs[i + 1]))
            {
                string raw = effectiveArgs[i + 1].Trim().Trim('"');
                if (!string.IsNullOrWhiteSpace(raw))
                {
                    try
                    {
                        return new LibraryLocationInfo(Path.GetFullPath(raw), LibraryLocationKind.CommandLine, raw);
                    }
                    catch { /* malformed CLI path falls through cleanly */ }
                }
            }
        }

        string exeDir = ResolveBaseDir(baseDir);

        string pathFile = Path.Combine(exeDir, PortablePathFileName);
        if (File.Exists(pathFile))
        {
            try
            {
                foreach (string rawLine in File.ReadLines(pathFile, Encoding.UTF8))
                {
                    string line = rawLine.Trim().Trim('"');
                    if (string.IsNullOrEmpty(line) || line.StartsWith('#'))
                        continue;
                    if (Path.IsPathRooted(line) && !Path.IsPathFullyQualified(line))
                        continue;
                    string resolved = Path.IsPathFullyQualified(line)
                        ? Path.GetFullPath(line)
                        : Path.GetFullPath(Path.Combine(exeDir, line));
                    return new LibraryLocationInfo(resolved, LibraryLocationKind.PortablePathFile, line);
                }
            }
            catch { /* fall through */ }
        }

        string portableDataDir = Path.Combine(exeDir, PortableDataDirName);
        string portableMarker = Path.Combine(exeDir, PortableMarkerFileName);
        if (Directory.Exists(portableDataDir) || File.Exists(portableMarker))
        {
            return new LibraryLocationInfo(
                Path.GetFullPath(portableDataDir),
                LibraryLocationKind.PortableDataDir,
                @".\" + PortableDataDirName);
        }

        string locConfig = LocationConfigPath(localAppData);
        if (File.Exists(locConfig))
        {
            try
            {
                var dto = JsonSerializer.Deserialize<LocationConfigDto>(File.ReadAllText(locConfig, Encoding.UTF8), s_jsonOptions);
                if (!string.IsNullOrWhiteSpace(dto?.DataDir))
                {
                    string raw = dto.DataDir.Trim().Trim('"');
                    if (Path.IsPathFullyQualified(raw))
                        return new LibraryLocationInfo(Path.GetFullPath(raw), LibraryLocationKind.CustomLocation, raw);
                }
            }
            catch { /* fall through */ }
        }

        return new LibraryLocationInfo(DefaultDataDir(localAppData), LibraryLocationKind.Default, null);
    }

    /// <summary>
    /// Keeps WebView2 runtime cache out of portable folders (using a deterministic SHA-256 keyed
    /// folder under <c>%TEMP%</c>) so portable/USB drives stay clean, small, and lock-free.
    /// </summary>
    public static string ResolveWebView2UserDataDir(LibraryLocationInfo info, string? tempDir = null)
    {
        if (IsPortable(info.Kind))
        {
            string tag = ShortDirHash(info.DataDir);
            string tmp = !string.IsNullOrWhiteSpace(tempDir) ? tempDir : Path.GetTempPath();
            return Path.Combine(tmp, $"Yuyue-WebView2-{tag}");
        }
        return Path.Combine(info.DataDir, "webview2");
    }

    public static bool CanWriteDirectory(string dirPath)
    {
        bool created = false;
        try
        {
            if (!Directory.Exists(dirPath))
            {
                Directory.CreateDirectory(dirPath);
                created = true;
            }
            string probe = Path.Combine(dirPath, $".yuyue-write-probe-{Guid.NewGuid():N}");
            File.WriteAllText(probe, "ok", s_utf8NoBom);
            File.Delete(probe);
            return true;
        }
        catch
        {
            return false;
        }
        finally
        {
            if (created)
            {
                try
                {
                    if (Directory.Exists(dirPath) && !Directory.EnumerateFileSystemEntries(dirPath).Any())
                        Directory.Delete(dirPath);
                }
                catch { }
            }
        }
    }

    public static bool IsAppDirWritable(string? baseDir = null) =>
        CanWriteDirectory(ResolveBaseDir(baseDir));

    public static string ResolveUserInputPath(string rawInput, bool relativeToApp, string? baseDir = null)
    {
        string cleaned = rawInput.Trim().Trim('"');
        if (string.IsNullOrWhiteSpace(cleaned))
            throw new ArgumentException("Empty path", nameof(rawInput));

        // Reject root-relative (`\YuyueData`) and drive-relative (`D:YuyueData`) ambiguous paths.
        if (Path.IsPathRooted(cleaned) && !Path.IsPathFullyQualified(cleaned))
            throw new ArgumentException("Ambiguous drive-relative or root-relative path", nameof(rawInput));

        if (relativeToApp && !Path.IsPathFullyQualified(cleaned))
            return Path.GetFullPath(Path.Combine(ResolveBaseDir(baseDir), cleaned));

        if (!relativeToApp && !Path.IsPathFullyQualified(cleaned))
            throw new ArgumentException("Custom library path must be an absolute path", nameof(rawInput));

        return Path.GetFullPath(cleaned);
    }

    public static bool IsCloudSyncPath(string fullPath)
    {
        if (string.IsNullOrWhiteSpace(fullPath)) return false;
        string[] segments = fullPath.Split([Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar], StringSplitOptions.RemoveEmptyEntries);
        foreach (string seg in segments)
        {
            foreach (string cloud in s_cloudFolderNames)
            {
                if (string.Equals(seg, cloud, StringComparison.OrdinalIgnoreCase)
                    || seg.StartsWith(cloud + " ", StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }
            }
        }
        return false;
    }

    /// <summary>
    /// Validates a candidate target library path without creating or deleting directories on disk
    /// (safe to invoke synchronously on every keystroke). Call <see cref="VerifyTargetWritable"/>
    /// on confirmation before scheduling a migration.
    /// </summary>
    public static LibraryTargetValidation ValidateTarget(
        string rawInput,
        bool relativeToApp,
        string currentDataDir,
        string? baseDir = null,
        bool checkWritability = false)
    {
        string cleaned = rawInput.Trim().Trim('"');
        if (string.IsNullOrWhiteSpace(cleaned))
            return new LibraryTargetValidation(false, "请输入或选择有效的书库文件夹路径", null, false, "");

        string resolved;
        try
        {
            resolved = ResolveUserInputPath(cleaned, relativeToApp, baseDir);
        }
        catch
        {
            return new LibraryTargetValidation(false, "路径格式无效，请检查后重试", null, false, "");
        }

        string exeDir = ResolveBaseDir(baseDir);
        string normCurrent = NormalizeDirForCompare(currentDataDir);
        string normTarget = NormalizeDirForCompare(resolved);
        string normExe = NormalizeDirForCompare(exeDir);

        if (SameDir(normCurrent, normTarget))
            return new LibraryTargetValidation(false, "目标位置与当前书库位置相同", null, false, resolved);

        if (IsSubPath(normTarget, normCurrent))
            return new LibraryTargetValidation(false, "目标位置不能位于当前书库目录内部", null, false, resolved);

        if (IsSubPath(normCurrent, normTarget))
            return new LibraryTargetValidation(false, "目标位置不能是当前书库的上级目录", null, false, resolved);

        string? targetRoot = Path.GetPathRoot(normTarget);
        if (!string.IsNullOrEmpty(targetRoot) && SameDir(normTarget, NormalizeDirForCompare(targetRoot)))
            return new LibraryTargetValidation(false, "目标位置不能是磁盘根目录，请选择或新建子文件夹", null, false, resolved);

        if (SameDir(normTarget, normExe) || IsSubPath(normExe, normTarget))
            return new LibraryTargetValidation(false, "目标位置不能是程序所在目录或其上级目录，请选择子目录（例如 .\\data）或其他文件夹", null, false, resolved);

        if (File.Exists(resolved))
            return new LibraryTargetValidation(false, "目标路径是一个已存在的文件，请选择文件夹", null, false, resolved);

        bool hasExisting = File.Exists(Path.Combine(resolved, "library.db"));
        if (!hasExisting && Directory.Exists(resolved))
        {
            try
            {
                if (Directory.EnumerateFileSystemEntries(resolved).Any())
                    return new LibraryTargetValidation(false, "目标目录非空且不含语阅书库，请选择空文件夹或新建子文件夹", null, false, resolved);
            }
            catch
            {
                return new LibraryTargetValidation(false, "无法访问目标目录，请检查权限或选择其他目录", null, false, resolved);
            }
        }

        if (checkWritability)
        {
            string? writeError = VerifyTargetWritable(resolved, requiresAppDirWrite: relativeToApp, baseDir);
            if (writeError is not null)
                return new LibraryTargetValidation(false, writeError, null, hasExisting, resolved);
        }

        string? warning = IsCloudSyncPath(resolved)
            ? "该目录位于网盘实时同步文件夹内，直接同步 SQLite 数据库可能引起文件锁冲突，建议使用语阅自带的同步功能。"
            : null;

        return new LibraryTargetValidation(true, null, warning, hasExisting, resolved);
    }

    /// <summary>
    /// Performs actual write-probe checks on confirmation (never on keystroke).
    /// Returns an error message when not writable, or <c>null</c> when writable.
    /// </summary>
    public static string? VerifyTargetWritable(string resolvedTarget, bool requiresAppDirWrite, string? baseDir = null)
    {
        if (requiresAppDirWrite && !IsAppDirWritable(baseDir))
            return "当前程序目录没有写入权限（如安装在 Program Files），无法修改便携模式配置";
        if (!CanWriteDirectory(resolvedTarget))
            return "目标目录没有写入权限，请选择其他目录";
        return null;
    }

    public static void ScheduleChange(PendingLibraryMigration migration, string? localAppData = null)
    {
        WriteAtomicUtf8(PendingMigrationPath(localAppData), JsonSerializer.Serialize(migration, s_jsonOptions));
    }

    /// <summary>
    /// Executes a pending library move/switch before <see cref="YuyueCore"/> opens SQLite.
    /// Serialized across processes with a named OS mutex, uses instant same-volume moves when safe,
    /// and rolls back completely if any step fails so the original library is never lost.
    /// </summary>
    public static LibraryMigrationOutcome? ExecutePendingMigrationIfAny(
        string? baseDir = null,
        string? localAppData = null)
    {
        string pendingPath = PendingMigrationPath(localAppData);
        if (!File.Exists(pendingPath)) return null;

        string mutexName = @"Local\Yuyue-LibraryMigration-" + ShortDirHash(DefaultDataDir(localAppData));
        using var mutex = new Mutex(false, mutexName);
        bool acquired = false;
        try
        {
            try
            {
                acquired = mutex.WaitOne(System.TimeSpan.FromSeconds(15));
            }
            catch (AbandonedMutexException)
            {
                acquired = true;
            }
            if (!acquired || !File.Exists(pendingPath))
                return null;

            return ExecutePendingMigrationLocked(pendingPath, baseDir, localAppData);
        }
        finally
        {
            if (acquired)
            {
                try { mutex.ReleaseMutex(); } catch { }
            }
        }
    }

    private static LibraryMigrationOutcome? ExecutePendingMigrationLocked(
        string pendingPath,
        string? baseDir,
        string? localAppData)
    {
        PendingLibraryMigration? pending;
        try
        {
            pending = JsonSerializer.Deserialize<PendingLibraryMigration>(File.ReadAllText(pendingPath, Encoding.UTF8), s_jsonOptions);
        }
        catch (Exception ex)
        {
            TryDeleteFile(pendingPath);
            return new LibraryMigrationOutcome(false, $"读取迁移配置失败：{ex.Message}", "", false);
        }

        if (pending is null || string.IsNullOrWhiteSpace(pending.TargetDir))
        {
            TryDeleteFile(pendingPath);
            return null;
        }

        string sourceDir = Path.GetFullPath(pending.SourceDir);
        string targetDir = Path.GetFullPath(pending.TargetDir);
        string exeDir = ResolveBaseDir(baseDir);

        bool targetExisted = Directory.Exists(targetDir);
        var movedEntries = new List<(string Src, string Dst, bool IsDir)>();
        var createdTargets = new List<(string Dst, bool IsDir)>();

        try
        {
            // Verify required config-directory permissions BEFORE mutating any user data.
            VerifyConfigPermissions(pending, exeDir, targetDir);

            bool shouldTransfer = pending.MoveData
                && Directory.Exists(sourceDir)
                && !SameDir(sourceDir, targetDir);

            Directory.CreateDirectory(targetDir);

            if (shouldTransfer)
            {
                WaitForDatabaseUnlock(Path.Combine(sourceDir, "library.db"));
                WaitForDatabaseUnlock(Path.Combine(sourceDir, "library.db-wal"));
                // Remove stale WAL/SHM sidecars in target so old frames cannot corrupt the copied database.
                TryDeleteFile(Path.Combine(targetDir, "library.db-wal"));
                TryDeleteFile(Path.Combine(targetDir, "library.db-shm"));

                TransferLibraryData(sourceDir, targetDir, movedEntries, createdTargets);

                foreach (string dbFile in new[] { "library.db", "library.db-wal" })
                {
                    string srcDb = Path.Combine(sourceDir, dbFile);
                    string dstDb = Path.Combine(targetDir, dbFile);
                    if (File.Exists(srcDb))
                    {
                        if (!File.Exists(dstDb) || new FileInfo(srcDb).Length != new FileInfo(dstDb).Length)
                            throw new IOException($"迁移后的 {dbFile} 校验不一致，已取消切换并保留原数据。");
                    }
                }

                RefreshRelativeLocalSources(sourceDir, targetDir);
            }

            ApplyLocationConfiguration(pending, exeDir, targetDir, localAppData);
            TryDeleteFile(pendingPath);

            if (shouldTransfer)
            {
                CleanupMigratedSource(sourceDir, exeDir);
            }

            if (pending.Mode is "custom" or "default")
            {
                DisablePortableDataDirTrigger(exeDir, targetDir, throwOnError: !shouldTransfer);
            }

            return new LibraryMigrationOutcome(true, null, targetDir, pending.MoveData);
        }
        catch (Exception ex)
        {
            RollbackTransfer(movedEntries, createdTargets, targetDir, targetExisted);
            TryDeleteFile(pendingPath);
            return new LibraryMigrationOutcome(false, ex.Message, targetDir, pending.MoveData);
        }
    }

    private static void VerifyConfigPermissions(PendingLibraryMigration pending, string exeDir, string targetDir)
    {
        bool needsExeDirWrite = pending.Mode is "portable_dir" or "portable_path";
        if (!needsExeDirWrite)
        {
            string pathFile = Path.Combine(exeDir, PortablePathFileName);
            string portableMarker = Path.Combine(exeDir, PortableMarkerFileName);
            string portableDataDir = Path.Combine(exeDir, PortableDataDirName);
            needsExeDirWrite = File.Exists(pathFile)
                || File.Exists(portableMarker)
                || (Directory.Exists(portableDataDir) && !SameDir(portableDataDir, targetDir));
        }

        if (needsExeDirWrite && !IsAppDirWritable(exeDir))
            throw new IOException("程序所在目录没有写入权限，无法更新便携模式配置，已取消迁移并保留原数据。");
    }

    private static void RollbackTransfer(
        List<(string Src, string Dst, bool IsDir)> movedEntries,
        List<(string Dst, bool IsDir)> createdTargets,
        string targetDir,
        bool targetExisted)
    {
        for (int i = movedEntries.Count - 1; i >= 0; i--)
        {
            var (src, dst, isDir) = movedEntries[i];
            try
            {
                if (isDir && Directory.Exists(dst) && !Directory.Exists(src))
                    Directory.Move(dst, src);
                else if (!isDir && File.Exists(dst) && !File.Exists(src))
                    File.Move(dst, src);
            }
            catch { /* best effort rollback */ }
        }

        for (int i = createdTargets.Count - 1; i >= 0; i--)
        {
            var (dst, isDir) = createdTargets[i];
            try
            {
                if (isDir && Directory.Exists(dst)) Directory.Delete(dst, recursive: true);
                else if (!isDir && File.Exists(dst)) File.Delete(dst);
            }
            catch { /* best effort rollback */ }
        }

        if (!targetExisted && Directory.Exists(targetDir))
        {
            try
            {
                if (!Directory.EnumerateFileSystemEntries(targetDir).Any())
                    Directory.Delete(targetDir);
            }
            catch { }
        }
    }

    private static void WaitForDatabaseUnlock(string dbPath)
    {
        if (!File.Exists(dbPath)) return;
        IOException? lastError = null;
        for (int attempt = 0; attempt < 20; attempt++)
        {
            try
            {
                using var stream = new FileStream(dbPath, FileMode.Open, FileAccess.ReadWrite, FileShare.None);
                return;
            }
            catch (IOException ex)
            {
                lastError = ex;
                Thread.Sleep(200);
            }
        }
        throw new IOException($"原书库文件 {Path.GetFileName(dbPath)} 仍被占用，已取消迁移并保留原数据。", lastError);
    }

    /// <summary>
    /// Recomputes relative link paths inside migrated <c>books/*/.local-source</c> descriptors
    /// against <paramref name="targetDir"/> (resolving portable sibling paths against
    /// <paramref name="sourceDir"/> first so drive-letter changes before migration are preserved),
    /// and writes UTF-8 without BOM so Rust <c>serde_json</c> parses cleanly.
    /// </summary>
    private static void RefreshRelativeLocalSources(string sourceDir, string targetDir)
    {
        string booksDir = Path.Combine(targetDir, "books");
        if (!Directory.Exists(booksDir)) return;
        string targetRoot = Path.GetPathRoot(Path.GetFullPath(targetDir)) ?? "";

        foreach (string bookDir in Directory.EnumerateDirectories(booksDir))
        {
            string marker = Path.Combine(bookDir, ".local-source");
            if (!File.Exists(marker)) continue;
            try
            {
                string raw = File.ReadAllText(marker, Encoding.UTF8);
                JsonNode? parsed = JsonNode.Parse(raw);

                // Upgrade legacy bare-string `.local-source` (`"D:\\Books\\a.epub"`) into structured form.
                if (parsed is JsonValue val && val.TryGetValue<string>(out string? legacyPath)
                    && !string.IsNullOrWhiteSpace(legacyPath) && Path.IsPathFullyQualified(legacyPath))
                {
                    string cleanLegacy = StripVerbatimPrefix(legacyPath);
                    var upgraded = new JsonObject
                    {
                        ["kind"] = "file",
                        ["path"] = cleanLegacy,
                    };
                    string legacyRoot = Path.GetPathRoot(Path.GetFullPath(cleanLegacy)) ?? "";
                    if (string.Equals(targetRoot, legacyRoot, StringComparison.OrdinalIgnoreCase))
                    {
                        string rel = Path.GetRelativePath(targetDir, cleanLegacy).Replace('\\', '/');
                        if (!string.IsNullOrWhiteSpace(rel) && !Path.IsPathRooted(rel))
                            upgraded["relative"] = rel;
                    }
                    WriteAtomicUtf8(marker, upgraded.ToJsonString());
                    continue;
                }

                if (parsed is not JsonObject obj) continue;
                string? kind = obj["kind"]?.GetValue<string>();
                string? absProp = kind switch
                {
                    "file" => "path",
                    "zip_entry" => "archive",
                    _ => null,
                };
                string? relProp = kind switch
                {
                    "file" => "relative",
                    "zip_entry" => "relative_archive",
                    _ => null,
                };
                if (absProp is null || relProp is null) continue;

                string? oldAbs = obj[absProp]?.GetValue<string>();
                string? oldRel = obj[relProp]?.GetValue<string>();

                // Prefer a live sibling resolved via `sourceDir + oldRel` (handles portable USB drive
                // letter changes prior to this move), otherwise fall back to `oldAbs`.
                string? effectivePath = null;
                if (!string.IsNullOrWhiteSpace(oldRel))
                {
                    try
                    {
                        string candidate = Path.GetFullPath(Path.Combine(sourceDir, oldRel));
                        if (File.Exists(candidate))
                            effectivePath = candidate;
                    }
                    catch { }
                }
                if (effectivePath is null && !string.IsNullOrWhiteSpace(oldAbs) && Path.IsPathFullyQualified(oldAbs))
                    effectivePath = StripVerbatimPrefix(oldAbs);
                if (effectivePath is null) continue;

                obj[absProp] = effectivePath;
                string sourceRoot = Path.GetPathRoot(Path.GetFullPath(effectivePath)) ?? "";
                if (string.Equals(targetRoot, sourceRoot, StringComparison.OrdinalIgnoreCase))
                {
                    string rel = Path.GetRelativePath(targetDir, effectivePath).Replace('\\', '/');
                    if (!string.IsNullOrWhiteSpace(rel) && !Path.IsPathRooted(rel))
                        obj[relProp] = rel;
                }
                else
                {
                    obj.Remove(relProp);
                }

                WriteAtomicUtf8(marker, obj.ToJsonString());
            }
            catch { /* best effort; existing descriptor remains intact */ }
        }
    }

    private static void TransferLibraryData(
        string sourceDir,
        string targetDir,
        List<(string Src, string Dst, bool IsDir)> movedEntries,
        List<(string Dst, bool IsDir)> createdTargets)
    {
        bool sameVolume = string.Equals(
            Path.GetPathRoot(Path.GetFullPath(sourceDir)),
            Path.GetPathRoot(Path.GetFullPath(targetDir)),
            StringComparison.OrdinalIgnoreCase);

        foreach (string entry in Directory.EnumerateFileSystemEntries(sourceDir))
        {
            string name = Path.GetFileName(entry);
            if (s_migrationSkipTopLevel.Contains(name))
                continue;

            string dest = Path.Combine(targetDir, name);
            bool isDbCore = string.Equals(name, "library.db", StringComparison.OrdinalIgnoreCase)
                || string.Equals(name, "library.db-wal", StringComparison.OrdinalIgnoreCase);

            if (Directory.Exists(entry))
            {
                // Same-volume O(1) directory rename avoids copying gigabytes of books/models on the same drive.
                if (sameVolume && !Directory.Exists(dest) && !File.Exists(dest))
                {
                    try
                    {
                        Directory.Move(entry, dest);
                        movedEntries.Add((entry, dest, true));
                        continue;
                    }
                    catch { /* fall back to recursive copy if locked or cross-mountpoint */ }
                }
                bool destExisted = Directory.Exists(dest);
                CopyDirectoryRecursive(entry, dest);
                if (!destExisted) createdTargets.Add((dest, true));
            }
            else if (File.Exists(entry))
            {
                if (!isDbCore && sameVolume && !File.Exists(dest) && !Directory.Exists(dest))
                {
                    try
                    {
                        File.Move(entry, dest);
                        movedEntries.Add((entry, dest, false));
                        continue;
                    }
                    catch { /* fall back to copy */ }
                }
                File.Copy(entry, dest, overwrite: true);
                createdTargets.Add((dest, false));
            }
        }
    }

    private static void CopyDirectoryRecursive(string sourceDir, string targetDir)
    {
        Directory.CreateDirectory(targetDir);
        foreach (string file in Directory.EnumerateFiles(sourceDir))
            File.Copy(file, Path.Combine(targetDir, Path.GetFileName(file)), overwrite: true);
        foreach (string sub in Directory.EnumerateDirectories(sourceDir))
            CopyDirectoryRecursive(sub, Path.Combine(targetDir, Path.GetFileName(sub)));
    }

    private static void ApplyLocationConfiguration(
        PendingLibraryMigration pending,
        string exeDir,
        string targetDir,
        string? localAppData)
    {
        string pathFile = Path.Combine(exeDir, PortablePathFileName);
        string portableMarker = Path.Combine(exeDir, PortableMarkerFileName);
        string locConfig = LocationConfigPath(localAppData);

        switch (pending.Mode)
        {
            case "portable_dir":
                Directory.CreateDirectory(Path.Combine(exeDir, PortableDataDirName));
                DeleteFileOrThrow(pathFile);
                DeleteFileOrThrow(portableMarker);
                TryDeleteFile(locConfig);
                break;

            case "portable_path":
            {
                string raw = string.IsNullOrWhiteSpace(pending.RawPath) ? @".\" + PortableDataDirName : pending.RawPath.Trim();
                WriteAtomicUtf8(pathFile, raw + "\n");
                DeleteFileOrThrow(portableMarker);
                TryDeleteFile(locConfig);
                break;
            }

            case "custom":
                DeleteFileOrThrow(pathFile);
                DeleteFileOrThrow(portableMarker);
                WriteAtomicUtf8(locConfig, JsonSerializer.Serialize(new LocationConfigDto { DataDir = targetDir }, s_jsonOptions));
                break;

            case "default":
            default:
                DeleteFileOrThrow(pathFile);
                DeleteFileOrThrow(portableMarker);
                TryDeleteFile(locConfig);
                break;
        }
    }

    private static void CleanupMigratedSource(string sourceDir, string exeDir)
    {
        try
        {
            foreach (string entry in Directory.EnumerateFileSystemEntries(sourceDir))
            {
                string name = Path.GetFileName(entry);
                if (string.Equals(name, LocationConfigFileName, StringComparison.OrdinalIgnoreCase)
                    || string.Equals(name, PendingMigrationFileName, StringComparison.OrdinalIgnoreCase))
                    continue;
                try
                {
                    if (Directory.Exists(entry)) Directory.Delete(entry, recursive: true);
                    else if (File.Exists(entry)) File.Delete(entry);
                }
                catch { /* best effort cleanup */ }
            }

            string portableDataDir = Path.Combine(exeDir, PortableDataDirName);
            if (SameDir(sourceDir, portableDataDir) && !Directory.EnumerateFileSystemEntries(sourceDir).Any())
                Directory.Delete(sourceDir);
        }
        catch { /* best effort cleanup */ }
    }

    private static void DisablePortableDataDirTrigger(string exeDir, string targetDir, bool throwOnError)
    {
        string portableDataDir = Path.Combine(exeDir, PortableDataDirName);
        if (!Directory.Exists(portableDataDir) || SameDir(portableDataDir, targetDir))
            return;
        try
        {
            if (!Directory.EnumerateFileSystemEntries(portableDataDir).Any())
            {
                Directory.Delete(portableDataDir);
                return;
            }
            string backup = Path.Combine(exeDir, $"{PortableDataDirName}.backup-{DateTime.Now:yyyyMMdd-HHmmss}");
            Directory.Move(portableDataDir, backup);
        }
        catch
        {
            if (throwOnError) throw;
        }
    }

    private static void WriteAtomicUtf8(string path, string content)
    {
        string? parent = Path.GetDirectoryName(path);
        if (!string.IsNullOrEmpty(parent)) Directory.CreateDirectory(parent);
        string tmp = path + ".tmp";
        File.WriteAllText(tmp, content, s_utf8NoBom);
        File.Move(tmp, path, overwrite: true);
    }

    private static void DeleteFileOrThrow(string path)
    {
        if (File.Exists(path)) File.Delete(path);
    }

    private static void TryDeleteFile(string path)
    {
        try { if (File.Exists(path)) File.Delete(path); } catch { }
    }

    private static string StripVerbatimPrefix(string path)
    {
        if (path.StartsWith(@"\\?\UNC\", StringComparison.OrdinalIgnoreCase))
            return @"\\" + path[8..];
        if (path.StartsWith(@"\\?\", StringComparison.Ordinal))
            return path[4..];
        return path;
    }

    private static string ResolveNearestLinkTarget(string fullPath)
    {
        try
        {
            string? cur = fullPath;
            var suffix = new Stack<string>();
            while (!string.IsNullOrEmpty(cur))
            {
                if (Directory.Exists(cur))
                {
                    FileSystemInfo? target = Directory.ResolveLinkTarget(cur, returnFinalTarget: true);
                    string resolvedBase = StripVerbatimPrefix(target?.FullName ?? cur);
                    while (suffix.Count > 0)
                        resolvedBase = Path.Combine(resolvedBase, suffix.Pop());
                    return Path.GetFullPath(resolvedBase);
                }
                string? parent = Path.GetDirectoryName(cur);
                if (string.IsNullOrEmpty(parent) || string.Equals(parent, cur, StringComparison.Ordinal))
                    break;
                suffix.Push(Path.GetFileName(cur));
                cur = parent;
            }
        }
        catch { /* inaccessible link falls back to lexical normalization */ }
        return fullPath;
    }

    private static string NormalizeDirForCompare(string path)
    {
        string full = StripVerbatimPrefix(Path.GetFullPath(path));
        full = ResolveNearestLinkTarget(full);
        string trimmed = full.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        // Preserve drive root (`C:\`) so `C:` isn't conflated with drive-relative.
        return trimmed.Length == 2 && trimmed[1] == ':' ? trimmed + Path.DirectorySeparatorChar : trimmed;
    }

    private static bool SameDir(string a, string b) =>
        string.Equals(NormalizeDirForCompare(a), NormalizeDirForCompare(b), StringComparison.OrdinalIgnoreCase);

    private static bool IsSubPath(string child, string parent)
    {
        string normParent = parent.EndsWith(Path.DirectorySeparatorChar) ? parent : parent + Path.DirectorySeparatorChar;
        return child.StartsWith(normParent, StringComparison.OrdinalIgnoreCase);
    }
}
