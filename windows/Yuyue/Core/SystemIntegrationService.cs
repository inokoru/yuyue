using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace Yuyue.Core;

/// <summary>
/// 1:1 port of <c>apple/Yuyue/App/MacMenuBar.swift</c>, <c>AppLanguage.swift</c>, and Windows system integration:
/// 1. <c>SetThreadExecutionState</c> preventing system sleep while audio is playing (<c>KeepAwakeWhileListening</c>).
/// 2. <c>HKCU\Software\Microsoft\Windows\CurrentVersion\Run</c> login background startup (<c>--background</c>).
/// 3. Dynamic Win32 <c>Shell_NotifyIconW</c> System Tray icon using the full-color blue fish
///    (<c>Assets/TrayIcon.png</c> + 10 fps 30-frame animated orange sound marks in
///    <c>Assets/TrayIconPlaying.png</c>) &amp; context menu.
/// 4. Bilingual UI localization (<c>L10n</c>) &amp; clean process relaunch on language switch.
/// </summary>
public sealed class SystemIntegrationService : IDisposable
{
    private const uint ES_CONTINUOUS = 0x80000000;
    private const uint ES_SYSTEM_REQUIRED = 0x00000001;
    private const string RunRegistryPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string RunValueName = "Yuyue";

    [DllImport("kernel32.dll")]
    private static extern uint SetThreadExecutionState(uint esFlags);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern ushort RegisterClassW(ref WNDCLASS lpWndClass);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr CreateWindowExW(
        uint dwExStyle, string lpClassName, string lpWindowName, uint dwStyle,
        int x, int y, int nWidth, int nHeight,
        IntPtr hWndParent, IntPtr hMenu, IntPtr hInstance, IntPtr lpParam);

