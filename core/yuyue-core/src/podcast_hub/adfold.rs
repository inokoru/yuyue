//! Bridges single neutral sentences sandwiched between two structured ad sentences
//! (marked by RSS / Podcasting 2.0 metadata or LLM analysis) so ad folds stay contiguous.

use crate::podcast_hub::parse::MagazineSentence;

/// Preserves structured `skip_reason` labels and bridges a single unmarked sentence sandwiched
/// between two `"ad"` sentences.
pub fn mark_skippable_sentences(sentences: &mut [MagazineSentence]) {
    let total = sentences.len();
    if total < 3 {
        return;
    }
    let flags: Vec<Option<String>> = sentences.iter().map(|s| s.skip_reason.clone()).collect();
    for i in 1..total - 1 {
        if flags[i].is_none() && flags[i - 1].as_deref() == Some("ad") && flags[i + 1].as_deref() == Some("ad") {
            sentences[i].skip_reason = Some("ad".to_string());
        }
    }
}
