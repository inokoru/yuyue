//! Property-based and integration tests for Book Companion:
//! - Strict authorization invariant (proptest over arbitrary spans, holes, emoji surrogates)
//! - Spec §2 arithmetic example ("甲乙丙丁" [0,2) + sentence 12)
//! - Canary leak prevention across all 3 fixture books (including unread chapter titles)
//! - Legacy breakpoint confirmation without silent inference
//! - Cross-device CRDT coverage merge, generation calibration, late old-gen rejection
//! - Turn lifecycle: duplicate callId, cancel invalidation, branch isolation, strict-text-only, budgets

use std::sync::atomic::{AtomicU64, Ordering};

use proptest::prelude::*;
use serde_json::Value;
use yuyue_core::companion::span::{full_section_span, slice_span, utf16_len};
use yuyue_core::{
    ChapterSummarySource, CompanionCapability, CompanionPriorTurn, CompanionRoute, CompanionScope,
    CompanionToolStatus, CompanionTurnRequest, MarkStyle, Position, ReplaceRule, SyncPart,
    TextPoint, TextSpan, YuyueCore,
};

static COUNTER: AtomicU64 = AtomicU64::new(1);

fn temp_dir(tag: &str) -> String {
    let n = COUNTER.fetch_add(1, Ordering::Relaxed);
    let dir = std::env::temp_dir().join(format!("yuyue-comp-{tag}-{}-{n}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    dir.to_string_lossy().into_owned()
}

fn companion_fixture(name: &str) -> String {
    format!("{}/../../fixtures/companion/{name}", env!("CARGO_MANIFEST_DIR"))
}

fn sync_pair(a: &YuyueCore, b: &YuyueCore) {
    let vb = b.sync_version().unwrap();
    let batch_ab = a.export_changes(vb).unwrap();
    let _ = b.import_changes(batch_ab).unwrap();
    let va = a.sync_version().unwrap();
    let batch_ba = b.export_changes(va).unwrap();
    let _ = a.import_changes(batch_ba).unwrap();
}

fn default_request(book_id: &str, question: &str) -> CompanionTurnRequest {
    CompanionTurnRequest {
        book_id: book_id.to_string(),
        attempt_id: "att-1".to_string(),
        question: question.to_string(),
        action_kind: None,
        scope: CompanionScope::ReadOnly,
        capability: CompanionCapability::ToolCalling,
        selection_span: None,
        selection_text: None,
        anchor: None,
        strict_text_only_inherited: false,
        prior_turns: Vec::new(),
        ui_lang: "zh".to_string(),
        global_prompt: None,
        context_char_budget: None,
        is_cloud_model: true,
        retry_of_turn_id: None,
        anchor_mark_id: None,
        include_notes: true,
    }
}

#[test]
fn arithmetic_hole_example_and_emoji_boundaries() {
    let dir = temp_dir("hole");
    let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
    let book = core.import_book(companion_fixture("novel-sample.txt")).unwrap();
    let rev = core.book_text_revision(book.id.clone()).unwrap();
    let detail = core.book(book.id.clone()).unwrap();

    // Locate the section containing "甲乙丙丁" and "钥匙🔑在箱底".
    let (target_sec, sents) = (0..detail.sections.len() as u32)
        .find_map(|sec| {
            let s = core.sentences(book.id.clone(), sec).unwrap();
            if s.iter().any(|x| x.contains("甲乙丙丁")) {
                Some((sec, s))
            } else {
                None
            }
        })
        .expect("should find section with 甲乙丙丁");

    let hole_sent_idx = sents.iter().position(|s| s.contains("甲乙丙丁")).unwrap() as u32;
    let hole_sent = &sents[hole_sent_idx as usize];
    let prefix_u16 = utf16_len(&hole_sent[..hole_sent.find("甲乙丙丁").unwrap()]);
    // Authorize only [prefix_u16, prefix_u16 + 2) => "甲乙" (leaving "丙丁" unread!).
    let partial_span = TextSpan {
        section: target_sec,
        start: TextPoint { sentence: hole_sent_idx, offset: prefix_u16 },
        end: TextPoint { sentence: hole_sent_idx, offset: prefix_u16 + 2 },
    };

    // Also authorize sentence hole_sent_idx + 2 completely, leaving hole_sent_idx + 1 completely unread!
    let later_idx = hole_sent_idx + 2;
    let later_span = TextSpan {
        section: target_sec,
        start: TextPoint { sentence: later_idx, offset: 0 },
        end: TextPoint { sentence: later_idx, offset: utf16_len(&sents[later_idx as usize]) },
    };

    assert!(core.record_read_spans(book.id.clone(), rev.digest.clone(), vec![partial_span, later_span]).unwrap());

    let plan = core.companion_begin_turn(default_request(&book.id, "找甲乙丙丁")).unwrap();

    // 1. Searching "乙丙" MUST return 0 hits (never crossing boundary into unread "丙").
    let r1 = core
        .companion_run_tool(plan.turn_id.clone(), "c1".into(), "search_book".into(), r#"{"query":"乙丙"}"#.into())
        .unwrap();
    assert_eq!(r1.status, CompanionToolStatus::NoHits);
    let v1: Value = serde_json::from_str(&r1.result_json).unwrap();
    assert_eq!(v1["hits"].as_array().unwrap().len(), 0);

    // 2. Searching "甲乙" hits partial_span; reading forward from it returns ONLY "甲乙", stops at hole!
    let r2 = core
        .companion_run_tool(plan.turn_id.clone(), "c2".into(), "search_book".into(), r#"{"query":"甲乙"}"#.into())
        .unwrap();
    assert_eq!(r2.status, CompanionToolStatus::Ok);
    let v2: Value = serde_json::from_str(&r2.result_json).unwrap();
    let pid = v2["hits"][0]["passageId"].as_str().unwrap().to_string();

    let r3 = core
        .companion_run_tool(
            plan.turn_id.clone(),
            "c3".into(),
            "read_passage".into(),
            format!(r#"{{"passageId":"{pid}","direction":"forward"}}"#),
        )
        .unwrap();
    assert_eq!(r3.status, CompanionToolStatus::Ok);
    let v3: Value = serde_json::from_str(&r3.result_json).unwrap();
    assert_eq!(v3["text"].as_str().unwrap(), "甲乙");
    assert_eq!(v3["truncatedByHole"].as_bool().unwrap(), true);
    assert!(v3["nextCursor"].is_null());

    // 3. Intermediate unread sentence (hole_sent_idx + 1, containing "钥匙🔑在箱底") is invisible!
    let r4 = core
        .companion_run_tool(plan.turn_id.clone(), "c4".into(), "search_book".into(), r#"{"query":"铜牌"}"#.into())
        .unwrap();
    assert_eq!(r4.status, CompanionToolStatus::NoHits);

    // 4. Later authorized sentence (hole_sent_idx + 2, containing "渡口") IS independently searchable!
    let r5 = core
        .companion_run_tool(plan.turn_id.clone(), "c5".into(), "search_book".into(), r#"{"query":"老钟"}"#.into())
        .unwrap();
    assert_eq!(r5.status, CompanionToolStatus::Ok);
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn canary_tokens_including_unread_chapter_titles_never_leak() {
    let dir = temp_dir("canary");
    let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
    let book = core.import_book(companion_fixture("novel-sample.txt")).unwrap();
    let rev = core.book_text_revision(book.id.clone()).unwrap();
    let detail = core.book(book.id.clone()).unwrap();

    // Find Chapter 1, Chapter 2, and Chapter 3 sections.
    let mut ch1_sec = None;
    let mut ch3_sec = None;
    for sec in 0..detail.sections.len() as u32 {
        let sents = core.sentences(book.id.clone(), sec).unwrap();
        let joined = sents.join("");
        if joined.contains("林岚把那把旧铜钥匙") {
            ch1_sec = Some(sec);
        }
        if joined.contains("CANARY_CH3_BODY_BETRAYAL") {
            ch3_sec = Some(sec);
        }
    }
    let ch1 = ch1_sec.expect("ch1");
    let ch3 = ch3_sec.expect("ch3");

    // Authorize full Chapter 1 AND only sentence 2 of Chapter 3 (NOT sentence 0 where CANARY_CH3_TITLE_SPOILER lives!).
    let ch1_sents = core.sentences(book.id.clone(), ch1).unwrap();
    let ch3_sents = core.sentences(book.id.clone(), ch3).unwrap();
    let ch1_span = full_section_span(ch1, &ch1_sents).unwrap();
    // Authorize only the last sentence of ch3 ("原来当年封存账本前...") so neither title canary nor body canary is covered!
    let last_ch3_idx = (ch3_sents.len() - 1) as u32;
    assert!(!ch3_sents[last_ch3_idx as usize].contains("CANARY_CH3"));
    let partial_ch3_span = TextSpan {
        section: ch3,
        start: TextPoint { sentence: last_ch3_idx, offset: 0 },
        end: TextPoint { sentence: last_ch3_idx, offset: utf16_len(&ch3_sents[last_ch3_idx as usize]) },
    };

    core.record_read_spans(book.id.clone(), rev.digest.clone(), vec![ch1_span, partial_ch3_span]).unwrap();

    let canaries = [
        "CANARY_CH3_TITLE_SPOILER",
        "CANARY_CH3_BODY_BETRAYAL",
        "CANARY_CH4_ENDING_SECRET",
        "CANARY_CH4_BODY_FINALE",
    ];

    let plan = core.companion_begin_turn(default_request(&book.id, "老钟和铜钥匙有什么关系？")).unwrap();
    let plan_blob = format!(
        "{}\n{}\n{}\n{}",
        plan.scope_label, plan.covered_ranges_summary, plan.system_prompt, plan.user_prompt
    );
    for c in canaries {
        assert!(!plan_blob.contains(c), "plan leaked canary {c}: {plan_blob}");
    }

    // list_sections MUST NOT leak CANARY_CH3_TITLE_SPOILER even though sentence 2 of ch3 is covered!
    let list_res = core
        .companion_run_tool(plan.turn_id.clone(), "ls1".into(), "list_sections".into(), "{}".into())
        .unwrap();
    for c in canaries {
        assert!(!list_res.result_json.contains(c), "list_sections leaked canary {c}: {}", list_res.result_json);
    }

    // Searching any canary returns NoHits.
    for (idx, c) in canaries.iter().enumerate() {
        let r = core
            .companion_run_tool(
                plan.turn_id.clone(),
                format!("sc{idx}"),
                "search_book".into(),
                format!(r#"{{"query":"{c}"}}"#),
            )
            .unwrap();
        assert_eq!(r.status, CompanionToolStatus::NoHits, "canary {c} must not hit");
    }

    // Authorized control term ("铜钥匙") IS found!
    let ctrl = core
        .companion_run_tool(plan.turn_id.clone(), "ctrl".into(), "search_book".into(), r#"{"query":"铜钥匙"}"#.into())
        .unwrap();
    assert_eq!(ctrl.status, CompanionToolStatus::Ok);
    assert!(ctrl.result_json.contains("铜钥匙"));
    for c in canaries {
        assert!(!ctrl.result_json.contains(c));
    }

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn legacy_breakpoint_requires_explicit_confirm_and_cross_device_generation_syncs() {
    let dir_a = temp_dir("dev-a");
    let dir_b = temp_dir("dev-b");
    let a = YuyueCore::open(dir_a.clone(), "Mac".into(), "macos".into()).unwrap();
    let b = YuyueCore::open(dir_b.clone(), "iPhone".into(), "ios".into()).unwrap();

    let book_a = a.import_book(companion_fixture("novel-sample.txt")).unwrap();
    let book_b = b.import_book(companion_fixture("novel-sample.txt")).unwrap();
    assert_eq!(book_a.id, book_b.id);
    let book_id = book_a.id;

    // Simulate legacy progress saved at section 1, sentence 2 WITHOUT confirmed coverage.
    a.save_progress(book_id.clone(), Position { section: 1, sentence: 2 }).unwrap();
    let sum = a.read_coverage_summary(book_id.clone(), "zh".into()).unwrap();
    assert!(sum.needs_legacy_confirm);
    assert_eq!(sum.legacy_breakpoint, Some(Position { section: 1, sentence: 2 }));
    assert_eq!(sum.covered_sections, 0);

    // Unconfirmed legacy progress MUST NOT grant search access!
    let plan_before = a.companion_begin_turn(default_request(&book_id, "铜钥匙在哪")).unwrap();
    assert!(plan_before.needs_legacy_confirm);
    let hit_before = a
        .companion_run_tool(plan_before.turn_id.clone(), "c1".into(), "search_book".into(), r#"{"query":"铜钥匙"}"#.into())
        .unwrap();
    assert_eq!(hit_before.status, CompanionToolStatus::NoHits);

    // Explicitly confirm up to section 1, sentence 2 -> now Chapter 1 & start of Chapter 2 are readable!
    let confirmed = a.confirm_read_up_to(book_id.clone(), Position { section: 1, sentence: 2 }, "zh".into()).unwrap();
    assert!(!confirmed.needs_legacy_confirm);
    assert!(confirmed.covered_sections >= 1);

    // Device B records a span in section 1 sentence 4 independently; sync merges union!
    let rev = b.book_text_revision(book_id.clone()).unwrap();
    let s1 = b.sentences(book_id.clone(), 1).unwrap();
    let b_span = TextSpan {
        section: 1,
        start: TextPoint { sentence: (s1.len() - 1) as u32, offset: 0 },
        end: TextPoint { sentence: (s1.len() - 1) as u32, offset: utf16_len(s1.last().unwrap()) },
    };
    b.record_read_spans(book_id.clone(), rev.digest.clone(), vec![b_span]).unwrap();
    sync_pair(&a, &b);

    let sum_a = a.read_coverage_summary(book_id.clone(), "zh".into()).unwrap();
    let sum_b = b.read_coverage_summary(book_id.clone(), "zh".into()).unwrap();
    assert_eq!(sum_a.sections, sum_b.sections);

    // Device A clears coverage -> mints new generation; sync supersedes both devices' old spans!
    let old_gen = sum_a.generation.clone();
    let cleared_a = a.clear_read_coverage(book_id.clone(), "zh".into()).unwrap();
    assert_ne!(cleared_a.generation, old_gen);
    assert_eq!(cleared_a.covered_sections, 0);
    // After explicit clear, legacy banner must not keep nagging.
    assert!(!cleared_a.needs_legacy_confirm);

    sync_pair(&a, &b);
    let sum_b_after = b.read_coverage_summary(book_id.clone(), "zh".into()).unwrap();
    assert_eq!(sum_b_after.generation, cleared_a.generation);
    assert_eq!(sum_b_after.covered_sections, 0);

    // Stale revision write is safely rejected!
    assert!(!b.record_read_spans(book_id.clone(), "stale-revision".into(), vec![b_span]).unwrap());

    // Spec §7: Persistent whole-book preference is strictly device-local (NEVER syncs across devices)!
    a.set_companion_whole_book(book_id.clone(), true).unwrap();
    let all_from_a = a.export_changes("{}".into()).unwrap();
    b.import_changes(all_from_a).unwrap();
    assert!(a.companion_whole_book(book_id.clone()).unwrap());
    assert!(!b.companion_whole_book(book_id.clone()).unwrap());

    // Revoking whole-book preference on the local device cancels active whole-book turns!
    b.set_companion_whole_book(book_id.clone(), true).unwrap();
    let mut whole_req = default_request(&book_id, "全书查老钟");
    whole_req.scope = CompanionScope::WholeBook;
    let whole_plan = b.companion_begin_turn(whole_req).unwrap();
    b.set_companion_whole_book(book_id.clone(), false).unwrap();
    let late_tool = b
        .companion_run_tool(whole_plan.turn_id.clone(), "late".into(), "search_book".into(), r#"{"query":"老钟"}"#.into())
        .unwrap();
    assert_eq!(late_tool.status, CompanionToolStatus::Cancelled);

    // Spec §2: Concurrent calibration branches on two devices -> opens ONLY their intersection,
    // flags has_conflict = true, and explicit merge resolves back to a single head!
    let s0 = a.sentences(book_id.clone(), 0).unwrap();
    let s1_full = full_section_span(1, &s1).unwrap();
    let s0_full = full_section_span(0, &s0).unwrap();
    let s0_half = TextSpan {
        section: 0,
        start: TextPoint { sentence: 0, offset: 0 },
        end: TextPoint { sentence: 1, offset: utf16_len(&s0[1]) },
    };
    // Device A calibrates to [s0_full, s1_full]; offline Device B calibrates to [s0_half] from same parent!
    a.set_read_coverage(book_id.clone(), vec![s0_full, s1_full], "zh".into()).unwrap();
    b.set_read_coverage(book_id.clone(), vec![s0_half], "zh".into()).unwrap();
    sync_pair(&a, &b);

    let conflict_a = a.read_coverage_summary(book_id.clone(), "zh".into()).unwrap();
    assert!(conflict_a.has_conflict, "concurrent calibrations MUST report conflict");
    assert_eq!(conflict_a.conflict_branches.len(), 2);
    // Effective scope is ONLY the intersection = s0_half (section 1 is NOT open!).
    assert_eq!(conflict_a.covered_sections, 1);
    assert_eq!(conflict_a.sections[0].spans, vec![s0_half]);

    // Explicit merge ("union") creates a single merge head referencing both parents!
    let merged = a.merge_read_coverage_branches(book_id.clone(), "union".into(), None, "zh".into()).unwrap();
    assert!(!merged.has_conflict);
    assert_eq!(merged.covered_sections, 2);
    sync_pair(&a, &b);
    let merged_b = b.read_coverage_summary(book_id.clone(), "zh".into()).unwrap();
    assert!(!merged_b.has_conflict);
    assert_eq!(merged_b.covered_sections, 2);

    // Spec §6: Sync narrowing immediately invalidates active turns on the receiving device!
    let active_b = b.companion_begin_turn(default_request(&book_id, "查铜钥匙")).unwrap();
    assert!(b.companion_preflight_turn(active_b.turn_id.clone(), false).unwrap().allowed);
    a.clear_read_coverage(book_id.clone(), "zh".into()).unwrap();
    sync_pair(&a, &b);
    let after_narrow = b.companion_preflight_turn(active_b.turn_id.clone(), false).unwrap();
    assert!(!after_narrow.allowed);

    // Spec §7: Deleting a book invalidates coverage & whole-book scope; re-importing the same
    // file hash MUST NOT resurrect old coverage or whole-book authorization!
    a.set_read_coverage(book_id.clone(), vec![s0_full], "zh".into()).unwrap();
    a.set_companion_whole_book(book_id.clone(), true).unwrap();
    a.delete_book(book_id.clone()).unwrap();
    let reimported = a.import_book(companion_fixture("novel-sample.txt")).unwrap();
    assert_eq!(reimported.id, book_id);
    assert!(!a.companion_whole_book(book_id.clone()).unwrap());
    let re_sum = a.read_coverage_summary(book_id.clone(), "zh".into()).unwrap();
    assert_eq!(re_sum.covered_sections, 0);

    let _ = std::fs::remove_dir_all(&dir_a);
    let _ = std::fs::remove_dir_all(&dir_b);
}

#[test]
fn protocol_error_on_mismatched_callid_generation_cap_retry_intersection_and_term_index() {
    let dir = temp_dir("proto");
    let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
    let book = core.import_book(companion_fixture("long-chapter-sample.txt")).unwrap();
    let rev = core.book_text_revision(book.id.clone()).unwrap();
    let s0 = core.sentences(book.id.clone(), 0).unwrap();
    let s0_full = full_section_span(0, &s0).unwrap();
    core.record_read_spans(book.id.clone(), rev.digest.clone(), vec![s0_full]).unwrap();

    let plan = core.companion_begin_turn(default_request(&book.id, "查正文")).unwrap();
    assert_eq!(plan.max_model_generations, 4);
    assert_eq!(plan.idle_timeout_ms, 30_000);
    assert_eq!(plan.total_timeout_ms, 120_000);

    // 4-generation hard cap in preflight.
    for expected_used in 1..=4 {
        let pf = core.companion_preflight_turn(plan.turn_id.clone(), true).unwrap();
        assert!(pf.allowed);
        assert_eq!(pf.generations_used, expected_used);
    }
    let pf5 = core.companion_preflight_turn(plan.turn_id.clone(), true).unwrap();
    assert!(!pf5.allowed);
    assert_eq!(pf5.reason.as_deref(), Some("generation_limit_reached"));

    // Duplicate callId with DIFFERENT args triggers ProtocolError!
    let plan2 = core.companion_begin_turn(default_request(&book.id, "查正文")).unwrap();
    let ok1 = core
        .companion_run_tool(plan2.turn_id.clone(), "dup".into(), "search_book".into(), r#"{"query":"第一"}"#.into())
        .unwrap();
    let ok2 = core
        .companion_run_tool(plan2.turn_id.clone(), "dup".into(), "search_book".into(), r#"{"query":"第一"}"#.into())
        .unwrap();
    assert_eq!(ok1, ok2);
    let err = core
        .companion_run_tool(plan2.turn_id.clone(), "dup".into(), "search_book".into(), r#"{"query":"完全不同"}"#.into())
        .unwrap();
    assert_eq!(err.status, CompanionToolStatus::ProtocolError);

    // Retry binds to intersection of original turn scope & current scope (never silently widens).
    let s1 = core.sentences(book.id.clone(), 1).unwrap();
    let s1_full = full_section_span(1, &s1).unwrap();
    core.record_read_spans(book.id.clone(), rev.digest.clone(), vec![s1_full]).unwrap();
    let mut expired = default_request(&book.id, "retry");
    expired.retry_of_turn_id = Some("evicted-turn".into());
    assert!(core.companion_begin_turn(expired).is_err());
    let mut retry_req = default_request(&book.id, "重试查CANARY_LONG_CH2");
    retry_req.retry_of_turn_id = Some(plan2.turn_id.clone());
    retry_req.scope = CompanionScope::WholeOnce;
    let retry_plan = core.companion_begin_turn(retry_req).unwrap();
    assert_eq!(retry_plan.effective_scope, CompanionScope::ReadOnly);
    let retry_search = core
        .companion_run_tool(retry_plan.turn_id.clone(), "r1".into(), "search_book".into(), r#"{"query":"CANARY_LONG_CH2"}"#.into())
        .unwrap();
    assert_eq!(retry_search.status, CompanionToolStatus::NoHits, "retry MUST NOT widen into newly read section 1");

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn forum_30_sequence_branch_isolation_duplicate_callid_and_long_chapter_budget() {
    let dir = temp_dir("forum");
    let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();

    // --- 1. Forum #30 3-turn sequence on concept-sample.txt ---
    let concept = core.import_book(companion_fixture("concept-sample.txt")).unwrap();
    let rev_c = core.book_text_revision(concept.id.clone()).unwrap();
    let s0 = core.sentences(concept.id.clone(), 0).unwrap();
    core.record_read_spans(concept.id.clone(), rev_c.digest.clone(), vec![full_section_span(0, &s0).unwrap()]).unwrap();

    let frankfurt_sent = s0.iter().position(|s| s.contains("法兰克福学派")).unwrap() as u32;
    let frankfurt_off = utf16_len(&s0[frankfurt_sent as usize][..s0[frankfurt_sent as usize].find("法兰克福学派").unwrap()]);
    let sel_span = TextSpan {
        section: 0,
        start: TextPoint { sentence: frankfurt_sent, offset: frankfurt_off },
        end: TextPoint { sentence: frankfurt_sent, offset: frankfurt_off + utf16_len("法兰克福学派") },
    };

    // Turn 1: selection query goes uniformly through ToolLoop so the model may answer directly or look up context.
    let mut req1 = default_request(&concept.id, "这是什么？");
    req1.action_kind = Some("explain".into());
    req1.selection_span = Some(sel_span);
    req1.selection_text = Some("法兰克福学派".into());
    let plan1 = core.companion_begin_turn(req1).unwrap();
    assert_eq!(plan1.route, CompanionRoute::ToolLoop);
    assert!(!plan1.tools.is_empty());
    assert!(plan1.system_prompt.contains("背景知识与原文分工"));
    assert!(!plan1.user_prompt.contains("CANARY_CONCEPT_CH3"));
    let _ = core.companion_finish_turn(plan1.turn_id.clone()).unwrap();

    // Turn 2: "那作者在这里认同他们吗？" -> ToolLoop, inherits selection evidence, tests duplicate callId & whole-turn exclusion!
    let mut req2 = default_request(&concept.id, "那作者在这里认同他们吗？");
    req2.prior_turns = vec![
        CompanionPriorTurn {
            turn_id: plan1.turn_id.clone(),
            scope_is_whole: false,
            completed: true,
            strict_text_only: false,
            question: "这是什么？".into(),
            answer: "法兰克福学派是以批判理论著称的思想流派。".into(),
            selection_text: Some("法兰克福学派".into()),
            selection_span: Some(sel_span),
            cited_spans: vec![sel_span],
        },
        // Simulate a prior whole-book turn AND an incomplete turn — BOTH must be excluded!
        CompanionPriorTurn {
            turn_id: "whole-leaked".into(),
            scope_is_whole: true,
            completed: true,
            strict_text_only: false,
            question: "全书结局是什么？".into(),
            answer: "CANARY_CONCEPT_CH3_BODY 秘密结局".into(),
            selection_text: None,
            selection_span: None,
            cited_spans: Vec::new(),
        },
        CompanionPriorTurn {
            turn_id: "cancelled-turn".into(),
            scope_is_whole: false,
            completed: false,
            strict_text_only: false,
            question: "被中断的问题".into(),
            answer: "半截回答".into(),
            selection_text: None,
            selection_span: None,
            cited_spans: Vec::new(),
        },
    ];
    let plan2 = core.companion_begin_turn(req2).unwrap();
    assert_eq!(plan2.route, CompanionRoute::ToolLoop);
    assert_eq!(plan2.history_messages.len(), 2); // Only the 1 compliant read-only completed turn!
    assert!(!plan2.history_messages.iter().any(|m| m.content.contains("CANARY_CONCEPT_CH3_BODY") || m.content.contains("半截回答")));
    assert!(!plan2.initial_evidence.is_empty());

    // Duplicate callId MUST reuse cached result and NOT increment tool_calls_used!
    let tc1 = core
        .companion_run_tool(plan2.turn_id.clone(), "dup-call".into(), "search_book".into(), r#"{"query":"法兰克福学派"}"#.into())
        .unwrap();
    let tc2 = core
        .companion_run_tool(plan2.turn_id.clone(), "dup-call".into(), "search_book".into(), r#"{"query":"法兰克福学派"}"#.into())
        .unwrap();
    assert_eq!(tc1, tc2);
    let rep2 = core.companion_finish_turn(plan2.turn_id.clone()).unwrap();
    assert_eq!(rep2.tool_calls_used, 1);

    // --- 2. Long chapter recap budget test ---
    let long_book = core.import_book(companion_fixture("long-chapter-sample.txt")).unwrap();
    let rev_l = core.book_text_revision(long_book.id.clone()).unwrap();
    let long_s0 = core.sentences(long_book.id.clone(), 0).unwrap();
    core.record_read_spans(long_book.id.clone(), rev_l.digest.clone(), vec![full_section_span(0, &long_s0).unwrap()]).unwrap();

    let mut recap_req = default_request(&long_book.id, "帮我回顾这一章");
    recap_req.action_kind = Some("chapter".into());
    recap_req.anchor = Some(Position { section: 0, sentence: 0 });
    recap_req.context_char_budget = Some(1200);
    let recap_plan = core.companion_begin_turn(recap_req).unwrap();
    assert_eq!(recap_plan.route, CompanionRoute::ToolLoop);
    assert!(!recap_plan.tools.is_empty());
    assert!(!recap_plan.user_prompt.contains("CANARY_LONG_CH2"));
    let read_res = core
        .companion_run_tool(recap_plan.turn_id.clone(), "read-ch0".into(), "read_passage".into(), r#"{"section":0}"#.into())
        .unwrap();
    assert!(!read_res.result_json.contains("CANARY_LONG_CH2"));

    let _ = std::fs::remove_dir_all(&dir);
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(32))]

    /// Property test: for ANY arbitrary authorized sub-spans (including arbitrary UTF-16 offsets
    /// that may fall inside emoji surrogate pairs and leave arbitrary holes), every search preview
    /// and every read_passage text returned by Book Companion MUST be a substring of an authorized
    /// span's exact text and NEVER leak any character from an unauthorized canary region!
    #[test]
    fn prop_every_returned_char_lies_strictly_inside_authorized_spans(
        s0_start in 0u32..16,
        s0_len in 1u32..12,
        s1_start in 0u32..16,
        s1_len in 1u32..12,
        query_pick in 0usize..6,
    ) {
        let dir = temp_dir("prop");
        let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
        let book = core.import_book(companion_fixture("novel-sample.txt")).unwrap();
        let rev = core.book_text_revision(book.id.clone()).unwrap();

        let sents0 = core.sentences(book.id.clone(), 0).unwrap();
        let sents1 = core.sentences(book.id.clone(), 1).unwrap();

        let sp0 = TextSpan {
            section: 0,
            start: TextPoint { sentence: 1, offset: s0_start },
            end: TextPoint { sentence: 1, offset: s0_start + s0_len },
        };
        let sp1 = TextSpan {
            section: 1,
            start: TextPoint { sentence: 2, offset: s1_start },
            end: TextPoint { sentence: 2, offset: s1_start + s1_len },
        };
        let _ = core.record_read_spans(book.id.clone(), rev.digest.clone(), vec![sp0, sp1]).unwrap();

        let summary = core.read_coverage_summary(book.id.clone(), "zh".into()).unwrap();
        let mut allowed_slices: Vec<String> = Vec::new();
        for sec_cov in &summary.sections {
            let sents = if sec_cov.section == 0 { &sents0 } else { &sents1 };
            for sp in &sec_cov.spans {
                allowed_slices.push(slice_span(sents, sp));
            }
        }

        let queries = ["铜钥匙", "老钟", "钥匙", "甲乙", "CANARY_CH3", "渡口"];
        let q = queries[query_pick];
        let plan = core.companion_begin_turn(default_request(&book.id, q)).unwrap();

        // Check search_book output.
        let sr = core
            .companion_run_tool(plan.turn_id.clone(), "p-s".into(), "search_book".into(), format!(r#"{{"query":"{q}"}}"#))
            .unwrap();
        prop_assert!(!sr.result_json.contains("CANARY_CH3"));
        prop_assert!(!sr.result_json.contains("CANARY_CH4"));

        let v: Value = serde_json::from_str(&sr.result_json).unwrap();
        if let Some(hits) = v["hits"].as_array() {
            for (idx, h) in hits.iter().enumerate() {
                let preview = h["preview"].as_str().unwrap().trim_matches('…');
                prop_assert!(
                    allowed_slices.iter().any(|allowed| allowed.contains(preview)),
                    "preview `{preview}` not contained in allowed slices {:?}", allowed_slices
                );
                let pid = h["passageId"].as_str().unwrap();
                let rr = core
                    .companion_run_tool(
                        plan.turn_id.clone(),
                        format!("p-r-{idx}"),
                        "read_passage".into(),
                        format!(r#"{{"passageId":"{pid}"}}"#),
                    )
                    .unwrap();
                if rr.status == CompanionToolStatus::Ok {
                    let rv: Value = serde_json::from_str(&rr.result_json).unwrap();
                    let txt = rv["text"].as_str().unwrap();
                    prop_assert!(
                        allowed_slices.iter().any(|allowed| allowed.contains(txt)),
                        "passage `{txt}` not contained in allowed slices {:?}", allowed_slices
                    );
                }
            }
        }

        let _ = std::fs::remove_dir_all(&dir);
    }
}

#[test]
fn remote_clear_blocks_buffered_pages_history_and_in_flight_replies() {
    let local_dir = temp_dir("clear-local");
    let remote_dir = temp_dir("clear-remote");
    let local = YuyueCore::open(local_dir.clone(), "Reader".into(), "macos".into()).unwrap();
    let remote = YuyueCore::open(remote_dir.clone(), "Phone".into(), "ios".into()).unwrap();
    let fixture = companion_fixture("novel-sample.txt");
    let book = local.import_book(fixture.clone()).unwrap().id;
    remote.import_book(fixture).unwrap();
    let revision = local.book_text_revision(book.clone()).unwrap().digest;
    let generation = local.read_coverage_generation(book.clone(), revision.clone()).unwrap();
    let span = full_section_span(0, &local.sentences(book.clone(), 0).unwrap()).unwrap();
    assert!(local.record_buffered_read_spans(book.clone(), revision.clone(), generation.clone(), vec![span]).unwrap());
    sync_pair(&local, &remote);

    let mut req = default_request(&book, "解释一下这里的线索");
    req.selection_span = Some(span);
    let original = local.companion_begin_turn(req).unwrap();
    local.companion_finish_turn(original.turn_id.clone()).unwrap();
    let mut followup = default_request(&book, "作者在这里表达了什么？");
    followup.prior_turns.push(CompanionPriorTurn {
        turn_id: original.turn_id, completed: true, scope_is_whole: false, strict_text_only: false,
        question: "解释这段".into(), answer: "前面的线索提到了铜钥匙".into(),
        selection_text: Some("铜钥匙".into()), selection_span: Some(span), cited_spans: vec![],
    });
    let in_flight = local.companion_begin_turn(followup.clone()).unwrap();
    assert_eq!(in_flight.history_messages.len(), 2);
    remote.clear_read_coverage(book.clone(), "zh".into()).unwrap();
    sync_pair(&remote, &local);

    let tid = in_flight.turn_id;
    assert!(local.companion_validate_segment(tid.clone(), "迟到的段落".into()).is_err());
    assert!(local.companion_validate_answer(tid.clone(), "迟到的答案".into()).is_err());
    assert!(local.companion_finish_turn(tid).is_err());
    assert!(!local.record_buffered_read_spans(book.clone(), revision.clone(), generation, vec![span]).unwrap());
    let after_clear = local.companion_begin_turn(followup).unwrap();
    assert!(after_clear.history_messages.is_empty());
    assert!(after_clear.initial_evidence.is_empty());
    assert!(!after_clear.user_prompt.contains("铜钥匙"));
    let new_generation = local.read_coverage_generation(book.clone(), revision.clone()).unwrap();
    assert!(local.record_buffered_read_spans(book, revision, new_generation, vec![span]).unwrap());
    std::fs::remove_dir_all(local_dir).unwrap();
    std::fs::remove_dir_all(remote_dir).unwrap();
}

#[test]
fn resume_uses_confirmed_excerpts_before_the_stop_and_keeps_them_when_tools_run_out() {
    let core = YuyueCore::open(temp_dir("resume"), "Mac".into(), "macos".into()).unwrap();
    let book = core.import_book(companion_fixture("novel-sample.txt")).unwrap();
    let sections = core.book(book.id.clone()).unwrap().sections;
    let (section, sentences) = (0..sections.len() as u32)
        .map(|section| (section, core.sentences(book.id.clone(), section).unwrap()))
        .find(|(_, sentences)| sentences.iter().any(|s| s.contains("甲乙丙丁")))
        .unwrap();
    let index = sentences.iter().position(|s| s.contains("甲乙丙丁")).unwrap() as u32;
    let offset = utf16_len(sentences[index as usize].split_once("甲乙丙丁").unwrap().0);
    let read = TextSpan::new(section, TextPoint { sentence: index, offset },
        TextPoint { sentence: index, offset: offset + 2 });
    let later = full_section_span(section, &sentences).unwrap();
    let revision = core.book_text_revision(book.id.clone()).unwrap();
    core.record_read_spans(book.id.clone(), revision.digest, vec![read, TextSpan::new(section,
        TextPoint { sentence: index + 1, offset: 0 }, later.end)]).unwrap();
    let request = |capability| CompanionTurnRequest {
        action_kind: Some("recap".into()),
        scope: CompanionScope::WholeBook,
        anchor: Some(Position { section, sentence: index }),
        capability,
        ..default_request(&book.id, "帮我回顾一下目前为止发生了什么？")
    };
    for capability in [CompanionCapability::PlainText, CompanionCapability::ToolCalling] {
        let plan = core.companion_begin_turn(request(capability)).unwrap();
        assert_eq!(plan.effective_scope, CompanionScope::ReadOnly);
        assert_eq!(plan.initial_evidence.len(), 1);
        assert_eq!(plan.initial_evidence[0].text, "甲乙");
        assert!(!plan.user_prompt.contains("丙丁"));
        if plan.tools.is_empty() { continue; }
        for n in 0..plan.max_tool_calls {
            let res = core.companion_run_tool(plan.turn_id.clone(), format!("call{n}"),
                "search_book".into(), r#"{"query":"铜牌"}"#.into()).unwrap();
            assert_eq!(res.status, CompanionToolStatus::NoHits);
        }
        let final_reply = core.companion_validate_answer(plan.turn_id.clone(), String::new()).unwrap();
        assert!(final_reply.clean_text.contains("核对出处"));
        assert_eq!(final_reply.cited_evidence[0].span, read);
        for _ in 0..plan.max_model_generations {
            assert!(core.companion_preflight_turn(plan.turn_id.clone(), true).unwrap().allowed);
        }
        let invalid = core.companion_validate_answer(plan.turn_id, "虚构的结论 [e99]".into()).unwrap();
        assert!(!invalid.clean_text.contains("虚构"));
        assert_eq!(invalid.cited_evidence[0].span, read);
        assert!(!invalid.needs_repair);
    }
    core.clear_read_coverage(book.id.clone(), "zh".into()).unwrap();
    let empty = core.companion_begin_turn(request(CompanionCapability::ToolCalling)).unwrap();
    assert_eq!(empty.route, CompanionRoute::NeedClarification);
    assert!(empty.clarification_prompt.unwrap().contains("阅读片段"));
}

#[test]
fn structured_markdown_skeleton_outline_multi_query_and_fingerprint_invariance() {
    let dir = temp_dir("md-structure");
    let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
    let md_path = std::path::PathBuf::from(&dir).join("structured-sample.md");
    std::fs::create_dir_all(&dir).unwrap();
    let md_doc = "\
# 第一章 渡口风声

### 老钟的叮嘱

秋雨落进江湾时，林舟在旧渡口等了半个钟头。老钟提着灯笼走到石阶前，把那把旧铜钥匙交给了林舟。

> 旧账本封存在北仓库，铜钥匙绝不可交给外人。

- 铜钥匙
- 铁柜
- 码头日志

### CANARY_UNREAD_SUBHEADING

未读段落里藏着 CANARY_UNREAD_BODY_TOKEN 与终极秘密。

# 第二章 仓库夜色

### 北仓核对

夜里林舟拿着铜钥匙赶往北仓库，再次与老钟核对渡口记录。老钟提醒林舟留心码头日志。
";
    std::fs::write(&md_path, md_doc).unwrap();
    let book = core.import_book(md_path.to_string_lossy().into_owned()).unwrap();
    let rev = core.book_text_revision(book.id.clone()).unwrap();

    // A short Markdown file imports as a single rich section containing headings, quotes, and lists.
    let sec = 0u32;
    let sents = core.sentences(book.id.clone(), sec).unwrap();
    let canary_start = sents
        .iter()
        .position(|s| s.contains("CANARY_UNREAD_SUBHEADING"))
        .expect("unread subheading") as u32;
    let ch2_start = sents
        .iter()
        .position(|s| s.contains("仓库夜色"))
        .expect("second heading") as u32;
    assert!(canary_start >= 2 && ch2_start > canary_start + 1);

    // Authorize two disjoint spans surrounding the unread CANARY_UNREAD_SUBHEADING + body hole!
    let span_before = TextSpan::new(
        sec,
        TextPoint { sentence: 0, offset: 0 },
        TextPoint { sentence: canary_start - 1, offset: utf16_len(&sents[(canary_start - 1) as usize]) },
    );
    let last_idx = (sents.len() - 1) as u32;
    let span_after = TextSpan::new(
        sec,
        TextPoint { sentence: ch2_start, offset: 0 },
        TextPoint { sentence: last_idx, offset: utf16_len(&sents[last_idx as usize]) },
    );
    core.record_read_spans(book.id.clone(), rev.digest.clone(), vec![span_before, span_after]).unwrap();

    // Add 1 highlight inside authorized span_before and 1 highlight inside the UNREAD middle hole.
    let auth_sent_idx = sents.iter().position(|s| s.contains("旧铜钥匙")).unwrap() as u32;
    let unread_body_idx = sents.iter().position(|s| s.contains("CANARY_UNREAD_BODY_TOKEN")).unwrap() as u32;
    core.add_mark(
        book.id.clone(),
        sec,
        TextPoint { sentence: auth_sent_idx, offset: 0 },
        TextPoint { sentence: auth_sent_idx, offset: utf16_len(&sents[auth_sent_idx as usize]) },
        sents[auth_sent_idx as usize].clone(),
        MarkStyle::Yellow,
        None,
    )
    .unwrap();
    core.add_mark(
        book.id.clone(),
        sec,
        TextPoint { sentence: unread_body_idx, offset: 0 },
        TextPoint { sentence: unread_body_idx, offset: utf16_len(&sents[unread_body_idx as usize]) },
        sents[unread_body_idx as usize].clone(),
        MarkStyle::Blue,
        None,
    )
    .unwrap();

    let mut req = default_request(&book.id, "老钟和铜钥匙在目前读到的内容里有什么线索？");
    req.anchor = Some(Position { section: sec, sentence: auth_sent_idx });
    let plan = core.companion_begin_turn(req).unwrap();
    assert_eq!(plan.route, CompanionRoute::ToolLoop);

    // 1. <book_outline> injected into user_prompt with authorized skeleton and ZERO unread leaks.
    assert!(plan.user_prompt.contains("<book_outline>"), "missing outline: {}", plan.user_prompt);
    assert!(plan.user_prompt.contains("</book_outline>"));
    assert!(plan.user_prompt.contains("老钟的叮嘱"));
    assert!(plan.user_prompt.contains("划线1处"), "must count only authorized mark: {}", plan.user_prompt);
    assert!(!plan.user_prompt.contains("划线2处"));
    assert!(!plan.user_prompt.contains("CANARY_UNREAD_SUBHEADING"));
    assert!(!plan.user_prompt.contains("CANARY_UNREAD_BODY_TOKEN"));

    // 2. Enriched list_sections skeleton respects spoiler fence strictly (even for holes in the same section).
    let ls = core
        .companion_run_tool(plan.turn_id.clone(), "ls-1".into(), "list_sections".into(), "{}".into())
        .unwrap();
    assert_eq!(ls.status, CompanionToolStatus::Ok);
    assert!(!ls.result_json.contains("CANARY_UNREAD"));
    let ls_v: Value = serde_json::from_str(&ls.result_json).unwrap();
    let secs = ls_v["sections"].as_array().unwrap();
    let sec_obj = secs.iter().find(|s| s["section"].as_u64() == Some(sec as u64)).unwrap();
    assert_eq!(sec_obj["coverage"].as_str(), Some("partial"));
    assert_eq!(sec_obj["current"].as_bool(), Some(true));
    assert!(sec_obj["readChars"].as_u64().unwrap() > 0);
    assert_eq!(sec_obj["markCount"].as_u64(), Some(1));
    let subs: Vec<&str> = sec_obj["subheadings"].as_array().unwrap().iter().filter_map(Value::as_str).collect();
    assert!(subs.iter().any(|s| s.contains("老钟的叮嘱")), "subs={subs:?}");
    assert!(subs.iter().any(|s| s.contains("北仓核对")), "subs={subs:?}");
    assert!(!subs.iter().any(|s| s.contains("CANARY")));
    assert!(!sec_obj["keywords"].as_array().unwrap().is_empty());
    assert!(ls_v["budget"]["callsLeft"].as_u64().is_some());

    // 3. Multi-query search_book returns authorized subheadings and never leaks unread hole.
    let sr = core
        .companion_run_tool(
            plan.turn_id.clone(),
            "sb-1".into(),
            "search_book".into(),
            r#"{"queries":["老钟","铜钥匙"]}"#.into(),
        )
        .unwrap();
    assert_eq!(sr.status, CompanionToolStatus::Ok);
    assert!(!sr.result_json.contains("CANARY_UNREAD"));
    let sr_v: Value = serde_json::from_str(&sr.result_json).unwrap();
    let hits = sr_v["hits"].as_array().unwrap();
    assert!(
        hits.iter().any(|h| h.get("subheading").and_then(Value::as_str).is_some_and(|s| s.contains("老钟的叮嘱"))),
        "expected authorized subheading in search hits: {}",
        sr.result_json
    );
    assert!(
        hits.iter().any(|h| h.get("subheading").and_then(Value::as_str).is_some_and(|s| s.contains("北仓核对"))),
        "expected second authorized subheading in search hits: {}",
        sr.result_json
    );

    // 4. read_passage returns Markdown-formatted authorized text with concise JSON, stops at hole, AND passes live fingerprint verification!
    let hit_before_hole = hits
        .iter()
        .find(|h| h.get("subheading").and_then(Value::as_str).is_some_and(|s| s.contains("老钟的叮嘱")))
        .expect("hit under 老钟的叮嘱")["passageId"]
        .as_str()
        .unwrap()
        .to_string();
    let rr = core
        .companion_run_tool(
            plan.turn_id.clone(),
            "rp-1".into(),
            "read_passage".into(),
            format!(r#"{{"passageId":"{hit_before_hole}"}}"#),
        )
        .unwrap();
    assert_eq!(rr.status, CompanionToolStatus::Ok);
    assert!(!rr.result_json.contains("CANARY_UNREAD"));
    let rr_v: Value = serde_json::from_str(&rr.result_json).unwrap();
    // Concise JSON omits machine coordinates and duplicate section index.
    assert!(rr_v.get("start").is_none());
    assert!(rr_v.get("end").is_none());
    assert!(rr_v.get("section").is_none());
    assert_eq!(rr_v["truncatedByHole"].as_bool(), Some(true));
    assert!(rr_v["budget"]["callsLeft"].as_u64().is_some());
    assert!(rr_v["budget"]["charsLeft"].as_u64().is_some());

    let md_text = rr_v["text"].as_str().unwrap();
    assert!(md_text.contains("\n\n"), "expected Markdown paragraph breaks: {md_text:?}");
    assert!(md_text.contains("### 老钟的叮嘱"), "expected Markdown subheading: {md_text:?}");
    assert!(md_text.contains("> 旧账本封存在北仓库"), "expected Markdown blockquote: {md_text:?}");
    assert!(md_text.contains("- 铜钥匙"), "expected Markdown list item: {md_text:?}");
    assert_eq!(rr.new_evidence.len(), 1);
    let ev_id = rr.new_evidence[0].evidence_id.clone();

    // Live intersection + fingerprint check MUST succeed even with Markdown-formatted evidence!
    assert!(core.companion_preflight_turn(plan.turn_id.clone(), true).unwrap().allowed);
    let seg = core
        .companion_validate_segment(plan.turn_id.clone(), format!("老钟在渡口把旧铜钥匙交给了林舟 [{ev_id}]。"))
        .unwrap();
    assert!(!seg.has_invalid_citation);
    let ans = core
        .companion_validate_answer(plan.turn_id.clone(), format!("老钟在渡口把旧铜钥匙交给了林舟 [{ev_id}]。"))
        .unwrap();
    assert!(!ans.needs_repair);
    assert_eq!(ans.cited_evidence.len(), 1);
    let rep = core.companion_finish_turn(plan.turn_id).unwrap();
    assert_eq!(rep.tool_calls_used, 3);

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn batch_read_passage_dedup_and_last_call_budget_hint() {
    let dir = temp_dir("batch-budget");
    let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
    let book = core.import_book(companion_fixture("novel-sample.txt")).unwrap();
    let rev = core.book_text_revision(book.id.clone()).unwrap();
    let s0 = core.sentences(book.id.clone(), 0).unwrap();
    let s1 = core.sentences(book.id.clone(), 1).unwrap();
    core.record_read_spans(
        book.id.clone(),
        rev.digest,
        vec![full_section_span(0, &s0).unwrap(), full_section_span(1, &s1).unwrap()],
    )
    .unwrap();

    let plan = core.companion_begin_turn(default_request(&book.id, "林舟和老钟在前两章做了什么？")).unwrap();
    assert_eq!(plan.route, CompanionRoute::ToolLoop);

    // Call 1: search across both sections.
    let sr = core
        .companion_run_tool(
            plan.turn_id.clone(),
            "c1".into(),
            "search_book".into(),
            r#"{"queries":["林舟","老钟"]}"#.into(),
        )
        .unwrap();
    assert_eq!(sr.status, CompanionToolStatus::Ok);
    let sv: Value = serde_json::from_str(&sr.result_json).unwrap();
    assert_eq!(sv["bySection"].as_array().expect("bySection across 2 sections").len(), 2);
    let hits = sv["hits"].as_array().unwrap();
    let pid_s0 = hits.iter().find(|h| h["section"].as_u64() == Some(0)).unwrap()["passageId"].as_str().unwrap().to_string();
    let pid_s1 = hits.iter().find(|h| h["section"].as_u64() == Some(1)).unwrap()["passageId"].as_str().unwrap().to_string();

    // Call 2: batch read_passage with duplicate pid_s0 + pid_s1 -> deduplicates to 2 unique passages in 1 tool call!
    let br = core
        .companion_run_tool(
            plan.turn_id.clone(),
            "c2".into(),
            "read_passage".into(),
            format!(r#"{{"passageIds":["{pid_s0}","{pid_s0}","{pid_s1}"]}}"#),
        )
        .unwrap();
    assert_eq!(br.status, CompanionToolStatus::Ok);
    let bv: Value = serde_json::from_str(&br.result_json).unwrap();
    let passages = bv["passages"].as_array().unwrap();
    assert_eq!(passages.len(), 2, "duplicate passageId should be deduplicated: {}", br.result_json);
    assert_eq!(br.new_evidence.len(), 2);
    assert_ne!(br.new_evidence[0].span.section, br.new_evidence[1].span.section);
    assert_eq!(bv["budget"]["callsLeft"].as_u64(), Some((plan.max_tool_calls - 2) as u64));
    assert!(bv["budget"].get("hint").is_none());

    // Calls 3..5: reach callsLeft == 1 -> budget.hint == "last_call".
    let mut fifth_json = Value::Null;
    for idx in 3..=5 {
        let r = core
            .companion_run_tool(plan.turn_id.clone(), format!("c{idx}"), "list_sections".into(), "{}".into())
            .unwrap();
        assert_eq!(r.status, CompanionToolStatus::Ok);
        if idx == 5 {
            fifth_json = serde_json::from_str(&r.result_json).unwrap();
        }
    }
    assert_eq!(fifth_json["budget"]["callsLeft"].as_u64(), Some(1));
    assert_eq!(fifth_json["budget"]["hint"].as_str(), Some("last_call"));

    // Call 6: last allowed call exhausts call budget; Call 7 returns BudgetExhausted.
    let sixth = core
        .companion_run_tool(plan.turn_id.clone(), "c6".into(), "list_sections".into(), "{}".into())
        .unwrap();
    assert_eq!(sixth.status, CompanionToolStatus::Ok);
    assert!(sixth.budget_exhausted);
    let seventh = core
        .companion_run_tool(plan.turn_id.clone(), "c7".into(), "list_sections".into(), "{}".into())
        .unwrap();
    assert_eq!(seventh.status, CompanionToolStatus::BudgetExhausted);

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn latin_trigram_term_index_matches_stems_and_short_aliases_on_large_book() {
    let dir = temp_dir("latin-trigram");
    let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
    std::fs::create_dir_all(&dir).unwrap();
    let txt_path = std::path::PathBuf::from(&dir).join("large-english.txt");

    // Generate >= 70 sentences across 3 chapters so the persistent TermIndex (>= 60 sentences) is active.
    let mut doc = String::from("Chapter 1 The Harbor\n\n");
    for i in 1..=35 {
        doc.push_str(&format!("Morning mist drifted slowly over harbor pier number {i} while sailors checked the ropes.\n"));
    }
    doc.push_str("Elena feared a sudden betrayal before midnight and hid the brass keys under the floorboards.\n\n");
    doc.push_str("Chapter 2 The Archive\n\n");
    for i in 1..=35 {
        doc.push_str(&format!("Dust settled quietly across archive shelf number {i} during the long winter evening.\n"));
    }
    doc.push_str("An experimental AI cataloged every ledger entry inside the municipal vault.\n\n");
    doc.push_str("Chapter 3 The Finale\n\n");
    doc.push_str("The final betrayal revealed CANARY_LARGE_LATIN_SECRET in the epilogue.\n");
    std::fs::write(&txt_path, doc).unwrap();

    let book = core.import_book(txt_path.to_string_lossy().into_owned()).unwrap();
    let rev = core.book_text_revision(book.id.clone()).unwrap();
    let detail = core.book(book.id.clone()).unwrap();

    let mut ch1 = None;
    let mut ch2 = None;
    for sec in 0..detail.sections.len() as u32 {
        let sents = core.sentences(book.id.clone(), sec).unwrap();
        let joined = sents.join(" ");
        if joined.contains("Elena feared") {
            ch1 = Some((sec, sents));
        } else if joined.contains("experimental AI") {
            ch2 = Some((sec, sents));
        }
    }
    let (s_ch1, sents1) = ch1.expect("chapter 1");
    let (s_ch2, sents2) = ch2.expect("chapter 2");
    assert!(sents1.len() + sents2.len() >= 60, "book must exceed TermIndex threshold");

    core.record_read_spans(
        book.id.clone(),
        rev.digest,
        vec![full_section_span(s_ch1, &sents1).unwrap(), full_section_span(s_ch2, &sents2).unwrap()],
    )
    .unwrap();

    let plan = core.companion_begin_turn(default_request(&book.id, "What happened with the betrayal and AI?")).unwrap();

    // Stem query "betray" MUST match "betrayal" even with active persistent TermIndex!
    let r_stem = core
        .companion_run_tool(plan.turn_id.clone(), "t1".into(), "search_book".into(), r#"{"query":"betray"}"#.into())
        .unwrap();
    assert_eq!(r_stem.status, CompanionToolStatus::Ok);
    assert!(r_stem.result_json.contains("betrayal"));
    assert!(!r_stem.result_json.contains("CANARY_LARGE_LATIN_SECRET"));

    // Stem query "key" MUST match "keys".
    let r_plural = core
        .companion_run_tool(plan.turn_id.clone(), "t2".into(), "search_book".into(), r#"{"query":"key"}"#.into())
        .unwrap();
    assert_eq!(r_plural.status, CompanionToolStatus::Ok);
    assert!(r_plural.result_json.contains("keys"));

    // Combined stem + 2-char Latin alias ("AI") MUST find BOTH sections without false pruning!
    let r_combo = core
        .companion_run_tool(
            plan.turn_id.clone(),
            "t3".into(),
            "search_book".into(),
            r#"{"queries":["betray","AI"]}"#.into(),
        )
        .unwrap();
    assert_eq!(r_combo.status, CompanionToolStatus::Ok);
    let cv: Value = serde_json::from_str(&r_combo.result_json).unwrap();
    let by_sec = cv["bySection"].as_array().expect("hits expected in both ch1 and ch2");
    assert_eq!(by_sec.len(), 2, "expected both ch1 ('betrayal') and ch2 ('AI'): {}", r_combo.result_json);
    assert!(!r_combo.result_json.contains("CANARY_LARGE_LATIN_SECRET"));

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn real_markdown_import_restores_gfm_tables_inline_emphasis_and_fenced_code_with_spoiler_fence() {
    let dir = temp_dir("md-rich-e2e");
    let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
    std::fs::create_dir_all(&dir).unwrap();
    let md_path = std::path::PathBuf::from(&dir).join("tech-guide.md");
    let md_doc = "\
# 系统设计笔记

## 使用 `Option` 与核心原则

这里重点强调 **零剧透边界**、*低耗检索*、~~旧方案~~ 和 `read_passage` 协议。

| 方案 | 精度 | 耗时 |
| :--- | :---: | ---: |
| 旧版 | 一般 | 206 |
| **新版** | 极高 | 72 |
| 秘密方案 | CANARY_TABLE_CELL | 999 |

```rust
fn check_scope() -> bool {
    true
}
// CANARY_CODE_LINE
```
";
    std::fs::write(&md_path, md_doc).unwrap();
    let book = core.import_book(md_path.to_string_lossy().into_owned()).unwrap();
    let rev = core.book_text_revision(book.id.clone()).unwrap();
    let sents = core.sentences(book.id.clone(), 0).unwrap();

    // Authorize everything up to row 2 ("72"), leaving row 3 ("秘密方案" / "CANARY_TABLE_CELL") UNREAD,
    // plus the first 3 lines of the Rust code block while leaving "// CANARY_CODE_LINE" UNREAD!
    let row2_end_idx = sents.iter().position(|s| s == "72").expect("cell 72") as u32;
    let code_start_idx = sents.iter().position(|s| s.contains("fn check_scope")).expect("code start") as u32;
    let canary_code_idx = sents.iter().position(|s| s.contains("CANARY_CODE_LINE")).expect("canary code") as u32;
    assert!(canary_code_idx > code_start_idx);

    let span_main = TextSpan::new(
        0,
        TextPoint { sentence: 0, offset: 0 },
        TextPoint { sentence: row2_end_idx, offset: utf16_len(&sents[row2_end_idx as usize]) },
    );
    let span_code = TextSpan::new(
        0,
        TextPoint { sentence: code_start_idx, offset: 0 },
        TextPoint { sentence: canary_code_idx - 1, offset: utf16_len(&sents[(canary_code_idx - 1) as usize]) },
    );
    core.record_read_spans(book.id.clone(), rev.digest.clone(), vec![span_main, span_code]).unwrap();

    let plan = core.companion_begin_turn(default_request(&book.id, "新版方案耗时多少？check_scope 返回什么？")).unwrap();
    assert_eq!(plan.route, CompanionRoute::ToolLoop);
    assert!(!plan.user_prompt.contains("CANARY_TABLE_CELL"));
    assert!(!plan.user_prompt.contains("CANARY_CODE_LINE"));

    // 1. Search and read the table + prose span.
    let sr = core
        .companion_run_tool(
            plan.turn_id.clone(),
            "s1".into(),
            "search_book".into(),
            r#"{"queries":["零剧透边界","check_scope"]}"#.into(),
        )
        .unwrap();
    assert_eq!(sr.status, CompanionToolStatus::Ok);
    assert!(!sr.result_json.contains("CANARY_TABLE_CELL"));
    assert!(!sr.result_json.contains("CANARY_CODE_LINE"));
    let sv: Value = serde_json::from_str(&sr.result_json).unwrap();
    let hits = sv["hits"].as_array().unwrap();
    let pid_main = hits.iter().find(|h| h["preview"].as_str().unwrap().contains("零剧透边界")).unwrap()["passageId"]
        .as_str()
        .unwrap()
        .to_string();
    let pid_code = hits.iter().find(|h| h["preview"].as_str().unwrap().contains("check_scope")).unwrap()["passageId"]
        .as_str()
        .unwrap()
        .to_string();

    let br = core
        .companion_run_tool(
            plan.turn_id.clone(),
            "r1".into(),
            "read_passage".into(),
            format!(r#"{{"passageIds":["{pid_main}","{pid_code}"]}}"#),
        )
        .unwrap();
    assert_eq!(br.status, CompanionToolStatus::Ok);
    assert!(!br.result_json.contains("CANARY_TABLE_CELL"));
    assert!(!br.result_json.contains("CANARY_CODE_LINE"));
    let bv: Value = serde_json::from_str(&br.result_json).unwrap();
    let passages = bv["passages"].as_array().unwrap();
    assert_eq!(passages.len(), 2);

    let main_md = passages[0]["text"].as_str().unwrap();
    assert!(main_md.contains("## 使用 `Option` 与核心原则"), "heading inline code: {main_md:?}");
    assert!(main_md.contains("**零剧透边界**"), "bold: {main_md:?}");
    assert!(main_md.contains("*低耗检索*"), "italic: {main_md:?}");
    assert!(main_md.contains("~~旧方案~~"), "strikethrough: {main_md:?}");
    assert!(main_md.contains("`read_passage`"), "inline code: {main_md:?}");
    assert!(main_md.contains("| 方案 | 精度 | 耗时 |"), "table header: {main_md:?}");
    assert!(main_md.contains("| :--- | :---: | ---: |"), "table align sep: {main_md:?}");
    assert!(main_md.contains("| 旧版 | 一般 | 206 |"), "table row 1: {main_md:?}");
    assert!(main_md.contains("| **新版** | 极高 | 72 |"), "table row 2 with bold: {main_md:?}");
    assert_eq!(passages[0]["truncatedByHole"].as_bool(), Some(true));

    let code_md = passages[1]["text"].as_str().unwrap();
    assert!(code_md.starts_with("```rust\n"), "code fence with lang: {code_md:?}");
    assert!(code_md.contains("fn check_scope() -> bool {"), "code body: {code_md:?}");
    assert!(code_md.contains("    true"), "code indentation preserved: {code_md:?}");
    assert!(code_md.ends_with("\n```"), "code closing fence: {code_md:?}");
    assert_eq!(passages[1]["truncatedByHole"].as_bool(), Some(true));

    // 2. Live preflight & citation validation pass (canonical fingerprint invariant under rich Markdown).
    assert!(core.companion_preflight_turn(plan.turn_id.clone(), true).unwrap().allowed);
    let e1 = &br.new_evidence[0].evidence_id;
    let e2 = &br.new_evidence[1].evidence_id;
    let ans = core
        .companion_validate_answer(
            plan.turn_id.clone(),
            format!("新版耗时 72 [{e1}]，而 check_scope 返回 true [{e2}]。"),
        )
        .unwrap();
    assert!(!ans.needs_repair);
    assert_eq!(ans.cited_evidence.len(), 2);
    core.companion_finish_turn(plan.turn_id.clone()).unwrap();

    // 3. Length-changing ReplaceRule degrades gracefully without misaligning `**` or panicking!
    core.save_replace_rule(ReplaceRule {
        id: String::new(),
        book: Some(book.id.clone()),
        find: "零剧透边界".into(),
        replace: "严格防剧透授权边界机制".into(),
        regex: false,
        speech_only: false,
        enabled: true,
        order: 0.0,
    })
    .unwrap();
    let mut stale_retry = default_request(&book.id, "retry");
    stale_retry.retry_of_turn_id = Some(plan.turn_id);
    assert!(core.companion_begin_turn(stale_retry).is_err());
    let rev2 = core.book_text_revision(book.id.clone()).unwrap();
    let sents2 = core.sentences(book.id.clone(), 0).unwrap();
    let span2 = TextSpan::new(
        0,
        TextPoint { sentence: 0, offset: 0 },
        TextPoint { sentence: row2_end_idx, offset: utf16_len(&sents2[row2_end_idx as usize]) },
    );
    core.record_read_spans(book.id.clone(), rev2.digest, vec![span2]).unwrap();
    let plan2 = core.companion_begin_turn(default_request(&book.id, "查严格防剧透授权边界机制")).unwrap();
    let sr2 = core
        .companion_run_tool(plan2.turn_id.clone(), "s2".into(), "search_book".into(), r#"{"query":"严格防剧透授权边界机制"}"#.into())
        .unwrap();
    assert_eq!(sr2.status, CompanionToolStatus::Ok);
    let pid2 = serde_json::from_str::<Value>(&sr2.result_json).unwrap()["hits"][0]["passageId"]
        .as_str()
        .unwrap()
        .to_string();
    let rr2 = core
        .companion_run_tool(plan2.turn_id.clone(), "r2".into(), "read_passage".into(), format!(r#"{{"passageId":"{pid2}"}}"#))
        .unwrap();
    assert_eq!(rr2.status, CompanionToolStatus::Ok);
    let txt2 = serde_json::from_str::<Value>(&rr2.result_json).unwrap()["text"].as_str().unwrap().to_string();
    // Modified sentence safely falls back to plain text (no corrupted `**`), while unaffected table still renders as GFM!
    assert!(txt2.contains("严格防剧透授权边界机制"), "{txt2:?}");
    assert!(!txt2.contains("**严格"), "length-changed sentence must not misalign inline markers: {txt2:?}");
    assert!(txt2.contains("| **新版** | 极高 | 72 |"), "unaffected table cells keep GFM + bold: {txt2:?}");

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn chapter_summaries_work_for_unread_chapters_sync_via_crdt_and_respect_companion_scope() {
    let dir_a = temp_dir("sum-dev-a");
    let dir_b = temp_dir("sum-dev-b");
    let dev_a = YuyueCore::open(dir_a.clone(), "Mac".into(), "macos".into()).unwrap();
    let dev_b = YuyueCore::open(dir_b.clone(), "iPhone".into(), "ios".into()).unwrap();

    let fixture = companion_fixture("novel-sample.txt");
    let book_a = dev_a.import_book(fixture.clone()).unwrap();
    let book_b = dev_b.import_book(fixture).unwrap();
    assert_eq!(book_a.id, book_b.id);
    let book_id = book_a.id;

    assert!(dev_a.chapter_summaries(book_id.clone(), "zh".into()).unwrap().is_empty());
    assert!(dev_a.chapter_summaries("missing-book".into(), "zh".into()).is_err());
    let rev = dev_a.book_text_revision(book_id.clone()).unwrap();
    let s0 = dev_a.sentences(book_id.clone(), 0).unwrap();
    let s0_full = full_section_span(0, &s0).unwrap();

    // Device A & B have ONLY read Chapter 0 (Chapters 1..3 are completely unread!).
    dev_a.record_read_spans(book_id.clone(), rev.digest.clone(), vec![s0_full]).unwrap();
    dev_b.record_read_spans(book_id.clone(), rev.digest.clone(), vec![s0_full]).unwrap();

    // 1. Reader CAN prepare & save a full-chapter summary for an UNREAD chapter (only_read_spans = false)!
    let unread_ch3_plan = dev_a
        .companion_prepare_chapter_summary(book_id.clone(), 3, false, "zh".into())
        .unwrap()
        .expect("unread chapter summary prompt should be allowed by default");
    assert!(unread_ch3_plan.covers_full_section);
    assert!(unread_ch3_plan.user_prompt.contains("CANARY_CH4"));

    // Optional `only_read_spans = true` returns None for an unread chapter.
    assert!(
        dev_a
            .companion_prepare_chapter_summary(book_id.clone(), 3, true, "zh".into())
            .unwrap()
            .is_none()
    );

    // Save summaries for both read Ch.0 and unread Ch.3 on Device A.
    let ch0_plan = dev_a
        .companion_prepare_chapter_summary(book_id.clone(), 0, false, "zh".into())
        .unwrap()
        .expect("ch0 summary prompt");
    let rec0 = dev_a
        .save_chapter_summary(
            book_id.clone(),
            0,
            "林舟在旧渡口拿到林岚转交的旧铜钥匙，并见到提灯笼的老钟。".into(),
            ChapterSummarySource::Ai,
            Some(ch0_plan.revision_digest),
            ch0_plan.covered_spans,
            "zh".into(),
        )
        .unwrap();
    assert!(rec0.is_read_covered);
    assert!(rec0.covers_full_section);
    assert!(!rec0.is_stale);

    let rec3 = dev_a
        .save_chapter_summary(
            book_id.clone(),
            3,
            "CANARY_SUMMARY_CH3_ENDING：终章揭晓秘密结局。".into(),
            ChapterSummarySource::Ai,
            Some(unread_ch3_plan.revision_digest),
            unread_ch3_plan.covered_spans,
            "zh".into(),
        )
        .unwrap();
    assert!(!rec3.is_read_covered);
    assert!(rec3.covers_full_section);

    // 2. CRDT sync carries BOTH chapter summaries to Device B, and `chapter_summaries()` shows BOTH!
    let vb = dev_b.sync_version().unwrap();
    let notes_batch = dev_a.export_changes_except(vb, vec![SyncPart::Reading]).unwrap();
    dev_b.import_changes(notes_batch).unwrap();

    let all_b = dev_b.chapter_summaries(book_id.clone(), "zh".into()).unwrap();
    assert_eq!(all_b.len(), 2);
    assert_eq!(all_b[0].section, 0);
    assert!(all_b[0].is_read_covered);
    assert_eq!(all_b[1].section, 3);
    assert!(!all_b[1].is_read_covered);
    assert!(all_b[1].summary.contains("CANARY_SUMMARY_CH3_ENDING"));

    // 3. In Book Companion ReadOnly mode, <book_outline> & list_sections inject Ch.0 summary
    //    and STILL never leak unread Ch.3 summary!
    let ro_plan = dev_b.companion_begin_turn(default_request(&book_id, "前面发生了什么？")).unwrap();
    assert!(ro_plan.user_prompt.contains("林舟在旧渡口拿到林岚转交的旧铜钥匙"));
    assert!(!ro_plan.user_prompt.contains("CANARY_SUMMARY_CH3_ENDING"));
    let ls_ro = dev_b
        .companion_run_tool(ro_plan.turn_id.clone(), "ls1".into(), "list_sections".into(), "{}".into())
        .unwrap();
    assert!(ls_ro.result_json.contains("林舟在旧渡口拿到林岚转交的旧铜钥匙"));
    assert!(!ls_ro.result_json.contains("CANARY_SUMMARY_CH3_ENDING"));
    dev_b.companion_finish_turn(ro_plan.turn_id).unwrap();

    // 4. In Book Companion WholeOnce mode, ALL saved chapter summaries (including Ch.3) ARE available!
    let mut whole_req = default_request(&book_id, "整本书结构是什么？");
    whole_req.scope = CompanionScope::WholeOnce;
    let whole_plan = dev_b.companion_begin_turn(whole_req).unwrap();
    assert!(whole_plan.user_prompt.contains("林舟在旧渡口拿到林岚转交的旧铜钥匙"));
    assert!(whole_plan.user_prompt.contains("CANARY_SUMMARY_CH3_ENDING"));
    dev_b.companion_finish_turn(whole_plan.turn_id).unwrap();

    // 5. Partial summary flags `can_refresh = true`, and `delete_chapter_summary` syncs tombstone!
    let s0_first = TextSpan::new(0, TextPoint { sentence: 0, offset: 0 }, TextPoint { sentence: 0, offset: utf16_len(&s0[0]) });
    let partial_rec = dev_b
        .save_chapter_summary(
            book_id.clone(),
            0,
            "第一章开头引入标题。".into(),
            ChapterSummarySource::User,
            Some(rev.digest),
            vec![s0_first],
            "zh".into(),
        )
        .unwrap();
    assert!(!partial_rec.covers_full_section);
    assert!(partial_rec.can_refresh);

    dev_b.delete_chapter_summary(book_id.clone(), 0).unwrap();
    let after_del_b = dev_b.chapter_summaries(book_id.clone(), "zh".into()).unwrap();
    assert_eq!(after_del_b.len(), 1);
    assert_eq!(after_del_b[0].section, 3);

    let va = dev_a.sync_version().unwrap();
    let del_batch = dev_b.export_changes_except(va, vec![SyncPart::Reading]).unwrap();
    dev_a.import_changes(del_batch).unwrap();
    let after_del_a = dev_a.chapter_summaries(book_id.clone(), "zh".into()).unwrap();
    assert!(after_del_a.iter().all(|r| r.section != 0));

    let _ = std::fs::remove_dir_all(&dir_a);
    let _ = std::fs::remove_dir_all(&dir_b);
}

#[test]
fn dynamic_budget_tiers_auto_promotion_stagnation_hints_and_repair_slot() {
    let dir = temp_dir("dyn-budget");
    let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
    std::fs::create_dir_all(&dir).unwrap();
    let txt_path = std::path::PathBuf::from(&dir).join("multi-chapter-mystery.txt");

    // 4 substantial chapters (> 4,500 chars total) so cloud starts in Standard and can promote to Deep.
    let mut doc = String::new();
    for ch in 1..=4 {
        doc.push_str(&format!("第{ch}章 线索第{ch}幕\n\n"));
        for p in 1..=18 {
            doc.push_str(&format!(
                "雨夜里的江岸边灯火昏黄，第{ch}章第{p}段记述了众人围绕码头仓库展开的漫长试探与对话，风声穿过石桥下的长廊。\n"
            ));
        }
        doc.push_str(&format!("林舟在第{ch}章暗格里发现了刻着暗纹的古铜铃，与旧账本相互印证。\n\n"));
    }
    std::fs::write(&txt_path, doc).unwrap();

    let book = core.import_book(txt_path.to_string_lossy().into_owned()).unwrap();
    let rev = core.book_text_revision(book.id.clone()).unwrap();
    let detail = core.book(book.id.clone()).unwrap();
    assert!(detail.sections.len() >= 4);

    let mut auth_spans = Vec::new();
    for sec in 0..4u32 {
        let sents = core.sentences(book.id.clone(), sec).unwrap();
        auth_spans.push(full_section_span(sec, &sents).unwrap());
    }
    core.record_read_spans(book.id.clone(), rev.digest, auth_spans).unwrap();

    // 1. Local model stays capped at Local tier (3 rounds / 6 calls / 5 gens) and NEVER promotes to Deep.
    let mut local_req = default_request(&book.id, "古铜铃到底怎么回事？");
    local_req.is_cloud_model = false;
    let local_plan = core.companion_begin_turn(local_req).unwrap();
    assert_eq!(local_plan.max_tool_rounds, 3);
    assert_eq!(local_plan.max_tool_calls, 6);
    assert_eq!(local_plan.max_model_generations, 5);
    assert!(core.companion_preflight_turn(local_plan.turn_id.clone(), true).unwrap().allowed);
    let local_sr = core
        .companion_run_tool(local_plan.turn_id.clone(), "l1".into(), "search_book".into(), r#"{"query":"古铜铃"}"#.into())
        .unwrap();
    let local_v: Value = serde_json::from_str(&local_sr.result_json).unwrap();
    assert_eq!(local_v["budget"]["tier"].as_str(), Some("local"));
    assert_eq!(local_v["budget"]["roundsLeft"].as_u64(), Some(2));
    core.companion_finish_turn(local_plan.turn_id).unwrap();

    // 2. Cloud Standard turn (zero keywords in question!) starts at Standard (3 soft rounds / 6 soft calls)
    //    and auto-promotes to Deep (5 rounds / 10 calls / 6,800 chars) when cross-section gain appears!
    let cloud_plan = core.companion_begin_turn(default_request(&book.id, "他为什么没把东西带走？")).unwrap();
    assert_eq!(cloud_plan.max_tool_rounds, 5);
    assert_eq!(cloud_plan.max_tool_calls, 6);
    assert_eq!(cloud_plan.max_model_generations, 7); // 5 tool rounds + 1 synthesis + 1 repair!

    // Round 1: list_sections stays Standard with roundsLeft = 2 (3 - 1).
    assert!(core.companion_preflight_turn(cloud_plan.turn_id.clone(), true).unwrap().allowed);
    let r1 = core
        .companion_run_tool(cloud_plan.turn_id.clone(), "c1".into(), "list_sections".into(), "{}".into())
        .unwrap();
    let v1: Value = serde_json::from_str(&r1.result_json).unwrap();
    assert_eq!(v1["budget"]["tier"].as_str(), Some("standard"));
    assert_eq!(v1["budget"]["roundsLeft"].as_u64(), Some(2));
    assert_eq!(v1["budget"]["callsLeft"].as_u64(), Some(5));

    // Round 2: search_book hits 4 chapters -> auto-promotes Standard -> Deep!
    assert!(core.companion_preflight_turn(cloud_plan.turn_id.clone(), true).unwrap().allowed);
    let r2 = core
        .companion_run_tool(cloud_plan.turn_id.clone(), "c2".into(), "search_book".into(), r#"{"query":"古铜铃"}"#.into())
        .unwrap();
    let v2: Value = serde_json::from_str(&r2.result_json).unwrap();
    assert_eq!(v2["budget"]["tier"].as_str(), Some("deep"));
    assert_eq!(v2["budget"]["roundsLeft"].as_u64(), Some(3)); // 5 - 2
    assert_eq!(v2["budget"]["callsLeft"].as_u64(), Some(8)); // 10 - 2
    assert!(!r2.budget_exhausted);

    // Advance to Round 5 (final allowed tool round): tool succeeds with budget_exhausted == true,
    // AND 2 generations STILL remain (6th for synthesis + 7th for citation repair)!
    for _ in 3..=5 {
        assert!(core.companion_preflight_turn(cloud_plan.turn_id.clone(), true).unwrap().allowed);
    }
    let r5 = core
        .companion_run_tool(cloud_plan.turn_id.clone(), "c5".into(), "list_sections".into(), "{}".into())
        .unwrap();
    assert_eq!(r5.status, CompanionToolStatus::Ok);
    assert!(r5.budget_exhausted);
    let synth_pf = core.companion_preflight_turn(cloud_plan.turn_id.clone(), true).unwrap();
    assert!(synth_pf.allowed);
    assert_eq!(synth_pf.generations_used, 6);
    let repair_pf = core.companion_preflight_turn(cloud_plan.turn_id.clone(), true).unwrap();
    assert!(repair_pf.allowed);
    assert_eq!(repair_pf.generations_used, 7);
    assert!(!core.companion_preflight_turn(cloud_plan.turn_id.clone(), true).unwrap().allowed);
    core.companion_finish_turn(cloud_plan.turn_id).unwrap();

    // 3. Stagnation hints: 2 consecutive NoHits -> no_hits_pivot_or_answer; duplicate read -> duplicate hint.
    let stag_plan = core.companion_begin_turn(default_request(&book.id, "查不存在的词")).unwrap();
    let nh1 = core
        .companion_run_tool(stag_plan.turn_id.clone(), "n1".into(), "search_book".into(), r#"{"query":"绝无此物甲"}"#.into())
        .unwrap();
    assert_eq!(nh1.status, CompanionToolStatus::NoHits);
    let nh2 = core
        .companion_run_tool(stag_plan.turn_id.clone(), "n2".into(), "search_book".into(), r#"{"query":"绝无此物乙"}"#.into())
        .unwrap();
    let nh2_v: Value = serde_json::from_str(&nh2.result_json).unwrap();
    assert_eq!(nh2_v["budget"]["hint"].as_str(), Some("no_hits_pivot_or_answer"));
    assert_eq!(nh2_v["budget"]["tier"].as_str(), Some("standard"));

    core.companion_finish_turn(stag_plan.turn_id).unwrap();

    // Separate turn with remaining call budget tests duplicate-read hint (without triggering `last_call`).
    let dup_plan = core.companion_begin_turn(default_request(&book.id, "查第1章暗格")).unwrap();
    let ok_s = core
        .companion_run_tool(dup_plan.turn_id.clone(), "d1".into(), "search_book".into(), r#"{"query":"第1章暗格"}"#.into())
        .unwrap();
    let pid = serde_json::from_str::<Value>(&ok_s.result_json).unwrap()["hits"][0]["passageId"]
        .as_str()
        .unwrap()
        .to_string();
    let _ = core
        .companion_run_tool(dup_plan.turn_id.clone(), "d2".into(), "read_passage".into(), format!(r#"{{"passageId":"{pid}"}}"#))
        .unwrap();
    let dup_r = core
        .companion_run_tool(dup_plan.turn_id.clone(), "d3".into(), "read_passage".into(), format!(r#"{{"passageId":"{pid}"}}"#))
        .unwrap();
    let dup_v: Value = serde_json::from_str(&dup_r.result_json).unwrap();
    assert_eq!(dup_v["budget"]["hint"].as_str(), Some("duplicate_excerpt_expand_or_answer"));
    core.companion_finish_turn(dup_plan.turn_id).unwrap();

    // 4. Explicit cross-book action (`characters`) starts directly in Deep tier.
    let mut deep_req = default_request(&book.id, "梳理主要人物关系");
    deep_req.action_kind = Some("characters".into());
    let deep_plan = core.companion_begin_turn(deep_req).unwrap();
    assert_eq!(deep_plan.max_tool_rounds, 5);
    assert_eq!(deep_plan.max_tool_calls, 10);
    assert_eq!(deep_plan.max_model_generations, 7);

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn search_book_diversifies_high_frequency_hits_across_sections() {
    let dir = temp_dir("search-diverse");
    let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
    std::fs::create_dir_all(&dir).unwrap();
    let txt_path = std::path::PathBuf::from(&dir).join("high-freq-name.txt");

    // "老钟" appears 6 times in Chapter 1 (anchor chapter) and 1-2 times in Chapters 2, 3, 4.
    let mut doc = String::from("第一章 码头\n\n");
    for i in 1..=6 {
        doc.push_str(&format!("第一幕第{i}次见面时，老钟提着风灯穿过青石阶与船工寒暄。\n"));
        doc.push_str("江面起雾，木船在缆绳边轻轻晃动，远处钟声低沉。\n");
    }
    doc.push_str("\n第二章 茶馆\n\n茶馆后院里老钟低声交代了账本的去向。\n");
    doc.push_str("\n第三章 仓库\n\n北仓库铁门前老钟留下了一张折叠的纸条。\n");
    doc.push_str("\n第四章 归途\n\n离开江湾前老钟把铜钥匙交还给了林舟。\n");
    std::fs::write(&txt_path, doc).unwrap();

    let book = core.import_book(txt_path.to_string_lossy().into_owned()).unwrap();
    let rev = core.book_text_revision(book.id.clone()).unwrap();
    let mut auth_spans = Vec::new();
    for sec in 0..4u32 {
        let sents = core.sentences(book.id.clone(), sec).unwrap();
        auth_spans.push(full_section_span(sec, &sents).unwrap());
    }
    core.record_read_spans(book.id.clone(), rev.digest, auth_spans).unwrap();

    let mut req = default_request(&book.id, "老钟在各章做了什么？");
    req.anchor = Some(Position { section: 0, sentence: 1 });
    let plan = core.companion_begin_turn(req).unwrap();

    // Book-wide search MUST diversify across all 4 chapters while keeping highest-scored Ch.0 hit first!
    let sr = core
        .companion_run_tool(plan.turn_id.clone(), "s1".into(), "search_book".into(), r#"{"query":"老钟"}"#.into())
        .unwrap();
    assert_eq!(sr.status, CompanionToolStatus::Ok);
    let sv: Value = serde_json::from_str(&sr.result_json).unwrap();
    assert_eq!(sv["bySection"].as_array().unwrap().len(), 4);
    let hits = sv["hits"].as_array().unwrap();
    assert_eq!(hits.len(), 5);
    assert_eq!(hits[0]["section"].as_u64(), Some(0));
    let hit_secs: std::collections::BTreeSet<u64> = hits.iter().filter_map(|h| h["section"].as_u64()).collect();
    assert_eq!(hit_secs.len(), 4, "hits should span all 4 matching sections, got {hit_secs:?}");

    // Section-scoped search stays strictly inside section 0.
    let scoped = core
        .companion_run_tool(plan.turn_id.clone(), "s2".into(), "search_book".into(), r#"{"query":"老钟","section":0}"#.into())
        .unwrap();
    let scv: Value = serde_json::from_str(&scoped.result_json).unwrap();
    let sc_hits = scv["hits"].as_array().unwrap();
    assert!(sc_hits.len() >= 4);
    assert!(sc_hits.iter().all(|h| h["section"].as_u64() == Some(0)));

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn polish_apply_snapshot_restore_and_keep_record_only_invalidate_companion_caches() {
    let dir = temp_dir("cache-invalidation");
    let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
    std::fs::create_dir_all(&dir).unwrap();
    let txt_path = std::path::PathBuf::from(&dir).join("polish.txt");
    std::fs::write(&txt_path, "第一章 院落\n\n宝玉往离乡院去了。他笑了。\n").unwrap();

    let book = core.import_book(txt_path.to_string_lossy().into_owned()).unwrap();
    let rev1 = core.book_text_revision(book.id.clone()).unwrap();
    let s0 = core.sentences(book.id.clone(), 0).unwrap();
    core.record_read_spans(book.id.clone(), rev1.digest.clone(), vec![full_section_span(0, &s0).unwrap()]).unwrap();

    // 1. audiobook_polish_apply invalidates cached text revision, cancels active turn, and rejects old retry.
    let active_before_polish = core.companion_begin_turn(default_request(&book.id, "离乡院在哪？")).unwrap();
    let asks = core.audiobook_polish_asks(book.id.clone()).unwrap();
    assert!(!asks.is_empty());
    let sent_idx = s0.iter().position(|s| s.contains("离乡")).unwrap() as u32;
    let answer = format!(r#"{{"fixes":[{{"section":0,"sentence":{sent_idx},"from":"离乡","to":"梨香"}}]}}"#);
    let fixed = core.audiobook_polish_apply(book.id.clone(), asks[0].id.clone(), answer.clone()).unwrap();
    assert_eq!(fixed, 1);

    let rev2 = core.book_text_revision(book.id.clone()).unwrap();
    assert_ne!(rev2.digest, rev1.digest, "polish_apply must invalidate text_cache and update TextRevision");
    assert!(!core.companion_preflight_turn(active_before_polish.turn_id.clone(), false).unwrap().allowed);
    let mut stale_retry = default_request(&book.id, "重试");
    stale_retry.retry_of_turn_id = Some(active_before_polish.turn_id);
    assert!(core.companion_begin_turn(stale_retry).is_err());

    // 2. restore_snapshot revalidates active turns when imported coverage narrows/clears scope.
    let s0_new = core.sentences(book.id.clone(), 0).unwrap();
    core.record_read_spans(book.id.clone(), rev2.digest.clone(), vec![full_section_span(0, &s0_new).unwrap()]).unwrap();
    let turn_before_restore = core.companion_begin_turn(default_request(&book.id, "梨香院在哪？")).unwrap();
    assert!(core.companion_preflight_turn(turn_before_restore.turn_id.clone(), false).unwrap().allowed);

    let dir_b = temp_dir("cache-invalidation-b");
    let dev_b = YuyueCore::open(dir_b.clone(), "iPhone".into(), "ios".into()).unwrap();
    let book_b = dev_b.import_book(txt_path.to_string_lossy().into_owned()).unwrap();
    let asks_b = dev_b.audiobook_polish_asks(book_b.id.clone()).unwrap();
    assert_eq!(dev_b.audiobook_polish_apply(book_b.id.clone(), asks_b[0].id.clone(), answer).unwrap(), 1);
    dev_b.clear_read_coverage(book_b.id.clone(), "zh".into()).unwrap();
    let snap_path = std::path::PathBuf::from(&dir_b).join("cleared.yuyue-snapshot");
    let snap_parts = yuyue_core::snapshot::SnapshotParts { progress: true, notes: true, words: true, settings: true, files: false };
    dev_b.make_snapshot(snap_path.to_string_lossy().into_owned(), snap_parts).unwrap();

    core.restore_snapshot(snap_path.to_string_lossy().into_owned(), false).unwrap();
    assert!(
        !core.companion_preflight_turn(turn_before_restore.turn_id, false).unwrap().allowed,
        "restore_snapshot must revalidate and cancel active turns whose scope narrowed"
    );
    let _ = std::fs::remove_dir_all(&dir_b);

    // 3. keep_record_only cancels active turns and clears companion caches.
    core.set_read_coverage(book.id.clone(), vec![full_section_span(0, &s0_new).unwrap()], "zh".into()).unwrap();
    let turn_before_record_only = core.companion_begin_turn(default_request(&book.id, "梨香院在哪？")).unwrap();
    assert!(core.companion_preflight_turn(turn_before_record_only.turn_id.clone(), false).unwrap().allowed);
    core.keep_record_only(book.id.clone()).unwrap();
    assert!(
        !core.companion_preflight_turn(turn_before_record_only.turn_id, false).unwrap().allowed,
        "keep_record_only must cancel active turns for the book"
    );

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn companion_notes_search_anchor_thought_spoiler_fence_and_opt_out() {
    let dir = temp_dir("notes-search");
    let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
    let book = core.import_book(companion_fixture("novel-sample.txt")).unwrap();

    // Confirm read coverage ONLY up to section 1 sentence 2 (section 2 is unread!).
    core.confirm_read_up_to(book.id.clone(), Position { section: 1, sentence: 2 }, "zh".into()).unwrap();

    let s0 = core.sentences(book.id.clone(), 0).unwrap();
    let s1 = core.sentences(book.id.clone(), 1).unwrap();
    let s2 = core.sentences(book.id.clone(), 2).unwrap();

    // Authorized highlight WITH thought in section 0.
    let m0 = core
        .add_mark(
            book.id.clone(),
            0,
            TextPoint { sentence: 1, offset: 0 },
            TextPoint { sentence: 1, offset: utf16_len(&s0[1]) },
            s0[1].clone(),
            MarkStyle::Yellow,
            Some("我认为这把铜钥匙就是整本书最大的伏笔，林岚明显隐瞒了真相。".into()),
        )
        .unwrap();

    // Authorized plain highlight WITHOUT thought in section 0.
    let _m0_plain = core
        .add_mark(
            book.id.clone(),
            0,
            TextPoint { sentence: 2, offset: 0 },
            TextPoint { sentence: 2, offset: utf16_len(&s0[2]) },
            s0[2].clone(),
            MarkStyle::Blue,
            None,
        )
        .unwrap();

    // Authorized highlight WITH thought in section 1.
    let m1 = core
        .add_mark(
            book.id.clone(),
            1,
            TextPoint { sentence: 1, offset: 0 },
            TextPoint { sentence: 1, offset: utf16_len(&s1[1]) },
            s1[1].clone(),
            MarkStyle::Yellow,
            Some("这里提到了自由意志与宿命的对照，很有意思。".into()),
        )
        .unwrap();

    // Unauthorized highlight WITH canary thought in UNREAD section 2 (MUST NEVER LEAK in ReadOnly!).
    let m2_unread = core
        .add_mark(
            book.id.clone(),
            2,
            TextPoint { sentence: 1, offset: 0 },
            TextPoint { sentence: 1, offset: utf16_len(&s2[1]) },
            s2[1].clone(),
            MarkStyle::Pink,
            Some("CANARY_UNREAD_THOUGHT_SECRET 结局大反转的想法".into()),
        )
        .unwrap();

    // 1. ToolLoop turn: outline shows thoughtCount, tools include search_notes, unread canary never leaks.
    let mut req = default_request(&book.id, "我之前关于铜钥匙和伏笔写过什么想法？");
    req.anchor = Some(Position { section: 1, sentence: 1 });
    let plan = core.companion_begin_turn(req).unwrap();
    assert!(plan.tools.iter().any(|t| t.name == "search_notes"));
    assert!(plan.user_prompt.contains("划线2处·想法1条"), "outline should show mark & thought counts: {}", plan.user_prompt);
    assert!(!plan.user_prompt.contains("CANARY_UNREAD_THOUGHT_SECRET"));
    assert!(!plan.system_prompt.contains("CANARY_UNREAD_THOUGHT_SECRET"));

    // list_sections exposes thoughtCount strictly for authorized marks.
    let ls = core.companion_run_tool(plan.turn_id.clone(), "ls-1".into(), "list_sections".into(), "{}".into()).unwrap();
    let ls_json: serde_json::Value = serde_json::from_str(&ls.result_json).unwrap();
    let secs = ls_json["sections"].as_array().unwrap();
    assert_eq!(secs[0]["markCount"].as_u64(), Some(2));
    assert_eq!(secs[0]["thoughtCount"].as_u64(), Some(1));

    // Searching for unread canary thought MUST return NoHits and NOT count unread mark/thought!
    let canary_res = core
        .companion_run_tool(
            plan.turn_id.clone(),
            "sn-canary".into(),
            "search_notes".into(),
            r#"{"query":"CANARY_UNREAD_THOUGHT_SECRET"}"#.into(),
        )
        .unwrap();
    assert_eq!(canary_res.status, CompanionToolStatus::NoHits);
    assert!(!canary_res.result_json.contains("CANARY_UNREAD_THOUGHT_SECRET"));
    let canary_json: serde_json::Value = serde_json::from_str(&canary_res.result_json).unwrap();
    assert_eq!(canary_json["totalAuthorizedThoughts"].as_u64(), Some(2));
    assert_eq!(canary_json["totalAuthorizedMarks"].as_u64(), Some(3));

    // Searching by thought keyword hits m0, returns verifiable evidenceId (with mark_id & note_text) and passageId!
    let hit_res = core
        .companion_run_tool(
            plan.turn_id.clone(),
            "sn-1".into(),
            "search_notes".into(),
            r#"{"queries":["伏笔","宿命"]}"#.into(),
        )
        .unwrap();
    assert_eq!(hit_res.status, CompanionToolStatus::Ok);
    let hit_json: serde_json::Value = serde_json::from_str(&hit_res.result_json).unwrap();
    let notes_arr = hit_json["notes"].as_array().unwrap();
    assert_eq!(notes_arr.len(), 2);
    assert_eq!(hit_res.new_evidence.len(), 2);
    assert!(hit_res.new_evidence.iter().any(|e| e.mark_id.as_deref() == Some(m0.id.as_str())
        && e.note_text.as_deref().is_some_and(|n| n.contains("伏笔"))));
    assert!(hit_res.new_evidence.iter().any(|e| e.mark_id.as_deref() == Some(m1.id.as_str())
        && e.note_text.as_deref().is_some_and(|n| n.contains("自由意志"))));

    // Calling read_passage with passageId returned by search_notes works seamlessly.
    let pid = notes_arr[0]["passageId"].as_str().unwrap();
    let rp = core
        .companion_run_tool(
            plan.turn_id.clone(),
            "rp-from-note".into(),
            "read_passage".into(),
            format!(r#"{{"passageId":"{pid}"}}"#),
        )
        .unwrap();
    assert_eq!(rp.status, CompanionToolStatus::Ok);

    // Validating an answer citing the note's evidenceId keeps mark_id & note_text intact.
    let eid = notes_arr[0]["evidenceId"].as_str().unwrap();
    let val = core
        .companion_validate_answer(plan.turn_id.clone(), format!("你在读书时写过关于伏笔的想法 [{eid}]。"))
        .unwrap();
    assert_eq!(val.cited_evidence.len(), 1);
    assert!(val.cited_evidence[0].note_text.is_some());

    // Browsing without query with onlyWithThoughts=false returns all 3 authorized marks (never unread m2).
    let browse_all = core
        .companion_run_tool(
            plan.turn_id.clone(),
            "sn-all".into(),
            "search_notes".into(),
            r#"{"onlyWithThoughts":false,"sort":"reading_order"}"#.into(),
        )
        .unwrap();
    assert_eq!(browse_all.status, CompanionToolStatus::Ok);
    let all_json: serde_json::Value = serde_json::from_str(&browse_all.result_json).unwrap();
    assert_eq!(all_json["notes"].as_array().unwrap().len(), 3);
    assert!(!browse_all.result_json.contains("CANARY_UNREAD_THOUGHT_SECRET"));

    let _ = core.companion_finish_turn(plan.turn_id).unwrap();

    // 2. Direct anchor thought injection (0 tool calls): tapping "问" on m0 injects <reader_thought> immediately.
    let mut anchor_req = default_request(&book.id, "结合我写的想法聊聊这句");
    anchor_req.selection_span = Some(TextSpan::new(
        0,
        TextPoint { sentence: 1, offset: 0 },
        TextPoint { sentence: 1, offset: utf16_len(&s0[1]) },
    ));
    anchor_req.selection_text = Some(s0[1].clone());
    anchor_req.anchor_mark_id = Some(m0.id.clone());
    let anchor_plan = core.companion_begin_turn(anchor_req).unwrap();
    assert!(anchor_plan.user_prompt.contains("<reader_thought"), "prompt: {}", anchor_plan.user_prompt);
    assert!(anchor_plan.user_prompt.contains("整本书最大的伏笔"));
    assert!(anchor_plan.initial_evidence.iter().any(|e| e.mark_id.as_deref() == Some(m0.id.as_str())
        && e.note_text.as_deref().is_some_and(|n| n.contains("伏笔"))));
    let _ = core.companion_finish_turn(anchor_plan.turn_id).unwrap();

    // Unread anchor_mark_id MUST NOT leak its thought when selection_span is not authorizing section 2.
    let mut bad_anchor_req = default_request(&book.id, "聊聊我那条想法");
    bad_anchor_req.anchor_mark_id = Some(m2_unread.id.clone());
    let bad_plan = core.companion_begin_turn(bad_anchor_req).unwrap();
    assert!(!bad_plan.user_prompt.contains("CANARY_UNREAD_THOUGHT_SECRET"));
    let _ = core.companion_finish_turn(bad_plan.turn_id).unwrap();

    // 3. PlainTextGuided mode pre-gathers matching authorized thoughts without tool calling.
    let mut pt_req = default_request(&book.id, "我写过关于自由意志的批注吗？");
    pt_req.capability = CompanionCapability::PlainText;
    let pt_plan = core.companion_begin_turn(pt_req).unwrap();
    assert!(pt_plan.tools.is_empty());
    assert!(pt_plan.user_prompt.contains("<reader_notes>"), "prompt: {}", pt_plan.user_prompt);
    assert!(pt_plan.user_prompt.contains("自由意志与宿命"));
    assert!(!pt_plan.user_prompt.contains("CANARY_UNREAD_THOUGHT_SECRET"));
    let _ = core.companion_finish_turn(pt_plan.turn_id).unwrap();

    // 4. Privacy opt-out (`include_notes = false`): hides search_notes, outline mark counts, anchor thought, and rejects tool call.
    let mut off_req = default_request(&book.id, "看看我写的想法");
    off_req.include_notes = false;
    off_req.selection_span = Some(TextSpan::new(
        0,
        TextPoint { sentence: 1, offset: 0 },
        TextPoint { sentence: 1, offset: utf16_len(&s0[1]) },
    ));
    off_req.anchor_mark_id = Some(m0.id.clone());
    let off_plan = core.companion_begin_turn(off_req).unwrap();
    assert!(!off_plan.tools.iter().any(|t| t.name == "search_notes"));
    assert!(!off_plan.user_prompt.contains("<reader_thought"));
    assert!(!off_plan.user_prompt.contains("划线"));
    assert!(!off_plan.user_prompt.contains("伏笔"));
    let denied = core
        .companion_run_tool(off_plan.turn_id.clone(), "sn-off".into(), "search_notes".into(), "{}".into())
        .unwrap();
    assert_eq!(denied.status, CompanionToolStatus::InvalidArgs);
    let _ = core.companion_finish_turn(off_plan.turn_id).unwrap();

    // 5. Mid-turn coverage narrowing cancels in-flight search_notes immediately.
    let live_plan = core.companion_begin_turn(default_request(&book.id, "查笔记")).unwrap();
    core.clear_read_coverage(book.id.clone(), "zh".into()).unwrap();
    let cancelled = core
        .companion_run_tool(live_plan.turn_id, "sn-narrowed".into(), "search_notes".into(), "{}".into())
        .unwrap();
    assert_eq!(cancelled.status, CompanionToolStatus::Cancelled);

    let _ = std::fs::remove_dir_all(&dir);
}
