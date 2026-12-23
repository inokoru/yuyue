# Persistent Windows UI Automation + Win32 Input + Window Screenshot worker for Yuyue e2e.
# Protocol: newline-delimited UTF-8 JSON on stdin -> newline-delimited UTF-8 JSON on stdout.
$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)

Add-Type -ReferencedAssemblies @(
  'UIAutomationClient',
  'UIAutomationTypes',
  'WindowsBase',
  'System.Drawing',
  'System.Runtime.Serialization'
) -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows;
using System.Windows.Automation;

public static class YuyueUiaBridge
{
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT
    {
        public int Left, Top, Right, Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct INPUT
    {
        public uint type;
        public InputUnion u;
    }

    [StructLayout(LayoutKind.Explicit)]
    public struct InputUnion
    {
        [FieldOffset(0)] public MOUSEINPUT mi;
        [FieldOffset(0)] public KEYBDINPUT ki;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MOUSEINPUT
    {
        public int dx;
        public int dy;
        public uint mouseData;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct KEYBDINPUT
    {
        public ushort wVk;
        public ushort wScan;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")] private static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
    [DllImport("kernel32.dll")] private static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] private static extern bool BringWindowToTop(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
    [DllImport("user32.dll")] private static extern bool SetCursorPos(int X, int Y);
    [DllImport("user32.dll")] private static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);
    [DllImport("user32.dll")] private static extern bool PrintWindow(IntPtr hwnd, IntPtr hdcBlt, uint nFlags);
    [DllImport("user32.dll")] private static extern short VkKeyScanW(char ch);
    [DllImport("user32.dll")] private static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
    private const uint WM_CLOSE = 0x0010;

    private const uint INPUT_MOUSE = 0;
    private const uint INPUT_KEYBOARD = 1;
    private const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
    private const uint MOUSEEVENTF_LEFTUP = 0x0004;
    private const uint MOUSEEVENTF_RIGHTDOWN = 0x0008;
    private const uint MOUSEEVENTF_RIGHTUP = 0x0010;
    private const uint MOUSEEVENTF_WHEEL = 0x0800;
    private const uint MOUSEEVENTF_HWHEEL = 0x01000;
    private const uint KEYEVENTF_EXTENDEDKEY = 0x0001;
    private const uint KEYEVENTF_KEYUP = 0x0002;
    private const uint KEYEVENTF_UNICODE = 0x0004;
    private const uint PW_RENDERFULLCONTENT = 0x00000002;

    private static readonly Dictionary<string, AutomationElement> LastNodes = new Dictionary<string, AutomationElement>();

    public static void InitDpi()
    {
        try
        {
            // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = -4
            SetProcessDpiAwarenessContext(new IntPtr(-4));
        }
        catch { }
    }

    public static IntPtr FindMainWindow(uint targetPid)
    {
        IntPtr best = IntPtr.Zero;
        long bestArea = 0;
        EnumWindows((h, l) =>
        {
            uint p;
            GetWindowThreadProcessId(h, out p);
            if (p != targetPid || !IsWindowVisible(h)) return true;
            RECT r;
            if (!GetWindowRect(h, out r)) return true;
            long w = r.Right - r.Left;
            long ht = r.Bottom - r.Top;
            if (w >= 200 && ht >= 150 && w * ht > bestArea)
            {
                bestArea = w * ht;
                best = h;
            }
            return true;
        }, IntPtr.Zero);
        return best;
    }

    public static bool FocusWindow(IntPtr h)
    {
        if (h == IntPtr.Zero) return false;
        uint curThread = GetCurrentThreadId();
        IntPtr fg = GetForegroundWindow();
        uint fgPid;
        uint fgThread = fg != IntPtr.Zero ? GetWindowThreadProcessId(fg, out fgPid) : 0;
        uint targetPid;
        uint targetThread = GetWindowThreadProcessId(h, out targetPid);
        if (fgThread != 0 && fgThread != curThread) AttachThreadInput(curThread, fgThread, true);
        if (targetThread != 0 && targetThread != curThread) AttachThreadInput(curThread, targetThread, true);
        if (IsIconic(h)) ShowWindow(h, 9);
        SetWindowPos(h, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0040);
        SetWindowPos(h, new IntPtr(-2), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0040);
        BringWindowToTop(h);
        SetForegroundWindow(h);
        if (targetThread != 0 && targetThread != curThread) AttachThreadInput(curThread, targetThread, false);
        if (fgThread != 0 && fgThread != curThread) AttachThreadInput(curThread, fgThread, false);
        return true;
    }

    public static Dictionary<string, object> WaitAndFocus(uint pid, int timeoutMs)
    {
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < timeoutMs)
        {
            try { Process.GetProcessById((int)pid); }
            catch { return new Dictionary<string, object> { { "ok", false }, { "error", "PROCESS_EXITED" } }; }

            IntPtr h = FindMainWindow(pid);
            if (h != IntPtr.Zero)
            {
                FocusWindow(h);
                RECT r;
                GetWindowRect(h, out r);
                return new Dictionary<string, object>
                {
                    { "ok", true },
                    { "hwnd", h.ToInt64() },
                    { "title", GetWindowTitle(h) },
                    { "left", r.Left },
                    { "top", r.Top },
                    { "width", Math.Max(1, r.Right - r.Left) },
                    { "height", Math.Max(1, r.Bottom - r.Top) }
                };
            }
            Thread.Sleep(150);
        }
        return new Dictionary<string, object> { { "ok", false }, { "error", "WINDOW_TIMEOUT" } };
    }

    public static string GetWindowTitle(IntPtr h)
    {
        var sb = new StringBuilder(512);
        GetWindowText(h, sb, sb.Capacity);
        return sb.ToString();
    }

    private static string MapRole(ControlType ct)
    {
        if (ct == null) return "generic";
        if (ct == ControlType.Button) return "button";
        if (ct == ControlType.Edit) return "textbox";
        if (ct == ControlType.CheckBox) return "checkbox";
        if (ct == ControlType.RadioButton) return "radio";
        if (ct == ControlType.ComboBox) return "combobox";
        if (ct == ControlType.List) return "list";
        if (ct == ControlType.ListItem) return "listitem";
        if (ct == ControlType.Menu) return "menu";
        if (ct == ControlType.MenuBar) return "menubar";
        if (ct == ControlType.MenuItem) return "menuitem";
        if (ct == ControlType.Tab) return "tablist";
        if (ct == ControlType.TabItem) return "tab";
        if (ct == ControlType.Tree) return "tree";
        if (ct == ControlType.TreeItem) return "treeitem";
        if (ct == ControlType.Slider) return "slider";
        if (ct == ControlType.Hyperlink) return "link";
        if (ct == ControlType.Document) return "document";
        if (ct == ControlType.Window) return "window";
        if (ct == ControlType.Pane) return "region";
        if (ct == ControlType.Group) return "group";
        if (ct == ControlType.Text) return "text";
        if (ct == ControlType.Image) return "img";
        if (ct == ControlType.ToolBar) return "toolbar";
        if (ct == ControlType.StatusBar) return "status";
        if (ct == ControlType.ProgressBar) return "progressbar";
        if (ct == ControlType.ScrollBar) return "scrollbar";
        if (ct == ControlType.Table || ct == ControlType.DataGrid) return "table";
        if (ct == ControlType.DataItem) return "row";
        if (ct == ControlType.HeaderItem) return "columnheader";
        if (ct == ControlType.Spinner) return "spinbutton";
        return "generic";
    }

    private static string Clip(string s, int max)
    {
        if (string.IsNullOrEmpty(s)) return null;
        return s.Length > max ? s.Substring(0, max) : s;
    }

    private static string RuntimeIdString(AutomationElement el, int fallbackCounter)
    {
        try
        {
            int[] rid = el.GetRuntimeId();
            if (rid != null && rid.Length > 0)
            {
                return string.Join("-", rid);
            }
        }
        catch { }
        return "n-" + fallbackCounter;
    }

    private static Dictionary<string, object> WalkNode(
        AutomationElement el,
        RECT winRect,
        int depth,
        int maxDepth,
        ref int nodeCount,
        int maxNodes,
        ref bool truncated,
        List<Rectangle> secureRects)
    {
        if (nodeCount >= maxNodes)
        {
            truncated = true;
            return null;
        }
        nodeCount++;

        ControlType ct = null;
        string name = null;
        string autoId = null;
        bool isEnabled = true;
        bool isOffscreen = false;
        bool hasFocus = false;
        bool isPassword = false;
        Rect br = Rect.Empty;
        try
        {
            ct = el.Current.ControlType;
            name = el.Current.Name;
            autoId = el.Current.AutomationId;
            isEnabled = el.Current.IsEnabled;
            isOffscreen = el.Current.IsOffscreen;
            hasFocus = el.Current.HasKeyboardFocus;
            isPassword = el.Current.IsPassword;
            br = el.Current.BoundingRectangle;
        }
        catch
        {
            return null;
        }

        string id = RuntimeIdString(el, nodeCount);
        LastNodes[id] = el;

        string role = MapRole(ct);
        var node = new Dictionary<string, object>();
        node["id"] = id;
        node["role"] = role;

        string clippedName = Clip(name, 256);
        if (!string.IsNullOrEmpty(clippedName))
        {
            node["name"] = clippedName;
            if (role == "text")
            {
                node["text"] = Clip(name, 512);
            }
        }

        if (!string.IsNullOrEmpty(autoId))
        {
            node["testId"] = autoId;
        }

        var states = new Dictionary<string, bool>();
        if (!isEnabled) states["disabled"] = true;
        if (isOffscreen) states["hidden"] = true;
        if (hasFocus) states["focused"] = true;
        if (isPassword) states["secure"] = true;

        object patObj;
        if (!isPassword && el.TryGetCurrentPattern(ValuePattern.Pattern, out patObj))
        {
            try
            {
                var vp = (ValuePattern)patObj;
                string val = vp.Current.Value;
                if (!string.IsNullOrEmpty(val)) node["value"] = Clip(val, 512);
                if (vp.Current.IsReadOnly) states["readonly"] = true;
            }
            catch { }
        }
        if (el.TryGetCurrentPattern(TogglePattern.Pattern, out patObj))
        {
            try
            {
                var tp = (TogglePattern)patObj;
                states["checked"] = tp.Current.ToggleState == ToggleState.On;
            }
            catch { }
        }
        if (el.TryGetCurrentPattern(SelectionItemPattern.Pattern, out patObj))
        {
            try
            {
                var sp = (SelectionItemPattern)patObj;
                if (sp.Current.IsSelected) states["selected"] = true;
            }
            catch { }
        }
        if (el.TryGetCurrentPattern(ExpandCollapsePattern.Pattern, out patObj))
        {
            try
            {
                var ep = (ExpandCollapsePattern)patObj;
                var ecs = ep.Current.ExpandCollapseState;
                if (ecs == ExpandCollapseState.Expanded || ecs == ExpandCollapseState.PartiallyExpanded)
                {
                    states["expanded"] = true;
                }
                else if (ecs == ExpandCollapseState.Collapsed)
                {
                    states["expanded"] = false;
                }
            }
            catch { }
        }

        if (states.Count > 0) node["states"] = states;

        if (!br.IsEmpty && !double.IsInfinity(br.Width) && !double.IsInfinity(br.Height) && br.Width > 0 && br.Height > 0)
        {
            int rx = (int)Math.Round(br.Left - winRect.Left);
            int ry = (int)Math.Round(br.Top - winRect.Top);
            int rw = (int)Math.Round(br.Width);
            int rh = (int)Math.Round(br.Height);
            node["rect"] = new Dictionary<string, int>
            {
                { "x", rx }, { "y", ry }, { "width", rw }, { "height", rh }
            };
            if (isPassword)
            {
                secureRects.Add(new Rectangle(rx, ry, rw, rh));
            }
        }

        if (depth < maxDepth)
        {
            var children = new List<Dictionary<string, object>>();
            try
            {
                var walker = TreeWalker.ControlViewWalker;
                AutomationElement child = walker.GetFirstChild(el);
                while (child != null)
                {
                    if (nodeCount >= maxNodes)
                    {
                        truncated = true;
                        break;
                    }
                    var cn = WalkNode(child, winRect, depth + 1, maxDepth, ref nodeCount, maxNodes, ref truncated, secureRects);
                    if (cn != null) children.Add(cn);
                    try { child = walker.GetNextSibling(child); }
                    catch { break; }
                }
            }
            catch { }
            if (children.Count > 0) node["children"] = children;
        }
        else
        {
            try
            {
                if (TreeWalker.ControlViewWalker.GetFirstChild(el) != null)
                {
                    truncated = true;
                }
            }
            catch { }
        }

        return node;
    }

    private static Dictionary<string, object> CaptureWindowPng(IntPtr hwnd, RECT winRect, List<Rectangle> secureRects, string outPath)
    {
        int width = Math.Max(1, winRect.Right - winRect.Left);
        int height = Math.Max(1, winRect.Bottom - winRect.Top);
        using (var bmp = new Bitmap(width, height, PixelFormat.Format32bppArgb))
        {
            bool printed = false;
            using (var g = Graphics.FromImage(bmp))
            {
                IntPtr hdc = g.GetHdc();
                try
                {
                    printed = PrintWindow(hwnd, hdc, PW_RENDERFULLCONTENT);
                }
                finally
                {
                    g.ReleaseHdc(hdc);
                }
            }

            if (!printed)
            {
                FocusWindow(hwnd);
                Thread.Sleep(60);
                using (var g = Graphics.FromImage(bmp))
                {
                    g.CopyFromScreen(winRect.Left, winRect.Top, 0, 0, new System.Drawing.Size(width, height), CopyPixelOperation.SourceCopy);
                }
            }

            if (secureRects != null && secureRects.Count > 0)
            {
                using (var g = Graphics.FromImage(bmp))
                using (var brush = new SolidBrush(Color.Black))
                {
                    foreach (var sr in secureRects)
                    {
                        g.FillRectangle(brush, sr);
                    }
                }
            }

            string dir = Path.GetDirectoryName(outPath);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            bmp.Save(outPath, ImageFormat.Png);
        }

        return new Dictionary<string, object>
        {
            { "width", width },
            { "height", height },
            { "masked", secureRects != null ? secureRects.Count : 0 }
        };
    }

    public static Dictionary<string, object> Snapshot(uint pid, int maxDepth, int maxNodes, string pixelsPath)
    {
        IntPtr hwnd = FindMainWindow(pid);
        if (hwnd == IntPtr.Zero)
        {
            return new Dictionary<string, object> { { "ok", false }, { "error", "APP_NOT_OPEN" } };
        }
        RECT winRect;
        if (!GetWindowRect(hwnd, out winRect))
        {
            return new Dictionary<string, object> { { "ok", false }, { "error", "WINDOW_UNREADABLE" } };
        }
        int width = Math.Max(1, winRect.Right - winRect.Left);
        int height = Math.Max(1, winRect.Bottom - winRect.Top);
        string title = GetWindowTitle(hwnd);

        LastNodes.Clear();
        int nodeCount = 0;
        bool truncated = false;
        var secureRects = new List<Rectangle>();
        Dictionary<string, object> rootNode = null;
        try
        {
            var rootEl = AutomationElement.FromHandle(hwnd);
            if (rootEl != null)
            {
                rootNode = WalkNode(rootEl, winRect, 0, maxDepth, ref nodeCount, maxNodes, ref truncated, secureRects);
            }
        }
        catch { }

        if (rootNode == null)
        {
            rootNode = new Dictionary<string, object>
            {
                { "id", "root" },
                { "role", "window" },
                { "name", title }
            };
        }
        else
        {
            rootNode["id"] = "root";
        }

        var result = new Dictionary<string, object>
        {
            { "ok", true },
            { "title", title },
            { "viewport", new Dictionary<string, int> { { "width", width }, { "height", height } } },
            { "truncated", truncated },
            { "root", rootNode }
        };

        if (!string.IsNullOrEmpty(pixelsPath))
        {
            result["pixels"] = CaptureWindowPng(hwnd, winRect, secureRects, pixelsPath);
        }

        return result;
    }

    public static Dictionary<string, object> Screenshot(uint pid, string outPath)
    {
        IntPtr hwnd = FindMainWindow(pid);
        if (hwnd == IntPtr.Zero)
        {
            return new Dictionary<string, object> { { "ok", false }, { "error", "APP_NOT_OPEN" } };
        }
        RECT winRect;
        GetWindowRect(hwnd, out winRect);
        var info = CaptureWindowPng(hwnd, winRect, null, outPath);
        info["ok"] = true;
        return info;
    }

    private static void MouseClick(int screenX, int screenY, bool rightButton, int count)
    {
        SetCursorPos(screenX, screenY);
        Thread.Sleep(25);
        uint down = rightButton ? MOUSEEVENTF_RIGHTDOWN : MOUSEEVENTF_LEFTDOWN;
        uint up = rightButton ? MOUSEEVENTF_RIGHTUP : MOUSEEVENTF_LEFTUP;
        for (int i = 0; i < count; i++)
        {
            var inputs = new INPUT[2];
            inputs[0].type = INPUT_MOUSE;
            inputs[0].u.mi.dwFlags = down;
            inputs[1].type = INPUT_MOUSE;
            inputs[1].u.mi.dwFlags = up;
            SendInput(2, inputs, Marshal.SizeOf(typeof(INPUT)));
            if (i + 1 < count) Thread.Sleep(55);
        }
    }

    private static void MouseDrag(int x1, int y1, int x2, int y2)
    {
        SetCursorPos(x1, y1);
        Thread.Sleep(30);
        var down = new INPUT[1];
        down[0].type = INPUT_MOUSE;
        down[0].u.mi.dwFlags = MOUSEEVENTF_LEFTDOWN;
        SendInput(1, down, Marshal.SizeOf(typeof(INPUT)));
        int steps = 12;
        for (int i = 1; i <= steps; i++)
        {
            int cx = x1 + (x2 - x1) * i / steps;
            int cy = y1 + (y2 - y1) * i / steps;
            SetCursorPos(cx, cy);
            Thread.Sleep(15);
        }
        var up = new INPUT[1];
        up[0].type = INPUT_MOUSE;
        up[0].u.mi.dwFlags = MOUSEEVENTF_LEFTUP;
        SendInput(1, up, Marshal.SizeOf(typeof(INPUT)));
    }

    private static void MouseWheel(int screenX, int screenY, string direction)
    {
        SetCursorPos(screenX, screenY);
        Thread.Sleep(20);
        var input = new INPUT[1];
        input[0].type = INPUT_MOUSE;
        int delta = 360;
        if (direction == "down")
        {
            input[0].u.mi.dwFlags = MOUSEEVENTF_WHEEL;
            input[0].u.mi.mouseData = unchecked((uint)(-delta));
        }
        else if (direction == "up")
        {
            input[0].u.mi.dwFlags = MOUSEEVENTF_WHEEL;
            input[0].u.mi.mouseData = unchecked((uint)delta);
        }
        else if (direction == "right")
        {
            input[0].u.mi.dwFlags = MOUSEEVENTF_HWHEEL;
            input[0].u.mi.mouseData = unchecked((uint)delta);
        }
        else
        {
            input[0].u.mi.dwFlags = MOUSEEVENTF_HWHEEL;
            input[0].u.mi.mouseData = unchecked((uint)(-delta));
        }
        SendInput(1, input, Marshal.SizeOf(typeof(INPUT)));
    }

    private static bool IsExtendedVk(ushort vk)
    {
        return vk == 0x21 || vk == 0x22 || vk == 0x23 || vk == 0x24 ||
               vk == 0x25 || vk == 0x26 || vk == 0x27 || vk == 0x28 ||
               vk == 0x2D || vk == 0x2E || vk == 0x5B || vk == 0x5C;
    }

    private static void SendVk(ushort vk, bool keyUp)
    {
        var input = new INPUT[1];
        input[0].type = INPUT_KEYBOARD;
        input[0].u.ki.wVk = vk;
        input[0].u.ki.dwFlags = (IsExtendedVk(vk) ? KEYEVENTF_EXTENDEDKEY : 0u) | (keyUp ? KEYEVENTF_KEYUP : 0u);
        SendInput(1, input, Marshal.SizeOf(typeof(INPUT)));
    }

    public static void TypeUnicode(string text)
    {
        if (string.IsNullOrEmpty(text)) return;
        foreach (char c in text)
        {
            var inputs = new INPUT[2];
            inputs[0].type = INPUT_KEYBOARD;
            inputs[0].u.ki.wScan = c;
            inputs[0].u.ki.dwFlags = KEYEVENTF_UNICODE;
            inputs[1].type = INPUT_KEYBOARD;
            inputs[1].u.ki.wScan = c;
            inputs[1].u.ki.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP;
            SendInput(2, inputs, Marshal.SizeOf(typeof(INPUT)));
            Thread.Sleep(6);
        }
    }

    public static void SendKeyCombo(ushort vk, char unicodeChar, ushort[] modifiers)
    {
        if (modifiers != null)
        {
            foreach (var m in modifiers) SendVk(m, false);
        }
        if (vk != 0)
        {
            SendVk(vk, false);
            Thread.Sleep(15);
            SendVk(vk, true);
        }
        else if (unicodeChar != '\0')
        {
            if (modifiers != null && modifiers.Length > 0)
            {
                short vkScan = VkKeyScanW(unicodeChar);
                if (vkScan != -1)
                {
                    ushort mappedVk = (ushort)(vkScan & 0xFF);
                    SendVk(mappedVk, false);
                    Thread.Sleep(15);
                    SendVk(mappedVk, true);
                }
            }
            else
            {
                TypeUnicode(unicodeChar.ToString());
            }
        }
        if (modifiers != null)
        {
            for (int i = modifiers.Length - 1; i >= 0; i--) SendVk(modifiers[i], true);
        }
    }

    private static bool TryElementCenter(AutomationElement el, out int cx, out int cy)
    {
        cx = 0; cy = 0;
        try
        {
            Rect r = el.Current.BoundingRectangle;
            if (r.IsEmpty || double.IsInfinity(r.Width) || double.IsInfinity(r.Height) || r.Width <= 0 || r.Height <= 0)
                return false;
            cx = (int)Math.Round(r.Left + r.Width / 2.0);
            cy = (int)Math.Round(r.Top + r.Height / 2.0);
            return true;
        }
        catch { return false; }
    }

    public static Dictionary<string, object> Perform(
        uint pid,
        string nodeId,
        string kind,
        string value,
        string direction,
        ushort vk,
        char unicodeChar,
        ushort[] modifiers)
    {
        IntPtr hwnd = FindMainWindow(pid);
        if (hwnd == IntPtr.Zero)
        {
            return new Dictionary<string, object> { { "ok", false }, { "error", "APP_NOT_OPEN" } };
        }
        RECT winRect;
        GetWindowRect(hwnd, out winRect);

        if (kind == "swipe" && nodeId == "root")
        {
            FocusWindow(hwnd);
            int rx = (winRect.Left + winRect.Right) / 2;
            int ry = (winRect.Top + winRect.Bottom) / 2;
            MouseWheel(rx, ry, direction ?? "down");
            return new Dictionary<string, object> { { "ok", true } };
        }

        AutomationElement el;
        if (!LastNodes.TryGetValue(nodeId, out el) || el == null)
        {
            return new Dictionary<string, object> { { "ok", false }, { "error", "NODE_STALE" } };
        }

        try
        {
            // Probe liveness
            var _ = el.Current.ControlType;
        }
        catch (ElementNotAvailableException)
        {
            return new Dictionary<string, object> { { "ok", false }, { "error", "NODE_STALE" } };
        }
        catch
        {
            return new Dictionary<string, object> { { "ok", false }, { "error", "NODE_STALE" } };
        }

        try
        {
            int cx, cy;
            object patObj;
            if (kind == "tap")
            {
                if (el.TryGetCurrentPattern(InvokePattern.Pattern, out patObj))
                {
                    ((InvokePattern)patObj).Invoke();
                }
                else if (el.TryGetCurrentPattern(SelectionItemPattern.Pattern, out patObj))
                {
                    ((SelectionItemPattern)patObj).Select();
                }
                else if (el.TryGetCurrentPattern(TogglePattern.Pattern, out patObj))
                {
                    ((TogglePattern)patObj).Toggle();
                }
                else if (TryElementCenter(el, out cx, out cy))
                {
                    FocusWindow(hwnd);
                    MouseClick(cx, cy, false, 1);
                }
                else
                {
                    return new Dictionary<string, object> { { "ok", false }, { "error", "NOT_ACTIONABLE" } };
                }
            }
            else if (kind == "doubleTap")
            {
                if (!TryElementCenter(el, out cx, out cy)) return new Dictionary<string, object> { { "ok", false }, { "error", "NOT_ACTIONABLE" } };
                FocusWindow(hwnd);
                MouseClick(cx, cy, false, 2);
            }
            else if (kind == "secondaryTap")
            {
                if (!TryElementCenter(el, out cx, out cy)) return new Dictionary<string, object> { { "ok", false }, { "error", "NOT_ACTIONABLE" } };
                FocusWindow(hwnd);
                MouseClick(cx, cy, true, 1);
            }
            else if (kind == "hover")
            {
                if (!TryElementCenter(el, out cx, out cy)) return new Dictionary<string, object> { { "ok", false }, { "error", "NOT_ACTIONABLE" } };
                FocusWindow(hwnd);
                SetCursorPos(cx, cy);
            }
            else if (kind == "focus")
            {
                FocusWindow(hwnd);
                try { el.SetFocus(); }
                catch
                {
                    if (TryElementCenter(el, out cx, out cy)) MouseClick(cx, cy, false, 1);
                }
            }
            else if (kind == "fill")
            {
                if (el.TryGetCurrentPattern(ValuePattern.Pattern, out patObj) && !((ValuePattern)patObj).Current.IsReadOnly)
                {
                    ((ValuePattern)patObj).SetValue(value ?? "");
                }
                else
                {
                    FocusWindow(hwnd);
                    if (TryElementCenter(el, out cx, out cy)) MouseClick(cx, cy, false, 1);
                    else { try { el.SetFocus(); } catch { } }
                    Thread.Sleep(40);
                    SendKeyCombo(0x41, '\0', new ushort[] { 0x11 }); // Ctrl+A
                    Thread.Sleep(20);
                    SendKeyCombo(0x08, '\0', null); // Backspace
                    Thread.Sleep(20);
                    TypeUnicode(value ?? "");
                }
            }
            else if (kind == "clear")
            {
                if (el.TryGetCurrentPattern(ValuePattern.Pattern, out patObj) && !((ValuePattern)patObj).Current.IsReadOnly)
                {
                    ((ValuePattern)patObj).SetValue("");
                }
                else
                {
                    FocusWindow(hwnd);
                    try { el.SetFocus(); } catch { }
                    SendKeyCombo(0x41, '\0', new ushort[] { 0x11 });
                    SendKeyCombo(0x08, '\0', null);
                }
            }
            else if (kind == "check" || kind == "uncheck")
            {
                bool want = (kind == "check");
                if (el.TryGetCurrentPattern(TogglePattern.Pattern, out patObj))
                {
                    var tp = (TogglePattern)patObj;
                    bool isOn = tp.Current.ToggleState == ToggleState.On;
                    if (isOn != want) tp.Toggle();
                }
                else if (el.TryGetCurrentPattern(SelectionItemPattern.Pattern, out patObj) && want)
                {
                    ((SelectionItemPattern)patObj).Select();
                }
                else
                {
                    return new Dictionary<string, object> { { "ok", false }, { "error", "UNSUPPORTED_CAPABILITY" } };
                }
            }
            else if (kind == "selectOption")
            {
                if (el.TryGetCurrentPattern(ExpandCollapsePattern.Pattern, out patObj))
                {
                    ((ExpandCollapsePattern)patObj).Expand();
                    Thread.Sleep(180);
                }
                var rootEl = AutomationElement.FromHandle(hwnd);
                var cond = new PropertyCondition(AutomationElement.NameProperty, value ?? "");
                var opt = el.FindFirst(TreeScope.Descendants, cond) ?? (rootEl != null ? rootEl.FindFirst(TreeScope.Descendants, cond) : null);
                if (opt == null)
                {
                    return new Dictionary<string, object> { { "ok", false }, { "error", "NOT_ACTIONABLE" }, { "message", "option not found: " + value } };
                }
                if (opt.TryGetCurrentPattern(SelectionItemPattern.Pattern, out patObj))
                {
                    ((SelectionItemPattern)patObj).Select();
                }
                else if (opt.TryGetCurrentPattern(InvokePattern.Pattern, out patObj))
                {
                    ((InvokePattern)patObj).Invoke();
                }
                else if (TryElementCenter(opt, out cx, out cy))
                {
                    FocusWindow(hwnd);
                    MouseClick(cx, cy, false, 1);
                }
            }
            else if (kind == "scrollIntoView")
            {
                if (el.TryGetCurrentPattern(ScrollItemPattern.Pattern, out patObj))
                {
                    ((ScrollItemPattern)patObj).ScrollIntoView();
                }
            }
            else if (kind == "swipe")
            {
                FocusWindow(hwnd);
                if (TryElementCenter(el, out cx, out cy)) MouseWheel(cx, cy, direction ?? "down");
                else MouseWheel((winRect.Left + winRect.Right) / 2, (winRect.Top + winRect.Bottom) / 2, direction ?? "down");
            }
            else if (kind == "press")
            {
                FocusWindow(hwnd);
                try { el.SetFocus(); } catch { }
                Thread.Sleep(30);
                SendKeyCombo(vk, unicodeChar, modifiers);
            }
            else
            {
                return new Dictionary<string, object> { { "ok", false }, { "error", "UNSUPPORTED_CAPABILITY" } };
            }
            return new Dictionary<string, object> { { "ok", true } };
        }
        catch (ElementNotAvailableException)
        {
            return new Dictionary<string, object> { { "ok", false }, { "error", "NODE_STALE" } };
        }
        catch (Exception ex)
        {
            return new Dictionary<string, object> { { "ok", false }, { "error", "ACTION_FAILED" }, { "message", ex.Message } };
        }
    }

    public static Dictionary<string, object> PerformAt(uint pid, int x, int y, string kind, int toX, int toY, string direction)
    {
        IntPtr hwnd = FindMainWindow(pid);
        if (hwnd == IntPtr.Zero)
        {
            return new Dictionary<string, object> { { "ok", false }, { "error", "APP_NOT_OPEN" } };
        }
        RECT winRect;
        GetWindowRect(hwnd, out winRect);
        int sx = winRect.Left + x;
        int sy = winRect.Top + y;
        FocusWindow(hwnd);
        Thread.Sleep(30);

        if (kind == "tap") MouseClick(sx, sy, false, 1);
        else if (kind == "doubleTap") MouseClick(sx, sy, false, 2);
        else if (kind == "secondaryTap") MouseClick(sx, sy, true, 1);
        else if (kind == "hover") SetCursorPos(sx, sy);
        else if (kind == "dragTo" || kind == "swipeTo") MouseDrag(sx, sy, winRect.Left + toX, winRect.Top + toY);
        else if (kind == "swipe") MouseWheel(sx, sy, direction ?? "down");
        else return new Dictionary<string, object> { { "ok", false }, { "error", "UNSUPPORTED_CAPABILITY" } };

        return new Dictionary<string, object> { { "ok", true } };
    }

    public static Dictionary<string, object> KeyboardType(uint pid, string text, bool replace)
    {
        IntPtr hwnd = FindMainWindow(pid);
        if (hwnd == IntPtr.Zero) return new Dictionary<string, object> { { "ok", false }, { "error", "APP_NOT_OPEN" } };
        FocusWindow(hwnd);
        Thread.Sleep(25);
        if (replace)
        {
            SendKeyCombo(0x41, '\0', new ushort[] { 0x11 });
            Thread.Sleep(20);
            SendKeyCombo(0x08, '\0', null);
            Thread.Sleep(20);
        }
        TypeUnicode(text ?? "");
        return new Dictionary<string, object> { { "ok", true } };
    }

    public static Dictionary<string, object> CloseWindowGraceful(uint pid, int timeoutMs)
    {
        IntPtr hwnd = FindMainWindow(pid);
        if (hwnd != IntPtr.Zero)
        {
            PostMessage(hwnd, WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
        }
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < timeoutMs)
        {
            try
            {
                var p = Process.GetProcessById((int)pid);
                if (p.HasExited) return new Dictionary<string, object> { { "ok", true }, { "graceful", true } };
            }
            catch
            {
                return new Dictionary<string, object> { { "ok", true }, { "graceful", true } };
            }
            Thread.Sleep(100);
        }
        return new Dictionary<string, object> { { "ok", true }, { "graceful", false } };
    }

    public static Dictionary<string, object> KeyboardPress(uint pid, ushort vk, char unicodeChar, ushort[] modifiers)
    {
        IntPtr hwnd = FindMainWindow(pid);
        if (hwnd == IntPtr.Zero) return new Dictionary<string, object> { { "ok", false }, { "error", "APP_NOT_OPEN" } };
        FocusWindow(hwnd);
        Thread.Sleep(25);
        SendKeyCombo(vk, unicodeChar, modifiers);
        return new Dictionary<string, object> { { "ok", true } };
    }
}
'@

[YuyueUiaBridge]::InitDpi()
[Console]::Out.WriteLine('{"ready":true}')
[Console]::Out.Flush()

$running = $true
while ($running -and $null -ne ($line = [Console]::In.ReadLine())) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    try {
        $req = $line | ConvertFrom-Json
        $cmd = [string]$req.cmd
        if ($cmd -eq 'quit') {
            [Console]::Out.WriteLine('{"ok":true}')
            [Console]::Out.Flush()
            $running = $false
            continue
        }
        $res = $null
        switch ($cmd) {
            'ping' {
                $res = @{ ok = $true }
            }
            'focus' {
                $res = [YuyueUiaBridge]::WaitAndFocus([uint32]$req.pid, [int]$req.timeoutMs)
            }
            'close' {
                $res = [YuyueUiaBridge]::CloseWindowGraceful([uint32]$req.pid, [int]$req.timeoutMs)
            }
            'snapshot' {
                $px = if ($null -ne $req.pixelsPath) { [string]$req.pixelsPath } else { $null }
                $res = [YuyueUiaBridge]::Snapshot([uint32]$req.pid, [int]$req.maxDepth, [int]$req.maxNodes, $px)
            }
            'screenshot' {
                $res = [YuyueUiaBridge]::Screenshot([uint32]$req.pid, [string]$req.outPath)
            }
            'perform' {
                $mods = @()
                if ($null -ne $req.modifiers) { $mods = [uint16[]]@($req.modifiers) }
                $ch = if ($null -ne $req.char -and ([string]$req.char).Length -gt 0) { ([string]$req.char)[0] } else { [char]0 }
                $res = [YuyueUiaBridge]::Perform(
                    [uint32]$req.pid,
                    [string]$req.nodeId,
                    [string]$req.kind,
                    [string]$req.value,
                    [string]$req.direction,
                    [uint16]$req.vk,
                    $ch,
                    $mods
                )
            }
            'performAt' {
                $res = [YuyueUiaBridge]::PerformAt(
                    [uint32]$req.pid,
                    [int]$req.x,
                    [int]$req.y,
                    [string]$req.kind,
                    [int]$req.toX,
                    [int]$req.toY,
                    [string]$req.direction
                )
            }
            'keyboardType' {
                $res = [YuyueUiaBridge]::KeyboardType([uint32]$req.pid, [string]$req.text, [bool]$req.replace)
            }
            'keyboardPress' {
                $mods = @()
                if ($null -ne $req.modifiers) { $mods = [uint16[]]@($req.modifiers) }
                $ch = if ($null -ne $req.char -and ([string]$req.char).Length -gt 0) { ([string]$req.char)[0] } else { [char]0 }
                $res = [YuyueUiaBridge]::KeyboardPress([uint32]$req.pid, [uint16]$req.vk, $ch, $mods)
            }
            default {
                $res = @{ ok = $false; error = 'UNKNOWN_CMD'; message = "Unknown command: $cmd" }
            }
        }
        $json = $res | ConvertTo-Json -Depth 64 -Compress
        [Console]::Out.WriteLine($json)
        [Console]::Out.Flush()
    } catch {
        $errObj = @{ ok = $false; error = 'ENGINE_FAILURE'; message = $_.Exception.Message }
        [Console]::Out.WriteLine(($errObj | ConvertTo-Json -Compress))
        [Console]::Out.Flush()
    }
}
