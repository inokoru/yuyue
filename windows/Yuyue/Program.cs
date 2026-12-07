using System.Runtime.InteropServices;
using Microsoft.UI.Dispatching;
using Microsoft.Windows.AppLifecycle;
using Yuyue.Core;

namespace Yuyue;

public static class Program
{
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
            string logDir = ResolveCrashLogDir(args);
            App.AppendCrashLog(logDir, "STARTUP_FATAL", "Fatal error during application startup", ex);
            try
            {
                MessageBoxW(
                    IntPtr.Zero,
                    $"语阅启动时遇到错误：{ex.Message}\n\n错误日志已保存到：\n{Path.Combine(logDir, "yuyue.log")}",
                    "语阅 Yuyue",
                    0x00000010); // MB_ICONERROR
            }
            catch { }
        }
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
