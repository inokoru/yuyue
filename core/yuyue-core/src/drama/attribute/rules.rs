//! Offline attribution placeholder: does not guess speakers from hand-written speech-verb or
//! character-role word lists. Every utterance stays `Unsure` until settled by the LLM or user.

use std::collections::HashSet;

use crate::drama::cast::CastTable;
use crate::drama::spans::RawSeg;
use crate::drama::{DecidedBy, DramaSpeaker, LineBasis, SegKind};
use crate::script::Cast as RuleCast;

/// What the offline layer says about one line (an utterance).
#[derive(Clone, Debug, PartialEq)]
pub struct RuleAnswer {
    pub utterance: u32,
    pub speaker: DramaSpeaker,
    pub basis: LineBasis,
    pub decided_by: DecidedBy,
    /// Optional speech-tag span `(sentence, start, end)` in characters.
    pub tag: Option<(u32, u32, u32)>,
}

/// Leaves every dialogue utterance `Unsure` so attribution comes from the LLM or user.
pub fn attribute(_rule_cast: &RuleCast, _cast: &mut CastTable, _sentences: &[String], segs: &[RawSeg]) -> Vec<RuleAnswer> {
    let mut out = Vec::new();
    let mut seen = HashSet::new();
    for seg in segs {
        let Some(u) = seg.utterance else { continue };
        if !seen.insert(u) || !matches!(seg.kind, SegKind::Speech | SegKind::Thought | SegKind::Quoted) {
            continue;
        }
        out.push(unsure(u));
    }
    out
}

fn unsure(u: u32) -> RuleAnswer {
    RuleAnswer {
        utterance: u,
        speaker: DramaSpeaker::Unsure { top: vec![] },
        basis: LineBasis::None,
        decided_by: DecidedBy::Unsure,
        tag: None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::drama::cast::from_rules;
    use crate::drama::spans::split;

    #[test]
    fn utterances_stay_unsure_for_llm_or_user() {
        let ss: Vec<String> = vec!["宝玉笑道：“你来了。”".into(), "“来了。”黛玉道。".into()];
        let rc = RuleCast::read(&[ss.clone()]);
        let mut cast = from_rules(&["宝玉".into(), "黛玉".into()]);
        let segs = split(&ss);
        let a = attribute(&rc, &mut cast, &ss, &segs);
        assert_eq!(a.len(), 2);
        assert!(a.iter().all(|x| x.decided_by == DecidedBy::Unsure));
    }
}
