using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using WinRT.Interop;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Pdf;
using Yuyue.Reader;
using Yuyue.UI.Audiobook;
using Yuyue.UI.Library;
using Yuyue.UI.Pdf;
using Yuyue.UI.Reader;
using Yuyue.UI.Settings;
using Yuyue.UI.Shell;
using Yuyue.UI.Theatre;

namespace Yuyue;

public interface IDebugScreenshotCapable
{
    Task<bool> SaveCompositeScreenshotAsync(string path);
}

public partial class App : Application
{
    public static App CurrentApp => (App)Current;

    public LibraryService Library { get; private set; } = null!;

    private MainWindow? _mainWindow;
    private LibraryView? _libraryView;
    private readonly List<MainWindow> _secondaryWindows = [];
    private MiniPlayerWindow? _miniPlayerWindow;
    private DesktopCaptionWindow? _captionWindow;

    private DispatcherTimer? _syncTimer;
    private Microsoft.UI.Dispatching.DispatcherQueue? _uiQueue;
    private Windows.UI.ViewManagement.UISettings? _uiSettings;
    private object? _activeAudioClaimant;
    private Action? _pauseActiveAudio;
    private readonly ConditionalWeakTable<object, object> _claimOwners = new();
    private bool _exitingApp;
    private bool _startupCompleted;
    private bool _isHiddenInTray;
    private IMiniPlayerSource? _captionSubscribedSource;
    private bool _captionLocallyHidden;

    public bool IsExitingApp => _exitingApp;
    public IMiniPlayerSource? ActiveMiniPlayerSource { get; private set; }

    public void SetActiveMiniPlayerSource(IMiniPlayerSource? source)
    {
        var prev = _captionSubscribedSource;
        if (prev is not null)
        {
            try { prev.StateChanged -= OnMiniPlayerSourceStateChanged; } catch { }
            _captionSubscribedSource = null;
        }

        ActiveMiniPlayerSource = source;
        _miniPlayerWindow?.BindSource(source);

        if (source is not null)
        {
            _captionSubscribedSource = source;
            source.StateChanged += OnMiniPlayerSourceStateChanged;
            if (!DesktopCaptionService.Shared.IsSessionActive
                || string.IsNullOrEmpty(DesktopCaptionService.Shared.Line.Text))
            {
                DesktopCaptionService.Shared.UpdateFromMiniPlayerSource(source);
            }
            if (source.IsPlaying)
                TryAutoShowDesktopCaption();
        }
        else if (prev is not null && DesktopCaptionService.Shared.IsSessionActive
            && MatchesMiniPlayerSource(DesktopCaptionService.Shared.Line, prev))
        {
            DesktopCaptionService.Shared.EndPlayback();
        }

        foreach (var w in EnumerateAllShellWindows())
            w.DispatcherQueue.TryEnqueue(w.UpdateTaskbarThumbToolbar);
    }

    private static bool MatchesMiniPlayerSource(CaptionLiveLine line, IMiniPlayerSource src)
    {
        if (string.IsNullOrEmpty(line.BookId)) return false;
        if (string.Equals(line.BookId, src.SourceId, StringComparison.Ordinal)) return true;
        int colon = src.SourceId.IndexOf(':');
        return colon > 0
            && string.Equals(line.BookId, src.SourceId[(colon + 1)..], StringComparison.Ordinal);
    }

    private void OnMiniPlayerSourceStateChanged()
    {
        var q = _uiQueue;
        void Sync()
        {
            var src = _captionSubscribedSource;
            if (src is null) return;
            var cap = DesktopCaptionService.Shared;
            if (!cap.IsSessionActive || string.IsNullOrEmpty(cap.Line.Text))
            {
                cap.UpdateFromMiniPlayerSource(src);
            }
            else if (MatchesMiniPlayerSource(cap.Line, src)
                && cap.IsPlaying != src.IsPlaying)
            {
                cap.SetPlaying(src.IsPlaying);
            }
            if (src.IsPlaying)
                TryAutoShowDesktopCaption();
        }
        if (q is not null && !q.HasThreadAccess) q.TryEnqueue(Sync);
        else Sync();
    }

    private void TryAutoShowDesktopCaption()
    {
        if (_captionWindow is not null || _captionLocallyHidden) return;
        var settings = DesktopCaptionService.Shared.Settings;
        if (!settings.Enabled) return;
        if (settings.TriggerMode == CaptionTriggerMode.AlwaysWhilePlaying)
        {
            ShowDesktopCaption();
        }
        else if (settings.TriggerMode == CaptionTriggerMode.WhenReaderBackground && !HasForegroundShellWindow())
        {
            ShowDesktopCaption();
        }
    }

    public void ClearActiveMiniPlayerSource(IMiniPlayerSource? source)
    {
        if (source is not null && !ReferenceEquals(ActiveMiniPlayerSource, source)) return;
        SetActiveMiniPlayerSource(null);
    }

    public void ReleaseAudioClaim(object claimant)
    {
        if (claimant is null) return;
        object normClaimant = NormalizeClaimant(claimant);
        object? normActive = _activeAudioClaimant is not null ? NormalizeClaimant(_activeAudioClaimant) : null;
        if (ReferenceEquals(normActive, normClaimant) || ReferenceEquals(_activeAudioClaimant, claimant))
        {
            _activeAudioClaimant = null;
            _pauseActiveAudio = null;
        }
    }

    public void RestoreAndSelectTab(MainWindow? preferredOwner, ITabContent tab)
    {
        MainWindow? host = EnumerateAllShellWindows().FirstOrDefault(w => w.Tabs.Contains(tab)) ?? preferredOwner;
        if (host is null)
        {
            ShowShelf();
            return;
        }
        if (ReferenceEquals(host, _mainWindow) && _isHiddenInTray)
        {
            _isHiddenInTray = false;
            Library.SystemIntegration.RefreshTrayState();
            Library.Analytics.TrackAppReopened();
        }
        try
        {
            host.AppWindow.Show();
            if (host.AppWindow.Presenter is Microsoft.UI.Windowing.OverlappedPresenter op
                && op.State == Microsoft.UI.Windowing.OverlappedPresenterState.Minimized)
                op.Restore();
        }
        catch { }
        host.RequestVisibilityStateSync();
        host.Activate();
        BringWindowToFront(host);
        host.SelectTab(tab);
    }

    public void ShowMiniPlayer(IMiniPlayerSource? source = null)
    {
        if (source is not null) ActiveMiniPlayerSource = source;
        if (_miniPlayerWindow is null)
        {
            _miniPlayerWindow = new MiniPlayerWindow(Library);
            _miniPlayerWindow.Closed += (_, _) => _miniPlayerWindow = null;
        }
        _miniPlayerWindow.BindSource(ActiveMiniPlayerSource);
        _miniPlayerWindow.ApplyAppearance();
        _miniPlayerWindow.Activate();
        BringWindowToFront(_miniPlayerWindow);
    }

    public bool IsDesktopCaptionOpen => _captionWindow is not null;

    public void ShowDesktopCaption()
    {
        _captionLocallyHidden = false;
        DesktopCaptionService.Shared.RefreshCatalog();
        if (_captionWindow is null)
        {
            _captionWindow = new DesktopCaptionWindow(Library);
            _captionWindow.Closed += (_, _) => _captionWindow = null;
        }
        _captionWindow.SyncGeometry(snap: false);
        _captionWindow.Activate();
    }

    public void CloseDesktopCaption()
    {
        if (_captionWindow is not null)
        {
            try { _captionWindow.Close(); } catch { }
            _captionWindow = null;
        }
    }

    public void ToggleDesktopCaption()
    {
        if (_captionWindow is not null)
        {
            _captionLocallyHidden = true;
            _captionWindow.Close();
            _captionWindow = null;
            return;
        }
        _captionLocallyHidden = false;
        if (!DesktopCaptionService.Shared.Settings.Enabled)
            DesktopCaptionService.Shared.UpdateSettings(s => s with { Enabled = true });
        ShowDesktopCaption();
    }

    private IEnumerable<MainWindow> EnumerateAllShellWindows()
    {
        if (_mainWindow is not null) yield return _mainWindow;
        foreach (var w in _secondaryWindows.ToArray()) yield return w;
    }