    [DllImport("user32.dll")]
    private static extern bool DestroyWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern IntPtr DefWindowProcW(IntPtr hWnd, uint uMsg, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern IntPtr CreatePopupMenu();

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern bool AppendMenuW(IntPtr hMenu, uint uFlags, nuint uIDNewItem, string? lpNewItem);

    [DllImport("user32.dll")]
    private static extern int TrackPopupMenu(IntPtr hMenu, uint uFlags, int x, int y, int nReserved, IntPtr hWnd, IntPtr prcRect);

    [DllImport("user32.dll")]
    private static extern bool DestroyMenu(IntPtr hMenu);

    [DllImport("user32.dll")]
    private static extern bool GetCursorPos(out POINT lpPoint);

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool DestroyIcon(IntPtr hIcon);

    [DllImport("user32.dll")]
    private static extern IntPtr CreateIconIndirect(ref ICONINFO piconinfo);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern uint RegisterWindowMessageW(string lpString);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SystemParametersInfoW(uint uiAction, uint uiParam, out int pvParam, uint fWinIni);

    [DllImport("gdi32.dll")]
    private static extern IntPtr CreateBitmap(int nWidth, int nHeight, uint nPlanes, uint nBitCount, IntPtr lpBits);

    [DllImport("gdi32.dll")]
    private static extern bool DeleteObject(IntPtr hObject);

    [StructLayout(LayoutKind.Sequential)]
    private struct ICONINFO
    {
        public bool fIcon;
        public uint xHotspot;
        public uint yHotspot;
        public IntPtr hbmMask;
        public IntPtr hbmColor;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern bool Shell_NotifyIconW(uint dwMessage, ref NOTIFYICONDATAW lpData);

    private delegate IntPtr WndProcDelegate(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WNDCLASS
    {
        public uint style;
        public WndProcDelegate lpfnWndProc;
        public int cbClsExtra;
        public int cbWndExtra;
        public IntPtr hInstance;
        public IntPtr hIcon;
        public IntPtr hCursor;
        public IntPtr hbrBackground;
        public string? lpszMenuName;
        public string lpszClassName;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct POINT { public int X; public int Y; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct NOTIFYICONDATAW
    {
        public uint cbSize;
        public IntPtr hWnd;
        public uint uID;
        public uint uFlags;
        public uint uCallbackMessage;
        public IntPtr hIcon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string szTip;
        public uint dwState;
        public uint dwStateMask;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)]
        public string szInfo;
        public uint uVersion;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)]
        public string szInfoTitle;
        public uint dwInfoFlags;
        public Guid guidItem;
        public IntPtr hBalloonIcon;
    }

    private const uint NIM_ADD = 0x00000000;
    private const uint NIM_MODIFY = 0x00000001;
    private const uint NIM_DELETE = 0x00000002;
    private const uint NIF_MESSAGE = 0x00000001;
    private const uint NIF_ICON = 0x00000002;
    private const uint NIF_TIP = 0x00000004;
    private const uint WM_SETTINGCHANGE = 0x001A;
    private const uint WM_APP_TRAY = 0x8000 + 42;
    private const uint WM_LBUTTONUP = 0x0202;
    private const uint WM_RBUTTONUP = 0x0205;
    private const uint SPI_GETCLIENTAREAANIMATION = 0x1042;
    private const uint MF_STRING = 0x0000;
    private const uint MF_GRAYED = 0x0001;
    private const uint MF_SEPARATOR = 0x0800;
    private const uint TPM_RETURNCMD = 0x0100;
    private const uint TPM_RIGHTBUTTON = 0x0002;

    private readonly LibraryService _library;
    private readonly HashSet<object> _activeAudioSources = new();
    private readonly Dictionary<object, (string? Title, Action? Toggle)> _sourceInfo = new();
    private object? _currentPlaybackSource;
    private readonly object _trayLock = new();
    private Microsoft.UI.Dispatching.DispatcherQueue? _uiQueue;
    private WndProcDelegate? _wndProc;
    private IntPtr _msgHwnd;
    private uint _taskbarCreatedMsg;
    private IntPtr _stillIcon;
    private IntPtr[] _playingIcons = [];
    private int _animFrameIndex;
    private bool _trayAdded;
    private bool _disposed;
    private System.Threading.Timer? _animTimer;

    public string? ActivePlaybackTitle { get; private set; }
    public bool IsAudioPlaying { get; private set; }
    public event Action? PlaybackStateChanged;
    public bool IsPlayingTitle(string? title) =>
        IsAudioPlaying && !string.IsNullOrWhiteSpace(title)
        && string.Equals(ActivePlaybackTitle, title, StringComparison.OrdinalIgnoreCase);
    public Action? TogglePlaybackCallback { get; set; }
    public Action? ShowShelfCallback { get; set; }
    public Action? OpenSettingsCallback { get; set; }
    public Action? ExitAppCallback { get; set; }
    public Action<string>? PlayPodcastIssueCallback { get; set; }

    public SystemIntegrationService(LibraryService library)
    {
        _library = library;
        try { _uiQueue = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread(); } catch { }
    }

    public void AttachUiQueue(Microsoft.UI.Dispatching.DispatcherQueue queue)
    {
        _uiQueue = queue;
        SyncLoginStartup(_library.Prefs.AutoLaunchOnLogin);
    }

    public void SetAudioPlaying(object source, bool playing, string? title = null, Action? toggleCallback = null)
    {
        bool changed;
        lock (_activeAudioSources)
        {
            bool prevPlaying = IsAudioPlaying;
            string? prevTitle = ActivePlaybackTitle;

            _sourceInfo.TryGetValue(source, out var prev);
            string? resolvedTitle = !string.IsNullOrWhiteSpace(title) ? title : prev.Title;
            Action? resolvedToggle = toggleCallback ?? prev.Toggle;
            if (resolvedTitle is not null || resolvedToggle is not null)
                _sourceInfo[source] = (resolvedTitle, resolvedToggle);

            if (playing)
            {
                _activeAudioSources.Add(source);
                _currentPlaybackSource = source;
                if (!string.IsNullOrWhiteSpace(resolvedTitle)) ActivePlaybackTitle = resolvedTitle;
                if (resolvedToggle is not null) TogglePlaybackCallback = resolvedToggle;
            }
            else
            {
                _activeAudioSources.Remove(source);
                if (_activeAudioSources.Count > 0 && Equals(_currentPlaybackSource, source))
                {
                    var next = _activeAudioSources.First();
                    _currentPlaybackSource = next;
                    if (_sourceInfo.TryGetValue(next, out var nextInfo))
                    {
                        ActivePlaybackTitle = nextInfo.Title;
                        TogglePlaybackCallback = nextInfo.Toggle;
                    }
                }
            }
            IsAudioPlaying = _activeAudioSources.Count > 0;
            changed = prevPlaying != IsAudioPlaying
                || !string.Equals(prevTitle, ActivePlaybackTitle, StringComparison.Ordinal);
        }

        if (!changed) return;
        ApplyPowerStayAwake();
        UpdateTrayState();
        NotifyPlaybackStateChanged();
    }

    public void ClearAudioSource(string source) => ClearAudioSource((object?)source);

    public void ClearAudioSource(object? source)
    {
        lock (_activeAudioSources)
        {
            if (source is null)
            {
                _activeAudioSources.Clear();
                _sourceInfo.Clear();
                _currentPlaybackSource = null;
                ActivePlaybackTitle = null;
                TogglePlaybackCallback = null;
                IsAudioPlaying = false;
            }
            else
            {
                var toRemove = new List<object> { source };
                string? strKey = source as string;
                foreach (var kv in _sourceInfo)
                {
                    if (Equals(kv.Key, source))
                    {
                        toRemove.Add(kv.Key);
                    }
                    else if (!string.IsNullOrWhiteSpace(strKey))
                    {
                        if ((kv.Key is string ks && string.Equals(ks, strKey, StringComparison.OrdinalIgnoreCase))
                            || (!string.IsNullOrEmpty(kv.Value.Title) && string.Equals(kv.Value.Title, strKey, StringComparison.OrdinalIgnoreCase))
                            || kv.Key.GetType().Name.Contains(strKey, StringComparison.OrdinalIgnoreCase))
                        {
                            toRemove.Add(kv.Key);
                        }
                    }
                }

                bool clearedCurrent = false;
                foreach (var k in toRemove)
                {
                    if (Equals(_currentPlaybackSource, k)) clearedCurrent = true;
                    _activeAudioSources.Remove(k);
                    _sourceInfo.Remove(k);
                }

                if (!string.IsNullOrWhiteSpace(strKey)
                    && !string.IsNullOrEmpty(ActivePlaybackTitle)
                    && string.Equals(ActivePlaybackTitle, strKey, StringComparison.OrdinalIgnoreCase))
                {
                    clearedCurrent = true;
                }

                if (clearedCurrent || _sourceInfo.Count == 0)
                {
                    if (_activeAudioSources.Count > 0)
                    {
                        var next = _activeAudioSources.First();
                        _currentPlaybackSource = next;
                        if (_sourceInfo.TryGetValue(next, out var nextInfo))
                        {
                            ActivePlaybackTitle = nextInfo.Title;
                            TogglePlaybackCallback = nextInfo.Toggle;
                        }
                        else
                        {
                            ActivePlaybackTitle = null;
                            TogglePlaybackCallback = null;
                        }
                    }
                    else
                    {
                        _currentPlaybackSource = null;
                        ActivePlaybackTitle = null;
                        TogglePlaybackCallback = null;
                    }
                }

                IsAudioPlaying = _activeAudioSources.Count > 0;
            }
        }

        ApplyPowerStayAwake();
        UpdateTrayState();
        NotifyPlaybackStateChanged();
    }

    private void NotifyPlaybackStateChanged()
    {
        var handler = PlaybackStateChanged;
        if (handler is null) return;
        if (_uiQueue is not null)
            _uiQueue.TryEnqueue(() => { try { handler(); } catch { } });
        else
            try { handler(); } catch { }
    }

    public void ApplyPowerStayAwake()
    {
        try
        {
            if (IsAudioPlaying && _library.Prefs.KeepAwakeWhileListening)
                SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED);
            else
                SetThreadExecutionState(ES_CONTINUOUS);
        }
        catch { }
    }

