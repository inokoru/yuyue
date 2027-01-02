using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using Xunit;
using Yuyue.Core;
using Yuyue.Reader;
using Yuyue.Speech;

namespace Yuyue.Tests;

[Collection("L10n")]
public sealed class ReleaseReadinessTests : IDisposable
{
    private readonly string _tempDir;

    public ReleaseReadinessTests()
    {
        _tempDir = Path.Combine(Path.GetTempPath(), $"yuyue-reltest-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_tempDir);
    }

    public void Dispose()
    {
        try { if (Directory.Exists(_tempDir)) Directory.Delete(_tempDir, recursive: true); } catch { }
    }

    [Fact]
    public async Task WifiTransfer_MalformedHttpRequests_Return400WithoutCrashing()
    {
        Assert.False(WifiTransferService.TryParseQuery("?id=%ZZ&offset=0", out _));
        Assert.True(WifiTransferService.TryParseQuery("?id=abc_1&offset=4096", out var q));
        Assert.Equal("abc_1", q["id"]);
        Assert.Equal("4096", q["offset"]);

        using var lib = new LibraryService(_tempDir);
        using var wifi = new WifiTransferService(lib);
        string url = wifi.Start();
        var uri = new Uri(url);

        static async Task<string> SendRawAsync(int port, string rawReq)
        {
            using var tcp = new TcpClient();
            await tcp.ConnectAsync("127.0.0.1", port);
            await using var s = tcp.GetStream();
            byte[] reqBytes = Encoding.ASCII.GetBytes(rawReq);
            await s.WriteAsync(reqBytes);
            byte[] buf = new byte[512];
            int n = await s.ReadAsync(buf);
            return Encoding.ASCII.GetString(buf, 0, n);
        }

        string badLenResp = await SendRawAsync(uri.Port, "POST /queue HTTP/1.1\r\nHost: localhost\r\nContent-Length: -12\r\n\r\n");
        Assert.StartsWith("HTTP/1.1 400 Bad Request", badLenResp);

        string nanLenResp = await SendRawAsync(uri.Port, "POST /queue HTTP/1.1\r\nHost: localhost\r\nContent-Length: notanumber\r\n\r\n");
        Assert.StartsWith("HTTP/1.1 400 Bad Request", nanLenResp);

        string badOffsetResp = await SendRawAsync(uri.Port, "PUT /chunk?id=test1&offset=-1 HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0\r\n\r\n");
        Assert.StartsWith("HTTP/1.1 400 Bad Request", badOffsetResp);
    }

    [Fact]
    public void WindowDpiMath_RoundTripsWithoutBallooningAcrossHiDpiScales()
    {
        // 150% DPI (144): physical 1620x1110 must convert back to 1080x740 DIPs, not stay 1620x1110!
        Assert.Equal((1080, 740), Yuyue.Design.ThemeHelper.PhysicalSizeToDip(1620, 1110, 144));
        // 200% DPI (192): physical 2080x1440 -> 1040x720 DIPs
        Assert.Equal((1040, 720), Yuyue.Design.ThemeHelper.PhysicalSizeToDip(2080, 1440, 192));
        // 100% DPI (96): unchanged
        Assert.Equal((1020, 640), Yuyue.Design.ThemeHelper.PhysicalSizeToDip(1020, 640, 96));
    }

    [Fact]
    public void PaperAppearance_PerBookOverride_DoesNotMutateGlobalPrefs()
    {
        using var lib = new LibraryService(_tempDir);
        lib.Prefs.PaperFollowAppearance = true;
        lib.Prefs.PaperLightId = "kami";
        lib.Prefs.PaperDarkId = "kaminight";

        var baseSettings = lib.GetReaderSettings();
        bool changed = PaperAppearance.PickPreset(lib, Paper.Dark, baseSettings, out var updated, appDarkOverride: false, perBookOverride: true);

        Assert.True(changed);
        Assert.Equal(Paper.Dark, updated.Paper);
        Assert.Null(updated.CustomPaper);
        // Global appearance prefs must remain completely untouched!
        Assert.True(lib.Prefs.PaperFollowAppearance);
        Assert.Equal("kami", lib.Prefs.PaperLightId);
        Assert.Equal("kaminight", lib.Prefs.PaperDarkId);
    }

    [Fact]
    public void ShelfAndKeptBooks_PartitionsPaperRecordsFromActiveShelf()
    {
        using var lib = new LibraryService(_tempDir);
        var paper = lib.Core.AddRecordBook("纸上山河", ["林徽因"], ReadingStatus.Reading);
        Assert.True(paper.Record);

        var (shelf, kept) = lib.GetShelfAndKeptBooks();
        Assert.DoesNotContain(shelf, b => b.Id == paper.Id);
        Assert.Contains(kept, b => b.Id == paper.Id);
    }

    [Fact]
    public void ReaderWebViewHost_RejectsMtaPrewarmAndBuildsSafeFallbacks()
    {
        ReaderWebViewHost.InvalidateSharedEnvironment();
        Exception? mtaGetEx = null;
        var mtaThread = new Thread(() =>
        {
            ReaderWebViewHost.PrewarmAsync(_tempDir);
            try
            {
                _ = ReaderWebViewHost.GetSharedEnvironmentAsync(_tempDir);
            }
            catch (Exception ex)
            {
                mtaGetEx = ex;
            }
        });
        mtaThread.SetApartmentState(ApartmentState.MTA);
        mtaThread.Start();
        mtaThread.Join();

        Assert.False(ReaderWebViewHost.HasCachedSharedEnvironment);
        Assert.IsType<InvalidOperationException>(mtaGetEx);

        var cjkFallbacks = ReaderWebViewHost.BuildFallbackUserDataDirs(
            @"C:\Users\张三\AppData\Local\Yuyue",
            commonAppData: @"C:\ProgramData",
            tempDir: @"C:\Users\张三\AppData\Local\Temp",
            processId: 4242);
        Assert.Equal(2, cjkFallbacks.Count);
        Assert.StartsWith(@"C:\ProgramData\Yuyue\wv2-", cjkFallbacks[0]);
        Assert.True(ReaderWebViewHost.IsAsciiPath(cjkFallbacks[0]));
        Assert.EndsWith("Yuyue-wv2-4242", cjkFallbacks[1]);

        var asciiFallbacks = ReaderWebViewHost.BuildFallbackUserDataDirs(
            @"C:\Users\alice\AppData\Local\Yuyue",
            commonAppData: @"C:\ProgramData",
            tempDir: @"C:\Users\alice\AppData\Local\Temp",
            processId: 4242);
        Assert.Single(asciiFallbacks);
        Assert.EndsWith("Yuyue-wv2-4242", asciiFallbacks[0]);

        Assert.True(ReaderWebViewHost.IsMissingRuntimeException(new FileNotFoundException("missing")));
        Assert.True(ReaderWebViewHost.IsMissingRuntimeException(
            new InvalidOperationException("wrapped", new COMException("Class not registered", unchecked((int)0x80040154)))));
        Assert.False(ReaderWebViewHost.IsMissingRuntimeException(new UnauthorizedAccessException("denied")));

        string formatted = ReaderWebViewHost.FormatInitFailureDetail(
            new COMException("Access is denied.", unchecked((int)0x80070005)),
            "131.0.2903.51");
        Assert.Equal("Access is denied. (0x80070005)", formatted);
        Assert.Contains("131.0.2903.51", ReaderWebViewHost.FormatInitFailureDetail(null, "131.0.2903.51"));
    }

    [Fact]
    public void StartupFailure_ClassifiesMissingNativeRuntimeAndFormatsActionableMessages()
    {
        Assert.Equal(
            StartupFailureKind.MissingNativeRuntime,
            Program.ClassifyStartupFailure(new DllNotFoundException("Unable to load DLL 'yuyue_core.dll'")));
        Assert.Equal(
            StartupFailureKind.MissingNativeRuntime,
            Program.ClassifyStartupFailure(new TypeInitializationException(
                "Yuyue.Core._UniFFILib",
                new DllNotFoundException("Unable to load DLL 'yuyue_core.dll'"))));
        Assert.Equal(
            StartupFailureKind.MissingNativeRuntime,
            Program.ClassifyStartupFailure(new AggregateException(
                new COMException("The specified module could not be found.", unchecked((int)0x8007007E)))));
        Assert.Equal(
            StartupFailureKind.MissingNativeRuntime,
            Program.ClassifyStartupFailure(new COMException("The specified procedure could not be found.", unchecked((int)0x8007007F))));
        Assert.Equal(
            StartupFailureKind.Generic,
            Program.ClassifyStartupFailure(new InvalidOperationException("generic startup error")));
        Assert.Equal(
            StartupFailureKind.Generic,
            Program.ClassifyStartupFailure(null));

        const string sampleLog = @"C:\Users\alice\AppData\Local\Yuyue\yuyue.log";
        bool prevEn = L10n.IsEnglish;
        bool prevHant = L10n.IsTraditional;
        try
        {
            L10n.IsEnglish = false;
            L10n.IsTraditional = false;
            string zhMissing = Program.FormatStartupFailureMessage(StartupFailureKind.MissingNativeRuntime, sampleLog);
            Assert.Contains("Microsoft Visual C++", zhMissing);
            Assert.Contains(sampleLog, zhMissing);
            string zhGeneric = Program.FormatStartupFailureMessage(StartupFailureKind.Generic, sampleLog);
            Assert.Contains(sampleLog, zhGeneric);

            L10n.IsEnglish = true;
            L10n.IsTraditional = false;
            string enMissing = Program.FormatStartupFailureMessage(StartupFailureKind.MissingNativeRuntime, sampleLog);
            Assert.Contains("Microsoft Visual C++ Redistributable", enMissing);
            Assert.Contains(sampleLog, enMissing);
            string enGeneric = Program.FormatStartupFailureMessage(StartupFailureKind.Generic, sampleLog);
            Assert.Contains("Yuyue failed to start", enGeneric);
            Assert.Contains(sampleLog, enGeneric);

            L10n.IsEnglish = false;
            L10n.IsTraditional = true;
            string hantMissing = Program.FormatStartupFailureMessage(StartupFailureKind.MissingNativeRuntime, sampleLog);
            Assert.Contains("Microsoft Visual C++", hantMissing);
            Assert.Contains("執行元件", hantMissing);
            Assert.Contains(sampleLog, hantMissing);
        }
        finally
        {
            L10n.IsEnglish = prevEn;
            L10n.IsTraditional = prevHant;
        }
    }

    [Fact]
    public void WindowsReleasePackaging_EnforcesWin10FloorManifestAndVcCrtBundling()
    {
        string installerText = File.ReadAllText(Path.Combine(TestPaths.RepoRoot, "windows", "installer.iss"), Encoding.UTF8);
        Assert.Contains("MinVersion=10.0.17763", installerText);

        string manifestText = File.ReadAllText(Path.Combine(TestPaths.RepoRoot, "windows", "Yuyue", "app.manifest"), Encoding.UTF8);
        Assert.Contains("<maxversiontested Id=\"10.0.22621.0\" />", manifestText);
        Assert.Contains("<supportedOS Id=\"{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}\" />", manifestText);

        string pkgScript = File.ReadAllText(Path.Combine(TestPaths.RepoRoot, "windows", "package-release.ps1"), Encoding.UTF8);
        Assert.Contains("vcruntime140.dll", pkgScript);
        Assert.Contains("vcruntime140_1.dll", pkgScript);
        Assert.Contains("msvcp140.dll", pkgScript);
        Assert.Contains("msvcp140_1.dll", pkgScript);
    }
}
