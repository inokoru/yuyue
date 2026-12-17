using System.Runtime.InteropServices;
using Yuyue.Core;

namespace Yuyue.Reader;

/// <summary>
/// Mitigates the WinUI 3 + WebView2 virtual-desktop click-absorption bug
/// (Yuyue #185 / upstream <c>MicrosoftEdge/WebView2Feedback#5668</c>).
/// <para>
/// When Windows Shell switches virtual desktops, it cloaks Yuyue's top-level window
/// (<c>DWMWA_CLOAKED = DWM_CLOAKED_SHELL</c>) without sending <c>WM_SHOWWINDOW</c>,
/// leaving WinUI 3 <c>WebView2</c> controllers visible and <c>msedgewebview2.exe</c>'s
/// top-level <c>Chrome_WidgetWin_1</c> (<c>WS_EX_LAYERED | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW</c>,
/// <c>alpha = 0</c>, missing <c>WS_EX_TRANSPARENT</c>) windows uncloaked above the desktop on
/// other virtual desktops, swallowing all desktop clicks.
/// </para>
/// <para>
/// Defense-in-depth combines two layers:
/// 1) Monitoring <c>EVENT_OBJECT_CLOAKED</c> / <c>EVENT_OBJECT_UNCLOAKED</c> so host windows
///    collapse their hosted <c>WebView2</c> controls while cloaked, hidden, or minimized.
/// 2) Defensively applying <c>WS_EX_TRANSPARENT</c> to any still-visible <c>alpha == 0</c>
///    surrogate <c>Chrome_WidgetWin_1</c> belonging to Yuyue's own <c>CoreWebView2.BrowserProcessId</c>
///    whenever it is not covered by a visible, uncloaked Yuyue host window, and restoring its
///    original style as soon as a host window becomes visible again.
/// </para>
/// </summary>
public static class WebView2VirtualDesktopGuard
{
    private const int DWMWA_CLOAKED = 14;
    private const int GWL_EXSTYLE = -20;

    internal const nint WS_EX_TRANSPARENT = 0x00000020;
    internal const nint WS_EX_TOOLWINDOW = 0x00000080;
    internal const nint WS_EX_LAYERED = 0x00080000;
    internal const nint WS_EX_NOREDIRECTIONBITMAP = 0x00200000;
    internal const nint WS_EX_NOACTIVATE = 0x08000000;
    internal const uint LWA_ALPHA = 0x00000002;

    private const uint EVENT_OBJECT_SHOW = 0x8002;
    private const uint EVENT_OBJECT_CLOAKED = 0x8017;
    private const uint EVENT_OBJECT_UNCLOAKED = 0x8018;
    private const uint WINEVENT_OUTOFCONTEXT = 0x0000;
    private const int OBJID_WINDOW = 0;
    private const int CHILDID_SELF = 0;

