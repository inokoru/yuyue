using System.IO.Compression;
using Xunit;
using Yuyue.Core;
using Yuyue.Speech;

namespace Yuyue.Tests;

public sealed class CoreServicesTests : IDisposable
{
    private readonly string _tempDir;

    public CoreServicesTests()
    {
        _tempDir = Path.Combine(Path.GetTempPath(), $"yuyue-core-test-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_tempDir);
    }

    public void Dispose()
    {
        try { if (Directory.Exists(_tempDir)) Directory.Delete(_tempDir, recursive: true); } catch { }
    }

    [Fact]
    public void BuiltInEcdict_LooksUpExactAndInflectedEnglishWords()
    {
        var dict = new BuiltInEcdict();
        Assert.True(dict.IsAvailable, $"Built-in ECDICT missing at {dict.FilePath}");
        Assert.True(new FileInfo(dict.FilePath).Length > 1_000_000);

        var direct = dict.LookUp("book");
        Assert.NotNull(direct);
        Assert.Equal("book", direct!.Headword);
        Assert.False(string.IsNullOrWhiteSpace(direct.Meaning));

        // Punctuation stripping + inflected forms
        var punctuated = dict.LookUp("\"books,\"");
        Assert.NotNull(punctuated);
        Assert.False(string.IsNullOrWhiteSpace(punctuated!.Meaning));

        var inflected = dict.LookUp("walked");
        Assert.NotNull(inflected);
        Assert.Equal("walk", inflected!.Headword);

        var running = dict.LookUp("running");
        Assert.NotNull(running);
        Assert.False(string.IsNullOrWhiteSpace(running!.Meaning));
    }

    [Fact]
    public void SecretStore_DpapiRoundTripPersistsAndDeletesSecrets()
    {
        string dir = Path.Combine(_tempDir, "secrets");
        Directory.CreateDirectory(dir);

        var store1 = new SecretStore(dir);
        store1.Set("openai_key", "sk-test-secret-12345");
        store1.Set("webdav_pass", "p@ssw0rd!");
        Assert.True(File.Exists(Path.Combine(dir, "secrets.dpapi")));

        // Verify the file on disk is actually encrypted (does not contain plaintext secret)
        byte[] raw = File.ReadAllBytes(Path.Combine(dir, "secrets.dpapi"));
        string rawAscii = System.Text.Encoding.UTF8.GetString(raw);
        Assert.DoesNotContain("sk-test-secret-12345", rawAscii);

        // Fresh SecretStore instance must decrypt both keys identically
        var store2 = new SecretStore(dir);
        Assert.Equal("sk-test-secret-12345", store2.Get("openai_key"));
        Assert.Equal("p@ssw0rd!", store2.Get("webdav_pass"));

        // Setting empty deletes the key
        store2.Set("openai_key", "");
        var store3 = new SecretStore(dir);
        Assert.Equal("", store3.Get("openai_key"));
        Assert.Equal("p@ssw0rd!", store3.Get("webdav_pass"));
    }

    [Fact]
    public void NoteExportHelpers_HashNotionIdAndObsidianFilename()
    {
        var m1 = new Mark("id-1", 0, new TextPoint(0, 0), new TextPoint(0, 5), "hello", MarkStyle.Yellow, "note-a", 1, false);
        var m2 = new Mark("id-2", 0, new TextPoint(0, 0), new TextPoint(0, 5), "hello", MarkStyle.Pink, "note-a", 2, true);
        var m3 = new Mark("id-3", 0, new TextPoint(0, 0), new TextPoint(0, 5), "hello", MarkStyle.Yellow, "note-b", 3, false);

        // Same text + note produces same FNV-1a 31-bit hash regardless of style/id; different note changes hash
        int h1 = NoteExportService.ComputeMarkHash(m1);
        int h2 = NoteExportService.ComputeMarkHash(m2);
        int h3 = NoteExportService.ComputeMarkHash(m3);
        Assert.True(h1 >= 0);
        Assert.Equal(h1, h2);
        Assert.NotEqual(h1, h3);

        // Notion URL & dashed UUID extraction
        Assert.Equal(
            "0123456789abcdef0123456789abcdef",
            NoteExportService.ExtractNotionPageId("https://www.notion.so/My-Notes-01234567-89ab-cdef-0123-456789abcdef?pvs=4"));
        Assert.Null(NoteExportService.ExtractNotionPageId("not-a-notion-id"));

        // Obsidian filename sanitization
        Assert.Equal("A-B-C", NoteExportService.SanitizeObsidianFileName("A/B:C"));
        Assert.Equal("未命名书籍", NoteExportService.SanitizeObsidianFileName("   "));
    }

    [Fact]
    public async Task SoundLibraryService_ImportLocalZip_RejectsZipWithoutManifest()
    {
        string libDir = Path.Combine(_tempDir, "rust-lib");
        Directory.CreateDirectory(libDir);
        using var core = YuyueCore.Open(libDir, "yuyue-tests", "windows");

        // SoundLibraryService: importing a zip without library.json throws InvalidDataException
        string badZip = Path.Combine(_tempDir, "bad-sounds.zip");
        using (var archive = ZipFile.Open(badZip, ZipArchiveMode.Create))
        {
            var entry = archive.CreateEntry("readme.txt");
            using var sw = new StreamWriter(entry.Open());
            await sw.WriteAsync("not a sound library");
        }
        await Assert.ThrowsAsync<InvalidDataException>(() =>
            SoundLibraryService.ImportLocalZipAsync(core, libDir, badZip));
        Assert.False(SoundLibraryService.IsInstalled(libDir));
    }

    [Fact]
    public void ReadingHeatmapBuilder_AlignsWeeksOnMondayAndComputesStreaks()
    {
        // 2026-03-11 is a Wednesday
        var today = new DateOnly(2026, 3, 11);
        DayTime[] times =
        [
            new("2026-03-08", "b1", 600, 0),    // Sunday -> level 1 (<15m)
            new("2026-03-09", "b1", 1200, 0),   // Monday -> level 2 (20m)
            new("2026-03-09", "b2", 0, 600),    // Same day listen -> total 30m -> level 3
            new("2026-03-10", "b1", 3600, 0),   // Tuesday -> level 4 (60m)
        ];

        var summary = ReadingHeatmapBuilder.Build(times, today, weekCount: 4);

        Assert.Equal(4, summary.Weeks.Count);
        foreach (var week in summary.Weeks)
        {
            Assert.Equal(7, week.Count);
            Assert.Equal(DayOfWeek.Monday, week[0].Date.DayOfWeek);
            Assert.Equal(DayOfWeek.Sunday, week[6].Date.DayOfWeek);
        }

        Assert.Equal(3, summary.ActiveDays);
        Assert.Equal(5400u, summary.TotalReadSeconds);
        Assert.Equal(600u, summary.TotalListenSeconds);
        Assert.Equal(3, summary.LongestStreak);
        Assert.Equal(3, summary.CurrentStreak);

        var lastWeek = summary.Weeks[^1];
        Assert.Equal(3, lastWeek[0].Level);
        Assert.Equal(4, lastWeek[1].Level);
        Assert.Equal(0, lastWeek[2].Level);
        Assert.False(lastWeek[2].IsFuture);
        Assert.True(lastWeek[3].IsFuture);
    }

    [Fact]
    public void ReadingHeatmapBuilder_BuildForYear_AlignsJan1ToDec31AndExcludesOutsideAndFutureDates()
    {
        var today = new DateOnly(2026, 2, 10);
        DayTime[] times =
        [
            new("2025-12-31", "b1", 3600, 0),
            new("2026-01-01", "b1", 900, 0),
            new("2026-02-09", "b1", 0, 1800),
            new("2026-02-10", "b1", 3600, 0),
            new("2026-02-11", "b1", 3600, 0),
        ];

        var summary = ReadingHeatmapBuilder.BuildForYear(times, 2026, today);

        Assert.Equal(new DateOnly(2026, 1, 1), summary.RangeStart);
        Assert.Equal(new DateOnly(2026, 12, 31), summary.RangeEnd);
        Assert.Equal(53, summary.Weeks.Count);
        foreach (var week in summary.Weeks)
        {
            Assert.Equal(7, week.Count);
            Assert.Equal(DayOfWeek.Monday, week[0].Date.DayOfWeek);
        }

        Assert.True(summary.Weeks[0][0].IsFuture);
        Assert.True(summary.Weeks[0][2].IsFuture);
        Assert.Equal(0u, summary.Weeks[0][2].TotalSeconds);

        Assert.False(summary.Weeks[0][3].IsFuture);
        Assert.Equal(2, summary.Weeks[0][3].Level);

        Assert.Equal(3, summary.ActiveDays);
        Assert.Equal(4500u, summary.TotalReadSeconds);
        Assert.Equal(1800u, summary.TotalListenSeconds);
        Assert.Equal(2, summary.CurrentStreak);
        Assert.Equal(2, summary.LongestStreak);
    }
}
