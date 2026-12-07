using System.Text.Json;
using Xunit;
using Yuyue.Core;

namespace Yuyue.Tests;

/// <summary>
/// Layer 2: Shared UniFFI conformance runner (Windows / C# side).
/// Executes the exact same <c>fixtures/conformance/*.json</c> scenarios as Rust, Swift, and Kotlin.
/// </summary>
public sealed class ConformanceTests
{
    public static IEnumerable<object[]> ConformanceCases()
    {
        string dir = TestPaths.Fixture("conformance");
        foreach (string file in Directory.GetFiles(dir, "*.json").OrderBy(p => p, StringComparer.Ordinal))
        {
            if (Path.GetFileName(file).Equals("reader-messages.json", StringComparison.OrdinalIgnoreCase))
                continue;
            yield return [Path.GetFileName(file)];
        }
    }

    [Theory]
    [MemberData(nameof(ConformanceCases))]
    public void SharedConformanceScenario_Passes(string fileName)
    {
        string fullPath = TestPaths.Fixture("conformance", fileName);
        using var doc = JsonDocument.Parse(File.ReadAllText(fullPath));
        var root = doc.RootElement;
        string id = root.GetProperty("id").GetString()!;
        var steps = root.GetProperty("steps");

        string work = Path.Combine(Path.GetTempPath(), $"yuyue-cs-conformance-{id}-{Guid.NewGuid():N}");
        Directory.CreateDirectory(work);

        var cores = new Dictionary<string, YuyueCore>(StringComparer.Ordinal);
        var vars = new Dictionary<string, string>(StringComparer.Ordinal);
        var geom = new PageGeometry(Paging.Native, 20.0, 50.0, 80.0, 1, false);

        try
        {
            int idx = 0;
            foreach (var step in steps.EnumerateArray())
            {
                string op = step.GetProperty("op").GetString()!;
                string ctx = $"{id}[{idx}] ({op})";
                switch (op)
                {
                    case "open":
                    {
                        string dev = step.GetProperty("device").GetString()!;
                        string name = step.GetProperty("name").GetString()!;
                        string platform = step.GetProperty("platform").GetString()!;
                        string dir = Path.Combine(work, $"dev-{dev}");
                        Directory.CreateDirectory(dir);
                        if (cores.TryGetValue(dev, out var existing))
                        {
                            existing.Dispose();
                            cores.Remove(dev);
                        }
                        cores[dev] = YuyueCore.Open(dir, name, platform);
                        break;
                    }
                    case "close":
                    {
                        string dev = step.GetProperty("device").GetString()!;
                        if (cores.TryGetValue(dev, out var existing))
                        {
                            existing.Dispose();
                            cores.Remove(dev);
                        }
                        break;
                    }
                    case "import_book":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string rel = step.GetProperty("fixture").GetString()!;
                        string fixturePath = TestPaths.Fixture(rel.Split('/'));
                        bool expectError = step.TryGetProperty("expect_error", out var ee) && ee.GetBoolean();
                        if (expectError)
                        {
                            Assert.ThrowsAny<Exception>(() => core.ImportBook(fixturePath));
                            break;
                        }
                        var book = core.ImportBook(fixturePath);
                        if (step.TryGetProperty("save_as", out var saveProp) && saveProp.GetString() is string saveKey)
                            vars[saveKey] = book.Id;
                        if (step.TryGetProperty("expect", out var exp))
                        {
                            if (exp.TryGetProperty("format", out var fmt))
                                Assert.Equal(ParseFormat(fmt.GetString()!), book.Format);
                            if (exp.TryGetProperty("available", out var avail))
                                Assert.Equal(avail.GetBoolean(), book.Available);
                            if (exp.TryGetProperty("same_id_as", out var sameRef))
                                Assert.Equal(vars[sameRef.GetString()!], book.Id);
                            if (exp.TryGetProperty("exact_id", out var exactId))
                                Assert.Equal(exactId.GetString()!, book.Id);
                            if (exp.TryGetProperty("title_contains", out var tc))
                                Assert.Contains(tc.GetString()!, book.Title);
                        }
                        break;
                    }
                    case "assert_books":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        var books = core.Books();
                        if (step.TryGetProperty("count", out var cnt))
                            Assert.Equal(cnt.GetInt32(), books.Length);
                        if (step.TryGetProperty("first_id_ref", out var firstRef))
                            Assert.Equal(vars[firstRef.GetString()!], books[0].Id);
                        break;
                    }
                    case "assert_sentences":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string bookId = vars[step.GetProperty("book").GetString()!];
                        uint section = step.GetProperty("section").GetUInt32();
                        string[] sents = core.Sentences(bookId, section);
                        if (step.TryGetProperty("min_count", out var minC))
                            Assert.True(sents.Length >= minC.GetInt32(), $"{ctx}: sentences len {sents.Length}");
                        if (step.TryGetProperty("any_contains", out var sub))
                            Assert.Contains(sents, s => s.Contains(sub.GetString()!, StringComparison.Ordinal));
                        break;
                    }
                    case "save_progress":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string bookId = vars[step.GetProperty("book").GetString()!];
                        core.SaveProgress(bookId, new Position(
                            step.GetProperty("section").GetUInt32(),
                            step.GetProperty("sentence").GetUInt32()));
                        break;
                    }
                    case "assert_progress":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string bookId = vars[step.GetProperty("book").GetString()!];
                        string kind = step.GetProperty("kind").GetString()!;
                        var got = kind == "own" ? core.Progress(bookId) : core.LatestProgress(bookId);
                        bool present = step.GetProperty("present").GetBoolean();
                        Assert.Equal(present, got is not null);
                        if (got is not null)
                        {
                            if (step.TryGetProperty("section", out var sec))
                                Assert.Equal(sec.GetUInt32(), got.Position.Section);
                            if (step.TryGetProperty("sentence", out var sen))
                                Assert.Equal(sen.GetUInt32(), got.Position.Sentence);
                            if (step.TryGetProperty("this_device", out var td))
                                Assert.Equal(td.GetBoolean(), got.ThisDevice);
                            if (step.TryGetProperty("min_fraction", out var mf))
                                Assert.True(got.Fraction >= mf.GetDouble(), $"{ctx}: fraction {got.Fraction}");
                        }
                        break;
                    }
                    case "set_reader_settings":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        var s = core.ReaderSettings();
                        if (step.TryGetProperty("paper", out var p)) s = s with { Paper = ParsePaper(p.GetString()!) };
                        if (step.TryGetProperty("mode", out var m)) s = s with { Mode = ParseMode(m.GetString()!) };
                        if (step.TryGetProperty("font", out var f)) s = s with { Font = ParseFont(f.GetString()!) };
                        if (step.TryGetProperty("font_size", out var fs)) s = s with { FontSize = fs.GetDouble() };
                        if (step.TryGetProperty("compress", out var c)) s = s with { Compress = c.GetBoolean() };
                        core.SetReaderSettings(s);
                        break;
                    }
                    case "assert_reader_settings":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        var s = core.ReaderSettings();
                        if (step.TryGetProperty("paper", out var p)) Assert.Equal(ParsePaper(p.GetString()!), s.Paper);
                        if (step.TryGetProperty("mode", out var m)) Assert.Equal(ParseMode(m.GetString()!), s.Mode);
                        if (step.TryGetProperty("font", out var f)) Assert.Equal(ParseFont(f.GetString()!), s.Font);
                        if (step.TryGetProperty("font_size", out var fs)) Assert.Equal(fs.GetDouble(), s.FontSize, 6);
                        if (step.TryGetProperty("compress", out var c)) Assert.Equal(c.GetBoolean(), s.Compress);
                        break;
                    }
                    case "set_book_reader_settings":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string bookId = vars[step.GetProperty("book").GetString()!];
                        if (step.TryGetProperty("clear", out var clr) && clr.GetBoolean())
                        {
                            core.SetBookReaderSettings(bookId, null);
                        }
                        else
                        {
                            var s = core.ReaderSettings();
                            if (step.TryGetProperty("paper", out var p)) s = s with { Paper = ParsePaper(p.GetString()!) };
                            if (step.TryGetProperty("font", out var f)) s = s with { Font = ParseFont(f.GetString()!) };
                            if (step.TryGetProperty("font_size", out var fs)) s = s with { FontSize = fs.GetDouble() };
                            core.SetBookReaderSettings(bookId, s);
                        }
                        break;
                    }
                    case "assert_section_document":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string bookId = vars[step.GetProperty("book").GetString()!];
                        uint section = step.GetProperty("section").GetUInt32();
                        string html = core.SectionDocument(bookId, section, geom);
                        foreach (var needle in step.GetProperty("contains").EnumerateArray())
                            Assert.Contains(needle.GetString()!, html, StringComparison.Ordinal);
                        break;
                    }
                    case "add_mark":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string bookId = vars[step.GetProperty("book").GetString()!];
                        string? note = step.TryGetProperty("note", out var np) && np.ValueKind == JsonValueKind.String ? np.GetString() : null;
                        var mark = core.AddMark(
                            bookId,
                            step.GetProperty("section").GetUInt32(),
                            new TextPoint(step.GetProperty("start_sentence").GetUInt32(), step.GetProperty("start_offset").GetUInt32()),
                            new TextPoint(step.GetProperty("end_sentence").GetUInt32(), step.GetProperty("end_offset").GetUInt32()),
                            step.GetProperty("text").GetString()!,
                            ParseStyle(step.GetProperty("style").GetString()!),
                            note);
                        if (step.TryGetProperty("save_as", out var saveProp) && saveProp.GetString() is string saveKey)
                            vars[saveKey] = mark.Id;
                        break;
                    }
                    case "set_mark_note":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string bookId = vars[step.GetProperty("book").GetString()!];
                        string markId = vars[step.GetProperty("mark").GetString()!];
                        string? note = step.TryGetProperty("note", out var np) && np.ValueKind == JsonValueKind.String ? np.GetString() : null;
                        core.SetMarkNote(bookId, markId, note);
                        break;
                    }
                    case "set_mark_style":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string bookId = vars[step.GetProperty("book").GetString()!];
                        string markId = vars[step.GetProperty("mark").GetString()!];
                        core.SetMarkStyle(bookId, markId, ParseStyle(step.GetProperty("style").GetString()!));
                        break;
                    }
                    case "assert_marks":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string bookId = vars[step.GetProperty("book").GetString()!];
                        var marks = core.Marks(bookId);
                        int count = step.GetProperty("count").GetInt32();
                        Assert.Equal(count, marks.Length);
                        if (count > 0)
                        {
                            if (step.TryGetProperty("first_style", out var fs))
                                Assert.Equal(ParseStyle(fs.GetString()!), marks[0].Style);
                            if (step.TryGetProperty("first_note", out var fn))
                                Assert.Equal(fn.GetString(), marks[0].Note);
                        }
                        break;
                    }
                    case "search_book":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string bookId = vars[step.GetProperty("book").GetString()!];
                        var hits = core.SearchBook(bookId, step.GetProperty("query").GetString()!);
                        Assert.True(hits.Length >= step.GetProperty("min_hits").GetInt32(), $"{ctx}: hits {hits.Length}");
                        break;
                    }
                    case "delete_book":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        core.DeleteBook(vars[step.GetProperty("book").GetString()!]);
                        break;
                    }
                    case "restore_book":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        core.RestoreBook(vars[step.GetProperty("book").GetString()!]);
                        break;
                    }
                    case "sleep_ms":
                    {
                        Thread.Sleep(step.GetProperty("ms").GetInt32());
                        break;
                    }
                    case "sync":
                    {
                        var from = cores[step.GetProperty("from").GetString()!];
                        var to = cores[step.GetProperty("to").GetString()!];
                        bool full = step.TryGetProperty("full", out var fp) && fp.GetBoolean();
                        string ver = full ? "{}" : to.SyncVersion();
                        SyncPart[] leftOut = step.TryGetProperty("left_out", out var lo)
                            ? lo.EnumerateArray().Select(e => ParseSyncPart(e.GetString()!)).ToArray()
                            : [];
                        string batch = leftOut.Length == 0 ? from.ExportChanges(ver) : from.ExportChangesExcept(ver, leftOut);
                        uint changed = leftOut.Length == 0 ? to.ImportChanges(batch) : to.ImportChangesExcept(batch, leftOut);
                        if (step.TryGetProperty("min_changed", out var mc))
                            Assert.True(changed >= mc.GetUInt32(), $"{ctx}: changed {changed}");
                        if (step.TryGetProperty("exact_changed", out var ec))
                            Assert.Equal(ec.GetUInt32(), changed);
                        break;
                    }
                    case "assert_conflicts":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        var conflicts = core.NoteConflicts();
                        int count = step.GetProperty("count").GetInt32();
                        Assert.Equal(count, conflicts.Length);
                        if (count > 0)
                        {
                            if (step.TryGetProperty("first_older_note", out var on))
                                Assert.Equal(on.GetString(), conflicts[0].Older.Note);
                            if (step.TryGetProperty("first_newer_note", out var nn))
                                Assert.Equal(nn.GetString(), conflicts[0].Newer.Note);
                        }
                        break;
                    }
                    case "resolve_conflict":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        core.ResolveNoteConflict(
                            vars[step.GetProperty("book").GetString()!],
                            vars[step.GetProperty("mark").GetString()!],
                            ParseChoice(step.GetProperty("choice").GetString()!));
                        break;
                    }
                    case "make_snapshot":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string snap = Path.Combine(work, step.GetProperty("snapshot_name").GetString()!);
                        ulong bytes = core.MakeSnapshot(snap, new SnapshotParts(
                            step.GetProperty("progress").GetBoolean(),
                            step.GetProperty("notes").GetBoolean(),
                            step.GetProperty("words").GetBoolean(),
                            step.GetProperty("settings").GetBoolean(),
                            step.GetProperty("files").GetBoolean()));
                        Assert.True(bytes > 0, $"{ctx}: empty snapshot");
                        break;
                    }
                    case "restore_snapshot":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string snap = Path.Combine(work, step.GetProperty("snapshot_name").GetString()!);
                        core.RestoreSnapshot(snap, step.GetProperty("replace").GetBoolean());
                        break;
                    }
                    case "assert_snapshot_counts":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        var counts = core.SnapshotCounts();
                        if (step.TryGetProperty("min_books", out var mb))
                            Assert.True(counts.Books >= mb.GetUInt32(), $"{ctx}: books {counts.Books}");
                        if (step.TryGetProperty("min_notes", out var mn))
                            Assert.True(counts.Notes >= mn.GetUInt32(), $"{ctx}: notes {counts.Notes}");
                        break;
                    }
                    case "assert_page_sentences":
                    {
                        var got = YuyueCoreMethods.PageSentences(step.GetProperty("text").GetString()!)
                            .Select(s => s.Text)
                            .ToArray();
                        var exp = step.GetProperty("expected_texts").EnumerateArray().Select(e => e.GetString()!).ToArray();
                        Assert.Equal(exp, got);
                        break;
                    }
                    case "assert_compare_versions":
                    {
                        foreach (var c in step.GetProperty("cases").EnumerateArray())
                        {
                            int got = Math.Sign(YuyueCoreMethods.CompareVersions(
                                c.GetProperty("a").GetString()!,
                                c.GetProperty("b").GetString()!));
                            Assert.Equal(c.GetProperty("sign").GetInt32(), got);
                        }
                        break;
                    }
                    case "assert_playback_after_sentence_end":
                    {
                        foreach (var c in step.GetProperty("cases").EnumerateArray())
                        {
                            var got = YuyueCoreMethods.PlaybackAfterSentenceEnd(
                                c.GetProperty("step_mode").GetBoolean(),
                                c.GetProperty("sleep_triggered").GetBoolean(),
                                c.GetProperty("loop_enabled").GetBoolean(),
                                c.GetProperty("loop_wraps").GetBoolean());
                            Assert.Equal(ParseStepEndOutcome(c.GetProperty("expected").GetString()!), got);
                        }
                        break;
                    }
                    case "assert_playback_control_action":
                    {
                        foreach (var c in step.GetProperty("cases").EnumerateArray())
                        {
                            var got = YuyueCoreMethods.PlaybackControlAction(
                                ParseSentencePlayState(c.GetProperty("state").GetString()!),
                                c.GetProperty("step_mode").GetBoolean(),
                                ParseStepControlInput(c.GetProperty("input").GetString()!),
                                c.GetProperty("headphone_marks_heard").GetBoolean());
                            Assert.Equal(ParseStepControlAction(c.GetProperty("expected").GetString()!), got);
                        }
                        break;
                    }
                    case "assert_playback_smart_rewind":
                    {
                        foreach (var c in step.GetProperty("cases").EnumerateArray())
                        {
                            bool got = YuyueCoreMethods.PlaybackShouldSmartRewind(
                                c.GetProperty("step_mode").GetBoolean(),
                                c.GetProperty("enabled").GetBoolean(),
                                c.GetProperty("paused_seconds").GetDouble(),
                                c.GetProperty("threshold_seconds").GetDouble());
                            Assert.Equal(c.GetProperty("expected").GetBoolean(), got);
                        }
                        break;
                    }
                    case "assert_capsule_geometry":
                    {
                        double vw = step.GetProperty("viewport_w").GetDouble();
                        double vh = step.GetProperty("viewport_h").GetDouble();
                        double cw = step.GetProperty("capsule_w").GetDouble();
                        double ch = step.GetProperty("capsule_h").GetDouble();
                        double il = step.GetProperty("inset_left").GetDouble();
                        double it = step.GetProperty("inset_top").GetDouble();
                        double ir = step.GetProperty("inset_right").GetDouble();
                        double ib = step.GetProperty("inset_bottom").GetDouble();
                        var init = YuyueCoreMethods.CapsulePositionFromRatio(
                            step.GetProperty("x_ratio").GetDouble(),
                            step.GetProperty("y_ratio").GetDouble(),
                            vw, vh, cw, ch, il, it, ir, ib);
                        Assert.InRange(Math.Abs(init.CenterX - step.GetProperty("expected_center_x").GetDouble()), 0, 1e-6);
                        var dragged = YuyueCoreMethods.CapsulePositionAfterDrag(
                            init.CenterX, init.CenterY,
                            step.GetProperty("drag_dx").GetDouble(),
                            step.GetProperty("drag_dy").GetDouble(),
                            vw, vh, cw, ch, il, it, ir, ib);
                        Assert.InRange(Math.Abs(dragged.CenterX - step.GetProperty("expected_clamped_x").GetDouble()), 0, 1e-6);
                        Assert.InRange(Math.Abs(dragged.CenterY - step.GetProperty("expected_clamped_y").GetDouble()), 0, 1e-6);
                        var tap = step.GetProperty("slop_tap");
                        var drag = step.GetProperty("slop_drag");
                        Assert.False(YuyueCoreMethods.CapsuleIsDrag(tap[0].GetDouble(), tap[1].GetDouble()));
                        Assert.True(YuyueCoreMethods.CapsuleIsDrag(drag[0].GetDouble(), drag[1].GetDouble()));
                        break;
                    }
                    case "assert_review_today":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string? book = step.TryGetProperty("book", out var bp) && bp.ValueKind == JsonValueKind.String ? vars[bp.GetString()!] : null;
                        var deck = core.ReviewToday(book, step.GetProperty("day_start").GetInt64(), step.GetProperty("count").GetUInt32());
                        if (step.TryGetProperty("exact_items", out var ei))
                            Assert.Equal(ei.GetInt32(), deck.Items.Length);
                        if (step.TryGetProperty("exact_done_today", out var ed))
                            Assert.Equal(ed.GetUInt32(), deck.DoneToday);
                        break;
                    }
                    case "set_mark_review":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        core.SetMarkReview(
                            vars[step.GetProperty("book").GetString()!],
                            vars[step.GetProperty("mark").GetString()!],
                            step.GetProperty("keep").GetBoolean());
                        break;
                    }
                    case "add_time":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        core.AddTime(
                            vars[step.GetProperty("book").GetString()!],
                            step.GetProperty("section").GetUInt32(),
                            step.GetProperty("read_seconds").GetUInt32(),
                            step.GetProperty("listen_seconds").GetUInt32(),
                            step.GetProperty("day").GetString()!);
                        break;
                    }
                    case "assert_day_times":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        var rows = core.DayTimes(step.GetProperty("from").GetString()!, step.GetProperty("to").GetString()!);
                        long totalR = rows.Sum(r => (long)r.ReadSeconds);
                        long totalL = rows.Sum(r => (long)r.ListenSeconds);
                        if (step.TryGetProperty("min_entries", out var me))
                            Assert.True(rows.Length >= me.GetInt32(), $"{ctx}: entries {rows.Length}");
                        if (step.TryGetProperty("min_read_seconds", out var mr))
                            Assert.True(totalR >= mr.GetInt64(), $"{ctx}: read {totalR}");
                        if (step.TryGetProperty("min_listen_seconds", out var ml))
                            Assert.True(totalL >= ml.GetInt64(), $"{ctx}: listen {totalL}");
                        break;
                    }
                    case "bookmark_undo_roundtrip":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string book = vars[step.GetProperty("book").GetString()!];
                        var bm = core.AddBookmark(book, step.GetProperty("section").GetUInt32(), step.GetProperty("sentence").GetUInt32());
                        core.DeleteBookmark(book, bm.Id);
                        Assert.Empty(core.Bookmarks(book));
                        core.RestoreBookmark(book, bm.Id);
                        Assert.Single(core.Bookmarks(book));
                        break;
                    }
                    case "collection_undo_roundtrip":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string book = vars[step.GetProperty("book").GetString()!];
                        var col = core.CreateCollection(step.GetProperty("name").GetString()!, null, book);
                        core.DeleteCollection(col.Id);
                        Assert.DoesNotContain(core.Collections(), c => c.Id == col.Id);
                        core.RestoreCollection(col.Id);
                        Assert.Contains(core.Collections(), c => c.Id == col.Id);
                        break;
                    }
                    case "custom_paper_undo_roundtrip":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        var paper = core.SaveCustomPaper(new CustomPaper("", step.GetProperty("name").GetString()!, step.GetProperty("bg").GetString()!, null, Paper.Kami, PaperTexture.None, null, null, null));
                        core.DeleteCustomPaper(paper.Id);
                        Assert.DoesNotContain(core.CustomPapers(), p => p.Id == paper.Id);
                        core.RestoreCustomPaper(paper.Id);
                        Assert.Contains(core.CustomPapers(), p => p.Id == paper.Id);
                        break;
                    }
                    case "word_undo_and_count":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string book = vars[step.GetProperty("book").GetString()!];
                        string word = step.GetProperty("word").GetString()!;
                        core.AddWord(word, null, "family name", book, 0, 0, "Mr. Bennet");
                        uint cnt = core.BookWordCount(book, word);
                        Assert.True(cnt >= step.GetProperty("min_book_count").GetUInt32(), $"{ctx}: count {cnt}");
                        core.DeleteWord(word);
                        Assert.DoesNotContain(core.Words(), w => w.Word.Equals(word, StringComparison.OrdinalIgnoreCase));
                        core.RestoreWord(word);
                        Assert.Contains(core.Words(), w => w.Word.Equals(word, StringComparison.OrdinalIgnoreCase));
                        break;
                    }
                    case "replace_rule_reorder":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string book = vars[step.GetProperty("book").GetString()!];
                        var r1 = core.SaveReplaceRule(new ReplaceRule("", book, "甲", "乙", false, false, true, 1.0));
                        var r2 = core.SaveReplaceRule(new ReplaceRule("", book, "丙", "丁", false, false, true, 2.0));
                        core.MoveReplaceRule(r2.Id, 0.5);
                        var ordered = core.ReplaceRules(book).OrderBy(r => r.Order).ToList();
                        int p2 = ordered.FindIndex(r => r.Id == r2.Id);
                        int p1 = ordered.FindIndex(r => r.Id == r1.Id);
                        Assert.True(p2 >= 0 && p1 >= 0 && p2 < p1, $"{ctx}: p2={p2}, p1={p1}");
                        break;
                    }
                    case "set_finished":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string book = vars[step.GetProperty("book").GetString()!];
                        bool finished = step.GetProperty("finished").GetBoolean();
                        core.SetFinished(book, finished);
                        var b = core.Books().First(x => x.Id == book);
                        Assert.Equal(finished ? ReadingStatus.Finished : ReadingStatus.Reading, b.Status);
                        break;
                    }
                    case "keep_record_only":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string book = vars[step.GetProperty("book").GetString()!];
                        var updated = core.KeepRecordOnly(book);
                        Assert.True(updated.Record);
                        Assert.False(updated.Available);
                        break;
                    }
                    case "purge_deleted":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        uint purged = core.PurgeDeleted(step.GetProperty("older_than_ms").GetInt64());
                        if (step.TryGetProperty("min_purged", out var mp))
                            Assert.True(purged >= mp.GetUInt32(), $"{ctx}: purged {purged}");
                        break;
                    }
                    case "companion_coverage_lifecycle":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        var peer = cores[step.GetProperty("peer").GetString()!];
                        string book = vars[step.GetProperty("book").GetString()!];
                        uint confirmSec = step.GetProperty("confirm_section").GetUInt32();
                        uint confirmSent = step.GetProperty("confirm_sentence").GetUInt32();
                        string canary = step.GetProperty("expect_canary_blocked").GetString()!;

                        var rev = core.BookTextRevision(book);
                        Assert.False(string.IsNullOrEmpty(rev.Digest), $"{ctx}: empty revision");

                        var before = core.ReadCoverageSummary(book, "zh");
                        Assert.True(before.NeedsLegacyConfirm, $"{ctx}: expected legacy confirm");
                        Assert.Equal(0u, before.CoveredSections);

                        var confirmed = core.ConfirmReadUpTo(book, new Position(confirmSec, confirmSent), "zh");
                        Assert.False(confirmed.NeedsLegacyConfirm, $"{ctx}: legacy confirm cleared");
                        Assert.True(confirmed.CoveredSections >= 1u, $"{ctx}: covered sections");
                        Assert.DoesNotContain(canary, confirmed.ScopeLabel, StringComparison.Ordinal);

                        var span0 = new TextSpan(0u, new TextPoint(0u, 0u), new TextPoint(0u, 4u));
                        core.RecordHeardSpans(book, rev.Digest, [span0]);
                        Assert.False(core.RecordReadSpans(book, "bad-rev", [span0]), $"{ctx}: stale revision rejected");

                        string peerV = peer.SyncVersion();
                        string batch = core.ExportChanges(peerV);
                        peer.ImportChanges(batch);
                        var peerSum = peer.ReadCoverageSummary(book, "zh");
                        Assert.Equal(confirmed.CoveredSections, peerSum.CoveredSections);

                        var cal = core.SetReadCoverage(book, [span0], "zh");
                        Assert.Equal(1u, cal.CoveredSections);
                        var cleared = core.ClearReadCoverage(book, "zh");
                        Assert.Equal(0u, cleared.CoveredSections);
                        core.ConfirmReadUpTo(book, new Position(confirmSec, confirmSent), "zh");

                        Assert.False(core.CompanionWholeBook(book));
                        core.SetCompanionWholeBook(book, true);
                        Assert.True(core.CompanionWholeBook(book));
                        core.SetCompanionWholeBook(book, false);
                        Assert.False(core.CompanionWholeBook(book));
                        break;
                    }
                    case "companion_scoped_turn":
                    {
                        var core = cores[step.GetProperty("device").GetString()!];
                        string book = vars[step.GetProperty("book").GetString()!];
                        string query = step.GetProperty("query").GetString()!;
                        string canary = step.GetProperty("canary").GetString()!;

                        var plan = core.CompanionBeginTurn(new CompanionTurnRequest(
                            BookId: book,
                            AttemptId: "conf-1",
                            Question: $"书里关于{query}写了什么？",
                            ActionKind: null,
                            Scope: CompanionScope.ReadOnly,
                            Capability: CompanionCapability.ToolCalling,
                            SelectionSpan: null,
                            SelectionText: null,
                            Anchor: new Position(0u, 0u),
                            StrictTextOnlyInherited: false,
                            PriorTurns: [],
                            UiLang: "zh",
                            GlobalPrompt: null,
                            ContextCharBudget: null,
                            IsCloudModel: true,
                            RetryOfTurnId: null));
                        Assert.Equal(CompanionRoute.ToolLoop, plan.Route);
                        Assert.DoesNotContain(canary, plan.SystemPrompt, StringComparison.Ordinal);
                        Assert.DoesNotContain(canary, plan.UserPrompt, StringComparison.Ordinal);

                        var srCanary = core.CompanionRunTool(plan.TurnId, "c-canary", "search_book", JsonSerializer.Serialize(new { query = canary }));
                        Assert.Equal(CompanionToolStatus.NoHits, srCanary.Status);

                        var sr = core.CompanionRunTool(plan.TurnId, "c-ok", "search_book", JsonSerializer.Serialize(new { query }));
                        Assert.Equal(CompanionToolStatus.Ok, sr.Status);
                        using var srDoc = JsonDocument.Parse(sr.ResultJson);
                        string pid = srDoc.RootElement.GetProperty("hits")[0].GetProperty("passageId").GetString()!;

                        var rr = core.CompanionRunTool(plan.TurnId, "c-read", "read_passage", JsonSerializer.Serialize(new { passageId = pid }));
                        Assert.Equal(CompanionToolStatus.Ok, rr.Status);
                        Assert.Single(rr.NewEvidence);
                        string eid = rr.NewEvidence[0].EvidenceId;

                        var validated = core.CompanionValidateAnswer(plan.TurnId, $"林岚把铜钥匙交给了林舟 [{eid}]，还有伪造引用 [e99]。");
                        Assert.Single(validated.CitedEvidence);
                        Assert.Equal(["e99"], validated.InvalidCitations);
                        Assert.True(validated.NeedsRepair);

                        var rep = core.CompanionFinishTurn(plan.TurnId);
                        Assert.Equal(3u, rep.ToolCallsUsed);

                        var plan2 = core.CompanionBeginTurn(new CompanionTurnRequest(
                            BookId: book,
                            AttemptId: "conf-2",
                            Question: "测试取消",
                            ActionKind: null,
                            Scope: CompanionScope.ReadOnly,
                            Capability: CompanionCapability.ToolCalling,
                            SelectionSpan: null,
                            SelectionText: null,
                            Anchor: null,
                            StrictTextOnlyInherited: false,
                            PriorTurns: [],
                            UiLang: "zh",
                            GlobalPrompt: null,
                            ContextCharBudget: null,
                            IsCloudModel: false,
                            RetryOfTurnId: null));
                        core.CompanionCancelTurn(plan2.TurnId);
                        var late = core.CompanionRunTool(plan2.TurnId, "late", "list_sections", "{}");
                        Assert.Equal(CompanionToolStatus.Cancelled, late.Status);
                        break;
                    }
                    default:
                        throw new InvalidOperationException($"{ctx}: unsupported op '{op}'");
                }
                idx++;
            }
        }
        finally
        {
            foreach (var c in cores.Values)
            {
                try { c.Dispose(); } catch { }
            }
            try { if (Directory.Exists(work)) Directory.Delete(work, recursive: true); } catch { }
        }
    }

    private static Paper ParsePaper(string s) => s switch
    {
        "plain" => Paper.Plain,
        "dark" => Paper.Dark,
        "kami" => Paper.Kami,
        "kaminight" => Paper.KamiNight,
        "sage" => Paper.Sage,
        "eink" => Paper.Eink,
        _ => throw new ArgumentOutOfRangeException(nameof(s), s, null),
    };

    private static LayoutMode ParseMode(string s) => s switch
    {
        "paginated" => LayoutMode.Paginated,
        "scrolled" => LayoutMode.Scrolled,
        _ => throw new ArgumentOutOfRangeException(nameof(s), s, null),
    };

    private static Font ParseFont(string s) => s switch
    {
        "sans" => Font.Sans,
        "serif" => Font.Serif,
        "kai" => Font.Kai,
        "wenkai" => Font.WenKai,
        "publisher" => Font.Publisher,
        _ => throw new ArgumentOutOfRangeException(nameof(s), s, null),
    };

    private static MarkStyle ParseStyle(string s) => s switch
    {
        "yellow" => MarkStyle.Yellow,
        "blue" => MarkStyle.Blue,
        "pink" => MarkStyle.Pink,
        "wave" => MarkStyle.Wave,
        "underline" => MarkStyle.Underline,
        "dotted" => MarkStyle.Dotted,
        _ => throw new ArgumentOutOfRangeException(nameof(s), s, null),
    };

    private static BookFormat ParseFormat(string s) => s switch
    {
        "epub" => BookFormat.Epub,
        "txt" => BookFormat.Txt,
        "markdown" => BookFormat.Markdown,
        "pdf" => BookFormat.Pdf,
        "mobi" => BookFormat.Mobi,
        "audio" => BookFormat.Audio,
        "podcast" => BookFormat.Podcast,
        _ => throw new ArgumentOutOfRangeException(nameof(s), s, null),
    };

    private static SyncPart ParseSyncPart(string s) => s switch
    {
        "reading" => SyncPart.Reading,
        "notes" => SyncPart.Notes,
        "settings" => SyncPart.Settings,
        _ => throw new ArgumentOutOfRangeException(nameof(s), s, null),
    };

    private static ConflictChoice ParseChoice(string s) => s switch
    {
        "older" => ConflictChoice.Older,
        "newer" => ConflictChoice.Newer,
        "both" => ConflictChoice.Both,
        _ => throw new ArgumentOutOfRangeException(nameof(s), s, null),
    };

    private static StepEndOutcome ParseStepEndOutcome(string s) => s switch
    {
        "sleep_at_loop" => StepEndOutcome.SleepAtLoop,
        "sleep_at_next" => StepEndOutcome.SleepAtNext,
        "sleep_at_done" => StepEndOutcome.SleepAtDone,
        "pause_at_done" => StepEndOutcome.PauseAtDone,
        "loop_back" => StepEndOutcome.LoopBack,
        "advance" => StepEndOutcome.Advance,
        _ => throw new ArgumentOutOfRangeException(nameof(s), s, null),
    };

    private static SentencePlayState ParseSentencePlayState(string s) => s switch
    {
        "stopped" => SentencePlayState.Stopped,
        "loading" => SentencePlayState.Loading,
        "playing" => SentencePlayState.Playing,
        "paused_mid" => SentencePlayState.PausedMid,
        "paused_at_end" => SentencePlayState.PausedAtEnd,
        _ => throw new ArgumentOutOfRangeException(nameof(s), s, null),
    };

    private static StepControlInput ParseStepControlInput(string s) => s switch
    {
        "play_pause" => StepControlInput.PlayPause,
        "play" => StepControlInput.Play,
        "pause" => StepControlInput.Pause,
        "next" => StepControlInput.Next,
        "previous" => StepControlInput.Previous,
        "replay_current" => StepControlInput.ReplayCurrent,
        "finish_current" => StepControlInput.FinishCurrent,
        "media_next" => StepControlInput.MediaNext,
        "media_previous" => StepControlInput.MediaPrevious,
        _ => throw new ArgumentOutOfRangeException(nameof(s), s, null),
    };

    private static StepControlAction ParseStepControlAction(string s) => s switch
    {
        "no_op" => StepControlAction.NoOp,
        "pause_mid" => StepControlAction.PauseMid,
        "resume_mid" => StepControlAction.ResumeMid,
        "replay_current" => StepControlAction.ReplayCurrent,
        "finish_current" => StepControlAction.FinishCurrent,
        "next_and_play" => StepControlAction.NextAndPlay,
        "next_stay_paused" => StepControlAction.NextStayPaused,
        "previous_and_play" => StepControlAction.PreviousAndPlay,
        "previous_stay_paused" => StepControlAction.PreviousStayPaused,
        "start_from_screen" => StepControlAction.StartFromScreen,
        "mark_heard" => StepControlAction.MarkHeard,
        _ => throw new ArgumentOutOfRangeException(nameof(s), s, null),
    };
}