    public static void SyncLoginStartup(bool enable)
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunRegistryPath, writable: true)
                ?? Registry.CurrentUser.CreateSubKey(RunRegistryPath, writable: true);
            if (key is null) return;

            if (enable)
            {
                string? exe = Environment.ProcessPath;
                if (!string.IsNullOrEmpty(exe) && File.Exists(exe))
                    key.SetValue(RunValueName, $"\"{exe}\" --background");
            }
            else
            {
                if (key.GetValue(RunValueName) is not null)
                    key.DeleteValue(RunValueName, throwOnMissingValue: false);
            }
        }
        catch { }
    }

    public Func<bool>? IsMainWindowHiddenInTray { get; set; }

    public void EnsureTrayVisible(bool forceVisible = false)
    {
        bool shouldShow = forceVisible
            || (IsMainWindowHiddenInTray?.Invoke() == true)
            || IsAudioPlaying
            || !string.IsNullOrEmpty(ActivePlaybackTitle)
            || _library.Prefs.AutoLaunchOnLogin;
        RunOnTrayThread(() =>
        {
            if (shouldShow) ShowOrUpdateTrayLocked();
            else RemoveTrayLocked();
        });
    }

    private void RunOnTrayThread(Action action)
    {
        if (_disposed) return;
        var q = _uiQueue;
        if (q is not null && !q.HasThreadAccess)
        {
            q.TryEnqueue(() =>
            {
                lock (_trayLock)
                {
                    if (!_disposed) action();
                }
            });
            return;
        }
        lock (_trayLock)
        {
            if (!_disposed) action();
        }
    }

    private bool _lastTrayAnimated;
    private bool _lastTrayPlaying;
    private string? _lastTrayTitle;
    private bool _clientAnimationsCached;
    private bool _clientAnimationsEnabled = true;
    private int _trayPreloadStarted;
    private const int TrayAnimIntervalMs = 250; // 4 fps reduces Shell_NotifyIconW cross-process IPC 2.5x while staying smooth

    public void RefreshTrayState() => UpdateTrayState();

    private bool AreClientAnimationsEnabledCached(bool refresh = false)
    {
        if (!refresh && _clientAnimationsCached) return _clientAnimationsEnabled;
        bool enabled = AreClientAnimationsEnabled();
        _clientAnimationsEnabled = enabled;
        _clientAnimationsCached = true;
        return enabled;
    }

    private static bool AreClientAnimationsEnabled()
    {
        try
        {
            return SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, out int enabled, 0)
                ? enabled != 0
                : true;
        }
        catch
        {
            return true;
        }
    }

    private bool ShouldAnimateTray(bool refreshAnimationSetting = false) =>
        IsAudioPlaying
        && (IsMainWindowHiddenInTray?.Invoke() == true)
        && AreClientAnimationsEnabledCached(refreshAnimationSetting);

    private void UpdateTrayState()
    {
        EnsureTrayVisible();
        bool animateInTray = ShouldAnimateTray(refreshAnimationSetting: true);
        lock (_trayLock)
        {
            if (!_disposed && animateInTray)
            {
                _animTimer ??= new System.Threading.Timer(
                    _ => TickTrayAnimation(),
                    null,
                    TrayAnimIntervalMs,
                    TrayAnimIntervalMs);
            }
            else
            {
                _animTimer?.Dispose();
                _animTimer = null;
                _animFrameIndex = 0;
                if (_trayAdded) RunOnTrayThread(() => ShowOrUpdateTrayLocked(frameIndex: null));
            }
        }
    }

    private void TickTrayAnimation()
    {
        if (_disposed) return;
        if (!ShouldAnimateTray())
        {
            lock (_trayLock)
            {
                if (_animTimer is not null && !ShouldAnimateTray())
                {
                    _animTimer.Dispose();
                    _animTimer = null;
                    _animFrameIndex = 0;
                    if (_trayAdded) RunOnTrayThread(() => ShowOrUpdateTrayLocked(frameIndex: null));
                }
            }
            return;
        }

        RunOnTrayThread(() =>
        {
            if (_trayAdded && ShouldAnimateTray())
            {
                int count = _playingIcons.Length > 0
                    ? _playingIcons.Length
                    : TrayIconRenderer.ExpectedPlayingFrameCount;
                _animFrameIndex = (_animFrameIndex + 1) % count;
                ShowOrUpdateTrayLocked(frameIndex: _animFrameIndex);
            }
        });
    }

    private void ShowOrUpdateTrayLocked(int? frameIndex = null, bool forceReadd = false)
    {
        try
        {
            bool isAnimatedFrame = frameIndex.HasValue;
            if (!forceReadd
                && !isAnimatedFrame
                && _trayAdded
                && !_lastTrayAnimated
                && _lastTrayPlaying == IsAudioPlaying
                && string.Equals(_lastTrayTitle, ActivePlaybackTitle, StringComparison.Ordinal))
            {
                return;
            }

            if (_msgHwnd == IntPtr.Zero)
            {
                _taskbarCreatedMsg = RegisterWindowMessageW("TaskbarCreated");
                _wndProc = OnTrayWndProc;
                string cls = "YuyueTrayMsgWnd_" + Environment.ProcessId;
                var wc = new WNDCLASS { lpfnWndProc = _wndProc, lpszClassName = cls };
                RegisterClassW(ref wc);
                _msgHwnd = CreateWindowExW(0, cls, "YuyueTray", 0, 0, 0, 0, 0, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
            }

            EnsureTrayIconsLoadedLocked();
            IntPtr iconToShow = (frameIndex is int idx && _playingIcons.Length > 0)
                ? _playingIcons[((idx % _playingIcons.Length) + _playingIcons.Length) % _playingIcons.Length]
                : _stillIcon;
            if (iconToShow == IntPtr.Zero) return;

            var nid = new NOTIFYICONDATAW
            {
                cbSize = (uint)Marshal.SizeOf<NOTIFYICONDATAW>(),
                hWnd = _msgHwnd,
                uID = 1,
                uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP,
                uCallbackMessage = WM_APP_TRAY,
                hIcon = iconToShow,
                szTip = string.IsNullOrEmpty(ActivePlaybackTitle)
                    ? "语阅"
                    : $"语阅 · {(IsAudioPlaying ? "正在播放" : "已暂停")}：{ActivePlaybackTitle}",
                szInfo = "",
                szInfoTitle = "",
            };

            Shell_NotifyIconW((_trayAdded && !forceReadd) ? NIM_MODIFY : NIM_ADD, ref nid);
            _trayAdded = true;
            _lastTrayAnimated = isAnimatedFrame;
            _lastTrayPlaying = IsAudioPlaying;
            _lastTrayTitle = ActivePlaybackTitle;
        }
        catch { }
    }

    private void RemoveTrayLocked()
    {
        _animTimer?.Dispose();
        _animTimer = null;
        _animFrameIndex = 0;
        if (!_trayAdded || _msgHwnd == IntPtr.Zero) return;
        try
        {
            var nid = new NOTIFYICONDATAW
            {
                cbSize = (uint)Marshal.SizeOf<NOTIFYICONDATAW>(),
                hWnd = _msgHwnd,
                uID = 1,
                szTip = "",
                szInfo = "",
                szInfoTitle = "",
            };
            Shell_NotifyIconW(NIM_DELETE, ref nid);
        }
        catch { }
        _trayAdded = false;
        _lastTrayAnimated = false;
        _lastTrayTitle = null;
    }

    private void EnsureTrayIconsLoadedLocked()
    {
        if (_stillIcon != IntPtr.Zero) return;

        // Kick off PNG sprite decoding off the UI thread so the first tray show never stalls frame delivery.
        if (Interlocked.CompareExchange(ref _trayPreloadStarted, 1, 0) == 0)
        {
            _ = Task.Run(() =>
            {
                _ = TrayIconRenderer.LoadDefault();
                if (!_disposed)
                    EnsureTrayVisible();
            });
            return;
        }
        if (!TrayIconRenderer.IsDefaultLoaded) return;

        var frames = TrayIconRenderer.LoadDefault();
        IntPtr still = CreateHIconFromBgra(frames.Side, frames.StillBgra);
        if (still == IntPtr.Zero) return;

        var playing = new List<IntPtr>(frames.PlayingFrames.Length);
        foreach (uint[] bgra in frames.PlayingFrames)
        {
            IntPtr h = CreateHIconFromBgra(frames.Side, bgra);
            if (h != IntPtr.Zero) playing.Add(h);
        }

        _stillIcon = still;
        _playingIcons = playing.ToArray();
    }

    private static void DestroyIconSet(IntPtr stillIcon, IntPtr[] playingIcons)
    {
        if (stillIcon != IntPtr.Zero) DestroyIcon(stillIcon);
        for (int i = 0; i < playingIcons.Length; i++)
        {
            if (playingIcons[i] != IntPtr.Zero) DestroyIcon(playingIcons[i]);
        }
    }

    private static unsafe IntPtr CreateHIconFromBgra(int side, uint[] bgra)
    {
        if (side <= 0 || bgra.Length != side * side) return IntPtr.Zero;
        byte[] mask = new byte[TrayIconRenderer.MaskBufferByteLength(side)];
        fixed (uint* pColor = bgra)
        fixed (byte* pMask = mask)
        {
            IntPtr hColor = CreateBitmap(side, side, 1, 32, (IntPtr)pColor);
            IntPtr hMask = CreateBitmap(side, side, 1, 1, (IntPtr)pMask);
            try
            {
                if (hColor == IntPtr.Zero || hMask == IntPtr.Zero) return IntPtr.Zero;
                var ii = new ICONINFO { fIcon = true, hbmMask = hMask, hbmColor = hColor };
                return CreateIconIndirect(ref ii);
            }
            finally
            {
                if (hColor != IntPtr.Zero) DeleteObject(hColor);
                if (hMask != IntPtr.Zero) DeleteObject(hMask);
            }
        }
    }

    private void PostTrayRefresh(bool forceReadd)
    {
        if (_disposed) return;
        var q = _uiQueue;
        if (q is null) return;
        q.TryEnqueue(() =>
        {
            bool shouldUpdateState = false;
            lock (_trayLock)
            {
                if (_disposed || !_trayAdded) return;
                if (forceReadd)
                {
                    _trayAdded = false;
                    ShowOrUpdateTrayLocked(
                        frameIndex: _lastTrayAnimated ? _animFrameIndex : null,
                        forceReadd: true);
                    return;
                }
                shouldUpdateState = (_animTimer is not null) != ShouldAnimateTray();
            }
            if (shouldUpdateState) UpdateTrayState();
        });
    }

    private IntPtr OnTrayWndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        if (msg == WM_APP_TRAY)
        {
            uint ev = (uint)(lParam.ToInt64() & 0xFFFF);
            if (ev == WM_LBUTTONUP)
            {
                ShowShelfCallback?.Invoke();
                return IntPtr.Zero;
            }
            if (ev == WM_RBUTTONUP)
            {
                ShowTrayPopupMenu();
                return IntPtr.Zero;
            }
        }
        else if (msg == WM_SETTINGCHANGE)
        {
            PostTrayRefresh(forceReadd: false);
        }
        else if (_taskbarCreatedMsg != 0 && msg == _taskbarCreatedMsg)
        {
            PostTrayRefresh(forceReadd: true);
        }
        return DefWindowProcW(hWnd, msg, wParam, lParam);
    }

    private void ShowTrayPopupMenu()
    {
        IntPtr menu = CreatePopupMenu();
        if (menu == IntPtr.Zero) return;

        var deskIssues = _library.Podcasts.GetIssues(PodcastPlacement.Desk)
            .Where(i => string.IsNullOrWhiteSpace(ActivePlaybackTitle)
                || !string.Equals(i.Title, ActivePlaybackTitle, StringComparison.OrdinalIgnoreCase))
            .Take(5)
            .ToArray();
        try
        {
            if (!string.IsNullOrEmpty(ActivePlaybackTitle))
            {
                string statePrefix = IsAudioPlaying ? L10n.Tr("正在播放：", "Playing: ") : L10n.Tr("已暂停：", "Paused: ");
                AppendMenuW(menu, MF_STRING | MF_GRAYED, 0, statePrefix + ActivePlaybackTitle);
                AppendMenuW(menu, MF_STRING, 1, IsAudioPlaying ? L10n.Tr("暂停", "Pause") : L10n.Tr("继续播放", "Resume"));
                AppendMenuW(menu, MF_SEPARATOR, 0, null);
            }

            if (deskIssues.Length > 0)
            {
                AppendMenuW(menu, MF_STRING | MF_GRAYED, 0, L10n.Tr("收听台待听", "On Your Desk"));
                for (int i = 0; i < deskIssues.Length; i++)
                {
                    string t = deskIssues[i].Title;
                    if (t.Length > 26) t = t[..26] + "…";
                    AppendMenuW(menu, MF_STRING, (nuint)(100 + i), "  " + t);
                }
                AppendMenuW(menu, MF_SEPARATOR, 0, null);
            }

            AppendMenuW(menu, MF_STRING, 2, L10n.Tr("打开书架", "Open Shelf"));
            AppendMenuW(menu, MF_STRING, 3, L10n.Tr("设置…", "Settings…"));
            AppendMenuW(menu, MF_SEPARATOR, 0, null);
            AppendMenuW(menu, MF_STRING, 4, L10n.Tr("退出语阅", "Quit Yuyue"));

            GetCursorPos(out var pt);
            SetForegroundWindow(_msgHwnd);
            int cmd = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, pt.X, pt.Y, 0, _msgHwnd, IntPtr.Zero);
            if (cmd == 1) TogglePlaybackCallback?.Invoke();
            else if (cmd == 2) ShowShelfCallback?.Invoke();
            else if (cmd == 3) OpenSettingsCallback?.Invoke();
            else if (cmd == 4) ExitAppCallback?.Invoke();
            else if (cmd >= 100 && cmd < 100 + deskIssues.Length)
                PlayPodcastIssueCallback?.Invoke(deskIssues[cmd - 100].Id);
        }
        finally
        {
            DestroyMenu(menu);
        }
    }

    public static void RelaunchApplication(string? extraArgs = null)
    {
        string? exe = Environment.ProcessPath;
        if (string.IsNullOrEmpty(exe) || !File.Exists(exe)) return;
        try
        {
            string args = string.IsNullOrWhiteSpace(extraArgs) ? "--relaunch" : $"--relaunch {extraArgs}";
            var psi = new ProcessStartInfo(exe)
            {
                Arguments = args,
                UseShellExecute = true,
            };
            Process.Start(psi);
            Environment.Exit(0);
        }
        catch { }
    }

    public void Dispose()
    {
        lock (_trayLock)
        {
            _disposed = true;
            try { SetThreadExecutionState(ES_CONTINUOUS); } catch { }
            RemoveTrayLocked();
            DestroyIconSet(_stillIcon, _playingIcons);
            _stillIcon = IntPtr.Zero;
            _playingIcons = [];
            if (_msgHwnd != IntPtr.Zero) { DestroyWindow(_msgHwnd); _msgHwnd = IntPtr.Zero; }
        }
    }
}

