using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.UI.Dispatching;
using Microsoft.Windows.AppLifecycle;
using Yuyue.Core;

namespace Yuyue;

internal enum StartupFailureKind
{
    Generic,
    MissingNativeRuntime,
}

public static class Program
{
    internal const string VcRedistDownloadUrl = "https://learn.microsoft.com/cpp/windows/latest-supported-vc-redist";
    private const uint MB_OK = 0x00000000;
    private const uint MB_YESNO = 0x00000004;
    private const uint MB_ICONERROR = 0x00000010;
    private const int IDYES = 6;
    private const int HRESULT_ERROR_MOD_NOT_FOUND = unchecked((int)0x8007007E);
    private const int HRESULT_ERROR_PROC_NOT_FOUND = unchecked((int)0x8007007F);

    private static int s_startupFatalReported;

    internal static LibraryMigrationOutcome? StartupMigrationOutcome { get; private set; }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int MessageBoxW(IntPtr hWnd, string text, string caption, uint type);

    [STAThread]
    private static void Main(string[] args)
    {
        AppDomain.CurrentDomain.UnhandledException += (_, ev) =>
            App.AppendCrashLog(ResolveCrashLogDir(args), "APPDOMAIN", "Unhandled domain exception", ev.ExceptionObject as Exception);
        TaskScheduler.UnobservedTaskException += (_, ev) =>
        {
            App.AppendCrashLog(ResolveCrashLogDir(args), "TASK", "Unobserved task exception", ev.Exception);
            ev.SetObserved();
        };

        try
        {
            WinRT.ComWrappersSupport.InitializeComWrappers();

            // Run pending library location change before single-instance key calculation & SQLite open,
            // unless the user explicitly launched an isolated library via `--library <path>`.
            if (!LibraryLocation.HasCommandLineLibraryOverride(args))
            {
                var migration = LibraryLocation.ExecutePendingMigrationIfAny();
                if (migration is not null)
                {
                    StartupMigrationOutcome = migration;
                    if (!migration.Succeeded)
                    {
                        App.AppendCrashLog(ResolveCrashLogDir(args), "MIGRATION_ERROR", migration.ErrorMessage ?? "Unknown migration error");
                    }
                }
            }

            if (DecideRedirection(args))
                return;

            Microsoft.UI.Xaml.Application.Start(_ =>
            {
                var context = new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread());
                SynchronizationContext.SetSynchronizationContext(context);
                new App();
            });
        }
        catch (Exception ex)
        {
            ReportStartupFatal(ex, ResolveCrashLogDir(args), "STARTUP_FATAL");
        }
    }

    internal static StartupFailureKind ClassifyStartupFailure(Exception? ex)
    {
        if (ex is null) return StartupFailureKind.Generic;

        var visited = new HashSet<object?>(ReferenceEqualityComparer.Instance);
        var queue = new Queue<Exception>();
        queue.Enqueue(ex);

        int inspected = 0;
        while (queue.Count > 0 && inspected < 32)
        {
            var cur = queue.Dequeue();
            if (!visited.Add(cur)) continue;
            inspected++;

            if (cur is DllNotFoundException
                || cur.HResult is HRESULT_ERROR_MOD_NOT_FOUND or HRESULT_ERROR_PROC_NOT_FOUND)
            {
                return StartupFailureKind.MissingNativeRuntime;
            }

            if (cur is AggregateException agg)
            {
                foreach (var inner in agg.InnerExceptions)
                {
                    if (inner is not null) queue.Enqueue(inner);
                }
            }
            else if (cur.InnerException is not null)
            {
                queue.Enqueue(cur.InnerException);
            }
        }

        return StartupFailureKind.Generic;
    }

    internal static string FormatStartupFailureMessage(StartupFailureKind kind, string logPath)
    {
        if (kind == StartupFailureKind.MissingNativeRuntime)
        {
            return string.Join(
                "\n",
                L10n.T("语阅缺少系统运行组件（Microsoft Visual C++ 运行库），无法启动。"),
                L10n.T("是否立即打开微软官方页面下载安装？"),
                "",
                L10n.T("错误日志：") + logPath);
        }

        return L10n.T("语阅启动失败，请尝试重新打开。若问题持续，可将以下位置的错误日志发送给开发者：") + "\n" + logPath;
    }

    internal static void ReportStartupFatal(
        Exception? ex,
        string? dataDir = null,
        string tag = "STARTUP_FATAL",
        string? message = null)
    {
        string logDir = !string.IsNullOrWhiteSpace(dataDir)
            ? dataDir
            : ResolveCrashLogDir(Environment.GetCommandLineArgs());
        string logPath = Path.Combine(logDir, "yuyue.log");

        App.AppendCrashLog(
            logDir,
            tag,
            string.IsNullOrWhiteSpace(message) ? "Fatal error during application startup" : message,
            ex);

        if (Interlocked.Exchange(ref s_startupFatalReported, 1) != 0)
            return;
        if (!Environment.UserInteractive)
            return;

        EnsureStartupL10nInitialized();

        var kind = ClassifyStartupFailure(ex);
        string body = FormatStartupFailureMessage(kind, logPath);
        try
        {
            if (kind == StartupFailureKind.MissingNativeRuntime)
            {
                int choice = MessageBoxW(IntPtr.Zero, body, "语阅 Yuyue", MB_YESNO | MB_ICONERROR);
                if (choice == IDYES)
                {
                    try
                    {
                        Process.Start(new ProcessStartInfo
                        {
                            FileName = VcRedistDownloadUrl,
                            UseShellExecute = true,
                        });
                    }
                    catch { }
                }
            }
            else
            {
                MessageBoxW(IntPtr.Zero, body, "语阅 Yuyue", MB_OK | MB_ICONERROR);
            }
        }
        catch { }
    }

    private static void EnsureStartupL10nInitialized()
    {
        try
        {
            if (L10n.Revision != 0) return;
            string sysLang = LibraryService.SystemUiLanguage();
            if (sysLang == "en") L10n.IsEnglish = true;
            else if (sysLang == "zh-Hant") L10n.IsTraditional = true;
        }
        catch { }
    }

    private static string ResolveCrashLogDir(string[] args)
    {
        try { return LibraryLocation.Resolve(args).DataDir; }
        catch { return LibraryLocation.DefaultDataDir(); }
    }

    private static bool DecideRedirection(string[] args)
    {
        // When relaunching for language switch or library move, wait briefly for the exiting process to release its instance key.
        bool isRelaunch = args.Any(a => a == "--relaunch");
        string key = BuildInstanceKey(args);

        for (int attempt = 0; attempt < (isRelaunch ? 16 : 1); attempt++)
        {
            try
            {
                var keyInstance = AppInstance.FindOrRegisterForKey(key);
                if (keyInstance.IsCurrent)
                    return false;

                if (isRelaunch && attempt < 15)
                {
                    Thread.Sleep(250);
                    continue;
                }

                var activationArgs = AppInstance.GetCurrent().GetActivatedEventArgs();
                Task.Run(() => keyInstance.RedirectActivationToAsync(activationArgs).AsTask().Wait()).Wait(System.TimeSpan.FromSeconds(5));
                return true;
            }
            catch
            {
                return false;
            }
        }
        return false;
    }

    private static string BuildInstanceKey(string[] args)
    {
        var loc = LibraryLocation.Resolve(args);
        if (loc.Kind == LibraryLocationKind.Default)
            return "yuyue-desktop-main";

        return "yuyue-lib-" + LibraryLocation.ShortDirHash(loc.DataDir);
    }
}
