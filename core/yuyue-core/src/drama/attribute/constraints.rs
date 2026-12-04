//! 硬约束: purely structural speaker constraints (no hand-written pronoun or self-address lists).
//!
//! 1. Someone not in the scene doesn't speak.
//! 2. Whoever a line directly addresses at its start followed by vocative punctuation
//!    (“宝玉，你来”) isn't the one saying it.

use crate::drama::cast::CastTable;

use super::ask::Cand;

/// Structural facts of a line derived from the cast index and punctuation.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct LineFacts {
    /// Called at the line's start: `宝玉，你来`.
    pub vocative: Vec<u32>,
    /// Named elsewhere inside the line.
    pub named_inside: Vec<u32>,
    /// Sentences of narration between the line before and this one (0: right after it).
    pub narration_before: u32,
    /// The line before ends cut off (—— or …): this one breaks in.
    pub interrupts: bool,
}

/// Extracts structural cast-name positions in `inner` (without the quote marks).
pub fn facts(cast: &CastTable, inner: &str, _tag: &str) -> LineFacts {
    let mut f = LineFacts::default();
    let hits = cast.find(inner);
    let chars: Vec<char> = inner.chars().collect();
    for h in &hits {
        let before: String = chars[..h.start].iter().collect();
        let after = chars.get(h.end).copied();
        let at_start = before.chars().all(|c| !c.is_alphanumeric());
        if at_start && matches!(after, Some('，' | '！' | ',' | '!' | '：' | '、')) {
            f.vocative.push(h.id);
        } else if !f.named_inside.contains(&h.id) {
            f.named_inside.push(h.id);
        }
    }
    f
}

/// Whether `c` may say a line with these structural facts in a scene with `present`.
pub fn allowed(c: Cand, f: &LineFacts, present: &[u32], _cast: &CastTable) -> bool {
    match c {
        Cand::Group => true,
        Cand::Char(id) => present.contains(&id) && !f.vocative.contains(&id),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::drama::cast::from_rules;

    #[test]
    fn who_a_line_calls_isnt_who_says_it() {
        let cast = from_rules(&["宝玉".into(), "黛玉".into()]);
        let f = facts(&cast, "宝玉，你来。", "");
        let bao = cast.resolve("宝玉").unwrap();
        let dai = cast.resolve("黛玉").unwrap();
        assert!(!allowed(Cand::Char(bao), &f, &[bao, dai], &cast));
        assert!(allowed(Cand::Char(dai), &f, &[bao, dai], &cast));
    }

    #[test]
    fn absent_people_dont_speak() {
        let cast = from_rules(&["Mr. Darcy".into(), "Elizabeth".into()]);
        let liz = cast.resolve("Elizabeth").unwrap();
        let darcy = cast.resolve("Mr. Darcy").unwrap();
        let f = facts(&cast, "Indeed.", "");
        assert!(allowed(Cand::Char(darcy), &f, &[darcy], &cast));
        assert!(!allowed(Cand::Char(liz), &f, &[darcy], &cast));
    }
}
