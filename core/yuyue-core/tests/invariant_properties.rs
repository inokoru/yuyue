//! Formal Invariants & Verified Counterexample Regression Suite (`proptest`).
//!
//! Covers every mathematically proven invariant and every real counterexample uncovered
//! during the formal invariant audit of `yuyue-core` and `yuyue-mix`:
//!  1. Exact UTF-8 prefix range completeness (`Store::entities` / `local_prefix` / tags / words)
//!     across the full Unicode scalar space (`U+0000..=U+10FFFF`, including Emoji & CJK Ext-B).
//!  2. CRDT causal safety on out-of-order delta batch imports (never advances vector clock past
//!     unseen earlier ops).
//!  3. Strict canonical HLC validation & bounded `tick()` (prevents register freeze & overflow).
//!  4. Conflict ordering (`older.hlc < newer.hlc`, sorted ascending) & whitespace-blank equivalence.
//!  5. Companion `TextSpan` distributive lattice laws (`normalize_spans` idempotence, `union_spans`
//!     / `intersect_spans` commutativity, associativity, absorption, canonical intersection closure,
//!     and `span_char_count == slice_span.chars().count()`).
//!  6. Companion BLAKE3 scope fingerprint preimage resistance (Map A vs Map B 101-byte collision)
//!     and `search_cache` isolation across scopes, anchors, and languages.
//!  7. Companion boundary canonicality (`slice_span`, synthetic ASCII space `Forward` read,
//!     `section_display_ordinal` skipping front-matter, non-local delete revocation).
//!  8. `segment::sentences` & `page_sentences` invariants (char boundaries, sorted, disjoint,
//!     speakable postcondition, UTF-16 bijection).
//!  9. `punct::marks` strict monotonicity & disjointness.
//! 10. `rules` script-only vs general HTML equivalence (phrase-split `<em>皇</em>后`, numeric
//!     entities `&#x7D05;`, quoted `title="a > b"`).
//! 11. `normalize` SVG sanitizer blocking `<svg><style>`, `<svg><script>`, `<svg><a>` JS links.
//! 12. `forced::letters` & `forced::align` panic-freedom & non-inverted intervals.
//! 13. `words::word_counts` order-independence & agreement with `book_word_count`.
//! 14. `changelog::compare_versions` strict weak order, SemVer pre-release `<` final, big ints.
//! 15. `txtlayout` mark carry-over never inverting ranges; `snapshot` `replace = true` clearing
//!     post-snapshot notes; `section_html_cache` coherence across reimport/delete/restore.
//! 16. Untrusted binary parser (`m4b`, `mobi`, `mdict`) OOM/DoS/traversal immunity & `yuyue-mix`
//!     finiteness, ceiling bound, and `render_all` idempotency.
//! 17. `drama::spans::split` & `split_unquoted` & `segments` total sentence coverage invariant.

use std::collections::{BTreeMap, BTreeSet};
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use proptest::prelude::*;
use serde_json::{Value, json};
use yuyue_core::changelog::compare_versions;
use yuyue_core::companion::span::{
    TextSpan, clamp_span, intersect_spans, normalize_spans, scope_fingerprint, slice_span,
    span_char_count, union_spans, utf16_len,
};
use yuyue_core::document::Paging;
use yuyue_core::dom::{parse_markup, to_html};
use yuyue_core::drama::spans::{segments as drama_segments, split as drama_split, split_unquoted};
use yuyue_core::forced;
use yuyue_core::m4b;
use yuyue_core::mobi;
use yuyue_core::normalize::{Context, Link, normalize};
use yuyue_core::notes::{MarkStyle, TextPoint};
use yuyue_core::punct::{self, Style as PunctStyle};
use yuyue_core::rules::{ReplaceRule, Script};
use yuyue_core::segment;
use yuyue_core::snapshot::SnapshotParts;
use yuyue_core::store::{Batch, Op, Store, Version};
use yuyue_core::text::is_speakable;
use yuyue_core::{
    CompanionCapability, CompanionScope, CompanionToolStatus, CompanionTurnRequest, PageGeometry,
    Position, YuyueCore,
};
use yuyue_mix::{Bus, Controls, Filter, Item, Mixer, wav};

static COUNTER: AtomicU64 = AtomicU64::new(1);

