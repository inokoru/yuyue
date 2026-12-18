//! Layer 2: Shared UniFFI conformance runner (Rust side).
//!
//! Executes every scenario JSON in `fixtures/conformance/` (except `reader-messages.json`)
//! against the public `YuyueCore` API. Identical runners exist in C# (Windows), Swift (Apple),
//! and Kotlin (Android).

use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde_json::Value;
use yuyue_core::changelog::compare_versions;
use yuyue_core::conflicts::ConflictChoice;
use yuyue_core::document::{Font, LayoutMode, Paging, Paper};
use yuyue_core::notes::{MarkStyle, TextPoint};
use yuyue_core::paper::{CustomPaper, PaperTexture};
use yuyue_core::playback::{
    SentencePlayState, StepControlAction, StepControlInput, StepEndOutcome,
    capsule_is_drag, capsule_position_after_drag, capsule_position_from_ratio,
    playback_after_sentence_end, playback_control_action, playback_should_smart_rewind,
};
use yuyue_core::rules::ReplaceRule;
use yuyue_core::segment::page_sentences;
use yuyue_core::shelf::ReadingStatus;
use yuyue_core::snapshot::SnapshotParts;
use yuyue_core::{
    BookFormat, CompanionCapability, CompanionRoute, CompanionScope, CompanionToolStatus,
    CompanionTurnRequest, PageGeometry, Position, SyncPart, TextSpan, YuyueCore,
};

fn repo_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../..").canonicalize().unwrap()
}

fn parse_paper(s: &str) -> Paper {
    match s {
        "plain" => Paper::Plain,
        "dark" => Paper::Dark,
        "kami" => Paper::Kami,
        "kaminight" => Paper::KamiNight,
        "sage" => Paper::Sage,
        "eink" => Paper::Eink,
        other => panic!("unknown paper: {other}"),
    }
}

fn parse_mode(s: &str) -> LayoutMode {
    match s {
        "paginated" => LayoutMode::Paginated,
        "scrolled" => LayoutMode::Scrolled,
        other => panic!("unknown mode: {other}"),
    }
}

fn parse_font(s: &str) -> Font {
    match s {
        "sans" => Font::Sans,
        "serif" => Font::Serif,
        "kai" => Font::Kai,
        "wenkai" => Font::WenKai,
        "publisher" => Font::Publisher,
        other => panic!("unknown font: {other}"),
    }
}

fn parse_style(s: &str) -> MarkStyle {
    match s {
        "yellow" => MarkStyle::Yellow,
        "blue" => MarkStyle::Blue,
        "pink" => MarkStyle::Pink,
        "wave" => MarkStyle::Wave,
        "underline" => MarkStyle::Underline,
        "dotted" => MarkStyle::Dotted,
        other => panic!("unknown mark style: {other}"),
    }
}

fn parse_format(s: &str) -> BookFormat {
    match s {
        "epub" => BookFormat::Epub,
        "txt" => BookFormat::Txt,
        "markdown" => BookFormat::Markdown,
        "pdf" => BookFormat::Pdf,
        "mobi" => BookFormat::Mobi,
        "audio" => BookFormat::Audio,
        "podcast" => BookFormat::Podcast,
        other => panic!("unknown book format: {other}"),
    }
}

fn parse_sync_part(s: &str) -> SyncPart {
    match s {
        "reading" => SyncPart::Reading,
        "notes" => SyncPart::Notes,
        "settings" => SyncPart::Settings,
        other => panic!("unknown sync part: {other}"),
    }
}

fn parse_choice(s: &str) -> ConflictChoice {
    match s {
        "older" => ConflictChoice::Older,
        "newer" => ConflictChoice::Newer,
        "both" => ConflictChoice::Both,
        other => panic!("unknown conflict choice: {other}"),
    }
}