    [StructLayout(LayoutKind.Sequential)]
    private struct RECT
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [ComImport]
    [Guid("a5cd92ff-29be-454c-8d04-d82879fb3f1b")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IVirtualDesktopManager
    {
        [PreserveSig]
        int IsWindowOnCurrentVirtualDesktop(IntPtr topLevelWindow, [MarshalAs(UnmanagedType.Bool)] out bool onCurrentDesktop);

        [PreserveSig]
        int GetWindowDesktopId(IntPtr topLevelWindow, out Guid desktopId);

        [PreserveSig]
        int MoveWindowToDesktop(IntPtr topLevelWindow, [In] ref Guid desktopId);
    }

    [ComImport]
    [Guid("aa509086-5ca9-4c25-8f95-589d3c07b48a")]
    [ClassInterface(ClassInterfaceType.None)]
    private class VirtualDesktopManagerCom { }

    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    private delegate void WinEventDelegate(
        IntPtr hWinEventHook,
        uint eventType,
        IntPtr hwnd,
        int idObject,
        int idChild,
        uint dwEventThread,
        uint dwmsEventTime);

    [DllImport("dwmapi.dll")]
    private static extern int DwmGetWindowAttribute(IntPtr hwnd, int dwAttribute, out uint pvAttribute, int cbAttribute);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool IsWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool IsIconic(IntPtr hWnd);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW", SetLastError = true)]
    private static extern nint GetWindowLongPtr(IntPtr hWnd, int nIndex);

    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW", SetLastError = true)]
    private static extern nint SetWindowLongPtr(IntPtr hWnd, int nIndex, nint dwNewLong);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetLayeredWindowAttributes(IntPtr hwnd, out uint pcrKey, out byte pbAlpha, out uint pdwFlags);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetClassNameW(IntPtr hWnd, char[] lpClassName, int nMaxCount);

    [DllImport("user32.dll")]
    private static extern IntPtr SetWinEventHook(
        uint eventMin,
        uint eventMax,
        IntPtr hmodWinEventProc,
        WinEventDelegate lpfnWinEventProc,
        uint idProcess,
        uint idThread,
        uint dwFlags);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool UnhookWinEvent(IntPtr hWinEventHook);

    private sealed class EnumContext
    {
        public required HashSet<uint> BrowserPids { get; init; }
        public required List<ScreenRect> VisibleHostRects { get; init; }
        public required HashSet<IntPtr> ShieldedHwnds { get; init; }
        public readonly char[] ClassNameBuffer = new char[64];
    }

    private static readonly object SyncLock = new();
    private static readonly Dictionary<IntPtr, Action?> RegisteredHosts = new();
    private static readonly HashSet<uint> BrowserPids = [];
    private static readonly Dictionary<uint, IntPtr> BrowserShowHooks = new();
    private static readonly HashSet<IntPtr> ShieldedHwnds = [];

    // Keep native callback delegates rooted in static fields so GC never collects their thunks.
    private static readonly WinEventDelegate s_winEventDelegate = OnWinEvent;
    private static readonly WinEventDelegate s_browserShowDelegate = OnBrowserShowEvent;
    private static readonly EnumWindowsProc s_enumWindowsDelegate = OnEnumWindow;
    private static IntPtr s_cloakHook;

    [ThreadStatic]
    private static IVirtualDesktopManager? t_virtualDesktopManager;
    [ThreadStatic]
    private static bool t_virtualDesktopManagerUnavailable;

    /// <summary>
    /// Returns true when a top-level host window is cloaked (e.g. on an inactive virtual desktop),
    /// hidden (e.g. in system tray), minimized, or explicitly reported off the current virtual desktop.
    /// Deliberately returns false for visible, uncloaked background windows on the same desktop so
    /// side-by-side reading stays live.
    /// </summary>
    internal static bool IsHostWindowOccluded(
        uint dwmCloaked,
        bool isVisible,
        bool isMinimized,
        bool? onCurrentVirtualDesktop) =>
        dwmCloaked != 0
        || !isVisible
        || isMinimized
        || onCurrentVirtualDesktop == false;

    /// <summary>
    /// Identifies Chromium/WebView2's invisible top-level composition surrogate window
    /// (<c>Chrome_WidgetWin_1</c> / <c>Chrome_WidgetWin_0</c> with <c>WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW</c>
    /// and either <c>WS_EX_LAYERED</c> with <c>alpha == 0</c> or <c>WS_EX_NOREDIRECTIONBITMAP</c>).
    /// Never matches real visible popups (<c>alpha &gt; 0</c>) or standard windows.
    /// </summary>
    internal static bool IsGhostWebView2Window(
        string? className,
        bool isVisible,
        nint exStyle,
        bool hasLayeredAttributes,
        uint layeredFlags,
        byte layeredAlpha)
    {
        if (!isVisible) return false;
        if (!string.Equals(className, "Chrome_WidgetWin_1", StringComparison.Ordinal)
            && !string.Equals(className, "Chrome_WidgetWin_0", StringComparison.Ordinal))
            return false;

        bool isSurrogateChrome = (exStyle & WS_EX_NOACTIVATE) != 0
            && (exStyle & WS_EX_TOOLWINDOW) != 0;
        if (!isSurrogateChrome) return false;

        if ((exStyle & WS_EX_LAYERED) != 0 && hasLayeredAttributes && (layeredFlags & LWA_ALPHA) != 0)
            return layeredAlpha == 0;

        return (exStyle & WS_EX_NOREDIRECTIONBITMAP) != 0;
    }

    /// <summary>
    /// Returns true when a ghost WebView2 surrogate window should be made click-through
    /// because no visible, unminimized, uncloaked Yuyue host window covers its screen rect.
    /// </summary>
    internal static bool ShouldShieldGhostWindow(
        ScreenRect ghostRect,
        IReadOnlyList<ScreenRect> visibleHostRects,
        int tolerancePx = 8)
    {
        if (!ghostRect.IsValid) return false;
        if (visibleHostRects.Count == 0) return true;

        int tol = Math.Max(0, tolerancePx);
        for (int i = 0; i < visibleHostRects.Count; i++)
        {
            var host = visibleHostRects[i];
            if (!host.IsValid) continue;
            if (ghostRect.X >= host.X - tol
                && ghostRect.Y >= host.Y - tol
                && ghostRect.Right <= host.Right + tol
                && ghostRect.Bottom <= host.Bottom + tol)
            {
                return false;
            }
        }
        return true;
    }

    /// <summary>
    /// Computes the next <c>GWL_EXSTYLE</c> for a ghost window without disturbing any pre-existing
    /// <c>WS_EX_TRANSPARENT</c> flag that was not added by this guard.
    /// </summary>
    internal static nint ComputeNextExStyle(nint currentExStyle, bool shouldShield, bool wasShieldedByUs)
    {
        if (shouldShield)
            return currentExStyle | WS_EX_TRANSPARENT;
        if (wasShieldedByUs)
            return currentExStyle & ~WS_EX_TRANSPARENT;
        return currentExStyle;
    }

    /// <summary>
    /// Queries DWM cloaking, Win32 visibility/minimization, and <c>IVirtualDesktopManager</c>
    /// to determine whether <paramref name="hwnd"/> is currently hidden from the user.
    /// </summary>
    public static bool IsWindowEffectivelyHidden(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero || !IsWindow(hwnd)) return true;

        uint cloaked = 0;
        try
        {
            if (DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, out uint attr, sizeof(uint)) == 0)
                cloaked = attr;
        }
        catch { }

