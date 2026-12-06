using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace Yuyue.Core;

/// <summary>
/// Registers per-format Windows Explorer file associations using dedicated document-page icons
/// (<c>Assets\FileIcons\book-*.ico</c>) instead of the app's own logo (<c>Yuyue.exe,0</c>).
/// </summary>
public static class WindowsFileAssociations
{
    public sealed record FormatAssociation(string Extension, string ProgId, string Description, string IconFileName);

    public static readonly IReadOnlyList<FormatAssociation> SupportedFormats =
    [
        new(".epub",     "Yuyue.EPUB",     "EPUB 电子书",   "book-epub.ico"),
        new(".pdf",      "Yuyue.PDF",      "PDF 文档",      "book-pdf.ico"),
        new(".mobi",     "Yuyue.MOBI",     "Kindle 电子书", "book-mobi.ico"),
        new(".azw3",     "Yuyue.MOBI",     "Kindle 电子书", "book-mobi.ico"),
        new(".txt",      "Yuyue.TXT",      "TXT 文本书",    "book-txt.ico"),
        new(".md",       "Yuyue.MD",       "Markdown 文档", "book-md.ico"),
        new(".markdown", "Yuyue.MD",       "Markdown 文档", "book-md.ico"),
        new(".m4b",      "Yuyue.M4B",      "M4B 有声书",    "book-audio.ico"),
        new(".yuyue",    "Yuyue.Snapshot", "语阅书库快照",  "book-yuyue.ico"),
    ];

    private const string FallbackIconFile = "book-doc.ico";

    [DllImport("shell32.dll")]
    private static extern void SHChangeNotify(uint wEventId, uint uFlags, IntPtr dwItem1, IntPtr dwItem2);

    private const uint SHCNE_ASSOCCHANGED = 0x08000000;
    private const uint SHCNF_IDLIST = 0x0000;

    /// <summary>
    /// Resolves the dedicated document icon path for a given file extension or icon file name.
    /// Falls back to <c>book-doc.ico</c> (never the software logo <c>AppIcon.ico</c>).
    /// </summary>
    public static string? ResolveIconPath(string iconFileName, string? baseDir = null)
    {
        string root = string.IsNullOrWhiteSpace(baseDir) ? AppContext.BaseDirectory : baseDir;
        string dir = Path.Combine(root, "Assets", "FileIcons");
        string specific = Path.Combine(dir, iconFileName);
        if (File.Exists(specific)) return specific;
        string fallback = Path.Combine(dir, FallbackIconFile);
        return File.Exists(fallback) ? fallback : null;
    }

    public static string FormatDefaultIconValue(string iconPath) => $"\"{iconPath}\",0";

    /// <summary>
    /// Registers all supported ebook/document formats under <c>HKCU\Software\Classes</c>
    /// with format-specific document icons, and notifies Windows Explorer to refresh icons immediately.
    /// </summary>
    public static void RegisterCurrentUser(string exePath, string? baseDir = null)
    {
        if (string.IsNullOrWhiteSpace(exePath)) return;
        string rootDir = string.IsNullOrWhiteSpace(baseDir)
            ? (Path.GetDirectoryName(exePath) ?? AppContext.BaseDirectory)
            : baseDir;

        var registeredProgIds = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var fmt in SupportedFormats)
        {
            if (registeredProgIds.Add(fmt.ProgId))
            {
                string? icoPath = ResolveIconPath(fmt.IconFileName, rootDir);
                WriteProgId(fmt.ProgId, fmt.Description, exePath, icoPath);
            }

            using var ek = Registry.CurrentUser.CreateSubKey($@"Software\Classes\{fmt.Extension}\OpenWithProgids");
            ek.SetValue(fmt.ProgId, "", RegistryValueKind.String);
            // Remove legacy generic ProgIds from OpenWithProgids if present so Explorer prefers the per-format icon
            try { ek.DeleteValue("Yuyue.Ebook", throwOnMissingValue: false); } catch { }
        }

        // Keep legacy ProgIds pointing to the generic document page icon (never Yuyue.exe,0)
        string? docIcon = ResolveIconPath(FallbackIconFile, rootDir);
        if (docIcon is not null)
        {
            UpdateProgIdDefaultIconIfExists("Yuyue.Ebook", docIcon);
            UpdateProgIdDefaultIconIfExists("Yuyue.Book", docIcon);
        }

        NotifyShellAssociationsChanged();
    }

    /// <summary>
    /// Upgrades existing user-level <c>Yuyue.Book</c> / <c>Yuyue.Ebook</c> registrations that still point
    /// <c>DefaultIcon</c> to <c>Yuyue.exe,0</c> so desktop book files stop showing the software logo.
    /// Safe no-op when no file associations were previously registered.
    /// </summary>
    public static void UpgradeLegacyDefaultIconsIfNeeded(string? exePath = null, string? baseDir = null)
    {
        try
        {
            string exe = string.IsNullOrWhiteSpace(exePath) ? (Environment.ProcessPath ?? "") : exePath;
            string rootDir = string.IsNullOrWhiteSpace(baseDir)
                ? (Path.GetDirectoryName(exe) ?? AppContext.BaseDirectory)
                : baseDir;
            string? docIcon = ResolveIconPath(FallbackIconFile, rootDir);
            if (docIcon is null) return;

            bool changed = false;
            foreach (var legacyId in new[] { "Yuyue.Ebook", "Yuyue.Book" })
            {
                using var icoKey = Registry.CurrentUser.OpenSubKey($@"Software\Classes\{legacyId}\DefaultIcon", writable: true);
                if (icoKey is null) continue;
                string current = icoKey.GetValue("") as string ?? "";
                if (current.Contains("Yuyue.exe", StringComparison.OrdinalIgnoreCase))
                {
                    icoKey.SetValue("", FormatDefaultIconValue(docIcon));
                    changed = true;
                }
            }

            if (changed && !string.IsNullOrWhiteSpace(exe))
            {
                // Also register per-format ProgIds so each extension gets its distinct EPUB/PDF/MOBI/MD/TXT icon
                RegisterCurrentUser(exe, rootDir);
            }
        }
        catch { }
    }

    public static void NotifyShellAssociationsChanged()
    {
        try { SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, IntPtr.Zero, IntPtr.Zero); }
        catch { }
    }

    private static void WriteProgId(string progId, string description, string exePath, string? iconPath)
    {
        using var k = Registry.CurrentUser.CreateSubKey($@"Software\Classes\{progId}");
        k.SetValue("", description);
        if (!string.IsNullOrEmpty(iconPath))
        {
            using var ico = k.CreateSubKey("DefaultIcon");
            ico.SetValue("", FormatDefaultIconValue(iconPath));
        }
        using var cmd = k.CreateSubKey(@"shell\open\command");
        cmd.SetValue("", $"\"{exePath}\" \"%1\"");
    }

    private static void UpdateProgIdDefaultIconIfExists(string progId, string iconPath)
    {
        try
        {
            using var k = Registry.CurrentUser.OpenSubKey($@"Software\Classes\{progId}", writable: true);
            if (k is null) return;
            using var ico = k.CreateSubKey("DefaultIcon");
            ico.SetValue("", FormatDefaultIconValue(iconPath));
        }
        catch { }
    }
}
