//! The core from the command line, for development.
//!
//! ```text
//! yuyue import <library> <file>...
//! yuyue list <library>
//! yuyue toc <library> <book>
//! yuyue doc <library> <book> <section> [--native]
//! yuyue sentences <library> <book> <section>
//! yuyue site <library> <out> [--app <reader build>] [--native]
//! ```
//!
//! `<book>` is an id or the start of one. `site` writes every book as static files laid out
//! like the app's URLs (`/book/<id>/s/<n>.html`, `/book/<id>/r/…`, `/app/…`), so the reader
//! can be tried in a desktop browser: `python3 -m http.server -d <out>`.

use std::fmt::Write as _;
use std::fs;
use std::path::Path;
use std::process::ExitCode;
use std::sync::Arc;

use yuyue_core::document::Paging;
use yuyue_core::{BookSummary, CoreError, MarkStyle, PageGeometry, Position, SectionKind, TextPoint, YuyueCore};

const USAGE: &str = "usage:
  yuyue import <library> <file>...
  yuyue list <library>
  yuyue toc <library> <book>
  yuyue doc <library> <book> <section> [--native]
  yuyue sentences <library> <book> <section>
  yuyue site <library> <out> [--app <reader build>] [--native]
  yuyue progress <library> <book> <section> <sentence>
  yuyue heard <library> <book> <section> <sentence>
  yuyue word <library> <book> <section> <sentence> <word> <phonetic|-> <meaning> <context>
  yuyue words <library>
  yuyue export <library>          (every change, as a device puts it in the sync folder)
  yuyue import-changes <library> <file>
  yuyue devices <library>
  yuyue lines <library> <book> <section>    (剧本: each quote and who says it, ? when unsure)
  yuyue pinyin <text file>          (读音: each line's pinyin, toneless)
  yuyue fa <tsv> <zh|en> <emissions.f32> <seconds> [<emissions.f32> <seconds>]…
                                   (强制对齐 sentences first–last of a section against the
                                    model's output, raw little-endian f32, 28 a frame)
  yuyue digest <file>              (BLAKE3, as the apps check a downloaded model)
  yuyue marks <m4b>                (an M4B's chapter marks: start in seconds, title)
  yuyue drama <library> <book> <section>       (声剧: each stretch, who, how sure, acting)
  yuyue drama-cast <library> <book>            (声剧: the cast, most lines first)
  yuyue drama-sounds <dir>                     (声剧: the built-in room tones and sounds, as WAV to listen to)
  yuyue drama-eval <library> <book> <answers.jsonl>…   (声剧: score against answer sheets)
  yuyue audiobook-eval <library> <book> <first> <last> (有声书: a made-up reading, aligned and scored)
  yuyue drama-llm <library> <book> <first> <last> <base url> <model> [<verify model>]
                                   (声剧: 认人 for sections first–last through an OpenAI-style chat
                                    endpoint — the whole book's cast, then each scene; answers are
                                    kept by their question in <library>/llm-cache, asked once)
  yuyue audiobook-letters <library> <book> <emissions.f32> <seconds>
                                   (有声书 without a transcriber: the alignment model's letters as the
                                    transcript — which book, then each sentence's rough time)
  yuyue cohere-asr <model.gguf> <audio.wav> [lang|auto] [clean|verbatim] [vad|novad]
                                   (本地离线语音识别: Cohere Transcribe 2.0 via transcribe.cpp)
  yuyue zhconv                 (stdin: JSON array of strings; stdout: the same strings in 繁體,
                                    using the books' ZhHant tables)";

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match run(&args) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("yuyue: {e}");
            ExitCode::FAILURE
        }
    }
}

fn run(args: &[String]) -> Result<(), String> {
    if args.first().map(String::as_str) == Some("zhconv") {
        return zhconv_stdin();
    }
    if args.first().map(String::as_str) == Some("s3-tool") {
        return s3_tool_stdin();
    }
    if args.first().map(String::as_str) == Some("kosync-tool") {
        return kosync_tool_stdin();
    }
    let native = args.iter().any(|a| a == "--native");
    let flag_value = |flag: &str| -> Result<Option<String>, String> {
        args.iter()
            .position(|a| a == flag)
            .map(|i| args.get(i + 1).cloned().ok_or_else(|| format!("{flag} needs a value")))
            .transpose()
    };
    let app = flag_value("--app")?;
    let device_name = flag_value("--device")?.unwrap_or_else(|| "yuyue cli".into());
    let platform_name = flag_value("--platform")?.unwrap_or_else(|| "cli".into());
    let value_flags = ["--app", "--device", "--platform"];
    let plain: Vec<&str> = args
        .iter()
        .enumerate()
        .filter(|(i, a)| {
            *a != "--native"
                && !value_flags.contains(&a.as_str())
                && !(*i > 0 && value_flags.contains(&args[i - 1].as_str()))
        })
        .map(|(_, a)| a.as_str())
        .collect();
    let geometry = PageGeometry {
        margin_shift: 0.0,
        paging: if native { Paging::Native } else { Paging::Snap },
        margin: 24.0,
        top: 56.0,
        bottom: 88.0,
        columns: 1,
        reduced_motion: false,
    };
    let open = |library: &str| YuyueCore::open(library.to_string(), device_name.clone(), platform_name.clone()).map_err(err);
    match plain.as_slice() {
        ["import", library, files @ ..] if !files.is_empty() => {
            let core = open(library)?;
            for file in files {
                match core.import_book(file.to_string()) {
                    Ok(b) => println!("{}  {}  ({} sections)", b.id, b.title, core.book(b.id.clone()).map_err(err)?.sections.len()),
                    Err(e) => eprintln!("{file}: {e}"),
                }
            }
            Ok(())
        }
        ["list", library] => {
            for b in open(library)?.books().map_err(err)? {
                println!(
                    "{}  {} — {}  [{}]  读 {} 分钟 · 听 {} 分钟  {:.0}%",
                    b.id,
                    b.title,
                    b.authors.join(", "),
                    b.language,
                    b.read_minutes,
                    b.listen_minutes,
                    b.progress * 100.0
                );
            }
            Ok(())
        }
        ["toc", library, book] => {
            let core = open(library)?;
            let detail = core.book(find(&core, book)?.id).map_err(err)?;
            println!("start: section {}", detail.start);
            for e in &detail.toc {
                let anchor = e.anchor.as_deref().map(|a| format!("#{a}")).unwrap_or_default();
                println!("{}{}  → {}{anchor}", "  ".repeat(e.depth as usize), e.title, e.section);
            }
            println!();
            for (i, s) in detail.sections.iter().enumerate() {
                let kind = match s.kind {
                    SectionKind::Text => "",
                    SectionKind::Image => " image",
                    SectionKind::Boilerplate => " boilerplate",
                };
                let flags = format!("{kind}{}{}", if s.linear { "" } else { " non-linear" }, if s.continued { " continued" } else { "" });
                println!("#{i} {}  {} sentences, {} units{flags}", s.title.as_deref().unwrap_or("—"), s.sentences, s.units);
            }
            Ok(())
        }
        ["doc", library, book, section] => {
            let core = open(library)?;
            let id = find(&core, book)?.id;
            print!("{}", core.section_document(id, number(section)?, geometry).map_err(err)?);
            Ok(())
        }
        ["dict-import", library, file] => {
            let d = open(library)?.import_dictionary(file.to_string()).map_err(err)?;
            println!("{}  {}  {} entries", d.id, d.title, d.entries);
            Ok(())
        }
        ["lookup", library, word] => {
            match open(library)?.look_up(word.to_string()).map_err(err)? {
                Some(e) => println!("{} · {}\n{}", e.dictionary, e.headword, e.summary),
                None => println!("(not found)"),
            }
            Ok(())
        }
        ["script", library, book, to] => {
            let core = open(library)?;
            let id = find(&core, book)?.id;
            let script = match *to {
                "simplified" => Some(yuyue_core::Script::Simplified),
                "traditional" => Some(yuyue_core::Script::Traditional),
                _ => None,
            };
            core.set_book_script(id, script).map_err(err)?;
            Ok(())
        }
        ["sentences", library, book, section] => {
            let core = open(library)?;
            let id = find(&core, book)?.id;
            for (i, s) in core.sentences(id, number(section)?).map_err(err)?.iter().enumerate() {
                println!("{i}\t{s}");
            }
            Ok(())
        }
        ["progress", library, book, section, sentence] => {
            let core = open(library)?;
            let id = find(&core, book)?.id;
            let position = Position { section: number(section)?, sentence: number(sentence)? };
            core.save_progress(id, position).map_err(err)
        }
        // 双击耳机: highlights a whole sentence as if marked while listening.
        ["heard", library, book, section, sentence] => {
            let core = open(library)?;
            let id = find(&core, book)?.id;
            let (section, sentence): (u32, u32) = (number(section)?, number(sentence)?);
            let raw = core.sentences(id.clone(), section).map_err(err)?.into_iter().nth(sentence as usize).ok_or("no such sentence")?;
            let text = raw.trim();
            let lead = raw.len() - raw.trim_start().len();
            let at = |bytes: usize| TextPoint { sentence, offset: raw[..bytes].encode_utf16().count() as u32 };
            let mark = core.mark_heard(id, section, at(lead), at(lead + text.len()), text.to_string(), MarkStyle::Yellow).map_err(err)?;
            println!("{}", mark.text);
            Ok(())
        }
        ["word", library, book, section, sentence, word, phonetic, meaning, context] => {
            let core = open(library)?;
            let id = find(&core, book)?.id;
            let w = core
                .add_word(word.to_string(), Some(phonetic.to_string()).filter(|p| p != "-"), Some(meaning.to_string()), id, number(section)?, number(sentence)?, context.to_string())
                .map_err(err)?;
            println!("{} · {}", w.word, w.meaning.unwrap_or_default());
            Ok(())
        }
        ["words", library] => {
            for w in open(library)?.words().map_err(err)? {
                println!("{}\t{}\t{}", w.word, if w.known { "掌握了" } else { "在学" }, w.meaning.unwrap_or_default());
            }
            Ok(())
        }
        ["export", library] => {
            print!("{}", open(library)?.export_changes("{}".into()).map_err(err)?);
            Ok(())
        }
        ["import-changes", library, file] => {
            let batch = fs::read_to_string(file).map_err(|e| e.to_string())?;
            println!("{} values changed", open(library)?.import_changes(batch).map_err(err)?);
            Ok(())
        }
        ["devices", library] => {
            for d in open(library)?.devices().map_err(err)? {
                let this = if d.this_device { " (this)" } else { "" };
                println!("{}  {} [{}]{this}  last: {:?} {:?} at {:?}", d.id, d.name, d.platform, d.last_book, d.last_fraction, d.last_at);
            }
            Ok(())
        }
        ["device-id", library] => {
            println!("{}", open(library)?.device_id());
            Ok(())
        }
        ["original-file", library, book] => {
            let core = open(library)?;
            let id = find(&core, book)?.id;
            println!("{}", core.original_file(id).map_err(err)?);
            Ok(())
        }
        ["delete-book", library, book] => {
            let core = open(library)?;
            let id = find(&core, book)?.id;
            core.delete_book(id).map_err(err)
        }
        ["mark", library, book, section, sentence, text, note] => {
            let core = open(library)?;
            let id = find(&core, book)?.id;
            let sen = number(sentence)?;
            let len = text.encode_utf16().count() as u32;
            let note_opt = if *note == "-" { None } else { Some(note.to_string()) };
            let m = core
                .add_mark(
                    id,
                    number(section)?,
                    TextPoint { sentence: sen, offset: 0 },
                    TextPoint { sentence: sen, offset: len },
                    text.to_string(),
                    MarkStyle::Yellow,
                    note_opt,
                )
                .map_err(err)?;
            println!("{}", m.id);
            Ok(())
        }
        ["mark-note", library, book, mark_id, note] => {
            let core = open(library)?;
            let id = find(&core, book)?.id;
            let note_opt = if *note == "-" { None } else { Some(note.to_string()) };
            core.set_mark_note(id, mark_id.to_string(), note_opt).map_err(err)
        }
        ["marks", library, book] => {
            let core = open(library)?;
            let id = find(&core, book)?.id;
            let items: Vec<_> = core
                .marks(id)
                .map_err(err)?
                .into_iter()
                .map(|m| serde_json::json!({ "id": m.id, "section": m.section, "text": m.text, "note": m.note, "style": format!("{:?}", m.style) }))
                .collect();
            println!("{}", serde_json::to_string(&items).map_err(|e| e.to_string())?);
            Ok(())
        }
        ["conflicts", library] => {
            let items: Vec<_> = open(library)?
                .note_conflicts()
                .map_err(err)?
                .into_iter()
                .map(|c| {
                    serde_json::json!({
                        "book": c.book,
                        "mark": c.mark,
                        "older_note": c.older.note,
                        "newer_note": c.newer.note,
                        "older_device": c.older.device_name,
                        "newer_device": c.newer.device_name,
                    })
                })
                .collect();
            println!("{}", serde_json::to_string(&items).map_err(|e| e.to_string())?);
            Ok(())
        }
        ["resolve-conflict", library, book, mark_id, choice] => {
            use yuyue_core::conflicts::ConflictChoice;
            let core = open(library)?;
            let id = find(&core, book)?.id;
            let c = match *choice {
                "older" => ConflictChoice::Older,
                "newer" => ConflictChoice::Newer,
                "both" => ConflictChoice::Both,
                _ => return Err("choice: older | newer | both".into()),
            };
            core.resolve_note_conflict(id, mark_id.to_string(), c).map_err(err)
        }
        ["settings", library] => {
            let s = open(library)?.reader_settings().map_err(err)?;
            println!(
                "{}",
                serde_json::json!({ "paper": s.paper, "mode": s.mode, "font": s.font, "font_size": s.font_size, "compress": s.compress })
            );
            Ok(())
        }
        ["settings", library, rest @ ..] if rest.len() == 2 || rest.len() == 3 => {
            use yuyue_core::document::{Font, Paper};
            let core = open(library)?;
            let mut s = core.reader_settings().map_err(err)?;
            let paper = rest[0];
            let font_size = rest[1];
            let font = rest.get(2).copied().unwrap_or("-");
            if paper != "-" {
                s.paper = match paper {
                    "plain" => Paper::Plain,
                    "dark" => Paper::Dark,
                    "kami" => Paper::Kami,
                    "kaminight" => Paper::KamiNight,
                    "sage" => Paper::Sage,
                    "eink" => Paper::Eink,
                    _ => return Err(format!("unknown paper: {paper}")),
                };
            }
            if font_size != "-" {
                s.font_size = font_size.parse().map_err(|_| format!("bad font_size: {font_size}"))?;
            }
            if font != "-" {
                s.font = match font {
                    "none" => None,
                    "sans" => Some(Font::Sans),
                    "serif" => Some(Font::Serif),
                    "kai" => Some(Font::Kai),
                    "wenkai" => Some(Font::WenKai),
                    "publisher" => Some(Font::Publisher),
                    _ => return Err(format!("unknown font: {font}")),
                };
            }
            core.set_reader_settings(s).map_err(err)
        }
        ["make-snapshot", library, out_file] => {
            use yuyue_core::snapshot::SnapshotParts;
            let bytes = open(library)?
                .make_snapshot(
                    out_file.to_string(),
                    SnapshotParts { progress: true, notes: true, words: true, settings: true, files: true },
                )
                .map_err(err)?;
            println!("{bytes}");
            Ok(())
        }
        ["cast-prompt", library, book, section] => {
            let core = open(library)?;
            let id = find(&core, book)?.id;
            let n = number(section)?;
            if let Some(p) = core.cast_next_chunk_prompt(id, n).map_err(err)? {
                println!("=== SYSTEM ===\n{}\n=== USER (chunk {}/{}, quotes {}) ===\n{}", p.system_prompt, p.chunk_index + 1, p.total_chunks, p.quote_count, p.user_prompt);
            } else {
                println!("section {n} already attributed or has no dialogue");
            }
            Ok(())
        }
        ["cast-show", library, book, section] => {
            let core = open(library)?;
            let id = find(&core, book)?.id;
            let n = number(section)?;
            let chars = core.cast_characters(id.clone(), n).map_err(err)?;
            for c in &chars {
                println!("{}\t{}\t{:?}\t{} 本章 / {} 累计", c.id, c.name, c.gender, c.lines_here, c.lines_so_far);
            }
            let bubbles = core.section_bubbles(id, n).map_err(err)?;
            for b in bubbles {
                println!("Q{}\ts{}-s{}\t{}", b.quote_index, b.first, b.last, b.who.as_deref().unwrap_or("-"));
            }
            Ok(())
        }
        // 发版: a version's notes from CHANGELOG.md — `md` for the GitHub release, `html-zh` /
        // `html-en` for the Mac's appcast.
        ["release-notes", log, version, format] => {
            use yuyue_core::changelog::{parse_changelog, release_html, release_markdown};
            let text = fs::read_to_string(log).map_err(|e| e.to_string())?;
            let r = parse_changelog(text).into_iter().find(|r| r.version == *version).ok_or_else(|| format!("CHANGELOG has no {version}"))?;
            let out = match *format {
                "md" => release_markdown(&r),
                "html-zh" => release_html(&r, true),
                "html-en" => release_html(&r, false),
                _ => return Err("format: md | html-zh | html-en".into()),
            };
            if out.trim().is_empty() || out == "<ul></ul>" {
                return Err(format!("{version} has no notes"));
            }
            print!("{out}");
            Ok(())
        }
        // update.json for the apps: the version, Android's code and APK (universal + optional --abi splits), and the notes.
        ["update-json", log, version, code, page, apk, size, sha256, changelog, rest @ ..] => {
            use yuyue_core::changelog::{Notes, UpdateApk, UpdateInfo, parse_changelog};
            let text = fs::read_to_string(log).map_err(|e| e.to_string())?;
            let r = parse_changelog(text).into_iter().find(|r| r.version == *version).ok_or_else(|| format!("CHANGELOG has no {version}"))?;
            let mut apks = Vec::new();
            let mut i = 0;
            while i < rest.len() {
                if rest[i] == "--abi" && i + 4 < rest.len() {
                    apks.push(UpdateApk {
                        abi: rest[i + 1].to_string(),
                        apk: rest[i + 2].to_string(),
                        size: rest[i + 3].parse().map_err(|_| "abi size: a number")?,
                        sha256: rest[i + 4].to_string(),
                    });
                    i += 5;
                } else {
                    return Err("usage: update-json <log> <version> <code> <page> <apk> <size> <sha256> <changelog> [--abi <abi> <apk> <size> <sha256>]...".into());
                }
            }
            let u = UpdateInfo {
                version: r.version,
                code: code.parse().map_err(|_| "code: a number")?,
                date: r.date,
                page: page.to_string(),
                apk: apk.to_string(),
                size: size.parse().map_err(|_| "size: a number")?,
                sha256: sha256.to_string(),
                apks,
                changelog: changelog.to_string(),
                notes: Notes { zh: r.notes_zh, en: r.notes_en },
            };
            println!("{}", serde_json::to_string_pretty(&u).map_err(|e| e.to_string())?);
            Ok(())
        }
        ["cast-export", library, book, out_file] => {
            let core = open(library)?;
            let id = find(&core, book)?.id;
            let json = core.cast_export_script(id).map_err(err)?;
            fs::write(out_file, json).map_err(|e| e.to_string())?;
            println!("exported -> {out_file}");
            Ok(())
        }
        ["cast-import", library, book, in_file] => {
            let core = open(library)?;
            let id = find(&core, book)?.id;
            let json = fs::read_to_string(in_file).map_err(|e| e.to_string())?;
            let n = core.cast_import_script(id, json).map_err(err)?;
            println!("imported {n} quotes");
            Ok(())
        }
        ["audiobook-eval", library, book, first, last] => {
            use yuyue_core::audiobook::eval::{Variant, make_in as make, run_in as run};
            let core = open(library)?;
            let id = find(&core, book)?.id;
            let sections: Vec<Vec<String>> = (number(first)?..=number(last)?).map(|i| core.sentences(id.clone(), i).unwrap_or_default()).collect();
            let text: String = sections.iter().flatten().take(200).cloned().collect();
            let zh = text.chars().filter(|c| ('\u{4e00}'..='\u{9fff}').contains(c)).count() * 3 >= text.chars().filter(char::is_ascii_alphabetic).count();
            let variants = [
                ("照念", Variant { homophone: 0.05, wrong: 0.03, ..Default::default() }),
                ("删 6% + 一整段", Variant { drop: 0.06, drop_run: 25, homophone: 0.05, wrong: 0.03, ..Default::default() }),
                ("头中尾插话", Variant { extra: 50.0, homophone: 0.05, wrong: 0.03, ..Default::default() }),
                ("都有", Variant { drop: 0.06, drop_run: 25, extra: 50.0, homophone: 0.08, wrong: 0.05 }),
            ];
            for (name, v) in variants {
                let t = std::time::Instant::now();
                let made = make(&sections, &v, 7, zh);
                let s = run(&sections, &made, 0.05, 7, zh);
                println!(
                    "{name}: 句 {} · 精确 {:.1}% · 偏出 0.3 s {:.2}% · 点错句 {:.2}% · 没念却给了时间 {} · 念了却判没念 {} · 插话漏进 {:.1}/{:.1} s · {:?}",
                    s.sentences, s.auto_share() * 100.0, s.off_rate() * 100.0, s.wrong_rate() * 100.0, s.unread_given_time, s.read_called_unread, s.extra_leaked, s.extra_total, t.elapsed()
                );
            }
            Ok(())
        }
        ["cast-llm", library, book, first, last, base, model] => {
            let core = open(library)?;
            let id = find(&core, book)?.id;
            let (first, last) = (number(first)?, number(last)?);
            let started = std::time::Instant::now();
            for sec in first..=last {
                while let Some(prompt) = core.cast_next_chunk_prompt(id.clone(), sec).map_err(err)? {
                    let body = serde_json::json!({
                        "model": model,
                        "messages": [
                            {"role": "system", "content": prompt.system_prompt},
                            {"role": "user", "content": prompt.user_prompt}
                        ],
                        "max_tokens": prompt.max_output_tokens,
                        "temperature": 0,
                    });
                    let out = std::process::Command::new("curl")
                        .args(["-s", "-m", "180", "-H", "Content-Type: application/json", "--data-binary", "@-", &format!("{}/chat/completions", base.trim_end_matches('/'))])
                        .stdin(std::process::Stdio::piped())
                        .stdout(std::process::Stdio::piped())
                        .spawn()
                        .and_then(|mut c| {
                            use std::io::Write;
                            c.stdin.take().unwrap().write_all(body.to_string().as_bytes())?;
                            c.wait_with_output()
                        })
                        .map_err(|e| e.to_string())?;
                    let v: serde_json::Value = serde_json::from_slice(&out.stdout).unwrap_or_default();
                    let text = v["choices"][0]["message"]["content"].as_str().unwrap_or_default().to_string();
                    let res = core.cast_apply_chunk_lines(id.clone(), sec, prompt.chunk_index, text, true).map_err(err)?;
                    eprintln!("sec {sec} chunk {}/{}: applied {}/{} quotes, +{} chars ({:?})", prompt.chunk_index + 1, prompt.total_chunks, res.applied_quotes, res.total_quotes, res.new_characters, started.elapsed());
                }
            }
            Ok(())
        }
        // 声纹: a WAV's model input (frames × 80, f32 little-endian) written out, for trying a
        // speaker model on it outside the app.
        ["speaker-features", wav, out] => {
            let bytes = fs::read(wav).map_err(|e| e.to_string())?;
            let (samples, rate) = read_wav(&bytes).ok_or("not a 16-bit or float WAV")?;
            let f = yuyue_core::drama::speaker::features(&samples, rate);
            let raw: Vec<u8> = f.data.iter().flat_map(|v| v.to_le_bytes()).collect();
            fs::write(out, raw).map_err(|e| e.to_string())?;
            println!("{}", f.frames);
            Ok(())
        }
        ["cohere-asr", model_path, wav, rest @ ..] => {
            let lang = rest.first().copied().filter(|s| *s != "auto").map(str::to_string);
            let style = match rest.get(1).copied() {
                Some("verbatim") => yuyue_core::AsrTranscriptStyle::Verbatim,
                _ => yuyue_core::AsrTranscriptStyle::Clean,
            };
            let vad_split = !matches!(rest.get(2).copied(), Some("novad"));
            let bytes = fs::read(wav).map_err(|e| e.to_string())?;
            let (samples, rate) = read_wav(&bytes).ok_or("not a 16-bit or float WAV")?;
            let hint_dir = std::env::current_exe()
                .ok()
                .and_then(|p| p.parent().map(|d| d.to_string_lossy().into_owned()));
            let engine = yuyue_core::CohereTranscriber::open(
                model_path.to_string(),
                yuyue_core::AsrBackendPreference::Auto,
                4,
                hint_dir,
            ).map_err(|e| e.to_string())?;
            let words = engine.transcribe_samples(samples, rate, lang, style, 0.0, true, vad_split).map_err(|e| e.to_string())?;
            println!("# backend={}", engine.active_backend());
            for w in words {
                println!("{:7.2} {:7.2} {}", w.t0, w.t1, w.text);
            }
            Ok(())
        }
        ["lines", library, book, section] => {
            let core = open(library)?;
            let id = find(&core, book)?.id;
            let n = number(section)?;
            let sentences = core.sentences(id.clone(), n).map_err(err)?;
            for l in core.section_bubbles(id, n).map_err(err)? {
                let quote: String = sentences[l.first as usize].chars().skip(l.start as usize).take((l.end - l.start) as usize).take(30).collect();
                println!("{}\t{}\tQ{}\t{quote}", l.first, l.who.as_deref().unwrap_or("?"), l.quote_index);
            }
            Ok(())
        }
        ["lines-json", library, book, section] => {
            // 剧本 as the reader's setBubbles takes it, for tests.
            let core = open(library)?;
            let id = find(&core, book)?.id;
            let lines: Vec<String> = core
                .section_bubbles(id, number(section)?)
                .map_err(err)?
                .into_iter()
                .map(|l| {
                    let who = l.who.map(|w| format!("{w:?}")).unwrap_or_else(|| "null".into());
                    format!(r#"{{"first":{},"last":{},"start":{},"end":{},"who":{who}}}"#, l.first, l.last, l.start, l.end)
                })
                .collect();
            println!("[{}]", lines.join(","));
            Ok(())
        }
        ["pinyin", file] => {
            for line in fs::read_to_string(file).map_err(|e| e.to_string())?.lines() {
                println!("{}", yuyue_core::reading::for_alignment(line).into_iter().map(|s| s.pinyin).collect::<Vec<_>>().join(" "));
            }
            Ok(())
        }
        ["digest", file] => {
            println!("{}", yuyue_core::file_digest(file.to_string()).map_err(err)?);
            Ok(())
        }
        ["marks", file] => {
            for m in yuyue_core::m4b::chapter_marks(Path::new(file)).map_err(err)? {
                println!("{:.2}\t{}", m.start, m.title.unwrap_or_default());
            }
            Ok(())
        }
        ["site", library, out] => site(&open(library)?, Path::new(library), Path::new(out), app.as_deref(), &geometry),
        _ => Err(USAGE.to_string()),
    }
}

fn err(e: CoreError) -> String {
    e.to_string()
}

fn number(s: &str) -> Result<u32, String> {
    s.parse().map_err(|_| format!("not a section number: {s}"))
}

fn find(core: &Arc<YuyueCore>, prefix: &str) -> Result<BookSummary, String> {
    let mut matches: Vec<_> = core.books().map_err(err)?.into_iter().filter(|b| b.id.starts_with(prefix)).collect();
    match matches.len() {
        1 => Ok(matches.remove(0)),
        0 => Err(format!("no book {prefix}")),
        _ => Err(format!("{prefix} matches more than one book")),
    }
}

fn site(core: &Arc<YuyueCore>, library: &Path, out: &Path, app: Option<&str>, geometry: &PageGeometry) -> Result<(), String> {
    let io = |e: std::io::Error| e.to_string();
    let mut index = String::from(
        "<!DOCTYPE html>\n<html lang=\"zh-CN\"><meta charset=\"utf-8\"><title>语阅 · 书页</title>\n<body style=\"font:16px/1.6 system-ui;margin:2em\">\n<h1>书页</h1>\n<ul>\n",
    );
    for b in core.books().map_err(err)? {
        let detail = core.book(b.id.clone()).map_err(err)?;
        let dir = out.join("book").join(&b.id);
        fs::create_dir_all(dir.join("s")).map_err(io)?;
        for n in 0..detail.sections.len() as u32 {
            let html = core.section_document(b.id.clone(), n, geometry.clone()).map_err(err)?;
            fs::write(dir.join("s").join(format!("{n}.html")), html).map_err(io)?;
        }
        let resources = library.join("books").join(&b.id).join("r");
        if resources.is_dir() {
            copy_dir(&resources, &dir.join("r")).map_err(io)?;
        }
        let _ = write!(index, "<li><a href=\"book/{}/s/{}.html\">{}</a> <small>", b.id, detail.start, escape(&b.title));
        for e in detail.toc.iter().filter(|e| e.depth == 0).take(200) {
            let _ = write!(index, " · <a href=\"book/{}/s/{}.html\">{}</a>", b.id, e.section, escape(&e.title));
        }
        index.push_str("</small></li>\n");
        println!("{}  {}", b.id, b.title);
    }
    index.push_str("</ul>\n</body>\n</html>\n");
    fs::write(out.join("index.html"), index).map_err(io)?;
    if let Some(app) = app {
        copy_dir(Path::new(app), &out.join("app")).map_err(io)?;
    }
    Ok(())
}

fn copy_dir(from: &Path, to: &Path) -> std::io::Result<()> {
    fs::create_dir_all(to)?;
    for entry in fs::read_dir(from)? {
        let entry = entry?;
        let target = to.join(entry.file_name());
        if entry.file_type()?.is_dir() {
            copy_dir(&entry.path(), &target)?;
        } else {
            fs::copy(entry.path(), target)?;
        }
    }
    Ok(())
}

fn escape(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;")
}

/// A WAV's samples (16-bit or 32-bit float, channels averaged) and rate.
fn read_wav(b: &[u8]) -> Option<(Vec<f32>, u32)> {
    if b.len() < 12 || &b[0..4] != b"RIFF" || &b[8..12] != b"WAVE" {
        return None;
    }
    let u16_at = |i: usize| u16::from_le_bytes([b[i], b[i + 1]]);
    let u32_at = |i: usize| u32::from_le_bytes([b[i], b[i + 1], b[i + 2], b[i + 3]]);
    let (mut format, mut channels, mut rate, mut bits) = (1u16, 1usize, 16_000u32, 16usize);
    let mut at = 12;
    while at + 8 <= b.len() {
        let size = u32_at(at + 4) as usize;
        let body = at + 8;
        match &b[at..at + 4] {
            b"fmt " => {
                format = u16_at(body);
                channels = u16_at(body + 2).max(1) as usize;
                rate = u32_at(body + 4);
                bits = u16_at(body + 14) as usize;
            }
            b"data" => {
                let end = b.len().min(body + size);
                let step = bits / 8 * channels;
                let n = (end - body) / step;
                let out = (0..n)
                    .map(|i| {
                        (0..channels)
                            .map(|c| {
                                let p = body + i * step + c * bits / 8;
                                if format == 3 && bits == 32 { f32::from_le_bytes([b[p], b[p + 1], b[p + 2], b[p + 3]]) } else { i16::from_le_bytes([b[p], b[p + 1]]) as f32 / 32768.0 }
                            })
                            .sum::<f32>()
                            / channels as f32
                    })
                    .collect();
                return Some((out, rate));
            }
            _ => {}
        }
        at = body + size + (size & 1);
    }
    None
}

/// Converts a JSON array of Simplified strings to 繁體 on stdout, with the same ZhHant
/// tables the books use. Used by scripts/l10n-zh-hant.py.
fn zhconv_stdin() -> Result<(), String> {
    let raw = std::io::read_to_string(std::io::stdin()).map_err(|e| e.to_string())?;
    let items: Vec<String> = serde_json::from_str(&raw).map_err(|e| format!("zhconv expects a JSON array of strings: {e}"))?;
    let out: Vec<String> = items.iter().map(|s| yuyue_core::i18n::zh_to_hant(s)).collect();
    serde_json::to_writer(std::io::stdout(), &out).map_err(|e| e.to_string())?;
    Ok(())
}

/// Signs S3 SigV4 requests or parses ListObjectsV2 XML via `yuyue-core::s3` for Layer 5 E2E tests.
fn s3_tool_stdin() -> Result<(), String> {
    let raw = std::io::read_to_string(std::io::stdin()).map_err(|e| e.to_string())?;
    let v: serde_json::Value = serde_json::from_str(&raw).map_err(|e| format!("s3-tool expects JSON: {e}"))?;
    let parse_cfg = |c: &serde_json::Value| -> yuyue_core::S3Config {
        let addr = match c.get("addressing").and_then(|x| x.as_str()).unwrap_or("auto") {
            "path" => yuyue_core::S3Addressing::Path,
            "virtual" => yuyue_core::S3Addressing::VirtualHosted,
            _ => yuyue_core::S3Addressing::Auto,
        };
        yuyue_core::S3Config {
            endpoint: c.get("endpoint").and_then(|x| x.as_str()).unwrap_or("").into(),
            bucket: c.get("bucket").and_then(|x| x.as_str()).unwrap_or("").into(),
            access_key_id: c.get("access_key_id").and_then(|x| x.as_str()).unwrap_or("").into(),
            secret_access_key: c.get("secret_access_key").and_then(|x| x.as_str()).unwrap_or("").into(),
            region: c.get("region").and_then(|x| x.as_str()).unwrap_or("").into(),
            prefix: c.get("prefix").and_then(|x| x.as_str()).unwrap_or("").into(),
            addressing: addr,
            user_agent: c.get("user_agent").and_then(|x| x.as_str()).unwrap_or("").into(),
        }
    };
    let req_json = |r: yuyue_core::S3SignedRequest| -> serde_json::Value {
        let headers: serde_json::Map<String, serde_json::Value> = r
            .headers
            .into_iter()
            .map(|h| (h.name, serde_json::Value::String(h.value)))
            .collect();
        serde_json::json!({ "method": r.method, "url": r.url, "headers": headers })
    };
    let out = match v.get("op").and_then(|x| x.as_str()).unwrap_or("") {
        "sign_list" => {
            let cfg = parse_cfg(&v["config"]);
            let token = v.get("continuation_token").and_then(|x| x.as_str()).map(str::to_string);
            let max_keys = v.get("max_keys").and_then(|x| x.as_u64()).map(|n| n as u32);
            let ts = v.get("timestamp").and_then(|x| x.as_i64()).unwrap_or(0);
            req_json(yuyue_core::s3_sign_list(cfg, token, max_keys, ts).map_err(err)?)
        }
        "sign_object" => {
            let cfg = parse_cfg(&v["config"]);
            let method = v.get("method").and_then(|x| x.as_str()).unwrap_or("GET").to_string();
            let name = v.get("name").and_then(|x| x.as_str()).unwrap_or("").to_string();
            let sha = v.get("payload_sha256_hex").and_then(|x| x.as_str()).unwrap_or("").to_string();
            let ts = v.get("timestamp").and_then(|x| x.as_i64()).unwrap_or(0);
            req_json(yuyue_core::s3_sign_object(cfg, method, name, sha, ts).map_err(err)?)
        }
        "parse_list" => {
            let xml = v.get("xml").and_then(|x| x.as_str()).unwrap_or("").to_string();
            let prefix = v.get("prefix").and_then(|x| x.as_str()).unwrap_or("").to_string();
            let page = yuyue_core::s3_parse_list(xml, prefix).map_err(err)?;
            let items: Vec<_> = page
                .items
                .into_iter()
                .map(|i| serde_json::json!({ "name": i.name, "tag": i.tag }))
                .collect();
            serde_json::json!({ "items": items, "next_continuation_token": page.next_continuation_token })
        }
        "sha256_file" => {
            let path = v.get("path").and_then(|x| x.as_str()).unwrap_or("").to_string();
            serde_json::json!({ "sha256": yuyue_core::s3_sha256_file_hex(path).map_err(err)? })
        }
        other => return Err(format!("unknown s3-tool op: {other}")),
    };
    serde_json::to_writer(std::io::stdout(), &out).map_err(|e| e.to_string())?;
    Ok(())
}

/// Exposes `yuyue-core::kosync` operations on stdin/stdout JSON for Layer 5 KOSync E2E tests.
fn kosync_tool_stdin() -> Result<(), String> {
    let raw = std::io::read_to_string(std::io::stdin()).map_err(|e| e.to_string())?;
    let v: serde_json::Value = serde_json::from_str(&raw).map_err(|e| format!("kosync-tool expects JSON: {e}"))?;
    let parse_mode = |s: &str| match s {
        "filename" => yuyue_core::KosyncMatchMode::Filename,
        _ => yuyue_core::KosyncMatchMode::Binary,
    };
    let parse_cfg = |c: &serde_json::Value| -> yuyue_core::KosyncConfig {
        yuyue_core::KosyncConfig {
            server_url: c.get("server_url").and_then(|x| x.as_str()).unwrap_or("").into(),
            username: c.get("username").and_then(|x| x.as_str()).unwrap_or("").into(),
            password: c.get("password").and_then(|x| x.as_str()).unwrap_or("").into(),
            device_name: c.get("device_name").and_then(|x| x.as_str()).unwrap_or("Yuyue CLI").into(),
            match_mode: parse_mode(c.get("match_mode").and_then(|x| x.as_str()).unwrap_or("binary")),
        }
    };
    let req_json = |r: yuyue_core::KosyncRequest| -> serde_json::Value {
        let headers: serde_json::Map<String, serde_json::Value> = r
            .headers
            .into_iter()
            .map(|h| (h.name, serde_json::Value::String(h.value)))
            .collect();
        serde_json::json!({ "method": r.method, "url": r.url, "headers": headers, "body": r.body })
    };
    let open_lib = || -> Result<Arc<YuyueCore>, String> {
        let lib = v.get("library").and_then(|x| x.as_str()).ok_or("missing library")?;
        let dev = v.get("device_name").and_then(|x| x.as_str()).unwrap_or("Yuyue CLI");
        let plat = v.get("platform").and_then(|x| x.as_str()).unwrap_or("cli");
        YuyueCore::open(lib.into(), dev.into(), plat.into()).map_err(err)
    };
    let out = match v.get("op").and_then(|x| x.as_str()).unwrap_or("") {
        "auth_request" => req_json(yuyue_core::kosync_build_auth_request(parse_cfg(&v["config"])).map_err(err)?),
        "get_request" => {
            let doc = v.get("document").and_then(|x| x.as_str()).unwrap_or("").into();
            req_json(yuyue_core::kosync_build_get_request(parse_cfg(&v["config"]), doc).map_err(err)?)
        }
        "put_request" => {
            let p = &v["payload"];
            let payload = yuyue_core::KosyncPushPayload {
                book_id: p.get("book_id").and_then(|x| x.as_str()).unwrap_or("").into(),
                document: p.get("document").and_then(|x| x.as_str()).unwrap_or("").into(),
                percentage: p.get("percentage").and_then(|x| x.as_f64()).unwrap_or(0.0),
                progress: p.get("progress").and_then(|x| x.as_str()).unwrap_or("").into(),
                device: p.get("device").and_then(|x| x.as_str()).unwrap_or("").into(),
                device_id: p.get("device_id").and_then(|x| x.as_str()).unwrap_or("").into(),
                section: p.get("section").and_then(|x| x.as_u64()).unwrap_or(0) as u32,
                sentence: p.get("sentence").and_then(|x| x.as_u64()).unwrap_or(0) as u32,
                position_at: p.get("position_at").and_then(|x| x.as_i64()).unwrap_or(0),
            };
            req_json(yuyue_core::kosync_build_put_request(parse_cfg(&v["config"]), payload).map_err(err)?)
        }
        "book_hash" => {
            let core = open_lib()?;
            let book_id = v.get("book_id").and_then(|x| x.as_str()).unwrap_or("").into();
            let mode = parse_mode(v.get("match_mode").and_then(|x| x.as_str()).unwrap_or("binary"));
            let hash = core.kosync_book_hash(book_id, mode).map_err(err)?;
            serde_json::json!({ "document": hash })
        }
        "prepare_push" => {
            let core = open_lib()?;
            let book_id = v.get("book_id").and_then(|x| x.as_str()).unwrap_or("").into();
            let mode = parse_mode(v.get("match_mode").and_then(|x| x.as_str()).unwrap_or("binary"));
            let dev = v.get("device_name").and_then(|x| x.as_str()).unwrap_or("Yuyue CLI").into();
            let force = v.get("force").and_then(|x| x.as_bool()).unwrap_or(false);
            let payload = core.kosync_prepare_push(book_id, mode, dev, force).map_err(err)?;
            serde_json::json!({
                "payload": payload.map(|p| serde_json::json!({
                    "book_id": p.book_id,
                    "document": p.document,
                    "percentage": p.percentage,
                    "progress": p.progress,
                    "device": p.device,
                    "device_id": p.device_id,
                    "section": p.section,
                    "sentence": p.sentence,
                    "position_at": p.position_at,
                }))
            })
        }
        "mark_pushed" => {
            let core = open_lib()?;
            let book_id = v.get("book_id").and_then(|x| x.as_str()).unwrap_or("").into();
            let document = v.get("document").and_then(|x| x.as_str()).unwrap_or("").into();
            let section = v.get("section").and_then(|x| x.as_u64()).unwrap_or(0) as u32;
            let sentence = v.get("sentence").and_then(|x| x.as_u64()).unwrap_or(0) as u32;
            let ts = v.get("server_timestamp").and_then(|x| x.as_i64()).unwrap_or(0);
            core.kosync_mark_pushed(book_id, document, section, sentence, ts).map_err(err)?;
            serde_json::json!({ "ok": true })
        }
        "apply_pull" => {
            let core = open_lib()?;
            let book_id = v.get("book_id").and_then(|x| x.as_str()).unwrap_or("").into();
            let body = v.get("body").and_then(|x| x.as_str()).unwrap_or("").to_string();
            let Some(remote) = yuyue_core::kosync_parse_progress_response(body).map_err(err)? else {
                return serde_json::to_writer(std::io::stdout(), &serde_json::json!({ "status": "empty" }))
                    .map_err(|e| e.to_string());
            };
            let outcome = core.kosync_apply_pull(book_id, remote).map_err(err)?;
            let status = match outcome.status {
                yuyue_core::KosyncPullStatus::Applied => "applied",
                yuyue_core::KosyncPullStatus::Unchanged => "unchanged",
                yuyue_core::KosyncPullStatus::IgnoredSelf => "ignored_self",
            };
            serde_json::json!({
                "status": status,
                "section": outcome.section,
                "sentence": outcome.sentence,
                "fraction": outcome.fraction,
                "device_name": outcome.device_name,
                "timestamp": outcome.timestamp,
            })
        }
        "latest_progress" => {
            let core = open_lib()?;
            let book_id = v.get("book_id").and_then(|x| x.as_str()).unwrap_or("").into();
            let p = core.latest_progress(book_id).map_err(err)?;
            serde_json::json!({
                "progress": p.map(|p| serde_json::json!({
                    "section": p.position.section,
                    "sentence": p.position.sentence,
                    "fraction": p.fraction,
                    "device": p.device,
                    "device_name": p.device_name,
                    "this_device": p.this_device,
                    "at": p.at,
                }))
            })
        }
        "infer_opds" => {
            let opds_url = v.get("opds_url").and_then(|x| x.as_str()).unwrap_or("").into();
            serde_json::json!({ "server_url": yuyue_core::kosync_infer_server_from_opds(opds_url) })
        }
        other => return Err(format!("unknown kosync-tool op: {other}")),
    };
    serde_json::to_writer(std::io::stdout(), &out).map_err(|e| e.to_string())?;
    Ok(())
}