    public void BindAudioClaimOwner(object child, object owner)
    {
        if (child is null || owner is null || ReferenceEquals(child, owner)) return;
        _claimOwners.AddOrUpdate(child, owner);
    }

    private object NormalizeClaimant(object claimant)
    {
        object cur = claimant;
        for (int i = 0; i < 4 && _claimOwners.TryGetValue(cur, out var owner) && !ReferenceEquals(cur, owner); i++)
            cur = owner;
        return cur;
    }

    public void ClaimAudioPlayback(object claimant, Action pauseCallback)
    {
        object normClaimant = NormalizeClaimant(claimant);
        object? normActive = _activeAudioClaimant is not null ? NormalizeClaimant(_activeAudioClaimant) : null;
        if (normActive is not null && !ReferenceEquals(normActive, normClaimant))
        {
            try { _pauseActiveAudio?.Invoke(); } catch { }
        }
        if (!ReferenceEquals(normActive, normClaimant) || ReferenceEquals(claimant, normClaimant))
            _pauseActiveAudio = pauseCallback;
        _activeAudioClaimant = normClaimant;
    }

    public string? GetActiveAudioBookId()
    {
        if (Library?.SystemIntegration.IsAudioPlaying != true) return null;
        foreach (var w in EnumerateAllShellWindows())
        {
            foreach (var tab in w.Tabs)
            {
                if (tab.IsAudioPlaying && !string.IsNullOrEmpty(tab.BookId))
                    return tab.BookId;
            }
        }
        return null;
    }

    public bool IsPodcastActiveAudioOwner() =>
        Library?.SystemIntegration.IsAudioPlaying == true
        && _libraryView is not null
        && _libraryView.IsAudioPlaying;

    public void ActivateActiveAudioSurface()
    {
        if (IsPodcastActiveAudioOwner())
        {
            ShowShelf();
            _libraryView?.SwitchTab("podcasts");
            return;
        }
        if (ActiveMiniPlayerSource is not null)
        {
            try
            {
                ActiveMiniPlayerSource.JumpToSource();
                return;
            }
            catch (ObjectDisposedException)
            {
                SetActiveMiniPlayerSource(null);
            }
        }
        foreach (var w in EnumerateAllShellWindows())
        {
            var playingTab = w.Tabs.FirstOrDefault(t => t.IsAudioPlaying);
            if (playingTab is not null)
            {
                RestoreAndSelectTab(w, playingTab);
                return;
            }
        }
        ShowShelf();
    }

    public void CloseBookWindows(string bookId)
    {
        if (string.IsNullOrEmpty(bookId)) return;
        foreach (var w in EnumerateAllShellWindows())
        {
            var tab = w.FindTabByBookId(bookId);
            if (tab is not null)
                _ = w.CloseTabAsync(tab, recordHistory: false);
        }
    }

    public void OpenBookRecordInPrimaryShelf(string bookId, string? subTab = null)
    {
        _libraryView?.OpenBookRecord(bookId, subTab);
    }

    public App()
    {
        InitializeComponent();
        UnhandledException += OnUnhandledException;
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        try
        {
            OnLaunchedCore(args);
            _startupCompleted = true;
        }
        catch (Exception ex)
        {
            Program.ReportStartupFatal(ex, Library?.DataDir, "STARTUP_LAUNCH");
            Environment.Exit(1);
        }
    }