fn run_scenario(path: &Path) {
    let raw = fs::read_to_string(path).unwrap_or_else(|e| panic!("read {}: {e}", path.display()));
    let scenario: Value = serde_json::from_str(&raw).unwrap_or_else(|e| panic!("parse {}: {e}", path.display()));
    let id = scenario["id"].as_str().expect("scenario id");
    let steps = scenario["steps"].as_array().expect("scenario steps");

    let nonce = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
    let work = std::env::temp_dir().join(format!("yuyue-conformance-{id}-{}-{nonce}", std::process::id()));
    let _ = fs::remove_dir_all(&work);
    fs::create_dir_all(&work).unwrap();

    let fixtures = repo_root().join("fixtures");
    let mut cores: HashMap<String, Arc<YuyueCore>> = HashMap::new();
    let mut vars: HashMap<String, String> = HashMap::new();

    let geom = PageGeometry {
        margin_shift: 0.0,
        paging: Paging::Native,
        margin: 20.0,
        top: 50.0,
        bottom: 80.0,
        columns: 1,
        reduced_motion: false,
    };

    for (idx, step) in steps.iter().enumerate() {
        let op = step["op"].as_str().unwrap_or_else(|| panic!("{id}[{idx}]: missing op"));
        let ctx = format!("{id}[{idx}] ({op})");
        match op {
            "open" => {
                let dev = step["device"].as_str().unwrap();
                let name = step["name"].as_str().unwrap();
                let platform = step["platform"].as_str().unwrap();
                let dir = work.join(format!("dev-{dev}"));
                let core = YuyueCore::open(dir.to_string_lossy().into_owned(), name.into(), platform.into())
                    .unwrap_or_else(|e| panic!("{ctx}: open failed: {e}"));
                cores.insert(dev.to_string(), core);
            }
            "close" => {
                let dev = step["device"].as_str().unwrap();
                cores.remove(dev);
            }
            "import_book" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let rel = step["fixture"].as_str().unwrap();
                let full = fixtures.join(rel);
                let res = core.import_book(full.to_string_lossy().into_owned());
                if step["expect_error"].as_bool().unwrap_or(false) {
                    assert!(res.is_err(), "{ctx}: expected error importing {rel}, got {res:?}");
                    continue;
                }
                let book = res.unwrap_or_else(|e| panic!("{ctx}: import_book failed: {e}"));
                if let Some(save) = step["save_as"].as_str() {
                    vars.insert(save.to_string(), book.id.clone());
                }
                if let Some(exp) = step.get("expect") {
                    if let Some(fmt) = exp["format"].as_str() {
                        assert_eq!(book.format, parse_format(fmt), "{ctx}: format mismatch");
                    }
                    if let Some(avail) = exp["available"].as_bool() {
                        assert_eq!(book.available, avail, "{ctx}: available mismatch");
                    }
                    if let Some(ref_k) = exp["same_id_as"].as_str() {
                        assert_eq!(book.id, vars[ref_k], "{ctx}: dedup id mismatch");
                    }
                    if let Some(exact) = exp["exact_id"].as_str() {
                        assert_eq!(book.id, exact, "{ctx}: exact_id mismatch");
                    }
                    if let Some(sub) = exp["title_contains"].as_str() {
                        assert!(book.title.contains(sub), "{ctx}: title '{}' missing '{}'", book.title, sub);
                    }
                }
            }
            "assert_books" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let books = core.books().unwrap();
                if let Some(count) = step["count"].as_u64() {
                    assert_eq!(books.len() as u64, count, "{ctx}: books count");
                }
                if let Some(first_ref) = step["first_id_ref"].as_str() {
                    assert_eq!(books[0].id, vars[first_ref], "{ctx}: first book id");
                }
            }
            "assert_sentences" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = &vars[step["book"].as_str().unwrap()];
                let section = step["section"].as_u64().unwrap() as u32;
                let sents = core.sentences(book.clone(), section).unwrap();
                if let Some(min) = step["min_count"].as_u64() {
                    assert!(sents.len() as u64 >= min, "{ctx}: sentences len {} < {min}", sents.len());
                }
                if let Some(sub) = step["any_contains"].as_str() {
                    assert!(sents.iter().any(|s| s.contains(sub)), "{ctx}: no sentence contains '{sub}'");
                }
            }
            "save_progress" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = &vars[step["book"].as_str().unwrap()];
                let pos = Position {
                    section: step["section"].as_u64().unwrap() as u32,
                    sentence: step["sentence"].as_u64().unwrap() as u32,
                };
                core.save_progress(book.clone(), pos).unwrap();
            }
            "assert_progress" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = &vars[step["book"].as_str().unwrap()];
                let kind = step["kind"].as_str().unwrap();
                let got = match kind {
                    "own" => core.progress(book.clone()).unwrap(),
                    "latest" => core.latest_progress(book.clone()).unwrap(),
                    other => panic!("{ctx}: unknown progress kind {other}"),
                };
                let present = step["present"].as_bool().unwrap();
                assert_eq!(got.is_some(), present, "{ctx}: progress presence");
                if let Some(p) = got {
                    if let Some(sec) = step["section"].as_u64() {
                        assert_eq!(p.position.section, sec as u32, "{ctx}: section");
                    }
                    if let Some(sen) = step["sentence"].as_u64() {
                        assert_eq!(p.position.sentence, sen as u32, "{ctx}: sentence");
                    }
                    if let Some(td) = step["this_device"].as_bool() {
                        assert_eq!(p.this_device, td, "{ctx}: this_device");
                    }
                    if let Some(min_f) = step["min_fraction"].as_f64() {
                        assert!(p.fraction >= min_f, "{ctx}: fraction {} < {min_f}", p.fraction);
                    }
                }
            }
            "set_reader_settings" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let mut s = core.reader_settings().unwrap();
                if let Some(p) = step["paper"].as_str() {
                    s.paper = parse_paper(p);
                }
                if let Some(m) = step["mode"].as_str() {
                    s.mode = parse_mode(m);
                }
                if let Some(f) = step["font"].as_str() {
                    s.font = Some(parse_font(f));
                }
                if let Some(fs) = step["font_size"].as_f64() {
                    s.font_size = fs;
                }
                if let Some(c) = step["compress"].as_bool() {
                    s.compress = c;
                }
                core.set_reader_settings(s).unwrap();
            }
            "assert_reader_settings" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let s = core.reader_settings().unwrap();
                if let Some(p) = step["paper"].as_str() {
                    assert_eq!(s.paper, parse_paper(p), "{ctx}: paper");
                }
                if let Some(m) = step["mode"].as_str() {
                    assert_eq!(s.mode, parse_mode(m), "{ctx}: mode");
                }
                if let Some(f) = step["font"].as_str() {
                    assert_eq!(s.font, Some(parse_font(f)), "{ctx}: font");
                }
                if let Some(fs) = step["font_size"].as_f64() {
                    assert!((s.font_size - fs).abs() < 1e-6, "{ctx}: font_size {} != {fs}", s.font_size);
                }
                if let Some(c) = step["compress"].as_bool() {
                    assert_eq!(s.compress, c, "{ctx}: compress");
                }
            }
            "set_book_reader_settings" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = &vars[step["book"].as_str().unwrap()];
                if step["clear"].as_bool().unwrap_or(false) {
                    core.set_book_reader_settings(book.clone(), None).unwrap();
                } else {
                    let mut s = core.reader_settings().unwrap();
                    if let Some(p) = step["paper"].as_str() {
                        s.paper = parse_paper(p);
                    }
                    if let Some(f) = step["font"].as_str() {
                        s.font = Some(parse_font(f));
                    }
                    if let Some(fs) = step["font_size"].as_f64() {
                        s.font_size = fs;
                    }
                    core.set_book_reader_settings(book.clone(), Some(s)).unwrap();
                }
            }
            "assert_section_document" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = &vars[step["book"].as_str().unwrap()];
                let section = step["section"].as_u64().unwrap() as u32;
                let html = core.section_document(book.clone(), section, geom.clone()).unwrap();
                for sub in step["contains"].as_array().unwrap() {
                    let needle = sub.as_str().unwrap();
                    assert!(html.contains(needle), "{ctx}: section_document missing '{needle}'");
                }
            }
            "add_mark" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = &vars[step["book"].as_str().unwrap()];
                let mark = core
                    .add_mark(
                        book.clone(),
                        step["section"].as_u64().unwrap() as u32,
                        TextPoint {
                            sentence: step["start_sentence"].as_u64().unwrap() as u32,
                            offset: step["start_offset"].as_u64().unwrap() as u32,
                        },
                        TextPoint {
                            sentence: step["end_sentence"].as_u64().unwrap() as u32,
                            offset: step["end_offset"].as_u64().unwrap() as u32,
                        },
                        step["text"].as_str().unwrap().to_string(),
                        parse_style(step["style"].as_str().unwrap()),
                        step["note"].as_str().map(str::to_string),
                    )
                    .unwrap();
                if let Some(save) = step["save_as"].as_str() {
                    vars.insert(save.to_string(), mark.id);
                }
            }
            "set_mark_note" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = &vars[step["book"].as_str().unwrap()];
                let mark = &vars[step["mark"].as_str().unwrap()];
                core.set_mark_note(book.clone(), mark.clone(), step["note"].as_str().map(str::to_string)).unwrap();
            }
            "set_mark_style" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = &vars[step["book"].as_str().unwrap()];
                let mark = &vars[step["mark"].as_str().unwrap()];
                core.set_mark_style(book.clone(), mark.clone(), parse_style(step["style"].as_str().unwrap())).unwrap();
            }
            "assert_marks" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = &vars[step["book"].as_str().unwrap()];
                let marks = core.marks(book.clone()).unwrap();
                let count = step["count"].as_u64().unwrap();
                assert_eq!(marks.len() as u64, count, "{ctx}: marks count");
                if count > 0 {
                    if let Some(st) = step["first_style"].as_str() {
                        assert_eq!(marks[0].style, parse_style(st), "{ctx}: mark style");
                    }
                    if let Some(note) = step["first_note"].as_str() {
                        assert_eq!(marks[0].note.as_deref(), Some(note), "{ctx}: mark note");
                    }
                }
            }
            "search_book" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = &vars[step["book"].as_str().unwrap()];
                let hits = core.search_book(book.clone(), step["query"].as_str().unwrap().into()).unwrap();
                let min_hits = step["min_hits"].as_u64().unwrap();
                assert!(hits.len() as u64 >= min_hits, "{ctx}: hits {} < {min_hits}", hits.len());
            }
            "delete_book" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = &vars[step["book"].as_str().unwrap()];
                core.delete_book(book.clone()).unwrap();
            }
            "restore_book" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = &vars[step["book"].as_str().unwrap()];
                core.restore_book(book.clone()).unwrap();
            }
            "sleep_ms" => {
                std::thread::sleep(Duration::from_millis(step["ms"].as_u64().unwrap()));
            }
            "sync" => {
                let from = &cores[step["from"].as_str().unwrap()];
                let to = &cores[step["to"].as_str().unwrap()];
                let full = step["full"].as_bool().unwrap_or(false);
                let version = if full { "{}".to_string() } else { to.sync_version().unwrap() };
                let left_out: Vec<SyncPart> = step
                    .get("left_out")
                    .and_then(Value::as_array)
                    .map(|arr| arr.iter().map(|v| parse_sync_part(v.as_str().unwrap())).collect())
                    .unwrap_or_default();
                let batch = if left_out.is_empty() {
                    from.export_changes(version).unwrap()
                } else {
                    from.export_changes_except(version, left_out.clone()).unwrap()
                };
                let changed = if left_out.is_empty() {
                    to.import_changes(batch).unwrap()
                } else {
                    to.import_changes_except(batch, left_out).unwrap()
                };
                if let Some(min_c) = step["min_changed"].as_u64() {
                    assert!(changed as u64 >= min_c, "{ctx}: changed {changed} < {min_c}");
                }
                if let Some(exact_c) = step["exact_changed"].as_u64() {
                    assert_eq!(changed as u64, exact_c, "{ctx}: changed {changed} != {exact_c}");
                }
            }
            "assert_conflicts" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let conflicts = core.note_conflicts().unwrap();
                let count = step["count"].as_u64().unwrap();
                assert_eq!(conflicts.len() as u64, count, "{ctx}: conflicts count");
                if count > 0 {
                    if let Some(o) = step["first_older_note"].as_str() {
                        assert_eq!(conflicts[0].older.note.as_deref(), Some(o), "{ctx}: older note");
                    }
                    if let Some(n) = step["first_newer_note"].as_str() {
                        assert_eq!(conflicts[0].newer.note.as_deref(), Some(n), "{ctx}: newer note");
                    }
                }
            }
            "resolve_conflict" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = &vars[step["book"].as_str().unwrap()];
                let mark = &vars[step["mark"].as_str().unwrap()];
                let choice = parse_choice(step["choice"].as_str().unwrap());
                core.resolve_note_conflict(book.clone(), mark.clone(), choice).unwrap();
            }
            "make_snapshot" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let snap = work.join(step["snapshot_name"].as_str().unwrap());
                let parts = SnapshotParts {
                    progress: step["progress"].as_bool().unwrap(),
                    notes: step["notes"].as_bool().unwrap(),
                    words: step["words"].as_bool().unwrap(),
                    settings: step["settings"].as_bool().unwrap(),
                    files: step["files"].as_bool().unwrap(),
                };
                let bytes = core.make_snapshot(snap.to_string_lossy().into_owned(), parts).unwrap();
                assert!(bytes > 0, "{ctx}: snapshot empty");
            }
            "restore_snapshot" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let snap = work.join(step["snapshot_name"].as_str().unwrap());
                let replace = step["replace"].as_bool().unwrap();
                core.restore_snapshot(snap.to_string_lossy().into_owned(), replace).unwrap();
            }
            "assert_snapshot_counts" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let counts = core.snapshot_counts().unwrap();
                if let Some(b) = step["min_books"].as_u64() {
                    assert!(counts.books as u64 >= b, "{ctx}: books {} < {b}", counts.books);
                }
                if let Some(n) = step["min_notes"].as_u64() {
                    assert!(counts.notes as u64 >= n, "{ctx}: notes {} < {n}", counts.notes);
                }
            }
            "assert_page_sentences" => {
                let text = step["text"].as_str().unwrap().to_string();
                let got: Vec<String> = page_sentences(text).into_iter().map(|s| s.text).collect();
                let exp: Vec<String> = step["expected_texts"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|v| v.as_str().unwrap().to_string())
                    .collect();
                assert_eq!(got, exp, "{ctx}: page_sentences");
            }
            "assert_compare_versions" => {
                for c in step["cases"].as_array().unwrap() {
                    let a = c["a"].as_str().unwrap().to_string();
                    let b = c["b"].as_str().unwrap().to_string();
                    let exp = c["sign"].as_i64().unwrap() as i32;
                    let got = compare_versions(a.clone(), b.clone()).signum();
                    assert_eq!(got, exp, "{ctx}: compare_versions({a}, {b})");
                }
            }
            "assert_playback_after_sentence_end" => {
                for c in step["cases"].as_array().unwrap() {
                    let got = playback_after_sentence_end(
                        c["step_mode"].as_bool().unwrap(),
                        c["sleep_triggered"].as_bool().unwrap(),
                        c["loop_enabled"].as_bool().unwrap(),
                        c["loop_wraps"].as_bool().unwrap(),
                    );
                    let exp = parse_step_end_outcome(c["expected"].as_str().unwrap());
                    assert_eq!(got, exp, "{ctx}: playback_after_sentence_end");
                }
            }
            "assert_playback_control_action" => {
                for c in step["cases"].as_array().unwrap() {
                    let got = playback_control_action(
                        parse_sentence_play_state(c["state"].as_str().unwrap()),
                        c["step_mode"].as_bool().unwrap(),
                        parse_step_control_input(c["input"].as_str().unwrap()),
                        c["headphone_marks_heard"].as_bool().unwrap(),
                    );
                    let exp = parse_step_control_action(c["expected"].as_str().unwrap());
                    assert_eq!(got, exp, "{ctx}: playback_control_action");
                }
            }
            "assert_playback_smart_rewind" => {
                for c in step["cases"].as_array().unwrap() {
                    let got = playback_should_smart_rewind(
                        c["step_mode"].as_bool().unwrap(),
                        c["enabled"].as_bool().unwrap(),
                        c["paused_seconds"].as_f64().unwrap(),
                        c["threshold_seconds"].as_f64().unwrap(),
                    );
                    assert_eq!(got, c["expected"].as_bool().unwrap(), "{ctx}: playback_should_smart_rewind");
                }
            }
            "assert_capsule_geometry" => {
                let vw = step["viewport_w"].as_f64().unwrap();
                let vh = step["viewport_h"].as_f64().unwrap();
                let cw = step["capsule_w"].as_f64().unwrap();
                let ch = step["capsule_h"].as_f64().unwrap();
                let il = step["inset_left"].as_f64().unwrap();
                let it = step["inset_top"].as_f64().unwrap();
                let ir = step["inset_right"].as_f64().unwrap();
                let ib = step["inset_bottom"].as_f64().unwrap();
                let init = capsule_position_from_ratio(
                    step["x_ratio"].as_f64().unwrap(),
                    step["y_ratio"].as_f64().unwrap(),
                    vw, vh, cw, ch, il, it, ir, ib,
                );
                assert!((init.center_x - step["expected_center_x"].as_f64().unwrap()).abs() < 1e-6, "{ctx}: init center_x");
                let dragged = capsule_position_after_drag(
                    init.center_x, init.center_y,
                    step["drag_dx"].as_f64().unwrap(),
                    step["drag_dy"].as_f64().unwrap(),
                    vw, vh, cw, ch, il, it, ir, ib,
                );
                assert!((dragged.center_x - step["expected_clamped_x"].as_f64().unwrap()).abs() < 1e-6, "{ctx}: clamped x");
                assert!((dragged.center_y - step["expected_clamped_y"].as_f64().unwrap()).abs() < 1e-6, "{ctx}: clamped y");
                let tap = step["slop_tap"].as_array().unwrap();
                let drag = step["slop_drag"].as_array().unwrap();
                assert!(!capsule_is_drag(tap[0].as_f64().unwrap(), tap[1].as_f64().unwrap()), "{ctx}: slop_tap");
                assert!(capsule_is_drag(drag[0].as_f64().unwrap(), drag[1].as_f64().unwrap()), "{ctx}: slop_drag");
            }
            "assert_review_today" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = step.get("book").and_then(|v| v.as_str()).map(|k| vars[k].clone());
                let day_start = step["day_start"].as_i64().unwrap();
                let count = step["count"].as_u64().unwrap() as u32;
                let deck = core.review_today(book, day_start, count).unwrap();
                if let Some(exp) = step["exact_items"].as_u64() {
                    assert_eq!(deck.items.len() as u64, exp, "{ctx}: review items");
                }
                if let Some(done) = step["exact_done_today"].as_u64() {
                    assert_eq!(deck.done_today as u64, done, "{ctx}: done_today");
                }
            }
            "set_mark_review" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = vars[step["book"].as_str().unwrap()].clone();
                let mark = vars[step["mark"].as_str().unwrap()].clone();
                let keep = step["keep"].as_bool().unwrap();
                core.set_mark_review(book, mark, keep).unwrap();
            }
            "add_time" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = vars[step["book"].as_str().unwrap()].clone();
                core.add_time(
                    book,
                    step["section"].as_u64().unwrap() as u32,
                    step["read_seconds"].as_u64().unwrap() as u32,
                    step["listen_seconds"].as_u64().unwrap() as u32,
                    step["day"].as_str().unwrap().to_string(),
                )
                .unwrap();
            }
            "assert_day_times" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let rows = core
                    .day_times(step["from"].as_str().unwrap().to_string(), step["to"].as_str().unwrap().to_string())
                    .unwrap();
                let total_r: u64 = rows.iter().map(|r| r.read_seconds as u64).sum();
                let total_l: u64 = rows.iter().map(|r| r.listen_seconds as u64).sum();
                if let Some(m) = step["min_entries"].as_u64() {
                    assert!(rows.len() as u64 >= m, "{ctx}: entries {} < {m}", rows.len());
                }
                if let Some(mr) = step["min_read_seconds"].as_u64() {
                    assert!(total_r >= mr, "{ctx}: read_seconds {total_r} < {mr}");
                }
                if let Some(ml) = step["min_listen_seconds"].as_u64() {
                    assert!(total_l >= ml, "{ctx}: listen_seconds {total_l} < {ml}");
                }
            }
            "bookmark_undo_roundtrip" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = vars[step["book"].as_str().unwrap()].clone();
                let bm = core
                    .add_bookmark(book.clone(), step["section"].as_u64().unwrap() as u32, step["sentence"].as_u64().unwrap() as u32)
                    .unwrap();
                core.delete_bookmark(book.clone(), bm.id.clone()).unwrap();
                assert_eq!(core.bookmarks(book.clone()).unwrap().len(), 0, "{ctx}: after delete");
                core.restore_bookmark(book.clone(), bm.id).unwrap();
                assert_eq!(core.bookmarks(book).unwrap().len(), 1, "{ctx}: after restore");
            }
            "collection_undo_roundtrip" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = vars[step["book"].as_str().unwrap()].clone();
                let col = core.create_collection(step["name"].as_str().unwrap().to_string(), None, Some(book)).unwrap();
                core.delete_collection(col.id.clone()).unwrap();
                assert!(core.collections().unwrap().iter().all(|c| c.id != col.id), "{ctx}: after delete");
                core.restore_collection(col.id.clone()).unwrap();
                assert!(core.collections().unwrap().iter().any(|c| c.id == col.id), "{ctx}: after restore");
            }
            "custom_paper_undo_roundtrip" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let paper = core
                    .save_custom_paper(CustomPaper {
                        id: String::new(),
                        name: step["name"].as_str().unwrap().to_string(),
                        bg: step["bg"].as_str().unwrap().to_string(),
                        ink: None,
                        layout: Paper::Kami,
                        texture: PaperTexture::None,
                        bg_image: None,
                        bg_image_mode: None,
                        bg_image_opacity: None,
                    })
                    .unwrap();
                core.delete_custom_paper(paper.id.clone()).unwrap();
                assert!(core.custom_papers().unwrap().iter().all(|p| p.id != paper.id), "{ctx}: after delete");
                core.restore_custom_paper(paper.id.clone()).unwrap();
                assert!(core.custom_papers().unwrap().iter().any(|p| p.id == paper.id), "{ctx}: after restore");
            }
            "word_undo_and_count" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = vars[step["book"].as_str().unwrap()].clone();
                let word = step["word"].as_str().unwrap().to_string();
                core.add_word(word.clone(), None, Some("family name".into()), book.clone(), 0, 0, "Mr. Bennet".into()).unwrap();
                let cnt = core.book_word_count(book, word.clone()).unwrap();
                assert!(cnt as u64 >= step["min_book_count"].as_u64().unwrap(), "{ctx}: book_word_count {cnt}");
                core.delete_word(word.clone()).unwrap();
                assert!(core.words().unwrap().iter().all(|w| !w.word.eq_ignore_ascii_case(&word)), "{ctx}: after delete");
                core.restore_word(word.clone()).unwrap();
                assert!(core.words().unwrap().iter().any(|w| w.word.eq_ignore_ascii_case(&word)), "{ctx}: after restore");
            }
            "replace_rule_reorder" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = vars[step["book"].as_str().unwrap()].clone();
                let r1 = core
                    .save_replace_rule(ReplaceRule {
                        id: String::new(),
                        book: Some(book.clone()),
                        find: "甲".into(),
                        replace: "乙".into(),
                        regex: false,
                        speech_only: false,
                        enabled: true,
                        order: 1.0,
                    })
                    .unwrap();
                let r2 = core
                    .save_replace_rule(ReplaceRule {
                        id: String::new(),
                        book: Some(book.clone()),
                        find: "丙".into(),
                        replace: "丁".into(),
                        regex: false,
                        speech_only: false,
                        enabled: true,
                        order: 2.0,
                    })
                    .unwrap();
                core.move_replace_rule(r2.id.clone(), 0.5).unwrap();
                let mut rules = core.replace_rules(Some(book)).unwrap();
                rules.sort_by(|a, b| a.order.total_cmp(&b.order));
                let pos2 = rules.iter().position(|r| r.id == r2.id).unwrap();
                let pos1 = rules.iter().position(|r| r.id == r1.id).unwrap();
                assert!(pos2 < pos1, "{ctx}: expected moved rule before first rule");
            }
            "set_finished" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = vars[step["book"].as_str().unwrap()].clone();
                let finished = step["finished"].as_bool().unwrap();
                core.set_finished(book.clone(), finished).unwrap();
                let b = core.books().unwrap().into_iter().find(|x| x.id == book).unwrap();
                let expected = if finished { ReadingStatus::Finished } else { ReadingStatus::Reading };
                assert_eq!(b.status, expected, "{ctx}: status mismatch");
            }
            "keep_record_only" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = vars[step["book"].as_str().unwrap()].clone();
                let updated = core.keep_record_only(book).unwrap();
                assert!(updated.record, "{ctx}: expected record=true");
                assert!(!updated.available, "{ctx}: expected available=false");
            }
            "purge_deleted" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let purged = core.purge_deleted(step["older_than_ms"].as_i64().unwrap()).unwrap();
                if let Some(min_p) = step["min_purged"].as_u64() {
                    assert!(purged as u64 >= min_p, "{ctx}: purged {purged} < {min_p}");
                }
            }
            "companion_coverage_lifecycle" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let peer = &cores[step["peer"].as_str().unwrap()];
                let book = vars[step["book"].as_str().unwrap()].clone();
                let confirm_sec = step["confirm_section"].as_u64().unwrap() as u32;
                let confirm_sent = step["confirm_sentence"].as_u64().unwrap() as u32;
                let canary = step["expect_canary_blocked"].as_str().unwrap();

                let rev = core.book_text_revision(book.clone()).unwrap();
                assert!(!rev.digest.is_empty(), "{ctx}: revision digest must be non-empty");

                let before = core.read_coverage_summary(book.clone(), "zh".into()).unwrap();
                assert!(before.needs_legacy_confirm, "{ctx}: expected legacy confirm before confirmation");
                assert_eq!(before.covered_sections, 0, "{ctx}: unconfirmed legacy book must not grant coverage");

                let confirmed = core
                    .confirm_read_up_to(book.clone(), Position { section: confirm_sec, sentence: confirm_sent }, "zh".into())
                    .unwrap();
                assert!(!confirmed.needs_legacy_confirm, "{ctx}: legacy confirm should clear after confirm");
                assert!(confirmed.covered_sections >= 1, "{ctx}: expected covered sections");
                assert!(!confirmed.scope_label.contains(canary), "{ctx}: canary leaked in scope_label");

                // Record heard span & read span idempotently, then sync to peer.
                let span0 = TextSpan {
                    section: 0,
                    start: TextPoint { sentence: 0, offset: 0 },
                    end: TextPoint { sentence: 0, offset: 4 },
                };
                let _ = core.record_heard_spans(book.clone(), rev.digest.clone(), vec![span0]).unwrap();
                assert!(!core.record_read_spans(book.clone(), "bad-rev".into(), vec![span0]).unwrap());

                let peer_v = peer.sync_version().unwrap();
                let batch = core.export_changes(peer_v).unwrap();
                peer.import_changes(batch).unwrap();
                let peer_sum = peer.read_coverage_summary(book.clone(), "zh".into()).unwrap();
                assert_eq!(peer_sum.covered_sections, confirmed.covered_sections, "{ctx}: peer coverage mismatch");

                // Calibrate via set_read_coverage and clear_read_coverage, then restore confirm for next step.
                let cal = core.set_read_coverage(book.clone(), vec![span0], "zh".into()).unwrap();
                assert_eq!(cal.covered_sections, 1, "{ctx}: calibrated coverage should have 1 section");
                let cleared = core.clear_read_coverage(book.clone(), "zh".into()).unwrap();
                assert_eq!(cleared.covered_sections, 0, "{ctx}: cleared coverage should be empty");
                let _ = core
                    .confirm_read_up_to(book.clone(), Position { section: confirm_sec, sentence: confirm_sent }, "zh".into())
                    .unwrap();

                // Persistent whole-book toggle.
                assert!(!core.companion_whole_book(book.clone()).unwrap());
                core.set_companion_whole_book(book.clone(), true).unwrap();
                assert!(core.companion_whole_book(book.clone()).unwrap());
                core.set_companion_whole_book(book.clone(), false).unwrap();
                assert!(!core.companion_whole_book(book.clone()).unwrap());
            }
            "companion_scoped_turn" => {
                let core = &cores[step["device"].as_str().unwrap()];
                let book = vars[step["book"].as_str().unwrap()].clone();
                let query = step["query"].as_str().unwrap();
                let canary = step["canary"].as_str().unwrap();

                let plan = core
                    .companion_begin_turn(CompanionTurnRequest {
                        book_id: book.clone(),
                        attempt_id: "conf-1".into(),
                        question: format!("书里关于{query}写了什么？"),
                        action_kind: None,
                        scope: CompanionScope::ReadOnly,
                        capability: CompanionCapability::ToolCalling,
                        selection_span: None,
                        selection_text: None,
                        anchor: Some(Position { section: 0, sentence: 0 }),
                        strict_text_only_inherited: false,
                        prior_turns: Vec::new(),
                        ui_lang: "zh".into(),
                        global_prompt: None,
                        context_char_budget: None,
                        is_cloud_model: true,
                        retry_of_turn_id: None,
                        anchor_mark_id: None,
                        include_notes: true,
                    })
                    .unwrap();
                assert_eq!(plan.route, CompanionRoute::ToolLoop, "{ctx}: expected ToolLoop route");
                assert!(!plan.system_prompt.contains(canary), "{ctx}: canary in system_prompt");
                assert!(!plan.user_prompt.contains(canary), "{ctx}: canary in user_prompt");

                let sr_canary = core
                    .companion_run_tool(
                        plan.turn_id.clone(),
                        "c-canary".into(),
                        "search_book".into(),
                        format!(r#"{{"query":"{canary}"}}"#),
                    )
                    .unwrap();
                assert_eq!(sr_canary.status, CompanionToolStatus::NoHits, "{ctx}: canary must return NoHits");

                let sr = core
                    .companion_run_tool(
                        plan.turn_id.clone(),
                        "c-ok".into(),
                        "search_book".into(),
                        format!(r#"{{"query":"{query}"}}"#),
                    )
                    .unwrap();
                assert_eq!(sr.status, CompanionToolStatus::Ok, "{ctx}: expected search hit for {query}");
                let sv: Value = serde_json::from_str(&sr.result_json).unwrap();
                let pid = sv["hits"][0]["passageId"].as_str().unwrap();

                let rr = core
                    .companion_run_tool(
                        plan.turn_id.clone(),
                        "c-read".into(),
                        "read_passage".into(),
                        format!(r#"{{"passageId":"{pid}"}}"#),
                    )
                    .unwrap();
                assert_eq!(rr.status, CompanionToolStatus::Ok, "{ctx}: expected read_passage Ok");
                assert_eq!(rr.new_evidence.len(), 1, "{ctx}: expected 1 evidence");
                let eid = &rr.new_evidence[0].evidence_id;

                let val = core
                    .companion_validate_answer(
                        plan.turn_id.clone(),
                        format!("林岚把铜钥匙交给了林舟 [{eid}]，还有伪造引用 [e99]。"),
                    )
                    .unwrap();
                assert_eq!(val.cited_evidence.len(), 1, "{ctx}: expected 1 valid cited evidence");
                assert_eq!(val.invalid_citations, vec!["e99".to_string()], "{ctx}: expected invalid e99");
                assert!(val.needs_repair, "{ctx}: expected needs_repair");

                let rep = core.companion_finish_turn(plan.turn_id.clone()).unwrap();
                assert_eq!(rep.tool_calls_used, 3, "{ctx}: expected 3 tool calls used");

                // Cancelled turn blocks late tool calls.
                let plan2 = core
                    .companion_begin_turn(CompanionTurnRequest {
                        book_id: book,
                        attempt_id: "conf-2".into(),
                        question: "测试取消".into(),
                        action_kind: None,
                        scope: CompanionScope::ReadOnly,
                        capability: CompanionCapability::ToolCalling,
                        selection_span: None,
                        selection_text: None,
                        anchor: None,
                        strict_text_only_inherited: false,
                        prior_turns: Vec::new(),
                        ui_lang: "zh".into(),
                        global_prompt: None,
                        context_char_budget: None,
                        is_cloud_model: false,
                        retry_of_turn_id: None,
                        anchor_mark_id: None,
                        include_notes: true,
                    })
                    .unwrap();
                core.companion_cancel_turn(plan2.turn_id.clone()).unwrap();
                let late = core
                    .companion_run_tool(plan2.turn_id, "late".into(), "list_sections".into(), "{}".into())
                    .unwrap();
                assert_eq!(late.status, CompanionToolStatus::Cancelled, "{ctx}: cancelled turn must reject tool calls");
            }
            other => panic!("{ctx}: unsupported op '{other}'"),
        }
    }

    drop(cores);
    let _ = fs::remove_dir_all(&work);
}

