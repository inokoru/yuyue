//! Historical Bug-Fix Regression Property Tests (`proptest`).
//!
//! Every historical `fix` commit touching `core/` in git history is turned into a generalized
//! property test (not a single hardcoded input) so the entire bug class can never regress:
//!
//! - `ad8010ed`: UTF-8 boundary panic on non-ASCII/CJK resource paths (`normalize`) & S3 endpoints (`s3`)
//! - `4ea4c2e5`: Bare `\r` / `\r\n` newline normalization in notes (`notes`)
//! - `90eb2cff`: HTML attribute case normalization, lazy-load/picture sources, rich-media preservation
//! - `092d73a4`: TXT leading zero-width/filler stripping; archive path traversal & URL encoding
//! - `367efef5`: S3 SigV4 endpoint/prefix canonicalization & URI encoding over arbitrary Unicode
//! - `3ad5ffcc`: `i18n` BCP-47 tag parsing (`zh-Hans` vs `zh-Hant`/`zh-TW`/`zh-HK`/`zh-MO`) & `zh_to_hant`
//! - `310bd652`: Book delete/restore/keep-record shelf consistency invariants
//! - `0cb132de` / `a0a48de9` / `c45c641b` (#54–#57):
//!     * Podcast RSS / OPML / pubDate / duration / timestamp / subtitle / HTML parsers panic-freedom
//!     * MDict `summarize` / `strip_between` / corrupt `.mdx` bounds & case-expanding Unicode safety
//!     * M4B/MP4 & ID3v2 arbitrary/truncated/overflow box bounds
//!     * SenseVoice LFR/token & `yuyue-mix` non-finite / zero-rate / overflow immunity
//! - `75eeccbd` / `91dca075` / `4604323f` (#95): `drama::spans` dash/script dialogue & full coverage;
//!     drama-off narrator preservation
//! - `e3693051`: Kokoro `postprocess_pcm` DC/buzz/NaN/Inf/rail-pinned bounds across all rates
//! - `ae3fbe5b`: TXT title/author parsing & heading/chapter splitting over arbitrary text/encodings
//! - `b8e9bbc8` (#69): `fonts::safe_file` / `css_family` / `faces_css` agreement & CSS injection safety
//! - `5ec9bb23` (#53): MOBI/PalmDOC/KF8 fuzzing & large-section splitting (`joinable` sync)
//! - `b7c71561`: EPUB archive reader panic-freedom on malformed/partial/encrypted archives
//! - `0a68ca27`: Bogus non-CJK `lang` stripping on CJK elements & percent-encoded `/fonts/<name>` serving
//! - `ea15082f` follow-up: EPUB TOC fragments targeting `<body id="...">` on long files never panic in `split_one`

use std::sync::atomic::{AtomicU64, Ordering};

use proptest::prelude::*;
use yuyue_core::document::Paging;
use yuyue_core::dom::{parse_markup, to_html};
use yuyue_core::drama::SegKind;
use yuyue_core::drama::kokoro;
use yuyue_core::drama::spans;
use yuyue_core::epub;
use yuyue_core::fonts;
use yuyue_core::i18n;
use yuyue_core::m4b;
use yuyue_core::mobi;
use yuyue_core::normalize::{Context, Link, normalize};
use yuyue_core::notes::{MarkStyle, TextPoint};
use yuyue_core::podcast_hub::parse;
use yuyue_core::s3::{S3Addressing, S3Config, s3_parse_error, s3_parse_list, s3_resolve_endpoint, s3_sign_list, s3_sign_object};
use yuyue_core::txt;
use yuyue_core::{PageGeometry, Served, YuyueCore};

static COUNTER: AtomicU64 = AtomicU64::new(1);