        bool visible = false;
        bool minimized = false;
        try
        {
            visible = IsWindowVisible(hwnd);
            minimized = IsIconic(hwnd);
        }
        catch { }

        if (IsHostWindowOccluded(cloaked, visible, minimized, onCurrentVirtualDesktop: null))
            return true;

        bool? onCurrentDesktop = TryIsWindowOnCurrentVirtualDesktop(hwnd);
        return IsHostWindowOccluded(cloaked, visible, minimized, onCurrentDesktop);
    }

    private static bool? TryIsWindowOnCurrentVirtualDesktop(IntPtr hwnd)
    {
        if (t_virtualDesktopManagerUnavailable) return null;
        if (Thread.CurrentThread.GetApartmentState() != ApartmentState.STA) return null;
        try
        {
            t_virtualDesktopManager ??= (IVirtualDesktopManager)new VirtualDesktopManagerCom();
            int hr = t_virtualDesktopManager.IsWindowOnCurrentVirtualDesktop(hwnd, out bool onCurrent);
            return hr == 0 ? onCurrent : null;
        }
        catch
        {
            t_virtualDesktopManagerUnavailable = true;
            t_virtualDesktopManager = null;
            return null;
        }
    }

    /// <summary>
    /// Registers a top-level Yuyue host window (must be called on the UI thread with an active Win32 message loop)
    /// so Shell <c>EVENT_OBJECT_CLOAKED</c> / <c>EVENT_OBJECT_UNCLOAKED</c> transitions notify it immediately.
    /// </summary>
    public static void RegisterHostWindow(IntPtr hwnd, Action? onVisibilityChanged)
    {
        if (hwnd == IntPtr.Zero) return;
        lock (SyncLock)
        {
            RegisteredHosts[hwnd] = onVisibilityChanged;
            if (s_cloakHook == IntPtr.Zero)
            {
                // idProcess = 0 is required because explorer.exe / dwm.exe posts EVENT_OBJECT_CLOAKED
                // when switching virtual desktops; OnWinEvent filters O(1) against RegisteredHosts.
                s_cloakHook = SetWinEventHook(
                    EVENT_OBJECT_CLOAKED,
                    EVENT_OBJECT_UNCLOAKED,
                    IntPtr.Zero,
                    s_winEventDelegate,
                    0,
                    0,
                    WINEVENT_OUTOFCONTEXT);
            }
        }
    }

    public static void UnregisterHostWindow(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero) return;
        IntPtr hookToRelease = IntPtr.Zero;
        lock (SyncLock)
        {
            RegisteredHosts.Remove(hwnd);
            if (RegisteredHosts.Count == 0 && s_cloakHook != IntPtr.Zero)
            {
                hookToRelease = s_cloakHook;
                s_cloakHook = IntPtr.Zero;
            }
        }
        if (hookToRelease != IntPtr.Zero)
        {
            try { UnhookWinEvent(hookToRelease); } catch { }
        }
        SyncBrowserProcessShields();
    }

    /// <summary>
    /// Records the <c>CoreWebView2.BrowserProcessId</c> of an initialized WebView2 instance so
    /// Layer 2 only ever inspects top-level surrogate windows owned by Yuyue's own browser process.
    /// </summary>
    public static void RegisterBrowserProcessId(uint processId)
    {
        if (processId == 0) return;
        lock (SyncLock)
        {
            BrowserPids.Add(processId);
            if (!BrowserShowHooks.ContainsKey(processId)
                && Thread.CurrentThread.GetApartmentState() == ApartmentState.STA)
            {
                try
                {
                    IntPtr hook = SetWinEventHook(
                        EVENT_OBJECT_SHOW,
                        EVENT_OBJECT_SHOW,
                        IntPtr.Zero,
                        s_browserShowDelegate,
                        processId,
                        0,
                        WINEVENT_OUTOFCONTEXT);
                    if (hook != IntPtr.Zero)
                        BrowserShowHooks[processId] = hook;
                }
                catch { }
            }
        }
        SyncBrowserProcessShields();
    }

    /// <summary>
    /// Scans top-level surrogate windows belonging to tracked Yuyue <c>msedgewebview2.exe</c> PIDs and
    /// toggles <c>WS_EX_TRANSPARENT</c> according to whether each window is covered by a visible,
    /// unminimized, uncloaked, non-click-through Yuyue host window.
    /// </summary>
    public static void SyncBrowserProcessShields()
    {
        HashSet<uint> pids;
        IntPtr[] hostHwnds;
        HashSet<IntPtr> shieldedSnapshot;
        lock (SyncLock)
        {
            if (BrowserPids.Count == 0 && ShieldedHwnds.Count == 0)
                return;
            pids = [.. BrowserPids];
            hostHwnds = [.. RegisteredHosts.Keys];
            shieldedSnapshot = [.. ShieldedHwnds];
        }

        // Prune destroyed HWNDs from our shield tracker.
        foreach (var h in shieldedSnapshot.ToArray())
        {
            if (!IsWindow(h))
                shieldedSnapshot.Remove(h);
        }

        var visibleHostRects = new List<ScreenRect>(hostHwnds.Length);
        foreach (var h in hostHwnds)
        {
            if (IsWindowEffectivelyHidden(h)) continue;
            try
            {
                nint hostEx = GetWindowLongPtr(h, GWL_EXSTYLE);
                if ((hostEx & WS_EX_TRANSPARENT) != 0) continue;
                if (GetWindowRect(h, out RECT r))
                {
                    var rect = new ScreenRect(r.Left, r.Top, r.Right - r.Left, r.Bottom - r.Top);
                    if (rect.IsValid)
                        visibleHostRects.Add(rect);
                }
            }
            catch { }
        }

        if (pids.Count > 0)
        {
            var ctx = new EnumContext
            {
                BrowserPids = pids,
                VisibleHostRects = visibleHostRects,
                ShieldedHwnds = shieldedSnapshot,
            };
            var handle = GCHandle.Alloc(ctx);
            try
            {
                EnumWindows(s_enumWindowsDelegate, GCHandle.ToIntPtr(handle));
            }
            catch { }
            finally
            {
                handle.Free();
            }
        }

        lock (SyncLock)
        {
            ShieldedHwnds.Clear();
            foreach (var h in shieldedSnapshot)
                ShieldedHwnds.Add(h);
        }
    }

    public static void Shutdown()
    {
        IntPtr hookToRelease;
        IntPtr[] browserHooks;
        IntPtr[] toRestore;
        lock (SyncLock)
        {
            hookToRelease = s_cloakHook;
            s_cloakHook = IntPtr.Zero;
            browserHooks = [.. BrowserShowHooks.Values];
            BrowserShowHooks.Clear();
            RegisteredHosts.Clear();
            BrowserPids.Clear();
            toRestore = [.. ShieldedHwnds];
            ShieldedHwnds.Clear();
        }
        if (hookToRelease != IntPtr.Zero)
        {
            try { UnhookWinEvent(hookToRelease); } catch { }
        }
        foreach (var h in browserHooks)
        {
            try { UnhookWinEvent(h); } catch { }
        }
        foreach (var h in toRestore)
        {
            try
            {
                if (!IsWindow(h)) continue;
                nint ex = GetWindowLongPtr(h, GWL_EXSTYLE);
                nint restored = ComputeNextExStyle(ex, shouldShield: false, wasShieldedByUs: true);
                if (restored != ex)
                    SetWindowLongPtr(h, GWL_EXSTYLE, restored);
            }
            catch { }
        }
    }

    private static void OnBrowserShowEvent(
        IntPtr hWinEventHook,
        uint eventType,
        IntPtr hwnd,
        int idObject,
        int idChild,
        uint dwEventThread,
        uint dwmsEventTime)
    {
        if (eventType != EVENT_OBJECT_SHOW
            || idObject != OBJID_WINDOW
            || idChild != CHILDID_SELF
            || hwnd == IntPtr.Zero)
            return;

        SyncBrowserProcessShields();
    }

    private static void OnWinEvent(
        IntPtr hWinEventHook,
        uint eventType,
        IntPtr hwnd,
        int idObject,
        int idChild,
        uint dwEventThread,
        uint dwmsEventTime)
    {
        if (idObject != OBJID_WINDOW || hwnd == IntPtr.Zero) return;
        if (eventType != EVENT_OBJECT_CLOAKED && eventType != EVENT_OBJECT_UNCLOAKED) return;

        bool isRegistered;
        Action? callback;
        lock (SyncLock)
        {
            isRegistered = RegisteredHosts.TryGetValue(hwnd, out callback);
        }
        if (!isRegistered) return;

        if (callback is not null)
        {
            try { callback(); } catch { }
        }
        else
        {
            SyncBrowserProcessShields();
        }
    }

    private static bool OnEnumWindow(IntPtr hwnd, IntPtr lParam)
    {
        if (lParam == IntPtr.Zero) return true;
        var handle = GCHandle.FromIntPtr(lParam);
        if (handle.Target is not EnumContext ctx) return true;

        try
        {
            GetWindowThreadProcessId(hwnd, out uint pid);
            if (!ctx.BrowserPids.Contains(pid)) return true;

            bool wasShielded = ctx.ShieldedHwnds.Contains(hwnd);
            bool visible = IsWindowVisible(hwnd);
            nint exStyle = GetWindowLongPtr(hwnd, GWL_EXSTYLE);

            if (!visible)
            {
                if (wasShielded)
                {
                    nint restored = ComputeNextExStyle(exStyle, shouldShield: false, wasShieldedByUs: true);
                    if (restored != exStyle)
                        SetWindowLongPtr(hwnd, GWL_EXSTYLE, restored);
                    ctx.ShieldedHwnds.Remove(hwnd);
                }
                return true;
            }

            int len = GetClassNameW(hwnd, ctx.ClassNameBuffer, ctx.ClassNameBuffer.Length);
            string className = len > 0 ? new string(ctx.ClassNameBuffer, 0, len) : "";

            bool hasLayered = false;
            uint layeredFlags = 0;
            byte layeredAlpha = 255;
            if ((exStyle & WS_EX_LAYERED) != 0)
            {
                hasLayered = GetLayeredWindowAttributes(hwnd, out _, out layeredAlpha, out layeredFlags);
            }

            bool isGhost = IsGhostWebView2Window(className, visible, exStyle, hasLayered, layeredFlags, layeredAlpha);
            if (!isGhost)
            {
                if (wasShielded)
                {
                    nint restored = ComputeNextExStyle(exStyle, shouldShield: false, wasShieldedByUs: true);
                    if (restored != exStyle)
                        SetWindowLongPtr(hwnd, GWL_EXSTYLE, restored);
                    ctx.ShieldedHwnds.Remove(hwnd);
                }
                return true;
            }

            ScreenRect ghostRect = default;
            if (GetWindowRect(hwnd, out RECT gr))
                ghostRect = new ScreenRect(gr.Left, gr.Top, gr.Right - gr.Left, gr.Bottom - gr.Top);

            bool shouldShield = ShouldShieldGhostWindow(ghostRect, ctx.VisibleHostRects);
            nint nextExStyle = ComputeNextExStyle(exStyle, shouldShield, wasShielded);

            if (nextExStyle != exStyle)
                SetWindowLongPtr(hwnd, GWL_EXSTYLE, nextExStyle);

            if (shouldShield)
            {
                // Track ownership only when we actually set WS_EX_TRANSPARENT (or already owned it)
                if (wasShielded || (exStyle & WS_EX_TRANSPARENT) == 0)
                    ctx.ShieldedHwnds.Add(hwnd);
            }
            else if (wasShielded)
            {
                ctx.ShieldedHwnds.Remove(hwnd);
            }
        }
        catch { }

        return true;
    }
}