fn parse_step_end_outcome(s: &str) -> StepEndOutcome {
    match s {
        "sleep_at_loop" => StepEndOutcome::SleepAtLoop,
        "sleep_at_next" => StepEndOutcome::SleepAtNext,
        "sleep_at_done" => StepEndOutcome::SleepAtDone,
        "pause_at_done" => StepEndOutcome::PauseAtDone,
        "loop_back" => StepEndOutcome::LoopBack,
        "advance" => StepEndOutcome::Advance,
        other => panic!("unknown step end outcome '{other}'"),
    }
}

fn parse_sentence_play_state(s: &str) -> SentencePlayState {
    match s {
        "stopped" => SentencePlayState::Stopped,
        "loading" => SentencePlayState::Loading,
        "playing" => SentencePlayState::Playing,
        "paused_mid" => SentencePlayState::PausedMid,
        "paused_at_end" => SentencePlayState::PausedAtEnd,
        other => panic!("unknown sentence play state '{other}'"),
    }
}

fn parse_step_control_input(s: &str) -> StepControlInput {
    match s {
        "play_pause" => StepControlInput::PlayPause,
        "play" => StepControlInput::Play,
        "pause" => StepControlInput::Pause,
        "next" => StepControlInput::Next,
        "previous" => StepControlInput::Previous,
        "replay_current" => StepControlInput::ReplayCurrent,
        "finish_current" => StepControlInput::FinishCurrent,
        "media_next" => StepControlInput::MediaNext,
        "media_previous" => StepControlInput::MediaPrevious,
        other => panic!("unknown step control input '{other}'"),
    }
}