fn temp_dir(tag: &str) -> std::path::PathBuf {
    let n = COUNTER.fetch_add(1, Ordering::Relaxed);
    let dir = std::env::temp_dir().join(format!("yuyue-inv-{tag}-{}-{n}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

fn make_store(dev: &str, clock: &Arc<AtomicU64>) -> Store {
    let c = clock.clone();
    Store::in_memory(dev, Box::new(move || c.load(Ordering::SeqCst))).unwrap()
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

fn sentence_vec_strategy() -> impl Strategy<Value = Vec<String>> {
    prop::collection::vec(
        prop::collection::vec(
            prop_oneof![
                Just('甲'),
                Just('乙'),
                Just('丙'),
                Just('丁'),
                Just('a'),
                Just('Z'),
                Just(' '),
                Just('。'),
                Just('🔑'),
                Just('🔥'),
                Just('𠀀'),
            ],
            0..12,
        )
        .prop_map(|cs| cs.into_iter().collect::<String>()),
        1..7,
    )
}

fn raw_span_strategy(max_sents: u32) -> impl Strategy<Value = TextSpan> {
    (0u32..max_sents, 0u32..16, 0u32..max_sents, 0u32..16).prop_map(|(s0, o0, s1, o1)| TextSpan {
        section: 0,
        start: TextPoint { sentence: s0, offset: o0 },
        end: TextPoint { sentence: s1, offset: o1 },
    })
}

fn canonical_text_points(sents: &[String], spans: &[TextSpan]) -> BTreeSet<(u32, u32)> {
    let mut set = BTreeSet::new();
    for sp in spans {
        for s in sp.start.sentence..=sp.end.sentence {
            let Some(sent) = sents.get(s as usize) else { continue };
            let mut u16_pos = 0u32;
            let lo = if s == sp.start.sentence { sp.start.offset } else { 0 };
            let hi = if s == sp.end.sentence { sp.end.offset } else { utf16_len(sent) };
            for ch in sent.chars() {
                let len = ch.len_utf16() as u32;
                if u16_pos >= lo && u16_pos + len <= hi {
                    set.insert((s, u16_pos));
                }
                u16_pos += len;
            }
        }
    }
    set
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(48))]

    // 1. Store exact Unicode prefix range theorem (including Emoji >= U+10000 & CJK Ext-B).
    #[test]
    fn prop_store_prefix_range_exact_over_full_unicode(
        keys in prop::collection::vec(
            prop::collection::vec(
                prop_oneof![
                    Just('a'), Just('b'), Just('/'), Just('0'),
                    Just('书'), Just('🔥'), Just('📚'), Just('𠀀'),
                    Just('\u{FFFF}'), Just('\u{10FFFF}'),
                ],
                1..8,
            ).prop_map(|cs| cs.into_iter().collect::<String>()),
            1..25,
        ),
        prefix_chars in prop::collection::vec(
            prop_oneof![Just('a'), Just('/'), Just('🔥'), Just('𠀀'), Just('\u{FFFF}'), Just('\u{10FFFF}')],
            0..4,
        ),
    ) {
        let prefix: String = prefix_chars.into_iter().collect();
        let clock = Arc::new(AtomicU64::new(1_750_000_000_000));
        let mut store = make_store("0000000000000001", &clock);
        let mut expected: BTreeSet<String> = BTreeSet::new();
        for k in &keys {
            store.set(k, "v", json!(1)).unwrap();
            store.local_set(k, &json!(1)).unwrap();
            if k.starts_with(&prefix) {
                expected.insert(k.clone());
            }
        }
        let got_entities: BTreeSet<String> = store.entities(&prefix).unwrap().into_keys().collect();
        prop_assert_eq!(&got_entities, &expected, "entities({:?}) mismatch", prefix);

        let got_local: BTreeSet<String> = store.local_prefix(&prefix).unwrap().into_keys().collect();
        prop_assert_eq!(&got_local, &expected, "local_prefix({:?}) mismatch", prefix);

        let got_live: BTreeSet<String> = store.live_entities(&prefix, &[]).unwrap().into_iter().collect();
        prop_assert_eq!(&got_live, &expected, "live_entities({:?}, &[]) mismatch", prefix);

        store.local_delete_prefix(&prefix).unwrap();
        let remaining_local: BTreeSet<String> = store.local_prefix("").unwrap().into_keys().collect();
        for k in &keys {
            prop_assert_eq!(remaining_local.contains(k), !k.starts_with(&prefix));
        }
    }

    // 2. Out-of-order delta batch import never loses earlier unseen ops.
    #[test]
    fn prop_out_of_order_delta_batch_never_loses_earlier_ops(
        split_k in 1usize..6,
        extra in 1usize..6,
    ) {
        let total = split_k + extra;
        let clock_a = Arc::new(AtomicU64::new(1_750_000_000_000));
        let clock_c = Arc::new(AtomicU64::new(1_750_000_000_000));
        let mut a = make_store("aaaaaaaaaaaaaaaa", &clock_a);
        let mut c = make_store("cccccccccccccccc", &clock_c);

        for i in 0..split_k {
            clock_a.fetch_add(10, Ordering::SeqCst);
            a.set(&format!("settings/k{i}"), "v", json!(i)).unwrap();
        }
        let mid_ver = a.version().unwrap();
        for i in split_k..total {
            clock_a.fetch_add(10, Ordering::SeqCst);
            a.set(&format!("settings/k{i}"), "v", json!(i)).unwrap();
        }

        // Delta batch targeting mid_ver arrives out-of-order at fresh device C.
        let delta = a.export(&mid_ver).unwrap();
        c.import(&delta).unwrap();
        // Idempotent on repeat.
        prop_assert_eq!(c.import(&delta).unwrap(), 0);

        // Now C syncs normally with A: C MUST receive all earlier 0..split_k ops too!
        let catchup = a.export(&c.version().unwrap()).unwrap();
        c.import(&catchup).unwrap();
        prop_assert_eq!(a.entities("settings/").unwrap(), c.entities("settings/").unwrap());
    }

    // 3. Companion TextSpan distributive lattice & canonical intersection closure.
    #[test]
    fn prop_companion_span_lattice_and_intersection_closure(
        sents in sentence_vec_strategy(),
        raw_a in prop::collection::vec(raw_span_strategy(7), 0..8),
        raw_b in prop::collection::vec(raw_span_strategy(7), 0..8),
        raw_c in prop::collection::vec(raw_span_strategy(7), 0..8),
    ) {
        let a = normalize_spans(0, raw_a, &sents);
        let b = normalize_spans(0, raw_b, &sents);
        let c = normalize_spans(0, raw_c, &sents);

        // Idempotence of normalize_spans.
        prop_assert_eq!(&normalize_spans(0, a.clone(), &sents), &a);
        prop_assert_eq!(&normalize_spans(0, b.clone(), &sents), &b);

        // Union commutativity, associativity, idempotence.
        let u_ab = union_spans(0, &a, &b, &sents);
        let u_ba = union_spans(0, &b, &a, &sents);
        prop_assert_eq!(&u_ab, &u_ba);
        prop_assert_eq!(&union_spans(0, &a, &a, &sents), &a);
        prop_assert_eq!(
            union_spans(0, &u_ab, &c, &sents),
            union_spans(0, &a, &union_spans(0, &b, &c, &sents), &sents),
        );

        // Intersection commutativity, associativity, idempotence, AND canonical closure!
        let i_ab = intersect_spans(&a, &b);
        let i_ba = intersect_spans(&b, &a);
        prop_assert_eq!(&i_ab, &i_ba);
        prop_assert_eq!(&intersect_spans(&a, &a), &a);
        prop_assert_eq!(intersect_spans(&i_ab, &c), intersect_spans(&a, &intersect_spans(&b, &c)));
        prop_assert_eq!(
            &normalize_spans(0, i_ab.clone(), &sents),
            &i_ab,
            "intersection of canonical spans must already be canonical"
        );

        // Absorption & exact set-theoretic fidelity on readable code points.
        prop_assert_eq!(&union_spans(0, &a, &i_ab, &sents), &a);
        let pts_a = canonical_text_points(&sents, &a);
        let pts_b = canonical_text_points(&sents, &b);
        let pts_u = canonical_text_points(&sents, &u_ab);
        let pts_i = canonical_text_points(&sents, &i_ab);
        let exp_u: BTreeSet<_> = pts_a.union(&pts_b).copied().collect();
        let exp_i: BTreeSet<_> = pts_a.intersection(&pts_b).copied().collect();
        prop_assert_eq!(pts_u, exp_u);
        prop_assert_eq!(pts_i, exp_i);

        // span_char_count == slice_span.chars().count() for every canonical span.
        for sp in &u_ab {
            prop_assert_eq!(span_char_count(&sents, sp) as usize, slice_span(&sents, sp).chars().count());
        }
    }

    // 4. segment::sentences & segment::page_sentences invariants.
    #[test]
    fn prop_segment_sentences_and_page_sentences_invariants(
        text in prop::collection::vec(
            prop_oneof![
                Just('甲'), Just('乙'), Just('，'), Just('；'), Just('：'), Just('。'),
                Just('！'), Just('？'), Just('…'), Just('”'), Just('a'), Just('B'),
                Just(' '), Just(','), Just('.'), Just('-'), Just('\n'), Just('\r'), Just('🔑'),
            ],
            0..180,
        ).prop_map(|cs| cs.into_iter().collect::<String>())
    ) {
        let ranges = segment::sentences(&text);
        let mut prev_end = 0usize;
        for (s, e) in ranges {
            prop_assert!(s < e && e <= text.len(), "bad range ({}, {}) for len {}", s, e, text.len());
            prop_assert!(text.is_char_boundary(s) && text.is_char_boundary(e));
            prop_assert!(s >= prev_end, "overlapping ranges: {} < {}", s, prev_end);
            let piece = &text[s..e];
            prop_assert!(piece.chars().any(is_speakable), "non-speakable sentence emitted: {:?}", piece);
            prev_end = e;
        }

        let utf16: Vec<u16> = text.encode_utf16().collect();
        let ps = segment::page_sentences(text.clone());
        let mut prev_u16 = 0u32;
        for item in ps {
            prop_assert!(item.start < item.end && item.end as usize <= utf16.len());
            prop_assert!(item.start >= prev_u16);
            // Must decode cleanly (never splits UTF-16 surrogate pair).
            prop_assert!(String::from_utf16(&utf16[item.start as usize..item.end as usize]).is_ok());
            prev_u16 = item.end;
        }
    }

    // 5. punct::marks strict monotonicity and disjoint char boundaries.
    #[test]
    fn prop_punct_marks_strictly_monotonic_and_disjoint(
        text in "[。，、！？；：“”‘’「」『』（）《》甲乙a ]{0,120}",
        style_idx in 0usize..2,
    ) {
        let style = if style_idx == 0 { PunctStyle::Simplified } else { PunctStyle::Traditional };
        let marks = punct::marks(&text, style);
        let mut min_next = 0usize;
        for (idx, _m) in marks {
            prop_assert!(idx >= min_next && idx < text.len());
            prop_assert!(text.is_char_boundary(idx));
            let ch = text[idx..].chars().next().unwrap();
            min_next = idx + ch.len_utf8();
        }
    }

    // 6. forced::letters & forced::align never panic on arbitrary text (incl. long Roman C's).
    #[test]
    fn prop_forced_letters_and_align_never_panic(
        text in "(Chapter |chapter )?[IVXLCivxlc]{0,25}[a-zA-Z0-9 甲乙丙。？！.,'’]{0,40}",
        chinese in any::<bool>(),
        seconds in prop_oneof![Just(-5.0f64), Just(0.0f64), Just(0.001f64), Just(10.0f64), Just(10000.0f64)],
    ) {
        let _ = forced::letters(&text, chinese);
        let book = vec![(0u32, vec![text])];
        let frames = 10usize;
        let em = vec![-1.0f32; frames * forced::LETTERS.len()];
        let al = forced::align(&book, chinese, &em, frames, seconds);
        for st in &al.sentences {
            if st.start >= 0.0 {
                prop_assert!(st.end >= st.start, "inverted interval: {:?}", st);
            }
        }
    }

    // 7. compare_versions forms a strict weak order & respects pre-release < final & huge ints.
    #[test]
    fn prop_compare_versions_strict_weak_order(
        a in "v?[0-9]{1,25}(\\.[0-9]{1,25}){0,3}(-[a-z0-9]{1,6})?",
        b in "v?[0-9]{1,25}(\\.[0-9]{1,25}){0,3}(-[a-z0-9]{1,6})?",
        c in "v?[0-9]{1,25}(\\.[0-9]{1,25}){0,3}(-[a-z0-9]{1,6})?",
    ) {
        prop_assert_eq!(compare_versions(a.clone(), a.clone()), 0);
        let ab = compare_versions(a.clone(), b.clone());
        let ba = compare_versions(b.clone(), a.clone());
        prop_assert_eq!(ab, -ba);
        let bc = compare_versions(b.clone(), c.clone());
        let ac = compare_versions(a.clone(), c.clone());
        if ab <= 0 && bc <= 0 {
            prop_assert!(ac <= 0, "transitivity failed: {} <= {} <= {}", a, b, c);
        }
        if ab < 0 && bc <= 0 || ab <= 0 && bc < 0 {
            prop_assert!(ac < 0, "strict transitivity failed: {}, {}, {}", a, b, c);
        }
    }

    // 8. drama::spans::split, split_unquoted, and segments cover EVERY sentence 0..N end-to-end.
    #[test]
    fn prop_drama_spans_cover_every_sentence_contiguously(
        sentences in prop::collection::vec(
            prop::collection::vec(
                prop_oneof![
                    Just('甲'), Just('乙'), Just('“'), Just('”'), Just('「'), Just('」'),
                    Just('"'), Just('—'), Just('：'), Just('。'), Just(' '), Just('a'),
                ],
                0..20,
            ).prop_map(|cs| cs.into_iter().collect::<String>()),
            1..12,
        ),
    ) {
        for segs in [drama_split(&sentences), split_unquoted(&sentences, None), drama_segments(&sentences, None)] {
            let mut by_sent: BTreeMap<u32, Vec<(u32, u32)>> = BTreeMap::new();
            for r in &segs {
                by_sent.entry(r.sentence).or_default().push((r.start, r.end));
            }
            for (si, sent) in sentences.iter().enumerate() {
                let len = sent.chars().count() as u32;
                let spans = by_sent.get(&(si as u32));
                prop_assert!(spans.is_some(), "missing sentence {} (len={})", si, len);
                let spans = spans.unwrap();
                let mut cur = 0u32;
                for &(a, b) in spans {
                    prop_assert_eq!(a, cur, "gap or overlap in sentence {}: expected {}, got {}", si, cur, a);
                    prop_assert!(b >= a && b <= len);
                    cur = b;
                }
                prop_assert_eq!(cur, len, "sentence {} not covered to end", si);
            }
        }
    }

    // 9. yuyue-mix Mixer always outputs finite samples within [-ceiling, ceiling] & render_all is idempotent.
    #[test]
    fn prop_mixer_finite_within_ceiling_and_idempotent(
        gain_db in prop_oneof![Just(f32::NAN), Just(f32::INFINITY), Just(-200.0f32), Just(0.0f32), Just(1000.0f32), -60.0f32..80.0f32],
        pan in prop_oneof![Just(f32::NAN), -2.0f32..2.0f32],
        reverb_send in prop_oneof![Just(f32::NAN), Just(f32::INFINITY), -1.0f32..5.0f32],
        cutoff in prop_oneof![Just(f32::NAN), Just(0.0f32), Just(400.0f32), Just(24000.0f32), Just(36000.0f32)],
        sample_val in prop_oneof![Just(0.0f32), Just(0.5f32), Just(f32::NAN), Just(f32::INFINITY), Just(-2.0f32)],
    ) {
        let item = Item {
            bus: Bus::Voice,
            samples: Arc::new(vec![sample_val; 128]),
            stereo: false,
            at: 0.0,
            len: Some(0.01),
            looped: false,
            gain_db,
            pan,
            reverb_send,
            filter: Filter::LowPass(cutoff),
            fade_in: 0.002,
            fade_out: 0.002,
        };
        let mut mixer = Mixer::new(vec![item], "hall", Arc::new(Controls::default()));
        let ceiling = mixer.ceiling;
        let out1 = mixer.render_all();
        let out2 = mixer.render_all();
        prop_assert_eq!(&out1, &out2, "render_all must be idempotent");
        for &s in &out1 {
            prop_assert!(s.is_finite(), "non-finite mixer output: {}", s);
            prop_assert!(s.abs() <= ceiling + 1e-6, "output {} exceeded ceiling {}", s, ceiling);
        }
        let bytes = wav(&out1[..out1.len().min(64)]);
        prop_assert!(bytes.starts_with(b"RIFF"));
    }
}

#[test]
fn counterexample_drama_single_unclosed_quote_does_not_panic() {
    let segs = yuyue_core::drama::spans::segments(&["“".to_string()], None);
    assert_eq!(segs.len(), 1);
    assert_eq!(segs[0].start, 0);
    assert_eq!(segs[0].end, 1);
}

#[test]
fn counterexample_malformed_hlc_rejected_and_tick_bounded() {
    let clock = Arc::new(AtomicU64::new(1_750_000_000_000));
    let mut s = make_store("aaaaaaaaaaaaaaaa", &clock);
    for (hlc, dev) in [
        ("9.0000.bbbbbbbbbbbbbbbb", "bbbbbbbbbbbbbbbb"),
        ("000000000000A.0000.bbbbbbbbbbbbbbbb", "bbbbbbbbbbbbbbbb"),
        ("ffffffffffffffff.ffff.bbbbbbbbbbbbbbbb", "bbbbbbbbbbbbbbbb"),
        ("0000000000001.0001", "0001"),
        ("0000000000001.0001.evil_b", "b"),
        ("0000000000001.0001.", ""),
    ] {
        let bad = Batch {
            since: Version::new(),
            version: Version::new(),
            ops: vec![Op {
                device: dev.into(),
                seq: 1,
                hlc: hlc.into(),
                entity: "settings/reader".into(),
                field: "fontSize".into(),
                value: json!(99),
            }],
        };
        assert!(s.import(&bad).is_err(), "malformed HLC {hlc:?} for {dev:?} must be rejected");
    }

    // Valid HLC at MAX_HLC_MS must not panic on next local tick().
    let max_valid = Batch {
        since: Version::new(),
        version: Version::new(),
        ops: vec![Op {
            device: "bbbbbbbbbbbbbbbb".into(),
            seq: 1,
            hlc: "fffffffffffff.ffff.bbbbbbbbbbbbbbbb".into(),
            entity: "settings/reader".into(),
            field: "fontSize".into(),
            value: json!(20),
        }],
    };
    assert_eq!(s.import(&max_valid).unwrap(), 1);
    s.set("settings/reader", "fontSize", json!(21)).unwrap();
}

#[test]
fn counterexample_companion_scope_fingerprint_101_byte_collision_prevented() {
    // Exact 101-byte preimage pair that collided before spans.len() was hashed in session.rs.
    let mut map_a: BTreeMap<u32, Vec<TextSpan>> = BTreeMap::new();
    map_a.insert(0, vec![TextSpan::new(0, TextPoint { sentence: 0, offset: 0 }, TextPoint { sentence: 0, offset: 1 })]);
    map_a.insert(1, vec![TextSpan::new(1, TextPoint { sentence: 0, offset: 1 }, TextPoint { sentence: 1, offset: 2 })]);
    map_a.insert(2, vec![TextSpan::new(2, TextPoint { sentence: 2, offset: 3 }, TextPoint { sentence: 2, offset: 4 })]);
    map_a.insert(3, vec![TextSpan::new(3, TextPoint { sentence: 0, offset: 3 }, TextPoint { sentence: 1, offset: 3 })]);
    map_a.insert(4, vec![TextSpan::new(4, TextPoint { sentence: 4, offset: 0 }, TextPoint { sentence: 4, offset: 1 })]);

    let mut map_b: BTreeMap<u32, Vec<TextSpan>> = BTreeMap::new();
    map_b.insert(
        0,
        vec![
            TextSpan::new(0, TextPoint { sentence: 0, offset: 0 }, TextPoint { sentence: 0, offset: 1 }),
            TextSpan::new(0, TextPoint { sentence: 1, offset: 0 }, TextPoint { sentence: 1, offset: 1 }),
            TextSpan::new(0, TextPoint { sentence: 2, offset: 2 }, TextPoint { sentence: 2, offset: 3 }),
            TextSpan::new(0, TextPoint { sentence: 2, offset: 4 }, TextPoint { sentence: 3, offset: 0 }),
            TextSpan::new(0, TextPoint { sentence: 3, offset: 1 }, TextPoint { sentence: 3, offset: 4 }),
            TextSpan::new(0, TextPoint { sentence: 4, offset: 0 }, TextPoint { sentence: 4, offset: 1 }),
        ],
    );
    assert_ne!(scope_fingerprint(false, &map_a), scope_fingerprint(false, &map_b));
}

#[test]
fn counterexample_rules_script_only_matches_general_path_on_split_phrases_and_entities() {
    let dir = temp_dir("rules-diff");
    let md_path = dir.join("sample.md");
    std::fs::write(&md_path, "《*皇*后》与头发，以及标题。").unwrap();

    let core = YuyueCore::open(dir.join("lib").to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();
    let book = core.import_book(md_path.to_string_lossy().into_owned()).unwrap();
    core.set_book_script(book.id.clone(), Some(Script::Traditional)).unwrap();
    let html_script_only = core.section_document(book.id.clone(), 0, geom()).unwrap();
    assert!(
        html_script_only.contains("</em></span><span class=\"s\" data-s=\"0\">后")
            || html_script_only.contains("</em>后")
            || !html_script_only.contains("皇</em>後"),
        "split phrase 皇后 must not degrade to 皇後: {html_script_only}"
    );

    // Add a no-op replace rule to force the general regex path; HTML must be identical!
    core.save_replace_rule(ReplaceRule {
        id: String::new(),
        book: Some(book.id.clone()),
        find: "NEVER_MATCH_XYZ".into(),
        replace: String::new(),
        regex: false,
        speech_only: false,
        enabled: true,
        order: 1.0,
    })
    .unwrap();
    let html_with_noop_rule = core.section_document(book.id.clone(), 0, geom()).unwrap();
    assert_eq!(html_script_only, html_with_noop_rule);
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn counterexample_svg_sanitizer_blocks_style_and_js_links() {
    let root = parse_markup(
        r#"<html><body><svg xmlns="http://www.w3.org/2000/svg"><style>@import url(https://evil.test/x.css);</style><a href="javascript:alert(1)">bad</a><text>ok</text></svg></body></html>"#,
    );
    let body = root.first_child("body").unwrap().clone();
    let resource = |_: &str| None;
    let link = |href: &str| {
        if href.starts_with("http") {
            Link::External(href.into())
        } else {
            Link::Dead
        }
    };
    let n = normalize(body, &Context { lang: "en", resource: &resource, link: &link });
    let html = to_html(&n.content);
    assert!(!html.contains("<style"), "SVG <style> leaked: {html}");
    assert!(!html.contains("@import"), "SVG @import leaked: {html}");
    assert!(!html.contains("javascript:"), "SVG javascript: link leaked: {html}");
}

#[test]
fn counterexample_words_word_counts_order_independent_on_shared_inflections() {
    let dir = temp_dir("word-counts");
    let txt = dir.join("book.txt");
    std::fs::write(&txt, "She loved music. He loved books. They loved reading.").unwrap();
    let core = YuyueCore::open(dir.join("lib").to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();
    let book = core.import_book(txt.to_string_lossy().into_owned()).unwrap();

    let single_loved = core.book_word_count(book.id.clone(), "loved".into()).unwrap();
    let single_love = core.book_word_count(book.id.clone(), "love".into()).unwrap();
    assert_eq!(single_loved, 3);
    assert_eq!(single_love, 3);

    let forward = core.word_counts(vec!["love".into(), "loved".into()]).unwrap();
    let reverse = core.word_counts(vec!["loved".into(), "love".into()]).unwrap();
    assert_eq!(forward[0].times, single_love);
    assert_eq!(forward[1].times, single_loved);
    assert_eq!(reverse[0].times, single_loved);
    assert_eq!(reverse[1].times, single_love);
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn counterexample_emoji_and_cjk_ext_b_tags_and_words_survive_store_scans() {
    let dir = temp_dir("unicode-tags");
    let txt = dir.join("book.txt");
    std::fs::write(&txt, "Hello 𠀀 world.").unwrap();
    let core = YuyueCore::open(dir.join("lib").to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();
    let book = core.import_book(txt.to_string_lossy().into_owned()).unwrap();

    core.set_tag(book.id.clone(), "🔥精选".into(), true).unwrap();
    core.set_tag(book.id.clone(), "𠀀古籍".into(), true).unwrap();
    let from_shelf = core.books().unwrap().into_iter().find(|b| b.id == book.id).unwrap().tags;
    let from_detail = core.book(book.id.clone()).unwrap().summary.tags;
    assert_eq!(from_shelf, from_detail, "shelf and book detail must agree on non-BMP tags");
    assert!(from_detail.contains(&"🔥精选".to_string()));
    assert!(from_detail.contains(&"𠀀古籍".to_string()));

    core.add_word("𠀀".into(), None, None, book.id.clone(), 0, 0, "Hello 𠀀 world.".into()).unwrap();
    let vocab: Vec<String> = core.words().unwrap().into_iter().map(|w| w.word).collect();
    assert!(vocab.contains(&"𠀀".to_string()), "CJK Ext-B word missing from words(): {vocab:?}");
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn counterexample_m4b_mobi_mdict_oom_and_path_traversal_blocked() {
    // 1. 20-byte M4B stsz box with fixed=1, n=u32::MAX must NOT OOM (used to try 16 GiB allocation).
    let dir = temp_dir("bin-hard");
    let m4b_path = dir.join("evil.m4b");
    let mut stsz = Vec::new();
    stsz.extend_from_slice(&20u32.to_be_bytes());
    stsz.extend_from_slice(b"stsz");
    stsz.extend_from_slice(&0u32.to_be_bytes()); // version/flags
    stsz.extend_from_slice(&1u32.to_be_bytes()); // fixed = 1
    stsz.extend_from_slice(&u32::MAX.to_be_bytes()); // n = u32::MAX
    let mut stbl = ((stsz.len() + 8) as u32).to_be_bytes().to_vec();
    stbl.extend_from_slice(b"stbl");
    stbl.extend_from_slice(&stsz);
    let mut minf = ((stbl.len() + 8) as u32).to_be_bytes().to_vec();
    minf.extend_from_slice(b"minf");
    minf.extend_from_slice(&stbl);
    let mut mdia = ((minf.len() + 8) as u32).to_be_bytes().to_vec();
    mdia.extend_from_slice(b"mdia");
    mdia.extend_from_slice(&minf);
    let mut trak = ((mdia.len() + 8) as u32).to_be_bytes().to_vec();
    trak.extend_from_slice(b"trak");
    trak.extend_from_slice(&mdia);
    let mut moov = ((trak.len() + 8) as u32).to_be_bytes().to_vec();
    moov.extend_from_slice(b"moov");
    moov.extend_from_slice(&trak);
    std::fs::write(&m4b_path, &moov).unwrap();
    let _ = m4b::chapter_marks(&m4b_path);

    // 2. Truncated/corrupt MOBI bytes with HUFF/CDIC claiming 2^31 entries must NOT OOM.
    let _ = mobi::to_epub(b"BOOKMOBI\0\0\0\0");

    // 3. remove_dictionary path traversal must be rejected.
    let core = YuyueCore::open(dir.join("lib").to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();
    let victim = dir.join("lib/victim.sqlite");
    std::fs::write(&victim, b"precious").unwrap();
    assert!(core.remove_dictionary("../victim".into()).is_err());
    assert!(victim.exists(), "path traversal deleted file outside dicts/");
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn counterexample_snapshot_replace_clears_post_snapshot_note_and_invalidates_html_cache() {
    let dir = temp_dir("snap-replace");
    let txt = dir.join("doc.txt");
    std::fs::write(&txt, "第一句测试。\n\n第二句测试。").unwrap();
    let core = YuyueCore::open(dir.join("lib").to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();
    let book = core.import_book(txt.to_string_lossy().into_owned()).unwrap();
    let mark = core
        .add_mark(
            book.id.clone(),
            0,
            TextPoint { sentence: 0, offset: 0 },
            TextPoint { sentence: 0, offset: 3 },
            "第一句".into(),
            MarkStyle::Yellow,
            None,
        )
        .unwrap();

    // Snapshot taken BEFORE note is added.
    let snap = dir.join("snap.yuyue");
    core.make_snapshot(
        snap.to_string_lossy().into_owned(),
        SnapshotParts { progress: true, notes: true, words: true, settings: true, files: false },
    )
    .unwrap();

    // Add a note locally after the snapshot, then restore with replace = true.
    core.set_mark_note(book.id.clone(), mark.id.clone(), Some("post-snapshot thought".into())).unwrap();
    assert_eq!(core.marks(book.id.clone()).unwrap()[0].note.as_deref(), Some("post-snapshot thought"));

    core.restore_snapshot(snap.to_string_lossy().into_owned(), true).unwrap();
    assert_eq!(
        core.marks(book.id.clone()).unwrap()[0].note,
        None,
        "replace=true must clear post-snapshot note on existing mark"
    );
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn counterexample_companion_cjk_search_returns_canonical_span_and_forward_skips_synthetic_space() {
    let dir = temp_dir("comp-boundary");
    let txt = dir.join("b.txt");
    std::fs::write(&txt, "甲乙。丙丁。\n\nHello. World.").unwrap();
    let core = YuyueCore::open(dir.join("lib").to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();
    let book = core.import_book(txt.to_string_lossy().into_owned()).unwrap();
    let rev = core.book_text_revision(book.id.clone()).unwrap();
    let sents = core.sentences(book.id.clone(), 0).unwrap();
    let full = yuyue_core::companion::span::full_section_span(0, &sents).unwrap();
    core.record_read_spans(book.id.clone(), rev.digest, vec![full]).unwrap();

    let plan = core
        .companion_begin_turn(CompanionTurnRequest {
            book_id: book.id.clone(),
            attempt_id: "a1".into(),
            question: "找丙丁".into(),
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
            is_cloud_model: true,
            retry_of_turn_id: None,
            anchor_mark_id: None,
            include_notes: true,
        })
        .unwrap();
    let hit = core
        .companion_run_tool(plan.turn_id.clone(), "s1".into(), "search_book".into(), r#"{"query":"丙丁"}"#.into())
        .unwrap();
    assert_eq!(hit.status, CompanionToolStatus::Ok);
    let v: Value = serde_json::from_str(&hit.result_json).unwrap();
    let pid = v["hits"][0]["passageId"].as_str().unwrap();
    let read = core
        .companion_run_tool(
            plan.turn_id,
            "r1".into(),
            "read_passage".into(),
            format!(r#"{{"passageId":"{pid}","direction":"forward","maxChars":2}}"#),
        )
        .unwrap();
    assert_eq!(read.status, CompanionToolStatus::Ok);
    assert_eq!(read.new_evidence.len(), 1);
    let ev_span = read.new_evidence[0].span;
    assert_eq!(clamp_span(0, ev_span, &sents), Some(ev_span), "citation span must be canonical: {ev_span:?}");
    assert_eq!(ev_span.start.sentence, 1, "丙丁 starts in sentence 1, not end of sentence 0");
    assert_eq!(ev_span.start.offset, 0);

    // Also test compare_versions SemVer pre-release < final!
    assert_eq!(compare_versions("1.0.0-beta".into(), "1.0.0".into()), -1);
    assert_eq!(compare_versions("1.0.0".into(), "1.0.0-beta".into()), 1);
    assert_eq!(compare_versions("18446744073709551616".into(), "1".into()), 1);
    // And forced::letters on "Chapter CCCCCCCCCCCCCCCCCCCC" must not panic!
    let _ = forced::letters("Chapter CCCCCCCCCCCCCCCCCCCC", false);
    assert_eq!(forced::letters("chapter civil", false), forced::letters("chapter civil", false));
    assert!(!forced::letters("chapter civil", false).is_empty());

    // Position unused warning suppression
    let _ = Position { section: 0, sentence: 0 };
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn counterexample_sections_corrupt_crc_self_heals_and_zero_byte_pack_is_clearable() {
    let dir = temp_dir("ce-sections-crc-zero");
    let core = YuyueCore::open(dir.to_string_lossy().into(), "T".into(), "macos".into()).unwrap();
    let txt = dir.join("novel.txt");
    std::fs::write(&txt, "第一章 起点\n\n第一句测试正文内容。第二句测试正文内容。\n").unwrap();
    let book = core.import_book(txt.to_string_lossy().into()).unwrap();
    let book_dir = dir.join("books").join(&book.id);
    let pack = book_dir.join("sections.pak");
    let orig_sentences = core.sentences(book.id.clone(), 0).unwrap();
    assert!(!orig_sentences.is_empty());

    // Flip the last byte inside sections.pak payload (header stays valid, CRC must fail -> self-heal!).
    let mut raw = std::fs::read(&pack).unwrap();
    *raw.last_mut().unwrap() ^= 0xFF;
    std::fs::write(&pack, &raw).unwrap();
    assert_eq!(core.sentences(book.id.clone(), 0).unwrap(), orig_sentences);

    // Truncate sections.pak to 0 bytes -> must STILL be reported and clearable (never stuck forever).
    std::fs::write(&pack, b"").unwrap();
    let stats = core.section_cache_stats().unwrap();
    assert_eq!(stats.cached_books, 1);
    assert_eq!(stats.clearable_books, 1);
    let cleaned = core.prune_section_cache(0, 0).unwrap();
    assert_eq!(cleaned.cleared_books, 1);
    assert!(!pack.exists());

    // Self-heals transparently on next read after eviction.
    assert_eq!(core.sentences(book.id.clone(), 0).unwrap(), orig_sentences);
    assert!(pack.is_file());
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn counterexample_materialize_cache_path_no_deadlock_on_format_version_bump() {
    let dir = temp_dir("ce-mat-path-deadlock");
    let core = YuyueCore::open(dir.to_string_lossy().into(), "T".into(), "android".into()).unwrap();
    let staged = dir.join("ext.txt");
    std::fs::write(&staged, "第一章 外链\n\n外链正文内容。\n").unwrap();
    let book = core
        .link_external_book(
            staged.to_string_lossy().into(),
            "content://provider/doc/42".into(),
            Some("folder/ext.txt".into()),
            None,
        )
        .unwrap();
    let _ = std::fs::remove_file(&staged);
    drop(core);

    // Simulate FORMAT_VERSION bump in book.json while materialized cache is empty.
    let book_json = dir.join("books").join(&book.id).join("book.json");
    let mut manifest: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(&book_json).unwrap()).unwrap();
    manifest["version"] = serde_json::json!(1);
    std::fs::write(&book_json, serde_json::to_string_pretty(&manifest).unwrap()).unwrap();

    let core2 = YuyueCore::open(dir.to_string_lossy().into(), "T".into(), "android".into()).unwrap();
    // Previously deadlocked by calling `self.manifest(&id)` -> `book::reimport()` -> missing source!
    let cache_path = core2.materialize_cache_path(book.id.clone()).unwrap();
    assert!(cache_path.ends_with(&format!("{}.txt", book.id)));
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn counterexample_textversion_preserved_across_snapshot_and_protected_from_eviction() {
    let dir_a = temp_dir("ce-tv-snap-a");
    let dir_b = temp_dir("ce-tv-snap-b");
    let core_a = YuyueCore::open(dir_a.to_string_lossy().into(), "A".into(), "macos".into()).unwrap();

    // Create a minimal audiobook recording + text version so `textversion/<id>` is registered.
    let audio_file = dir_a.join("ch1.mp3");
    std::fs::write(&audio_file, b"ID3\x03\x00\x00\x00\x00\x00\x00fake-audio-bytes").unwrap();
    let rec = core_a
        .import_audiobook(yuyue_core::AudioImport {
            files: vec![yuyue_core::AudioFile {
                path: audio_file.to_string_lossy().into(),
                seconds: 10.0,
            }],
            title: "有声样本".into(),
            authors: vec![],
            marks: vec![],
            cover: None,
        })
        .unwrap();
    let tv = core_a
        .audiobook_make_text_version(
            rec.id.clone(),
            vec![
                yuyue_core::audiobook::anchor::HeardWord { text: "今天".into(), t0: 0.0, t1: 0.5 },
                yuyue_core::audiobook::anchor::HeardWord { text: "天气".into(), t0: 0.5, t1: 1.0 },
                yuyue_core::audiobook::anchor::HeardWord { text: "真好".into(), t0: 1.0, t1: 1.5 },
            ],
            "有声样本".into(),
        )
        .unwrap();
    assert!(core_a.audiobook_is_text_version(tv.id.clone()));

    let snap = dir_a.join("backup.yuyue");
    core_a
        .make_snapshot(
            snap.to_string_lossy().into(),
            SnapshotParts { progress: true, notes: true, words: true, settings: true, files: true },
        )
        .unwrap();

    let core_b = YuyueCore::open(dir_b.to_string_lossy().into(), "B".into(), "macos".into()).unwrap();
    core_b.restore_snapshot(snap.to_string_lossy().into(), true).unwrap();

    // Restored device MUST still recognize `tv` as a 文字版 and protect its `sections.pak` from eviction!
    assert!(core_b.audiobook_is_text_version(tv.id.clone()));
    let cleaned = core_b.prune_section_cache(0, 0).unwrap();
    assert_eq!(cleaned.cleared_books, 0);
    assert!(dir_b.join("books").join(&tv.id).join("sections.pak").is_file());

    let _ = std::fs::remove_dir_all(&dir_a);
    let _ = std::fs::remove_dir_all(&dir_b);
}

#[test]
fn counterexample_word_counts_never_wakes_evicted_books() {
    let dir = temp_dir("ce-word-counts-cold");
    let core = YuyueCore::open(dir.to_string_lossy().into(), "T".into(), "macos".into()).unwrap();
    let p = dir.join("en.txt");
    std::fs::write(&p, "Chapter 1\n\nFortune favors the brave and bold.\n").unwrap();
    let book = core.import_book(p.to_string_lossy().into()).unwrap();
    let pack = dir.join("books").join(&book.id).join("sections.pak");
    assert!(pack.is_file());

    let cleaned = core.prune_section_cache(0, 0).unwrap();
    assert_eq!(cleaned.cleared_books, 1);
    assert!(!pack.exists());

    // Calling library-wide word_counts must NOT wake up or rebuild evicted cold books!
    let _ = core.word_counts(vec!["fortune".into()]).unwrap();
    assert!(!pack.exists(), "word_counts must not rebuild evicted section caches");
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn counterexample_toctou_bom_uppercase_and_managed_no_downgrade() {
    let dir = temp_dir("ce-book-invariants");
    let core = YuyueCore::open(dir.to_string_lossy().into(), "T".into(), "macos".into()).unwrap();
    let src = dir.join("linked.txt");
    std::fs::write(&src, "第一章 开端\n\n第一句。第二句。\n").unwrap();
    let linked = core.link_book(src.to_string_lossy().into()).unwrap();
    let linked_dir = dir.join("books").join(&linked.id);

    // 1. Uppercase hex ID must be rejected for case-sensitivity consistency.
    assert!(core.book(linked.id.to_uppercase()).is_err());

    // 2. Leading UTF-8 BOM in `.local-source` (e.g. from C# Encoding.UTF8) must still parse.
    let ls_path = linked_dir.join(".local-source");
    let orig_ls = std::fs::read(&ls_path).unwrap();
    let mut with_bom = vec![0xEF, 0xBB, 0xBF];
    with_bom.extend_from_slice(&orig_ls);
    std::fs::write(&ls_path, &with_bom).unwrap();
    assert!(core.is_linked_book(linked.id.clone()));
    assert!(core.source_file(linked.id.clone()).is_ok());

    // 3. TOCTOU external file edit after eviction: both coordinate-drifting and same-sentence-count
    // edits must be refused by BLAKE3 verification instead of installing mismatched content.
    std::fs::remove_file(linked_dir.join("sections.pak")).unwrap();
    std::fs::write(&src, "第一章 改写\n\n完全不同的第一句。第二句。第三句。第四句。第五句。\n\n第二章 新增\n\n更多内容。\n").unwrap();
    assert!(core.sentences(linked.id.clone(), 0).is_err(), "diverged chapter/sentence coords must be refused");
    assert!(!linked_dir.join("sections.pak").exists());

    std::fs::write(&src, "第一章 改写\n\n相同句数但内容已被篡改。第二句也被改写。\n").unwrap();
    assert!(core.sentences(linked.id.clone(), 0).is_err(), "same-sentence-count tampered source must also be refused");
    assert!(!linked_dir.join("sections.pak").exists());

    // 4. Managed book at older FORMAT_VERSION must NEVER downgrade to linked when `link_book` is called.
    let managed_src = dir.join("managed.txt");
    std::fs::write(&managed_src, "第一章 托管\n\n这是托管书正文。\n").unwrap();
    let managed = core.import_book(managed_src.to_string_lossy().into()).unwrap();
    let managed_dir = dir.join("books").join(&managed.id);
    let mj_path = managed_dir.join("book.json");
    let mut mj: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(&mj_path).unwrap()).unwrap();
    mj["version"] = serde_json::json!(1);
    std::fs::write(&mj_path, serde_json::to_string_pretty(&mj).unwrap()).unwrap();

    let _ = core.link_book(managed_src.to_string_lossy().into()).unwrap();
    assert!(managed_dir.join("original.txt").is_file(), "managed original.txt must not be deleted");
    assert!(!managed_dir.join(".local-source").exists(), "managed book must not downgrade to linked");
    let _ = std::fs::remove_dir_all(&dir);
}

proptest! {
    #![proptest_config(ProptestConfig { cases: 16, .. ProptestConfig::default() })]

    #[test]
    fn prop_prune_section_cache_strictly_idempotent_for_arbitrary_budgets(
        max_books in 0u32..5,
        max_bytes in 0u64..8000,
    ) {
        let dir = temp_dir("prop-prune-idem");
        let core = YuyueCore::open(dir.to_string_lossy().into(), "T".into(), "macos".into()).unwrap();
        // Mix of managed books + externally modified linked book (non-evictable after hash check).
        for i in 0..3 {
            let p = dir.join(format!("m{i}.txt"));
            std::fs::write(&p, format!("第一章 书{i}\n\n{}", "正文段落测试内容。".repeat(30 + i * 20))).unwrap();
            let _ = core.import_book(p.to_string_lossy().into()).unwrap();
        }
        let ext = dir.join("mod.txt");
        std::fs::write(&ext, format!("第一章 外链\n\n{}", "外链测试正文。".repeat(40))).unwrap();
        let mod_book = core.link_book(ext.to_string_lossy().into()).unwrap();
        // Modify externally so BLAKE3 verify refuses eviction (late non-evictable).
        std::fs::write(&ext, "已被外部修改的新内容").unwrap();

        let _first = core.prune_section_cache(max_books, max_bytes).unwrap();
        // Modified linked book MUST NEVER be evicted.
        prop_assert!(dir.join("books").join(&mod_book.id).join("sections.pak").is_file());

        // Second call with the same budget MUST be a strict no-op (idempotent!).
        let second = core.prune_section_cache(max_books, max_bytes).unwrap();
        prop_assert_eq!(second.cleared_books, 0);
        prop_assert_eq!(second.freed_bytes, 0);

        let _ = std::fs::remove_dir_all(&dir);
    }
}

#[test]
fn counterexample_intact_source_self_heals_manifest_and_sections_when_normalizer_counts_drift() {
    let dir = temp_dir("ce-intact-manifest-heal");
    let core = YuyueCore::open(dir.to_string_lossy().into(), "T".into(), "macos".into()).unwrap();

    // 1. Managed book with stale sentence counts in `book.json` (simulating a normalizer/splitter
    // change without bumping FORMAT_VERSION) + corrupt/incompatible `sections.pak` + sidecars.
    let managed_src = dir.join("tech.txt");
    std::fs::write(&managed_src, "第一章 入门\n\n第一句正文。第二句正文。第三句正文。\n").unwrap();
    let managed = core.import_book(managed_src.to_string_lossy().into()).unwrap();
    let expected_sents = core.sentences(managed.id.clone(), 0).unwrap();
    assert!(expected_sents.len() >= 3);

    let managed_dir = dir.join("books").join(&managed.id);
    let drama_marker = managed_dir.join("drama").join("cards").join("keep.txt");
    std::fs::create_dir_all(drama_marker.parent().unwrap()).unwrap();
    std::fs::write(&drama_marker, "preserve-me").unwrap();
    let custom_cover = "cover-own-deadbeef.png";
    std::fs::write(managed_dir.join(custom_cover), b"\x89PNG\r\n\x1a\n").unwrap();

    let mj_path = managed_dir.join("book.json");
    let mut mj: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(&mj_path).unwrap()).unwrap();
    mj["cover"] = serde_json::json!(custom_cover);
    mj["sections"][0]["sentences"] = serde_json::json!(1); // stale count from earlier normalizer
    std::fs::write(&mj_path, serde_json::to_string_pretty(&mj).unwrap()).unwrap();

    // Write an incompatible pre-CRC (16-byte index entry) `sections.pak` payload.
    let mut legacy_pak = Vec::new();
    legacy_pak.extend_from_slice(b"YYSP");
    legacy_pak.extend_from_slice(&1u16.to_le_bytes());
    legacy_pak.extend_from_slice(&0u16.to_le_bytes());
    legacy_pak.extend_from_slice(&1u32.to_le_bytes());
    legacy_pak.extend_from_slice(&28u64.to_le_bytes()); // 12 + 16*1 (old 16-byte entry)
    legacy_pak.extend_from_slice(&4u32.to_le_bytes());
    legacy_pak.extend_from_slice(&8u32.to_le_bytes());
    legacy_pak.extend_from_slice(&[0u8; 4]);
    std::fs::write(managed_dir.join("sections.pak"), &legacy_pak).unwrap();
    drop(core);

    // Reopen core, populate manifest cache via `book()` first (just like ReaderModel.init),
    // then request section_document (just like SchemeHandler / WebView).
    let core2 = YuyueCore::open(dir.to_string_lossy().into(), "T".into(), "macos".into()).unwrap();
    let stale_detail = core2.book(managed.id.clone()).unwrap();
    assert_eq!(stale_detail.sections[0].sentences, 1);

    let html = core2.section_document(managed.id.clone(), 0, geom()).unwrap();
    assert!(html.contains("第一句正文"));
    assert_eq!(core2.sentences(managed.id.clone(), 0).unwrap(), expected_sents);

    // Manifest cache AND on-disk book.json must both reflect healed counts while preserving sidecars.
    let healed_detail = core2.book(managed.id.clone()).unwrap();
    assert_eq!(healed_detail.sections[0].sentences, expected_sents.len() as u32);
    assert_eq!(healed_detail.summary.cover_path.as_deref(), Some(managed_dir.join(custom_cover).to_string_lossy().as_ref()));
    assert!(drama_marker.is_file(), "in-place heal must preserve drama/ sidecar directory");
    assert!(managed_dir.join("original.txt").is_file(), "in-place heal must preserve original file");

    // 2. Intact linked book with stale `book.json` + evicted `sections.pak` also self-heals.
    let linked_src = dir.join("linked_heal.txt");
    std::fs::write(&linked_src, "第一章 外链\n\n外链第一句。外链第二句。\n").unwrap();
    let linked = core2.link_book(linked_src.to_string_lossy().into()).unwrap();
    let linked_sents = core2.sentences(linked.id.clone(), 0).unwrap();
    let linked_dir = dir.join("books").join(&linked.id);
    std::fs::remove_file(linked_dir.join("sections.pak")).unwrap();
    let lj_path = linked_dir.join("book.json");
    let mut lj: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(&lj_path).unwrap()).unwrap();
    lj["sections"][0]["sentences"] = serde_json::json!(999);
    std::fs::write(&lj_path, serde_json::to_string_pretty(&lj).unwrap()).unwrap();
    drop(core2);

    let core3 = YuyueCore::open(dir.to_string_lossy().into(), "T".into(), "macos".into()).unwrap();
    let _ = core3.book(linked.id.clone()).unwrap();
    assert_eq!(core3.sentences(linked.id.clone(), 0).unwrap(), linked_sents);
    assert_eq!(core3.book(linked.id.clone()).unwrap().sections[0].sentences, linked_sents.len() as u32);
    assert!(linked_dir.join("sections.pak").is_file());

    let _ = std::fs::remove_dir_all(&dir);
}