    private void OnLaunchedCore(LaunchActivatedEventArgs args)
    {
        Library = new LibraryService();
        ApplyUiTypography();
        ApplyAccentResources();

        Library.Sync.LibraryChanged += () => _uiQueue?.TryEnqueue(() =>
        {
            _libraryView?.RefreshBooks();
            DesktopCaptionService.Shared.ReloadSettings();
            DesktopCaptionService.Shared.RefreshCatalog();
        });
        Library.Sync.StatusChanged += () => _mainWindow?.DispatcherQueue.TryEnqueue(() => _libraryView?.UpdateSyncFooter());
        Library.WatchedFolder.Imported += () => _mainWindow?.DispatcherQueue.TryEnqueue(() => _libraryView?.RefreshBooks());
        Library.Fonts.Changed += () =>
        {
            string uiFont = Library.Prefs.UiFont;
            if (!string.IsNullOrWhiteSpace(uiFont) &&
                !string.Equals(uiFont, UiTypography.DefaultFontId, StringComparison.OrdinalIgnoreCase))
            {
                _uiQueue?.TryEnqueue(() =>
                {
                    string curUiFont = Library.Prefs.UiFont;
                    bool fellBack = false;
                    if (!Library.Fonts.IsReady(curUiFont) && !Library.Fonts.IsDownloading(curUiFont) && Library.Fonts.FindPack(curUiFont) is null)
                    {
                        Library.Prefs.UiFont = UiTypography.DefaultFontId;
                        Library.SavePrefs();
                        curUiFont = UiTypography.DefaultFontId;
                        fellBack = true;
                    }
                    string? nextSource = Library.Fonts.ResolveUiFontSource(curUiFont);
                    if (fellBack || !string.Equals(nextSource, UiTypography.ActiveFontSource, StringComparison.Ordinal))
                        BroadcastAppearanceChanged();
                });
            }
        };

        var cliArgs = Environment.GetCommandLineArgs();
        bool startBackground = cliArgs.Any(a => a == "--background");
        _isHiddenInTray = startBackground;
        Library.Analytics.TrackAppLaunch(startBackground);

        var uiQueue = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread();
        _uiQueue = uiQueue;
        Library.SystemIntegration.AttachUiQueue(uiQueue);
        try
        {
            _uiSettings = new Windows.UI.ViewManagement.UISettings();
            _uiSettings.ColorValuesChanged += (_, _) => uiQueue.TryEnqueue(BroadcastAppearanceChanged);
            _uiSettings.TextScaleFactorChanged += (_, _) => uiQueue.TryEnqueue(() =>
            {
                Library.ApplyUiLanguage();
                BroadcastAppearanceChanged();
            });
        }
        catch { }

        Library.SystemIntegration.IsMainWindowHiddenInTray = () => _isHiddenInTray;
        Library.SystemIntegration.ShowShelfCallback = () => uiQueue.TryEnqueue(ShowShelf);
        Library.SystemIntegration.OpenSettingsCallback = () => uiQueue.TryEnqueue(() =>
        {
            if (_isHiddenInTray)
            {
                _isHiddenInTray = false;
                Library.SystemIntegration.RefreshTrayState();
                Library.Analytics.TrackAppReopened();
            }
            OpenSettings("general");
        });
        Library.SystemIntegration.PlayPodcastIssueCallback = id => uiQueue.TryEnqueue(() => OpenPodcastIssue(id));
        DesktopCaptionService.Shared.Attach(Library, uiQueue);
        DesktopCaptionService.Shared.OnOpenSettings = () => uiQueue.TryEnqueue(() => OpenSettings("tools/caption"));
        DesktopCaptionService.Shared.OnPlaybackBecameActive = () => uiQueue.TryEnqueue(TryAutoShowDesktopCaption);
        DesktopCaptionService.Shared.OnPlayBook = (bookId, ensurePlaying) =>
        {
            if (_uiQueue is not null && !_uiQueue.HasThreadAccess)
            {
                _uiQueue.TryEnqueue(() =>
                {
                    if (!PlayBookInBackground(bookId, ensurePlaying))
                        OpenBook(bookId, autoListen: true);
                });
                return true;
            }
            return PlayBookInBackground(bookId, ensurePlaying);
        };
        Library.SystemIntegration.ToggleCaptionCallback = () => uiQueue.TryEnqueue(ToggleDesktopCaption);
        Library.SystemIntegration.ToggleCaptionLockCallback = () => uiQueue.TryEnqueue(() =>
            DesktopCaptionService.Shared.SetLocked(!DesktopCaptionService.Shared.Locked));
        Library.SystemIntegration.MarkCaptionHeardCallback = () => uiQueue.TryEnqueue(() =>
            DesktopCaptionService.Shared.TriggerMarkHeard());
        Library.SystemIntegration.JumpToCaptionSourceCallback = () => uiQueue.TryEnqueue(() =>
            DesktopCaptionService.Shared.TriggerJumpToSource());
        Library.SystemIntegration.OpenCaptionSettingsCallback = () => uiQueue.TryEnqueue(() => OpenSettings("tools/caption"));
        Library.SystemIntegration.OpenCaptionBookPickerCallback = () => uiQueue.TryEnqueue(() =>
        {
            if (DesktopCaptionService.Shared.Locked)
                DesktopCaptionService.Shared.SetLocked(false);
            ShowDesktopCaption();
            DesktopCaptionService.Shared.OnRequestBookPicker?.Invoke();
        });
        Library.SystemIntegration.IsCaptionVisible = () => IsDesktopCaptionOpen;
        Library.SystemIntegration.IsCaptionLocked = () => DesktopCaptionService.Shared.Locked;
        Library.SystemIntegration.RegisterCaptionHotKeys();
        Library.SystemIntegration.ExitAppCallback = () => uiQueue.TryEnqueue(ExitApplicationCleanly);

        try { Microsoft.Windows.AppLifecycle.AppInstance.GetCurrent().Activated += OnInstanceActivated; } catch { }

        uiQueue.TryEnqueue(
            Microsoft.UI.Dispatching.DispatcherQueuePriority.Low,
            () => ReaderWebViewHost.PrewarmAsync(Library.DataDir));
        Library.Ecdict.PrewarmAsync();
        Speech.AudioPlayer.PrewarmVoicesAsync();
        _ = Task.Run(() => WindowsFileAssociations.UpgradeLegacyDefaultIconsIfNeeded());

        if (startBackground)
            Library.SystemIntegration.EnsureTrayVisible(forceVisible: true);
        else
            ShowShelf();

        if (!startBackground && _mainWindow is not null)
        {
            var migration = Program.StartupMigrationOutcome;
            if (migration is not null)
            {
                string msg = migration.Succeeded
                    ? (migration.MovedData ? $"书库已迁移至：{migration.TargetDir}" : $"已切换书库至：{migration.TargetDir}")
                    : $"书库位置更改失败：{migration.ErrorMessage}";
                _mainWindow.ShowToast(msg);
            }
            else if (Library.Secrets.DecryptionFailedOnLoad)
            {
                _mainWindow.ShowToast("检测到便携书库在新电脑打开，同步密码与 API 密钥需在本机重新填写");
            }
        }

        if (Library.Sync.IsEnabled) _ = Library.Sync.SyncNowAsync();
        if (Library.Kosync.IsEnabled) _ = Library.Kosync.SyncAllAsync();
        Library.Kosync.ProgressChanged += () => NotifyShelfRefresh();
        _ = Library.Updates.CheckForUpdatesAsync(manual: false);
        _syncTimer = new DispatcherTimer { Interval = SyncService.KeepUpInterval };
        _syncTimer.Tick += (_, _) =>
        {
            if (HasForegroundShellWindow())
            {
                if (Library.Sync.IsEnabled) Library.Sync.OnForeground();
                if (Library.Kosync.IsEnabled) Library.Kosync.OnForeground();
            }
        };
        _syncTimer.Start();

        var files = new List<string>();
        string? deepLinkUri = null;
        bool openSettings = false;
        string? settingsPage = null;
        string? shelfTab = null;
        string? viewModeOverride = null;
#if DEBUG
        bool seedDemo = false;
        string? debugOpenQuery = null;
        string? debugSplitQuery = null;
        string? debugRecordQuery = null;
        string? debugRecordTab = null;
        string? debugPanel = null;
        string? debugLeftPanel = null;
        bool debugListenBar = false;
        bool debugQuickSearch = false;
        string? debugTheme = null;
        string? debugSettingsDialog = null;
        uint? debugSection = null;
        string? tocBenchPath = null;
#endif
        for (int i = 1; i < cliArgs.Length; i++)
        {
            if (cliArgs[i] == "--library") { i++; continue; }
            if (cliArgs[i] == "--background" || cliArgs[i] == "--relaunch") continue;
            if (cliArgs[i] == "--tab" && i + 1 < cliArgs.Length) { shelfTab = cliArgs[++i]; continue; }
            if (cliArgs[i] == "--view" && i + 1 < cliArgs.Length) { viewModeOverride = cliArgs[++i]; continue; }
#if DEBUG
            if (cliArgs[i] == "--seed-demo") { seedDemo = true; continue; }
            if (cliArgs[i] == "--open" && i + 1 < cliArgs.Length) { debugOpenQuery = cliArgs[++i]; continue; }
            if (cliArgs[i] == "--split" && i + 1 < cliArgs.Length) { debugSplitQuery = cliArgs[++i]; continue; }
            if (cliArgs[i] == "--record" && i + 1 < cliArgs.Length) { debugRecordQuery = cliArgs[++i]; continue; }
            if (cliArgs[i] == "--record-tab" && i + 1 < cliArgs.Length) { debugRecordTab = cliArgs[++i]; continue; }
            if (cliArgs[i] == "--section" && i + 1 < cliArgs.Length && uint.TryParse(cliArgs[++i], out var ds)) { debugSection = ds; continue; }
            if (cliArgs[i] == "--panel" && i + 1 < cliArgs.Length) { debugPanel = cliArgs[++i]; continue; }
            if (cliArgs[i] == "--left-panel" && i + 1 < cliArgs.Length) { debugLeftPanel = cliArgs[++i]; continue; }
            if (cliArgs[i] == "--listen-bar") { debugListenBar = true; continue; }
            if (cliArgs[i] == "--quick-search") { debugQuickSearch = true; continue; }
            if (cliArgs[i] == "--settings-dialog" && i + 1 < cliArgs.Length) { debugSettingsDialog = cliArgs[++i]; continue; }
            if (cliArgs[i] == "--dark") { debugTheme = "dark"; continue; }
            if (cliArgs[i] == "--light") { debugTheme = "light"; continue; }
            if (cliArgs[i] == "--toc-bench" && i + 1 < cliArgs.Length) { tocBenchPath = cliArgs[++i]; continue; }
#endif
            if (cliArgs[i] == "--settings")
            {
                openSettings = true;
                if (i + 1 < cliArgs.Length && !cliArgs[i + 1].StartsWith("-") && !File.Exists(cliArgs[i + 1]))
                    settingsPage = cliArgs[++i];
                continue;
            }
            if (cliArgs[i].StartsWith("yuyue://", StringComparison.OrdinalIgnoreCase))
            {
                deepLinkUri = cliArgs[i];
                continue;
            }
            if (File.Exists(cliArgs[i])) files.Add(cliArgs[i]);
        }

        if (!string.IsNullOrWhiteSpace(viewModeOverride))
        {
            Library.Prefs.ShelfViewMode = viewModeOverride;
            Library.SavePrefs();
            _libraryView?.ApplyAppearance();
        }

#if DEBUG
        if (!string.IsNullOrEmpty(debugTheme))
        {
            Library.Prefs.ThemeMode = debugTheme;
            Library.SavePrefs();
            BroadcastAppearanceChanged();
        }
        if (seedDemo) SeedDemoLibrary();
#endif

#if DEBUG
        if (!string.IsNullOrEmpty(tocBenchPath))
        {
            _ = RunTocBenchLaunchAsync(tocBenchPath, files.ToList());
            files.Clear();
        }
        else
#endif
        if (files.Count > 0 && _libraryView is not null)
        {
            _ = _libraryView.ImportPathsAsync(files, openFirst: true, source: "share_in");
        }
#if DEBUG
        else if (!string.IsNullOrEmpty(debugOpenQuery))
        {
            BookSummary? MatchBook(string q) => Library.GetKeptBooks().FirstOrDefault(b =>
                b.Title.Contains(q, StringComparison.OrdinalIgnoreCase) ||
                b.Id.Contains(q, StringComparison.OrdinalIgnoreCase) ||
                b.Authors.Any(a => a.Contains(q, StringComparison.OrdinalIgnoreCase)) ||
                (q.Equals("hlm", StringComparison.OrdinalIgnoreCase) && b.Authors.Any(a => a.Contains("Cao", StringComparison.OrdinalIgnoreCase))));

            var match = MatchBook(debugOpenQuery);
            if (match is not null)
            {
                string? splitId = !string.IsNullOrEmpty(debugSplitQuery) ? MatchBook(debugSplitQuery)?.Id : null;
                OpenBook(match.Id, section: debugSection, splitBookId: splitId);
                if (_mainWindow?.FindTabByBookId(match.Id) is ReaderTabView rtab)
                {
                    if (!string.IsNullOrEmpty(debugLeftPanel)) rtab.PrimaryPane.OpenLeftPane(debugLeftPanel);
                    rtab.PrimaryPane.ConfigureDebugView(debugPanel, debugListenBar);
                }
            }
        }
#endif
        else if (!startBackground && !openSettings && shelfTab is null)
        {
            if (Library.Prefs.RestoreLastTabs && Library.Prefs.LastOpenTabs.Count > 0)
            {
                var existingIds = Library.GetShelfBooks().Select(b => b.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
                foreach (var saved in Library.Prefs.LastOpenTabs.Take(6))
                {
                    if (!existingIds.Contains(saved.BookId)) continue;
                    if (string.Equals(saved.Kind, "theatre", StringComparison.OrdinalIgnoreCase))
                        OpenTheatreTab(saved.BookId);
                    else
                        OpenBook(saved.BookId, splitBookId: saved.SplitBookId);
                }
            }
        }

#if DEBUG
        if (!string.IsNullOrEmpty(debugRecordQuery))
        {
            var recMatch = Library.GetKeptBooks().FirstOrDefault(b =>
                b.Title.Contains(debugRecordQuery, StringComparison.OrdinalIgnoreCase) ||
                b.Id.Contains(debugRecordQuery, StringComparison.OrdinalIgnoreCase) ||
                (debugRecordQuery.Equals("hlm", StringComparison.OrdinalIgnoreCase) && b.Authors.Any(a => a.Contains("Cao", StringComparison.OrdinalIgnoreCase))));
            if (recMatch is not null)
            {
                ShowShelf();
                _libraryView?.OpenBookRecord(recMatch.Id, debugRecordTab);
            }
        }
#endif

        if (shelfTab is not null)
        {
            ShowShelf();
            _libraryView?.SwitchTab(shelfTab);
        }

        if (openSettings)
            OpenSettings(settingsPage ?? "general");

#if DEBUG
        if (!string.IsNullOrEmpty(debugSettingsDialog) && _mainWindow?.ActiveTab is SettingsView sv)
            sv.OpenDebugDialog(debugSettingsDialog);

        if (debugQuickSearch && _mainWindow is { } qsWin)
        {
            qsWin.DispatcherQueue.TryEnqueue(async () =>
            {
                await Task.Delay(350);
                if (qsWin.WindowXamlRoot is { } xr)
                    _ = Shelf.QuickSearchDialog.ShowAsync(xr, Library, qsWin.ActiveTab?.BookId);
            });
        }
#endif

        if (!string.IsNullOrEmpty(deepLinkUri))
            HandleDeepLink(deepLinkUri);

#if DEBUG
        if (Environment.GetEnvironmentVariable("YUYUE_DUMP_WINDOW") is string dumpWinPath && !string.IsNullOrEmpty(dumpWinPath))
            _ = DumpActiveWindowForDebugAsync(dumpWinPath);
#endif
    }

#if DEBUG
    private async Task DumpActiveWindowForDebugAsync(string path)
    {
        bool hasReader = _mainWindow?.ActiveTab is ReaderTabView;
        int baseWait = hasReader ? 5200 : 1400;
        if (int.TryParse(Environment.GetEnvironmentVariable("YUYUE_DUMP_DELAY_MS"), out int customDelay) && customDelay >= 200)
            baseWait = customDelay;
        await Task.Delay(baseWait);

        MainWindow? activeWin = _secondaryWindows.LastOrDefault() ?? _mainWindow;
        if (activeWin is not null)
        {
            try { await activeWin.SaveCompositeScreenshotAsync(path); } catch { }
        }
        if (Environment.GetEnvironmentVariable("YUYUE_DUMP_EXIT") == "1")
        {
            await Task.Delay(120);
            ExitApplicationCleanly();
        }
    }

    private async Task RunTocBenchLaunchAsync(string outputPath, List<string> importFiles)
    {
        try
        {
            await Task.Delay(400);
            if (importFiles.Count == 0)
                throw new InvalidOperationException("--toc-bench requires an EPUB path to import");
            var book = Library.ImportBook(importFiles[0]);
            OpenBook(book.Id, section: 0);
            ReaderTabView? rtab = null;
            for (int i = 0; i < 150; i++)
            {
                rtab = _mainWindow?.FindTabByBookId(book.Id) as ReaderTabView;
                if (rtab is not null) break;
                await Task.Delay(100);
            }
            if (rtab is null)
                throw new TimeoutException("reader tab did not open for TOC bench");
            await rtab.PrimaryPane.RunTocBenchAsync(outputPath);
        }
        catch (Exception ex)
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(outputPath)!);
                await File.WriteAllTextAsync(outputPath, System.Text.Json.JsonSerializer.Serialize(new { error = ex.ToString() }));
            }
            catch { }
        }
        finally
        {
            try { ExitApplicationCleanly(); } catch { Environment.Exit(0); }
        }
    }

    private void SeedDemoLibrary()
    {
        if (Library.GetShelfBooks().Count > 0) return;
        string repoRoot = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "..", "..", "..", "..", "..", "..", ".."));
        string fixtures = Path.Combine(repoRoot, "fixtures", "books");
        if (!Directory.Exists(fixtures)) return;

        string? hlmId = null, gatsbyId = null, prideId = null, beiyingId = null, pdfId = null;
        foreach (var file in new[] { "hongloumeng.epub", "great-gatsby.epub", "pride-and-prejudice.epub", "beiying.epub", "sample.pdf" })
        {
            string full = Path.Combine(fixtures, file);
            if (!File.Exists(full)) continue;
            try
            {
                var b = Library.ImportBook(full);
                if (file.StartsWith("hongloumeng")) hlmId = b.Id;
                else if (file.StartsWith("great-gatsby")) gatsbyId = b.Id;
                else if (file.StartsWith("pride")) prideId = b.Id;
                else if (file.StartsWith("beiying")) beiyingId = b.Id;
                else { pdfId = b.Id; Library.SetStatus(b.Id, ReadingStatus.Finished); }
            }
            catch { }
        }

        if (pdfId is not null)
        {
            try
            {
                string? pdfPath = Library.TryOriginalFile(pdfId);
                if (!string.IsNullOrEmpty(pdfPath) && File.Exists(pdfPath))
                {
                    var layout = PdfInfoReader.ExtractPageLayout(pdfPath, 0);
                    Library.Core.SetPdfInfo(pdfId, new PdfInfo(5, "sample", [], (ulong)Math.Max(100, layout.Text.Length * 5), null));
                    var sents = YuyueCoreMethods.PageSentences(layout.Text);
                    var body = sents.Where(s => s.Text.Trim().Length >= 10).ToArray();
                    if (body.Length >= 1)
                        Library.AddMark(pdfId, 0, new TextPoint(0, body[0].Start), new TextPoint(0, body[0].End), body[0].Text.Trim(), MarkStyle.Yellow, null);
                    if (body.Length >= 5)
                        Library.AddMark(pdfId, 0, new TextPoint(0, body[4].Start), new TextPoint(0, body[4].End), body[4].Text.Trim(), MarkStyle.Wave, "平淡白描里全是沉重。");
                }
            }
            catch { }
        }

        if (beiyingId is not null) Library.SetStatus(beiyingId, ReadingStatus.Finished);
        if (prideId is not null) Library.SetStatus(prideId, ReadingStatus.Want);

        uint PickProseSection(string id, double targetRatio)
        {
            var d = Library.GetBookDetail(id);
            int start = Math.Clamp((int)Math.Round(d.Sections.Length * targetRatio), 0, Math.Max(0, d.Sections.Length - 1));
            for (int offset = 0; offset < d.Sections.Length; offset++)
            {
                uint cand = (uint)((start + offset) % Math.Max(1, d.Sections.Length));
                var sents = Library.GetSpokenSentences(id, cand);
                if (sents.Count >= 10 && sents.Sum(s => s.Length) >= 900) return cand;
            }
            return (uint)start;
        }

        if (gatsbyId is not null)
        {
            Library.SetStatus(gatsbyId, ReadingStatus.Reading);
            uint gSec = PickProseSection(gatsbyId, 0.24);
            Library.SaveProgress(gatsbyId, gSec, 280);
            Library.AddTime(gatsbyId, gSec, 1260, 420);
            try
            {
                Library.AddWord("vulnerable", "/ˈvʌlnərəbl/", "adj. 易受伤害的；脆弱的", gatsbyId, gSec, 0, "In my younger and more vulnerable years my father gave me some advice.");
                var w2 = Library.AddWord("consequence", "/ˈkɒnsɪkwəns/", "n. 结果；重要性", gatsbyId, gSec, 2, "Reserving judgments is a matter of infinite hope.");
                Library.SetWordKnown(w2.Word, true);
            }
            catch { }
        }

        if (hlmId is not null)
        {
            Library.SetStatus(hlmId, ReadingStatus.Reading);
            uint sec = PickProseSection(hlmId, 0.36);
            Library.SaveProgress(hlmId, sec, 0);
            Library.AddTime(hlmId, sec, 2400, 900);
            try
            {
                var sents = Library.GetSpokenSentences(hlmId, sec);
                if (sents.Count >= 5)
                {
                    string s0 = sents[1];
                    string s1 = sents[2];
                    string s2 = sents[4];
                    Library.AddMark(hlmId, sec, new TextPoint(1, 0), new TextPoint(1, (uint)Math.Min(28, s0.Length)), s0[..Math.Min(28, s0.Length)], MarkStyle.Yellow, null);
                    Library.AddMark(hlmId, sec, new TextPoint(2, 0), new TextPoint(2, (uint)Math.Min(32, s1.Length)), s1[..Math.Min(32, s1.Length)], MarkStyle.Wave, "所有的伏笔都在不经意的闲笔里悄然种下。");
                    Library.AddMark(hlmId, sec, new TextPoint(4, 0), new TextPoint(4, (uint)Math.Min(26, s2.Length)), s2[..Math.Min(26, s2.Length)], MarkStyle.Pink, "读懂热闹很容易，读出苍凉却要走很远的路。");
                }
            }
            catch { }
        }

        try
        {
            var c1 = Library.CreateCollection("文学经典", hlmId);
            if (beiyingId is not null) Library.SetInCollection(c1.Id, beiyingId, true);
            var c2 = Library.CreateCollection("英文原版", gatsbyId);
            if (prideId is not null) Library.SetInCollection(c2.Id, prideId, true);
            Library.CreateCollection("睡前读物", beiyingId);
            Library.Prefs.PinnedCollectionIds = [c1.Id, c2.Id];
            Library.SavePrefs();
        }
        catch { }

        _libraryView?.RefreshBooks();
    }