fn parse_step_control_action(s: &str) -> StepControlAction {
    match s {
        "no_op" => StepControlAction::NoOp,
        "pause_mid" => StepControlAction::PauseMid,
        "resume_mid" => StepControlAction::ResumeMid,
        "replay_current" => StepControlAction::ReplayCurrent,
        "finish_current" => StepControlAction::FinishCurrent,
        "next_and_play" => StepControlAction::NextAndPlay,
        "next_stay_paused" => StepControlAction::NextStayPaused,
        "previous_and_play" => StepControlAction::PreviousAndPlay,
        "previous_stay_paused" => StepControlAction::PreviousStayPaused,
        "start_from_screen" => StepControlAction::StartFromScreen,
        "mark_heard" => StepControlAction::MarkHeard,
        other => panic!("unknown step control action '{other}'"),
    }
}

#[test]
fn shared_conformance_suite_passes() {
    let dir = repo_root().join("fixtures/conformance");
    let mut files: Vec<PathBuf> = fs::read_dir(&dir)
        .unwrap()
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| {
            p.extension().is_some_and(|e| e == "json")
                && p.file_name().is_some_and(|n| n != "reader-messages.json")
        })
        .collect();
    files.sort();
    assert!(!files.is_empty(), "no conformance fixtures found in {}", dir.display());
    for path in files {
        run_scenario(&path);
    }
}
