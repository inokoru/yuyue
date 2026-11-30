//! The few words the core says to people itself (errors, the 常用规则, a chapter's 读/听 line),
//! in the interface's language. The apps set it once at launch from the system's.

use std::sync::atomic::{AtomicU8, Ordering};

const EN: u8 = 0;
const HANS: u8 = 1;
const HANT: u8 = 2;

static UI: AtomicU8 = AtomicU8::new(HANS);

/// "en…" is English; "zh-Hant" / "zh-TW" / "zh-HK" / "zh-MO" is Traditional Chinese;
/// any other "zh…" stays Simplified.
#[uniffi::export]
pub fn set_ui_language(language: String) {
    UI.store(parse_ui_language(&language), Ordering::Relaxed);
}

fn parse_ui_language(language: &str) -> u8 {
    let l = language.to_ascii_lowercase().replace('_', "-");
    if l.starts_with("zh") {
        if is_traditional_tag(&l) { HANT } else { HANS }
    } else {
        EN
    }
}

fn is_traditional_tag(l: &str) -> bool {
    l.contains("hant")
        || l.starts_with("zh-tw")
        || l.starts_with("zh-hk")
        || l.starts_with("zh-mo")
        || l.contains("-tw-")
        || l.contains("-hk-")
        || l.contains("-mo-")
}

pub fn english() -> bool {
    UI.load(Ordering::Relaxed) == EN
}

pub fn traditional() -> bool {
    UI.load(Ordering::Relaxed) == HANT
}

/// Convert Simplified Chinese UI text with the same ZhHant tables the books use.
pub fn zh_to_hant(text: &str) -> String {
    zhconv::zhconv(text, zhconv::Variant::ZhHant)
}

/// The Chinese or the English, whichever the interface speaks.
pub fn tr(zh: &str, en: &str) -> String {
    if english() {
        en.to_string()
    } else if traditional() {
        zh_to_hant(zh)
    } else {
        zh.to_string()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn language_tags() {
        assert_eq!(parse_ui_language("en"), EN);
        assert_eq!(parse_ui_language("en-US"), EN);
        assert_eq!(parse_ui_language("zh-Hans"), HANS);
        assert_eq!(parse_ui_language("zh-CN"), HANS);
        assert_eq!(parse_ui_language("zh"), HANS);
        assert_eq!(parse_ui_language("zh-Hant"), HANT);
        assert_eq!(parse_ui_language("zh-Hant-TW"), HANT);
        assert_eq!(parse_ui_language("zh-TW"), HANT);
        assert_eq!(parse_ui_language("zh-HK"), HANT);
        assert_eq!(parse_ui_language("zh_MO"), HANT);
    }

    #[test]
    fn tr_follows_ui_language() {
        set_ui_language("zh-Hans".into());
        assert_eq!(tr("简体中文界面", "Simplified Chinese interface"), "简体中文界面");
        set_ui_language("zh-Hant".into());
        assert_eq!(tr("简体中文界面", "Simplified Chinese interface"), "簡體中文界面");
        set_ui_language("en".into());
        assert_eq!(tr("简体中文界面", "Simplified Chinese interface"), "Simplified Chinese interface");
        set_ui_language("zh-Hans".into());
    }
}