#endif

    [DllImport("user32.dll")]
    private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool IsIconic(IntPtr hWnd);

    private const int SW_RESTORE = 9;

    private static void BringWindowToFront(Window win)
    {
        try
        {
            IntPtr hwnd = WindowNative.GetWindowHandle(win);
            if (hwnd != IntPtr.Zero)
            {
                if (IsIconic(hwnd)) ShowWindow(hwnd, SW_RESTORE);
                SetForegroundWindow(hwnd);
            }
        }
        catch { }
    }

    public void RelaunchApplication() => ShutdownAndExit(relaunch: true, skipAutoStagedUpdate: true);

    public void ExitForUpdateInstall() => ShutdownAndExit(relaunch: false, skipAutoStagedUpdate: true);

    private void ExitApplicationCleanly() => ShutdownAndExit(relaunch: false, skipAutoStagedUpdate: false);

    private void ShutdownAndExit(bool relaunch, bool skipAutoStagedUpdate = false)
    {
        if (_exitingApp) return;
        _exitingApp = true;
        try { _syncTimer?.Stop(); } catch { }
        try { _headlessAudioSession?.Dispose(); _headlessAudioSession = null; } catch { }
        try { _pauseActiveAudio?.Invoke(); } catch { }
        try { _mainWindow?.SaveWindowGeometry(flush: true); } catch { }
        if (_mainWindow is not null && Library.Prefs.RestoreLastTabs)
        {
            Library.Prefs.LastOpenTabs = _mainWindow.CaptureOpenTabsState();
            Library.SavePrefs();
        }
        try { _miniPlayerWindow?.Close(); } catch { }
        try { _captionWindow?.Close(); } catch { }
        foreach (var w in _secondaryWindows.ToArray())
            try { w.ForceCloseWindow(); } catch { }
        try { _mainWindow?.ForceCloseWindow(); } catch { }
        try { WebView2VirtualDesktopGuard.Shutdown(); } catch { }
        try { Library?.Sync.FlushBeforeExit(SyncService.ExitFlushTimeout); } catch { }
        var updates = Library?.Updates;
        try { Library?.Dispose(); } catch { }

        if (!relaunch && !skipAutoStagedUpdate && updates is not null && updates.IsStaged)
        {
            try { updates.LaunchStagedInstaller(relaunch: false); } catch { }
        }
        else if (relaunch)
        {
            try
            {
                string? exePath = Environment.ProcessPath;
                if (!string.IsNullOrEmpty(exePath))
                {
                    System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo
                    {
                        FileName = exePath,
                        Arguments = "--relaunch",
                        UseShellExecute = true,
                    });
                }
            }
            catch { }
        }

        Environment.Exit(0);
    }

    private void CheckExitIfAllWindowsClosed()
    {
        if (_exitingApp) return;
        if (_mainWindow is not null || _secondaryWindows.Count > 0) return;
        if (_isHiddenInTray) return;
        if (Library?.Prefs.AutoLaunchOnLogin == true && Library.Prefs.CloseWindowBehavior != "exit") return;
        ExitApplicationCleanly();
    }

    private MainWindow EnsureMainWindow()
    {
        if (_mainWindow is not null) return _mainWindow;

        var win = new MainWindow(Library, isPrimaryShell: true);
        _libraryView = new LibraryView(win, Library);
        win.AddTab(_libraryView, select: true);

        win.SettingsTabFactory = page => new SettingsView(win, Library, page, win.CloseSettings);
        win.FilesDroppedHandler = async paths =>
        {
            if (_libraryView is not null)
            {
                string? colId = win.ActiveTab is LibraryView lv ? lv.ActiveCollectionId : null;
                await _libraryView.ImportPathsAsync(paths, openFirst: false, source: "drag_drop", targetCollectionId: colId);
            }
        };
        win.TabTearOutRequested += TearOutTabToNewWindow;
        win.ShellWindowClosingToTray += _ =>
        {
            _isHiddenInTray = true;
            Library.SystemIntegration.RefreshTrayState();
            Library.Analytics.TrackAppBackgrounded();
            Library.Sync.PushIfDirty();
            Library.Kosync.PushIfDirty();
        };
        HookSyncLifecycle(win);
        win.Closed += (_, _) =>
        {
            _mainWindow = null;
            _libraryView = null;
            CheckExitIfAllWindowsClosed();
        };

        _mainWindow = win;
        return win;
    }

    public void ShowShelf()
    {
        var win = EnsureMainWindow();
        if (_isHiddenInTray)
        {
            _isHiddenInTray = false;
            Library.SystemIntegration.RefreshTrayState();
            Library.Analytics.TrackAppReopened();
        }
        try { win.AppWindow.Show(); } catch { }
        win.RequestVisibilityStateSync();
        win.Activate();
        BringWindowToFront(win);
        if (_libraryView is not null) win.SelectTab(_libraryView);
    }

    public void OpenPodcastIssue(string issueId)
    {
        ShowShelf();
        _libraryView?.OpenPodcastInline(issueId);
    }

    public void TryOpenBookFromAnywhere(BookSummary book, bool autoListen = false, uint? section = null, int? sentence = null, string? askQuestion = null, string? searchQuery = null)
    {
        if (book.Record || !book.Available)
        {
            ShowShelf();
            _libraryView?.TryOpenBook(book, autoListen, section, sentence, askQuestion, searchQuery);
            return;
        }
        OpenBook(book.Id, autoListen, section, sentence, askQuestion, searchQuery);
    }

    public void OpenBookInNewWindow(string bookId, bool autoListen = false)
    {
        OpenBook(bookId, autoListen, forceNewWindow: true);
    }

    public void TearOutTabToNewWindow(MainWindow source, ITabContent tab)
    {
        if (!source.CanTearOutTab(tab)) return;

        // Defer by one UI turn so any open tab MenuFlyout / reader More Flyout / pointer-drag release
        // on the source window finishes dismissing and restoring focus BEFORE we activate the new window.
        var queue = source.DispatcherQueue ?? _uiQueue;
        if (queue is not null)
            queue.TryEnqueue(() => TearOutTabToNewWindowCore(source, tab));
        else
            TearOutTabToNewWindowCore(source, tab);
    }

    private void TearOutTabToNewWindowCore(MainWindow source, ITabContent tab)
    {
        if (!source.CanTearOutTab(tab)) return;

        // Prefer recreating a fresh tab instance directly inside the new MainWindow instead of reparenting
        // live XAML elements (especially WebView2 and attached Flyouts) across HWND / XamlRoot boundaries.
        // WinUI 3's WebView2 caches m_xamlHostHwnd on first load and never rebinds it after cross-window
        // reparenting (microsoft-ui-xaml#7335/#9175), causing clicks on overlapping windows to steal focus
        // back to the source window.
        var transferFactory = tab.PrepareWindowTransfer();
        if (transferFactory is not null)
        {
            if (!source.CloseTabForTransfer(tab)) return;
            var win = CreateSecondaryWindow(cascadeAnchor: source);
            ITabContent recreated;
            try
            {
                recreated = transferFactory(win);
            }
            catch
            {
                try { win.ForceCloseWindow(); } catch { }
                throw;
            }
            win.AddTab(recreated, select: true);
            try { win.AppWindow.Show(); } catch { }
            win.Activate();
            BringWindowToFront(win);
            return;
        }

        var detached = source.DetachTabForTransfer(tab);
        if (detached is null) return;
        var fallbackWin = CreateSecondaryWindow(cascadeAnchor: source);
        detached.SetOwnerWindow(fallbackWin);
        fallbackWin.AddTab(detached, select: true);
        try { fallbackWin.AppWindow.Show(); } catch { }
        fallbackWin.Activate();
        BringWindowToFront(fallbackWin);
    }

    private MainWindow CreateSecondaryWindow(MainWindow? cascadeAnchor = null)
    {
        var win = new MainWindow(Library, isPrimaryShell: false, cascadeAnchor: cascadeAnchor);
        win.SettingsTabFactory = page => new SettingsView(win, Library, page, win.CloseSettings);
        win.FilesDroppedHandler = async paths =>
        {
            ShowShelf();
            if (_libraryView is not null)
                await _libraryView.ImportPathsAsync(paths, openFirst: false, source: "drag_drop");
        };
        win.TabTearOutRequested += TearOutTabToNewWindow;
        HookSyncLifecycle(win);
        win.Closed += (_, _) =>
        {
            _secondaryWindows.Remove(win);
            CheckExitIfAllWindowsClosed();
        };
        _secondaryWindows.Add(win);
        return win;
    }

    private bool HasForegroundShellWindow()
    {
        if (_isHiddenInTray) return false;
        foreach (var w in EnumerateAllShellWindows())
        {
            if (w.IsForegroundWindow()) return true;
        }
        return false;
    }

    private void HookSyncLifecycle(MainWindow win)
    {
        win.Activated += (_, args) =>
        {
            if (_exitingApp) return;
            var sync = Library?.Sync is { IsEnabled: true } enabledSync ? enabledSync : null;
            if (args.WindowActivationState != WindowActivationState.Deactivated)
            {
                sync?.OnForeground();
                _ = Library?.Updates.CheckIfDueAsync();
            }
            else
            {
                // Defer slightly so switching between primary/secondary Yuyue windows settles first.
                win.DispatcherQueue?.TryEnqueue(() =>
                {
                    if (_exitingApp || HasForegroundShellWindow()) return;
                    sync?.PushIfDirty();
                    if (DesktopCaptionService.Shared.IsPlaying)
                        TryAutoShowDesktopCaption();
                });
            }
        };
    }

    private HeadlessBookAudioSession? _headlessAudioSession;

    /// <summary>
    /// Starts or toggles background playback for <paramref name="bookId"/> directly from Desktop
    /// Book-Lyrics without opening or focusing any reader/shelf window.
    /// </summary>
    public bool PlayBookInBackground(string bookId, bool ensurePlaying = true)
    {
        if (string.IsNullOrEmpty(bookId)) return false;
        if (_headlessAudioSession is { } existing && string.Equals(existing.BookId, bookId, StringComparison.Ordinal))
        {
            if (!ensurePlaying || !existing.IsPlaying)
                existing.TogglePlayPause();
            return true;
        }
        foreach (var w in EnumerateAllShellWindows())
        {
            var tab = w.FindTabByBookId(bookId);
            if (tab is ReaderTabView rtab)
            {
                try { _headlessAudioSession?.Dispose(); } catch { }
                _headlessAudioSession = null;
                if (ensurePlaying) rtab.PrimaryPane.TriggerListen();
                else rtab.PrimaryPane.TriggerToggleListen();
                return true;
            }
            if (tab is PdfTabView ptab)
            {
                try { _headlessAudioSession?.Dispose(); } catch { }
                _headlessAudioSession = null;
                ptab.TriggerListen();
                return true;
            }
            if (tab is AudiobookTabView atab)
            {
                try { _headlessAudioSession?.Dispose(); } catch { }
                _headlessAudioSession = null;
                atab.EnsurePlaying();
                return true;
            }
        }
        BookSummary? summary = null;
        try { summary = Library.GetKeptBooks().FirstOrDefault(b => string.Equals(b.Id, bookId, StringComparison.Ordinal)); }
        catch { }
        if (summary is null || !summary.Available || summary.Record || summary.Format == BookFormat.Podcast)
            return false;
        if (summary.Format is BookFormat.Audio or BookFormat.Pdf)
            return false;

        try { _headlessAudioSession?.Dispose(); } catch { }
        _headlessAudioSession = null;

        var session = HeadlessBookAudioSession.TryStart(Library, bookId, _uiQueue);
        if (session is null) return false;
        _headlessAudioSession = session;
        return true;
    }

    public void OpenBook(
        string bookId,
        bool autoListen = false,
        uint? section = null,
        int? sentence = null,
        string? askQuestion = null,
        string? searchQuery = null,
        string? splitBookId = null,
        bool forceNewWindow = false)
    {
        // Hand off an active headless background session seamlessly to the newly opened tab.
        if (_headlessAudioSession is { } hs && string.Equals(hs.BookId, bookId, StringComparison.Ordinal))
        {
            bool wasPlaying = hs.IsPlaying;
            section ??= hs.CurrentSection;
            sentence ??= hs.CurrentSentence;
            autoListen = autoListen || wasPlaying;
            _headlessAudioSession = null;
            try { hs.Dispose(); } catch { }
        }

        // 1. Focus existing open tab if already open in any window
        foreach (var w in EnumerateAllShellWindows())
        {
            var existing = w.FindTabByBookId(bookId);
            if (existing is not null)
            {
                try { w.AppWindow.Show(); } catch { }
                w.Activate();
                BringWindowToFront(w);
                w.SelectTab(existing);

                if (existing is ReaderTabView rtab)
                {
                    if (section is uint s) rtab.PrimaryPane.JumpTo(s, sentence ?? 0);
                    if (autoListen) rtab.PrimaryPane.TriggerListen();
                    if (!string.IsNullOrWhiteSpace(askQuestion)) rtab.PrimaryPane.AskCompanion(askQuestion);
                    if (!string.IsNullOrWhiteSpace(searchQuery)) rtab.PrimaryPane.HighlightSearch(searchQuery);
                    if (!string.IsNullOrWhiteSpace(splitBookId)) rtab.OpenSplitBook(splitBookId);
                }
                else if (existing is PdfTabView ptab)
                {
                    if (sentence is int page) ptab.JumpToPage(page);
                    if (autoListen) ptab.TriggerListen();
                }
                else if (existing is AudiobookTabView atab)
                {
                    if (section == 0 && sentence == 0) atab.JumpToStartAndPlay();
                    else if (autoListen) atab.EnsurePlaying();
                }
                return;
            }
        }

        // 2. Determine book format & validate local file
        BookFormat fmt = BookFormat.Epub;
        string knownTitle = "书籍";
        try
        {
            var found = Library.GetKeptBooks().FirstOrDefault(b => b.Id == bookId);
            if (found is not null) { fmt = found.Format; knownTitle = found.Title; }
            else
            {
                var det = Library.GetBookDetail(bookId);
                fmt = det.Summary.Format;
                knownTitle = det.Summary.Title;
            }
        }
        catch { }

        if (!ReaderRecapAndSleepHelper.TryValidateBookOpen(Library, bookId, fmt, out string failTitle, out string failDetail))
        {
            ShowShelf();
            if (_mainWindow is not null)
            {
                _ = _mainWindow.DispatcherQueue.TryEnqueue(async () =>
                {
                    await Task.Delay(50);
                    if (_mainWindow?.WindowXamlRoot is XamlRoot xr)
                    {
                        await ReaderRecapAndSleepHelper.ShowBookOpenFailureAsync(
                            _mainWindow, xr, Library, knownTitle, failTitle, failDetail,
                            reimportedId =>
                            {
                                _libraryView?.RefreshBooks();
                                OpenBook(reimportedId, autoListen);
                                return Task.CompletedTask;
                            });
                    }
                });
            }
            return;
        }

        // 3. Choose target window (single-window TabView by default, or standalone window if configured)
        MainWindow targetWin = (!forceNewWindow && Library.Prefs.OpenBookInTab)
            ? EnsureMainWindow()
            : CreateSecondaryWindow(cascadeAnchor: _secondaryWindows.LastOrDefault() ?? _mainWindow);

        ITabContent tab = fmt switch
        {
            BookFormat.Audio => new AudiobookTabView(targetWin, Library, bookId, autoPlay: autoListen, startFromBeginning: section == 0 && sentence == 0),
            BookFormat.Pdf => new PdfTabView(targetWin, Library, bookId, autoListen, sentence is int p && p >= 0 ? (uint)p : null),
            _ => new ReaderTabView(targetWin, Library, bookId, autoListen, section, sentence, askQuestion, searchQuery, splitBookId),
        };

        targetWin.AddTab(tab, select: true);
        try { targetWin.AppWindow.Show(); } catch { }
        targetWin.Activate();
        BringWindowToFront(targetWin);
    }

    public void OpenTheatreTab(string bookId, uint? section = null, uint? sceneIndex = null, bool autoPlay = false)
    {
        foreach (var w in EnumerateAllShellWindows())
        {
            var existing = w.Tabs.OfType<TheatreTabView>()
                .FirstOrDefault(t => string.Equals(t.BookId, bookId, StringComparison.OrdinalIgnoreCase));
            if (existing is not null)
            {
                try { w.AppWindow.Show(); } catch { }
                w.Activate();
                BringWindowToFront(w);
                w.SelectTab(existing);
                existing.FocusEpisode(section, sceneIndex, autoPlay);
                return;
            }
        }

        MainWindow targetWin = EnsureMainWindow();
        var tab = new TheatreTabView(targetWin, Library, bookId, section, sceneIndex, autoPlay);
        targetWin.AddTab(tab, select: true);
        try { targetWin.AppWindow.Show(); } catch { }
        targetWin.Activate();
        BringWindowToFront(targetWin);
    }

    public void OpenSettings(string? initialPage = null)
    {
        var win = EnsureMainWindow();
        try { win.AppWindow.Show(); } catch { }
        win.RequestVisibilityStateSync();
        win.Activate();
        BringWindowToFront(win);
        win.ShowSettings(initialPage ?? "general");
    }

    public void ApplyUiTypography()
    {
        if (Library is null) return;
        string uiFont = string.IsNullOrWhiteSpace(Library.Prefs.UiFont)
            ? UiTypography.DefaultFontId
            : Library.Prefs.UiFont.Trim();
        string? resolved = Library.Fonts.ResolveUiFontSource(uiFont);
        UiTypography.Configure(uiFont, resolved, Library.Prefs.UiTextScale);
        UiTypography.ApplyThemeFontResource(Resources);
    }

    public void BroadcastAppearanceChanged()
    {
        ApplyUiTypography();
        ApplyAccentResources();
        foreach (var w in EnumerateAllShellWindows()) w.ApplyAppearance();
        _miniPlayerWindow?.ApplyAppearance();
        _captionWindow?.ApplyAppearance();
    }

    public void BroadcastReaderSettingsChanged(object? excludeSender = null)
    {
        foreach (var w in EnumerateAllShellWindows())
            foreach (var tab in w.Tabs) tab.OnReaderSettingsChanged(excludeSender);
    }

    public void BroadcastVoiceChanged()
    {
        foreach (var w in EnumerateAllShellWindows())
            foreach (var tab in w.Tabs) tab.OnVoiceChanged();
    }

    public void BroadcastForeignPrefsChanged()
    {
        foreach (var w in EnumerateAllShellWindows())
            foreach (var tab in w.Tabs) tab.OnForeignPrefsChanged();
    }

    public void ApplyAccentResources()
    {
        var tint = Library.Prefs.Tint;
        string[] baseKeys =
        [
            "YYAccentBrush",
            "AccentFillColorDefaultBrush",
            "SliderTrackValueFill",
            "SliderThumbBackground",
            "ToggleSwitchFillOn",
            "CheckBoxCheckBackgroundFillChecked",
            "CheckBoxCheckBackgroundStrokeChecked",
            "CheckBoxCheckBackgroundFillIndeterminate",
            "CheckBoxCheckBackgroundStrokeIndeterminate",
            "TextControlBorderBrushFocused",
            "ComboBoxItemPillFillBrush",
            "HyperlinkButtonForeground",
        ];
        string[] hoverKeys =
        [
            "AccentFillColorSecondaryBrush",
            "SliderTrackValueFillPointerOver",
            "SliderThumbBackgroundPointerOver",
            "ToggleSwitchFillOnPointerOver",
            "CheckBoxCheckBackgroundFillCheckedPointerOver",
            "CheckBoxCheckBackgroundStrokeCheckedPointerOver",
            "HyperlinkButtonForegroundPointerOver",
        ];
        string[] pressKeys =
        [
            "AccentFillColorTertiaryBrush",
            "SliderTrackValueFillPressed",
            "SliderThumbBackgroundPressed",
            "ToggleSwitchFillOnPressed",
            "CheckBoxCheckBackgroundFillCheckedPressed",
            "CheckBoxCheckBackgroundStrokeCheckedPressed",
            "HyperlinkButtonForegroundPressed",
        ];

        static Windows.UI.Color ShiftShade(Windows.UI.Color c, int delta) => Windows.UI.Color.FromArgb(
            c.A,
            (byte)Math.Clamp(c.R + delta, 0, 255),
            (byte)Math.Clamp(c.G + delta, 0, 255),
            (byte)Math.Clamp(c.B + delta, 0, 255));

        void SetDictBrush(ResourceDictionary dict, string key, Windows.UI.Color color)
        {
            if (dict.TryGetValue(key, out var v) && v is Microsoft.UI.Xaml.Media.SolidColorBrush b)
            {
                try
                {
                    b.Color = color;
                    return;
                }
                catch { }
            }
            dict[key] = new Microsoft.UI.Xaml.Media.SolidColorBrush(color);
        }

        void UpdateDict(ResourceDictionary dict, YYTintColors c, bool dark)
        {
            var hover = ShiftShade(c.Fill, dark ? 14 : -12);
            var press = ShiftShade(c.Fill, dark ? -10 : -24);
            var onFill = ThemeHelper.OnAccentFill(c.Fill);
            var bp = ThemeHelper.ButtonPalette(tint.Id, dark);
            foreach (var k in baseKeys) SetDictBrush(dict, k, c.Fill);
            foreach (var k in hoverKeys) SetDictBrush(dict, k, hover);
            foreach (var k in pressKeys) SetDictBrush(dict, k, press);
            SetDictBrush(dict, "YYAccentSoftBrush", c.Soft);
            SetDictBrush(dict, "YYAccentEdgeBrush", c.Edge);
            SetDictBrush(dict, "YYAccentButtonBgBrush", c.Fill);
            SetDictBrush(dict, "YYAccentButtonFgBrush", onFill);
            SetDictBrush(dict, "YYAccentButtonBorderBrush", c.Fill);
            SetDictBrush(dict, "YYAccentButtonHoverBgBrush", hover);
            SetDictBrush(dict, "YYAccentButtonHoverBorderBrush", hover);
            SetDictBrush(dict, "YYAccentButtonPressBgBrush", press);
            SetDictBrush(dict, "YYSoftAccentButtonFgBrush", bp.Ink);
            SetDictBrush(dict, "YYSoftAccentButtonHoverBgBrush", bp.WashHover);
            SetDictBrush(dict, "YYSoftAccentButtonPressBgBrush", bp.WashPress);
            SetDictBrush(dict, "YYActiveButtonBgBrush", bp.Stone);
            SetDictBrush(dict, "YYActiveButtonFgBrush", bp.InkSoft);
            SetDictBrush(dict, "YYActiveButtonBorderBrush", bp.NeutralStroke);
            SetDictBrush(dict, "YYActiveButtonHoverBgBrush", bp.StoneHover);
            SetDictBrush(dict, "YYActiveButtonHoverBorderBrush", bp.StrokeSoft);
        }

        bool appDark = ThemeHelper.IsDark(Library.Prefs.ToElementTheme());
        ThemeHelper.ApplyControlThemeResources(Resources, appDark, tint);
        if (Resources.ThemeDictionaries.TryGetValue("Light", out var l) && l is ResourceDictionary ld) UpdateDict(ld, tint.Light, dark: false);
        if (Resources.ThemeDictionaries.TryGetValue("Dark", out var d) && d is ResourceDictionary dd) UpdateDict(dd, tint.Dark, dark: true);
    }

    internal static (string Action, string? Target)? ParseDeepLinkUri(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw) || !Uri.TryCreate(raw.Trim(), UriKind.Absolute, out var uri))
            return null;
        if (!string.Equals(uri.Scheme, "yuyue", StringComparison.OrdinalIgnoreCase))
            return null;
        string action = (uri.Host ?? "").Trim().ToLowerInvariant();
        string target = Uri.UnescapeDataString(uri.AbsolutePath.Trim('/'));
        if (string.IsNullOrEmpty(action)) return null;
        return (action, string.IsNullOrWhiteSpace(target) ? null : target);
    }

    private void HandleDeepLink(string rawUri)
    {
        var parsed = ParseDeepLinkUri(rawUri);
        if (parsed is null) return;
        var (action, target) = parsed.Value;
        switch (action)
        {
            case "open" when !string.IsNullOrWhiteSpace(target):
                OpenBook(target);
                break;
            case "settings":
                OpenSettings(target ?? "general");
                break;
            case "tab" when !string.IsNullOrWhiteSpace(target):
                ShowShelf();
                _libraryView?.SwitchTab(target);
                break;
            case "podcast" when !string.IsNullOrWhiteSpace(target):
                OpenPodcastIssue(target);
                break;
            default:
                ShowShelf();
                break;
        }
    }

    private void OnInstanceActivated(object? sender, Microsoft.Windows.AppLifecycle.AppActivationArguments e)
    {
        var files = new List<string>();
        string? deepLinkUri = null;
        string? settingsPage = null;
        string? shelfTab = null;

        try
        {
            if (e.Data is Windows.ApplicationModel.Activation.IProtocolActivatedEventArgs protoArgs && protoArgs.Uri is not null)
                deepLinkUri = protoArgs.Uri.AbsoluteUri;
            else if (e.Data is Windows.ApplicationModel.Activation.IFileActivatedEventArgs fileArgs)
            {
                foreach (var item in fileArgs.Files)
                    if (item is Windows.Storage.StorageFile sf && File.Exists(sf.Path)) files.Add(sf.Path);
            }
            else if (e.Data is Windows.ApplicationModel.Activation.ILaunchActivatedEventArgs launchArgs
                     && !string.IsNullOrWhiteSpace(launchArgs.Arguments))
            {
                var tokens = SplitCommandLineArgs(launchArgs.Arguments);
                for (int i = 0; i < tokens.Count; i++)
                {
                    string tok = tokens[i];
                    if (tok == "--library") { i++; continue; }
                    if (tok == "--background" || tok == "--relaunch") continue;
                    if (tok == "--tab" && i + 1 < tokens.Count) { shelfTab = tokens[++i]; continue; }
                    if (tok == "--settings")
                    {
                        settingsPage = (i + 1 < tokens.Count && !tokens[i + 1].StartsWith("-") && !File.Exists(tokens[i + 1]))
                            ? tokens[++i] : "general";
                        continue;
                    }
                    if (tok.StartsWith("yuyue://", StringComparison.OrdinalIgnoreCase)) { deepLinkUri = tok; continue; }
                    if (File.Exists(tok)) files.Add(tok);
                }
            }
        }
        catch { }

        _uiQueue?.TryEnqueue(() =>
        {
            bool wasHidden = _isHiddenInTray;
            ShowShelf();
            if (!wasHidden) Library.Analytics.TrackAppReopened();
            if (shelfTab is not null) _libraryView?.SwitchTab(shelfTab);
            if (settingsPage is not null) OpenSettings(settingsPage);
            if (!string.IsNullOrEmpty(deepLinkUri)) HandleDeepLink(deepLinkUri);
            if (files.Count > 0 && _libraryView is not null)
                _ = _libraryView.ImportPathsAsync(files, openFirst: true, source: "share_in");
        });
    }

    private static List<string> SplitCommandLineArgs(string cmdLine)
    {
        var result = new List<string>();
        var cur = new System.Text.StringBuilder();
        bool inQuotes = false;
        foreach (char ch in cmdLine)
        {
            if (ch == '"') { inQuotes = !inQuotes; continue; }
            if (char.IsWhiteSpace(ch) && !inQuotes)
            {
                if (cur.Length > 0) { result.Add(cur.ToString()); cur.Clear(); }
                continue;
            }
            cur.Append(ch);
        }
        if (cur.Length > 0) result.Add(cur.ToString());
        return result;
    }

    public void NotifyShelfRefresh() => _libraryView?.RefreshBooks();

    public void ReloadAllAfterRestore()
    {
        ApplyAccentResources();
        foreach (var w in EnumerateAllShellWindows())
        {
            w.ApplyAppearance();
            foreach (var tab in w.Tabs) tab.OnSnapshotRestored();
        }
        _miniPlayerWindow?.ApplyAppearance();
    }

    private static readonly object LogLock = new();

    internal static void AppendCrashLog(string? dataDir, string tag, string message, Exception? ex = null)
    {
        try
        {
            string logDir = string.IsNullOrWhiteSpace(dataDir)
                ? LibraryLocation.DefaultDataDir()
                : dataDir;
            Directory.CreateDirectory(logDir);
            string logPath = Path.Combine(logDir, "yuyue.log");
            lock (LogLock)
            {
                if (File.Exists(logPath) && new FileInfo(logPath).Length > 2L * 1024L * 1024L)
                {
                    string prev = logPath + ".1";
                    if (File.Exists(prev)) File.Delete(prev);
                    File.Move(logPath, prev);
                }
                string detail = ex is not null ? $"\r\n{ex}" : "";
                File.AppendAllText(logPath, $"[{DateTime.Now:yyyy-MM-dd HH:mm:ss}] {tag}: {message}{detail}\r\n\r\n");
            }
        }
        catch { }
    }

    private void OnUnhandledException(object sender, Microsoft.UI.Xaml.UnhandledExceptionEventArgs e)
    {
        System.Diagnostics.Debug.WriteLine($"[Yuyue Unhandled] {e.Exception}");
        if (!_startupCompleted)
        {
            Program.ReportStartupFatal(e.Exception, Library?.DataDir, "STARTUP_UNHANDLED", e.Message);
            return;
        }
        AppendCrashLog(Library?.DataDir, "UNHANDLED", e.Message, e.Exception);
    }
}
