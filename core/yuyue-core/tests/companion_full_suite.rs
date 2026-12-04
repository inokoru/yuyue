//! End-to-end integration tests for Multi-Book Comparative Reading ("对照阅读"):
//! per-book authorization isolation, independent evidence namespaces, mid-session revocation,
//! and preserving reader notes when a cited book is deleted.

use std::path::PathBuf;

use yuyue_core::YuyueCore;
use yuyue_core::companion::span::full_section_span;
use yuyue_core::companion::{
    CompanionScope, CompanionToolStatus, ResearchBookSpec, ResearchNoteCitation,
};

fn companion_fixture(name: &str) -> String {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/companion")
        .join(name)
        .to_string_lossy()
        .into_owned()
}

fn temp_dir(tag: &str) -> String {
    let p = std::env::temp_dir().join(format!(
        "yuyue-companion-research-{tag}-{}",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    let _ = std::fs::remove_dir_all(&p);
    std::fs::create_dir_all(&p).unwrap();
    p.to_string_lossy().into_owned()
}

#[test]
fn multi_book_research_isolation_revocation_and_delete_note_preservation() {
    let dir = temp_dir("research");
    let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();

    let b1 = core.import_book(companion_fixture("novel-sample.txt")).unwrap();
    let b2 = core.import_book(companion_fixture("concept-sample.txt")).unwrap();
    let b3_unselected = core.import_book(companion_fixture("long-chapter-sample.txt")).unwrap();

    let r1 = core.book_text_revision(b1.id.clone()).unwrap();
    let r2 = core.book_text_revision(b2.id.clone()).unwrap();
    let r3 = core.book_text_revision(b3_unselected.id.clone()).unwrap();
    let b1_s0 = full_section_span(0, &core.sentences(b1.id.clone(), 0).unwrap()).unwrap();
    let b2_s0 = full_section_span(0, &core.sentences(b2.id.clone(), 0).unwrap()).unwrap();
    let b3_s0 = full_section_span(0, &core.sentences(b3_unselected.id.clone(), 0).unwrap()).unwrap();
    core.record_read_spans(b1.id.clone(), r1.digest, vec![b1_s0]).unwrap();
    core.record_read_spans(b2.id.clone(), r2.digest, vec![b2_s0]).unwrap();
    core.record_read_spans(b3_unselected.id.clone(), r3.digest, vec![b3_s0]).unwrap();

    // 1. Multi-book research selects ONLY b1 & b2 (never b3_unselected).
    let plan = core
        .companion_research_begin(
            vec![
                ResearchBookSpec { book_id: b1.id.clone(), scope: CompanionScope::ReadOnly },
                ResearchBookSpec { book_id: b2.id.clone(), scope: CompanionScope::ReadOnly },
            ],
            "比较两本书的线索与观点".into(),
            "zh".into(),
        )
        .unwrap();
    assert_eq!(plan.books.len(), 2);
    assert_eq!(plan.books[0].namespace, "b1");
    assert_eq!(plan.books[1].namespace, "b2");

    let sr = core
        .companion_research_search(plan.session_id.clone(), "铜钥匙".into())
        .unwrap();
    assert!(!sr.groups.iter().any(|g| g.book_id == b3_unselected.id));
    let g1 = sr.groups.iter().find(|g| g.book_id == b1.id).unwrap();
    let g2 = sr.groups.iter().find(|g| g.book_id == b2.id).unwrap();
    assert_eq!(g1.status, CompanionToolStatus::Ok);
    assert_eq!(g2.status, CompanionToolStatus::NoHits);

    let pid1 = g1.hits[0].passage_id.clone();
    let ev1 = core
        .companion_research_read_passage(plan.session_id.clone(), pid1.clone())
        .unwrap();
    assert!(ev1.evidence_id.starts_with("b1:e"));

    // 2. Save comparison note citing b1, then revoke b1 mid-session.
    let note = core
        .companion_research_save_note(
            None,
            "对照笔记".into(),
            "读者自己写的对比结论".into(),
            vec![ResearchNoteCitation {
                book_id: b1.id.clone(),
                book_title: b1.title.clone(),
                section_label: ev1.section_label.clone(),
                span: ev1.span,
                quote: ev1.text.clone(),
                source_removed: false,
            }],
        )
        .unwrap();

    core.companion_research_revoke_book(plan.session_id.clone(), b1.id.clone()).unwrap();
    assert!(core.companion_research_read_passage(plan.session_id.clone(), pid1).is_err());

    // b2 remains searchable after b1 is revoked.
    let sr_after = core
        .companion_research_search(plan.session_id.clone(), "法兰克福学派".into())
        .unwrap();
    assert!(!sr_after.groups.iter().any(|g| g.book_id == b1.id));
    assert!(sr_after.groups.iter().any(|g| g.book_id == b2.id && g.status == CompanionToolStatus::Ok));

    // 3. Delete b1 -> comparison note preserves reader text and marks b1 citation "来源已移除".
    core.delete_book(b1.id.clone()).unwrap();
    let notes_after = core.companion_research_list_notes("zh".into()).unwrap();
    let n_after = notes_after.iter().find(|n| n.id == note.id).unwrap();
    assert_eq!(n_after.content, "读者自己写的对比结论");
    assert!(n_after.citations[0].source_removed);
    assert_eq!(n_after.citations[0].section_label, "来源已移除");

    let md = core.companion_research_export_note_markdown(note.id.clone(), "zh".into()).unwrap();
    assert!(md.contains("对照笔记"));
    assert!(md.contains("来源已移除"));

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn narrowing_a_research_book_expires_its_handles_and_keeps_other_books_searchable() {
    let dir = temp_dir("research-narrow");
    let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
    let novel = core.import_book(companion_fixture("novel-sample.txt")).unwrap().id;
    let concepts = core.import_book(companion_fixture("concept-sample.txt")).unwrap().id;
    for id in [&novel, &concepts] {
        let span = full_section_span(0, &core.sentences(id.clone(), 0).unwrap()).unwrap();
        core.set_read_coverage(id.clone(), vec![span], "zh".into()).unwrap();
    }
    let session = core.companion_research_begin(
        [&novel, &concepts].into_iter().map(|id| ResearchBookSpec {
            book_id: id.clone(), scope: CompanionScope::ReadOnly
        }).collect(), "比较原文".into(), "zh".into(),
    ).unwrap().session_id;
    let search = |query: &str| core.companion_research_search(session.clone(), query.into()).unwrap();
    let old_hit = search("铜钥匙").merged_hits[0].passage_id.clone();
    core.companion_research_read_passage(session.clone(), old_hit.clone()).unwrap();
    core.companion_research_preflight(session.clone()).unwrap();
    core.clear_read_coverage(novel.clone(), "zh".into()).unwrap();
    assert!(core.companion_research_preflight(session.clone()).is_err());
    assert!(core.companion_research_read_passage(session.clone(), old_hit.clone()).is_err());
    assert!(search("铜钥匙").merged_hits.is_empty());
    assert_eq!(search("法兰克福学派").merged_hits[0].book_id, concepts);
    let span = full_section_span(0, &core.sentences(novel.clone(), 0).unwrap()).unwrap();
    core.set_read_coverage(novel, vec![span], "zh".into()).unwrap();
    assert!(core.companion_research_read_passage(session, old_hit).is_err());
    std::fs::remove_dir_all(dir).unwrap();
}