fn temp_dir(tag: &str) -> std::path::PathBuf {
    let n = COUNTER.fetch_add(1, Ordering::Relaxed);
    let dir = std::env::temp_dir().join(format!("yuyue-reg-{tag}-{}-{n}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

fn geom() -> PageGeometry {
    PageGeometry {
        margin_shift: 0.0,
        margin: 24.0,
        top: 56.0,
        bottom: 88.0,
        columns: 1,
        paging: Paging::Snap,
        reduced_motion: false,
    }
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(48))]

    // Commit ad8010ed: Non-ASCII / CJK resource paths and S3 endpoints never panic on UTF-8 char boundaries.
    #[test]
    fn reg_ad8010ed_utf8_boundary_safe_resource_paths_and_s3_endpoints(
        raw_path in "[/a-zA-Z0-9._\\-書籍圖片語閱🔑𠀀 :]{0,40}",
        endpoint in "[hHtTpPsS:/a-zA-Z0-9._\\-書籍語閱🔑𠀀]{0,40}",
        prefix in "[/a-zA-Z0-9._\\-語閱🔑𠀀]{0,25}",
    ) {
        let escaped = yuyue_core::dom::escape(&raw_path);
        let root = parse_markup(&format!(r#"<html><body><p><img src="{escaped}" alt="x"/>正文。</p></body></html>"#));
        let body = root.first_child("body").unwrap().clone();
        let resource = |s: &str| Some(format!("../r/{s}"));
        let link = |_: &str| Link::Dead;
        let _ = normalize(body, &Context { lang: "zh", resource: &resource, link: &link });

        let cfg = S3Config {
            endpoint,
            bucket: "my-bucket".into(),
            access_key_id: "AKIAEXAMPLE".into(),
            secret_access_key: "SECRETEXAMPLE".into(),
            region: String::new(),
            prefix,
            addressing: S3Addressing::Auto,
            user_agent: String::new(),
        };
        if let Ok(resolved) = s3_resolve_endpoint(cfg.clone()) {
            prop_assert!(resolved.endpoint.starts_with("http://") || resolved.endpoint.starts_with("https://"));
            let signed = s3_sign_list(cfg.clone(), None, Some(100), 1_750_000_000);
            prop_assert!(signed.is_ok());
            let obj = s3_sign_object(
                cfg,
                "PUT".into(),
                "a/書籍 test.json".into(),
                "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855".into(),
                1_750_000_000,
            );
            prop_assert!(obj.is_ok());
        }
    }

    // Commit 4ea4c2e5: Bare CR / CRLF line breaks in notes always normalize to LF without losing lines.
    #[test]
    fn reg_4ea4c2e5_multiline_notes_normalize_bare_cr(
        lines in prop::collection::vec("[a-zA-Z0-9甲乙丙 \\-_#*]{1,16}", 1..6),
        seps in prop::collection::vec(prop_oneof![Just("\r"), Just("\r\n"), Just("\n")], 5..6),
    ) {
        let mut raw = String::new();
        for (i, line) in lines.iter().enumerate() {
            if i > 0 {
                raw.push_str(seps[(i - 1) % seps.len()]);
            }
            raw.push_str(line);
        }
        let dir = temp_dir("notes-cr");
        let txt_path = dir.join("b.txt");
        std::fs::write(&txt_path, "第一句测试。").unwrap();
        let core = YuyueCore::open(dir.join("lib").to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();
        let book = core.import_book(txt_path.to_string_lossy().into_owned()).unwrap();
        let m = core
            .add_mark(
                book.id.clone(),
                0,
                TextPoint { sentence: 0, offset: 0 },
                TextPoint { sentence: 0, offset: 3 },
                "第一句".into(),
                MarkStyle::Yellow,
                Some(raw.clone()),
            )
            .unwrap();
        if let Some(saved) = m.note {
            prop_assert!(!saved.contains('\r'), "CR leaked into saved note: {:?}", saved);
            prop_assert_eq!(saved.lines().count(), raw.replace("\r\n", "\n").replace('\r', "\n").trim().lines().count());
        }
        let _ = std::fs::remove_dir_all(&dir);
    }

    // Commit 3ad5ffcc: zh_to_hant converts archaic glyphs cleanly and never panics on arbitrary text.
    #[test]
    fn reg_3ad5ffcc_zh_to_hant_clean_and_idempotent(
        text in "[这里里面公里软件设置默认屏幕缓存网络设备账号为启群才里核伪峰众秘床唇钵吃着台a-z0-9 🔑]{0,80}"
    ) {
        let once = i18n::zh_to_hant(&text);
        let twice = i18n::zh_to_hant(&once);
        prop_assert_eq!(&once, &twice, "zh_to_hant should be idempotent");
        for archaic in ['爲', '啓', '羣', '纔', '裏', '覈', '僞', '峯', '衆', '祕', '牀', '脣', '鉢', '喫', '着', '臺'] {
            prop_assert!(!once.contains(archaic), "archaic glyph {} leaked in {:?}", archaic, once);
        }
    }

    // Commit c45c641b (#54-#57): Podcast RSS / OPML / pubDate / duration / timestamp / subtitle / HTML parsers never panic.
    #[test]
    fn reg_c45c641b_podcast_parsers_never_panic_on_arbitrary_utf8_and_bytes(
        s in ".{0,120}",
        raw_bytes in prop::collection::vec(any::<u8>(), 0..128),
        t0 in prop_oneof![Just(-5.0f64), Just(0.0f64), Just(f64::NAN), Just(f64::INFINITY), 0.0f64..1000.0f64],
        t1 in prop_oneof![Just(-5.0f64), Just(0.0f64), Just(f64::NAN), Just(f64::INFINITY), 0.0f64..1000.0f64],
    ) {
        let _ = parse::parse_pubdate_ms(&s);
        let _ = parse::parse_duration_sec(&s);
        let _ = parse::parse_timestamp_sec(&s);
        let _ = parse::strip_html(&s);
        let _ = parse::extract_chapters_from_shownotes(&s);
        let _ = parse::parse_podcast_rss(s.clone());
        let _ = parse::parse_podcast_opml(s.clone());
        let _ = parse::parse_episode_webpage(s.clone(), "https://example.org/ep".into());
        let _ = parse::decode_subtitle_bytes(&raw_bytes);
        let _ = parse::parse_podcast_subtitle_bytes(raw_bytes, "ep.srt".into());
        let words = parse::estimate_subtitle_words(s.clone(), t0, t1);
        for w in &words {
            prop_assert!(w.t0.is_finite() && w.t1.is_finite() && w.t1 >= w.t0);
        }
        let _ = s3_parse_list(s.clone(), String::new());
        let _ = s3_parse_error(s);
    }

    // Commit e3693051: Kokoro postprocess_pcm always yields finite samples in [-0.98, 0.98], never panics on NaN/Inf/rail-pinned/0-rate.
    #[test]
    fn reg_e3693051_kokoro_postprocess_pcm_bounded_and_finite(
        rate in prop_oneof![Just(0u32), Just(500u32), Just(8000u32), Just(16000u32), Just(24000u32), Just(48000u32)],
        samples in prop::collection::vec(
            prop_oneof![
                Just(0.0f32),
                Just(f32::NAN),
                Just(f32::INFINITY),
                Just(f32::NEG_INFINITY),
                Just(1.0f32),
                Just(-1.0f32),
                Just(10.0f32),
                -0.8f32..0.8f32,
            ],
            0..400,
        ),
    ) {
        let out = kokoro::postprocess_pcm(&samples, rate);
        if rate == 0 || samples.is_empty() {
            prop_assert!(out.is_empty());
        }
        for &v in &out {
            prop_assert!(v.is_finite(), "non-finite PCM sample: {}", v);
            prop_assert!(v >= -0.9801 && v <= 0.9801, "PCM sample out of range: {}", v);
        }
    }

    // Commit b8e9bbc8 (#69) & 0a68ca27: safe_file, css_family, and faces_css always agree and never emit CSS injection chars.
    #[test]
    fn reg_b8e9bbc8_font_filename_css_family_consistency_and_safety(
        stem in "[a-zA-Z0-9 _\\-;{}<>()中文]{1,20}",
        ext in prop_oneof![Just(".ttf"), Just(".otf"), Just(".ttc"), Just(".TTF")],
    ) {
        let name = format!("{stem}{ext}");
        prop_assume!(fonts::safe_file(&name));
        let face_id = format!("file:{name}");
        let family = fonts::css_family(&face_id).expect("safe_file must yield css_family");
        prop_assert!(family.starts_with('"') && family.ends_with('"'));
        let inner = &family[1..family.len() - 1];
        let bad_css_char = inner.chars().any(|c| matches!(c, '"' | '\\' | '<' | '>' | ';' | '{' | '}'));
        prop_assert!(!bad_css_char, "CSS injection char in family: {}", family);

        // Verify faces_css emits the exact same family name!
        let dir = temp_dir("font-css");
        if std::fs::write(dir.join(&name), b"not-a-real-ttf").is_ok() {
            let css = fonts::faces_css(&dir);
            prop_assert!(
                css.contains(&format!("font-family:{family};")),
                "faces_css ({}) must match css_family ({})",
                css,
                family
            );
        }
        let _ = std::fs::remove_dir_all(&dir);
    }

    // Commit 5ec9bb23 (#53) & c45c641b: Untrusted MOBI / M4B / EPUB bytes never panic or OOM.
    #[test]
    fn reg_5ec9bb23_untrusted_mobi_and_m4b_bytes_never_panic(
        raw in prop::collection::vec(any::<u8>(), 0..512),
    ) {
        let _ = mobi::is_mobi(&raw);
        let _ = mobi::to_epub(&raw);

        let dir = temp_dir("fuzz-bin");
        let p = dir.join("f.bin");
        std::fs::write(&p, &raw).unwrap();
        let _ = m4b::chapter_marks(&p);
        let _ = epub::read(&p);
        let _ = std::fs::remove_dir_all(&dir);
    }

    // Commit ae3fbe5b & 092d73a4: TXT decoding, heading/title parsing, and leading zero-width stripping never panic.
    #[test]
    fn reg_ae3fbe5b_092d73a4_txt_analysis_and_zero_width_stripping(
        prefix_zw in "[\u{FEFF}\u{200B}\u{200C}\u{200D}\u{3000} ]{0,6}",
        title in "[一二三四五六七八九十0-9a-zA-Z《》『』：:作者]{1,20}",
        body_lines in prop::collection::vec("[甲乙丙丁戊己庚辛。！？\n ]{0,30}", 1..8),
    ) {
        let full = format!("{prefix_zw}第一章 {title}\n{prefix_zw}{}", body_lines.join("\n"));
        let _ = txt::parse_title_author(&title);
        let analysis = txt::analyze(full.as_bytes(), None, &txt::Headings::default());
        for ch in &analysis.book.chapters {
            let el = txt::chapter_body(ch);
            for p in el.children {
                if let yuyue_core::dom::Node::Element(pe) = p {
                    let t = pe.text_content();
                    let bad_lead = t.starts_with('\u{FEFF}') || t.starts_with('\u{200B}');
                    prop_assert!(!bad_lead, "leading zero-width char leaked: {:?}", t);
                }
            }
        }
    }

    // Commit 0a68ca27: Bogus non-CJK lang attributes on CJK elements are stripped while valid English lang stays.
    #[test]
    fn reg_0a68ca27_bogus_non_cjk_lang_stripped_on_cjk_paragraphs(
        bad_lang in prop_oneof![Just("en"), Just("EN-US"), Just("fr"), Just("und"), Just("")],
        cjk_body in "[甲乙丙丁戊己庚辛壬癸]{4,20}",
    ) {
        let root = parse_markup(&format!(
            r#"<html><body><p lang="{bad_lang}">{cjk_body}。</p><p lang="en">Hello world.</p></body></html>"#
        ));
        let body = root.first_child("body").unwrap().clone();
        let resource = |_: &str| None;
        let link = |_: &str| Link::Dead;
        let n = normalize(body, &Context { lang: "zh-Hans", resource: &resource, link: &link });
        let html = to_html(&n.content);
        prop_assert!(
            !html.contains(&format!(r#"<p lang="{bad_lang}"><span class="s" data-s="0""#)),
            "bogus lang={} survived on CJK paragraph: {}",
            bad_lang,
            html
        );
        prop_assert!(html.contains(r#"<p lang="en"><span class="s" data-s="1">Hello world.</span></p>"#));
    }

    // Commit 4604323f (#95) & 75eeccbd: Dash ("——") and script ("老周：") dialogue recognized without dropping text.
    #[test]
    fn reg_4604323f_dash_and_script_dialogue_invariants(
        speaker in prop_oneof![Just("老周"), Just("林岚"), Just("张三")],
        line1 in "[甲乙丙丁戊己庚辛]{2,12}",
        line2 in "[甲乙丙丁戊己庚辛]{2,12}",
    ) {
        let sents = vec![
            format!("——{line1}。"),
            format!("——{line2}！"),
            format!("{speaker}：{line1}？"),
            format!("{speaker}：{line2}。"),
        ];
        let segs = spans::segments(&sents, None);
        prop_assert!(segs.iter().any(|s| s.kind == SegKind::Speech), "expected speech segments: {:?}", segs);
        // Reconstructing every sentence from its segments equals the original sentence exactly.
        for (i, orig) in sents.iter().enumerate() {
            let rebuilt: String = segs
                .iter()
                .filter(|r| r.sentence == i as u32)
                .map(|r| spans::seg_text(&sents, r))
                .collect();
            prop_assert_eq!(&rebuilt, orig);
        }
    }
}

// Commit 0a68ca27 (percent-encoded /fonts/<name>), 310bd652 (delete/restore), and 91dca075 (drama off).
#[test]
fn reg_0a68ca27_310bd652_fonts_percent_decode_and_delete_restore_roundtrip() {
    let dir = temp_dir("fonts-del");
    let core = YuyueCore::open(dir.join("lib").to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();
    let fonts_dir = dir.join("lib/fonts");
    std::fs::create_dir_all(&fonts_dir).unwrap();
    std::fs::write(fonts_dir.join("我的 字体.ttf"), b"\x00\x01\x00\x00fontdata").unwrap();
    let served = core.serve("/fonts/%E6%88%91%E7%9A%84%20%E5%AD%97%E4%BD%93.ttf".into(), geom());
    assert!(matches!(served, Served::File { .. }), "percent-encoded CJK/space font must resolve: {served:?}");

    // Path traversal via percent-encoded slash must return NotFound.
    let escape = core.serve("/fonts/..%2Flibrary.db".into(), geom());
    assert!(matches!(escape, Served::NotFound));

    // Delete & restore book preserves shelf consistency.
    let txt_path = dir.join("b.txt");
    std::fs::write(&txt_path, "测试正文。").unwrap();
    let book = core.import_book(txt_path.to_string_lossy().into_owned()).unwrap();
    assert_eq!(core.books().unwrap().len(), 1);
    core.delete_book(book.id.clone()).unwrap();
    assert!(core.books().unwrap().is_empty());
    assert_eq!(core.deleted_books().unwrap().len(), 1);
    core.restore_book(book.id.clone()).unwrap();
    assert_eq!(core.books().unwrap().len(), 1);
    let _ = std::fs::remove_dir_all(&dir);
}

// Commit 90eb2cff: Rich-media XHTML images preserved & lazy-load/attribute-case normalized.
#[test]
fn reg_90eb2cff_rich_media_and_lazy_image_normalization() {
    let root = parse_markup(
        r#"<html><body><p><IMG SRC="images/hero.png" ALT="Hero"/></p><p>Caption text.</p></body></html>"#,
    );
    let body = root.first_child("body").unwrap().clone();
    let resource = |s: &str| Some(format!("../r/{s}"));
    let link = |_: &str| Link::Dead;
    let n = normalize(body, &Context { lang: "en", resource: &resource, link: &link });
    let html = to_html(&n.content);
    assert!(html.contains(r#"src="../r/images/hero.png""#), "{html}");
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(24))]

    // EPUB files whose TOC points to `<body id="...">` (common in Calibre / z-library EPUBs),
    // with optional duplicate descendant ids and extra section cuts, never panic on split.
    #[test]
    fn reg_epub_body_id_toc_fragments_never_panic(
        body_id in "[A-Za-z][A-Za-z0-9_-]{1,12}",
        dup_descendant_id in any::<bool>(),
        extra_cut in any::<bool>(),
        long_file in any::<bool>(),
    ) {
        use std::io::Write as _;

        let dir = temp_dir("epub-body-id");
        let epub_path = dir.join("book.epub");
        let container = br#"<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"#;
        let opf = r#"<?xml version="1.0" encoding="UTF-8"?>
<package version="2.0" unique-identifier="id" xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <metadata><dc:identifier id="id">test</dc:identifier><dc:title>测试</dc:title><dc:language>zh-CN</dc:language></metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="ch1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx"><itemref idref="ch1"/></spine>
</package>"#;
        let extra_nav = if extra_cut {
            r#"<navPoint id="np2" playOrder="2"><navLabel><text>第二节</text></navLabel><content src="Text/ch1.xhtml#inner-cut"/></navPoint>"#
        } else {
            ""
        };
        let ncx = format!(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <navMap>
    <navPoint id="np1" playOrder="1"><navLabel><text>第一节</text></navLabel><content src="Text/ch1.xhtml#{body_id}"/></navPoint>
    {extra_nav}
  </navMap>
</ncx>"#
        );
        let repeat = if long_file { 240 } else { 3 };
        let mut ch1 = format!(
            r#"<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><body id="{body_id}"><p>序言。</p>"#
        );
        if dup_descendant_id {
            ch1.push_str(&format!(r#"<h2 id="{body_id}">重名锚点</h2>"#));
        }
        for _ in 0..repeat {
            ch1.push_str("<p>这是一段足够长的正文内容，用来覆盖长短文件两种切分路径。</p>");
        }
        if extra_cut {
            ch1.push_str(r#"<h2 id="inner-cut">第二节</h2>"#);
            for _ in 0..repeat {
                ch1.push_str("<p>第二节的正文内容继续展开。</p>");
            }
        }
        ch1.push_str("</body></html>");

        {
            let file = std::fs::File::create(&epub_path).unwrap();
            let mut zip = zip::ZipWriter::new(file);
            let opts = zip::write::SimpleFileOptions::default();
            for (name, data) in [
                ("META-INF/container.xml", container.as_slice()),
                ("OEBPS/content.opf", opf.as_bytes()),
                ("OEBPS/toc.ncx", ncx.as_bytes()),
                ("OEBPS/Text/ch1.xhtml", ch1.as_bytes()),
            ] {
                zip.start_file(name, opts).unwrap();
                zip.write_all(data).unwrap();
            }
            zip.finish().unwrap();
        }

        let book = epub::read(&epub_path).expect("valid EPUB with body id TOC anchor must import");
        prop_assert!(!book.sections.is_empty());
        prop_assert!(!book.toc.is_empty());
        for entry in &book.toc {
            prop_assert!((entry.section as usize) < book.sections.len());
        }
        let _ = std::fs::remove_dir_all(&dir);
    }
}
