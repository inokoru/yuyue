//! Cross-platform desktop keyboard shortcut catalog, normalization, validation, and conflict engine.
//!
//! Shared between macOS and Windows so both shells stay 1:1 aligned on action IDs, portable chord
//! syntax (`Primary+Alt+t`, `Shift+f3`, `space`, `right`), OS-reserved guards, and conflict checks.

use std::collections::BTreeMap;

/// Desktop platform whose default bindings and display formatting are requested.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ShortcutPlatform {
    Mac,
    Windows,
}

/// Visual grouping in Settings → 快捷键.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ShortcutCategory {
    Navigation,
    Reading,
    Listening,
    Window,
}

/// Static specification of one customizable shortcut action.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ShortcutSpec {
    pub id: String,
    pub category: ShortcutCategory,
    /// Whether an unmodified single key (e.g. `right`, `space`, `f11`) is permitted.
    pub allow_plain_key: bool,
    pub default_chord: String,
}

/// Validation failure when assigning a candidate chord to an action.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ShortcutValidationError {
    InvalidFormat,
    ModifierRequired,
    ReservedSystem,
}

/// Another action that currently holds the same effective chord.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ShortcutConflict {
    pub action_id: String,
    pub chord: String,
}

/// Resolved effective shortcut for one action after merging user overrides with defaults.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ShortcutBinding {
    pub id: String,
    pub chord: String,
    pub is_custom: bool,
    pub display_label: String,
}

struct ActionDef {
    id: &'static str,
    category: ShortcutCategory,
    allow_plain_key: bool,
    default_mac: &'static str,
    default_windows: &'static str,
}

const ACTIONS: &[ActionDef] = &[
    // Navigation
    ActionDef {
        id: "next_page",
        category: ShortcutCategory::Navigation,
        allow_plain_key: true,
        default_mac: "right",
        default_windows: "right",
    },
    ActionDef {
        id: "prev_page",
        category: ShortcutCategory::Navigation,
        allow_plain_key: true,
        default_mac: "left",
        default_windows: "left",
    },
    ActionDef {
        id: "next_chapter",
        category: ShortcutCategory::Navigation,
        allow_plain_key: false,
        default_mac: "Primary+Alt+down",
        default_windows: "Primary+Alt+down",
    },
    ActionDef {
        id: "prev_chapter",
        category: ShortcutCategory::Navigation,
        allow_plain_key: false,
        default_mac: "Primary+Alt+up",
        default_windows: "Primary+Alt+up",
    },
    ActionDef {
        id: "jump_progress",
        category: ShortcutCategory::Navigation,
        allow_plain_key: false,
        default_mac: "Primary+Alt+g",
        default_windows: "Primary+g",
    },
    // Reading
    ActionDef {
        id: "book_search",
        category: ShortcutCategory::Reading,
        allow_plain_key: false,
        default_mac: "Primary+f",
        default_windows: "Primary+f",
    },
    ActionDef {
        id: "search_next",
        category: ShortcutCategory::Reading,
        allow_plain_key: true,
        default_mac: "Primary+g",
        default_windows: "f3",
    },
    ActionDef {
        id: "search_prev",
        category: ShortcutCategory::Reading,
        allow_plain_key: true,
        default_mac: "Primary+Shift+g",
        default_windows: "Shift+f3",
    },
    ActionDef {
        id: "toggle_bookmark",
        category: ShortcutCategory::Reading,
        allow_plain_key: false,
        default_mac: "Primary+d",
        default_windows: "Primary+d",
    },
    ActionDef {
        id: "font_increase",
        category: ShortcutCategory::Reading,
        allow_plain_key: false,
        default_mac: "Primary++",
        default_windows: "Primary++",
    },
    ActionDef {
        id: "font_decrease",
        category: ShortcutCategory::Reading,
        allow_plain_key: false,
        default_mac: "Primary+-",
        default_windows: "Primary+-",
    },
    ActionDef {
        id: "toggle_translate",
        category: ShortcutCategory::Reading,
        allow_plain_key: false,
        default_mac: "",
        default_windows: "",
    },
    // Listening
    ActionDef {
        id: "toggle_play",
        category: ShortcutCategory::Listening,
        allow_plain_key: true,
        default_mac: "space",
        default_windows: "space",
    },
    ActionDef {
        id: "prev_sentence",
        category: ShortcutCategory::Listening,
        allow_plain_key: false,
        default_mac: "Primary+[",
        default_windows: "Primary+[",
    },
    ActionDef {
        id: "next_sentence",
        category: ShortcutCategory::Listening,
        allow_plain_key: false,
        default_mac: "Primary+]",
        default_windows: "Primary+]",
    },
    ActionDef {
        id: "replay_sentence",
        category: ShortcutCategory::Listening,
        allow_plain_key: false,
        default_mac: "",
        default_windows: "",
    },
    // Window & Panels
    ActionDef {
        id: "quick_search",
        category: ShortcutCategory::Window,
        allow_plain_key: false,
        default_mac: "Primary+k",
        default_windows: "Primary+k",
    },
    ActionDef {
        id: "toggle_toc",
        category: ShortcutCategory::Window,
        allow_plain_key: false,
        default_mac: "Primary+Alt+t",
        default_windows: "Primary+Alt+t",
    },
    ActionDef {
        id: "toggle_sidebar",
        category: ShortcutCategory::Window,
        allow_plain_key: false,
        default_mac: "Primary+Alt+n",
        default_windows: "Primary+Alt+n",
    },
    ActionDef {
        id: "toggle_companion",
        category: ShortcutCategory::Window,
        allow_plain_key: false,
        default_mac: "Primary+j",
        default_windows: "Primary+j",
    },
    ActionDef {
        id: "toggle_immersive",
        category: ShortcutCategory::Window,
        allow_plain_key: true,
        default_mac: "Primary+Ctrl+f",
        default_windows: "f11",
    },
];

fn find_action(id: &str) -> Option<&'static ActionDef> {
    ACTIONS.iter().find(|a| a.id == id)
}

fn default_for(def: &ActionDef, platform: ShortcutPlatform) -> &'static str {
    match platform {
        ShortcutPlatform::Mac => def.default_mac,
        ShortcutPlatform::Windows => def.default_windows,
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct ParsedChord {
    primary: bool,
    ctrl: bool,
    alt: bool,
    shift: bool,
    key: String,
}

fn is_function_key(key: &str) -> bool {
    if let Some(rest) = key.strip_prefix('f') {
        matches!(rest.parse::<u8>(), Ok(1..=12))
    } else {
        false
    }
}

fn canonical_key(raw: &str) -> Option<String> {
    let lower = raw.trim().to_ascii_lowercase();
    if lower.is_empty() {
        return None;
    }
    let mapped = match lower.as_str() {
        " " | "space" | "spacebar" => "space",
        "up" | "uparrow" | "arrowup" => "up",
        "down" | "downarrow" | "arrowdown" => "down",
        "left" | "leftarrow" | "arrowleft" => "left",
        "right" | "rightarrow" | "arrowright" => "right",
        "pageup" | "pgup" | "prior" => "pageup",
        "pagedown" | "pgdn" | "next" => "pagedown",
        "home" => "home",
        "end" => "end",
        "return" | "enter" => "return",
        "tab" => "tab",
        "plus" | "=" | "+" => "+",
        "minus" | "-" => "-",
        "[" | "bracketleft" | "leftbracket" => "[",
        "]" | "bracketright" | "rightbracket" => "]",
        "," | "comma" => ",",
        "." | "period" => ".",
        "/" | "slash" => "/",
        ";" | "semicolon" => ";",
        "'" | "quote" => "'",
        "\\" | "backslash" => "\\",
        "`" | "backquote" | "grave" => "`",
        other => {
            if other.len() == 1 {
                let b = other.as_bytes()[0];
                if b.is_ascii_lowercase() || b.is_ascii_digit() {
                    return Some(other.to_string());
                }
                return None;
            }
            if is_function_key(other) {
                return Some(other.to_string());
            }
            return None;
        }
    };
    Some(mapped.to_string())
}

fn parse_chord(raw: &str, platform: ShortcutPlatform) -> Option<ParsedChord> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }

    // Handle trailing literal "+" key (e.g. "Primary++", "Ctrl+Shift++", or bare "+").
    let (prefix_part, explicit_plus) = if trimmed == "+" {
        ("", true)
    } else if let Some(prefix) = trimmed.strip_suffix("++") {
        (prefix, true)
    } else {
        (trimmed, false)
    };

    let mut tokens: Vec<&str> = if prefix_part.is_empty() {
        Vec::new()
    } else {
        prefix_part.split('+').map(str::trim).collect()
    };
    if explicit_plus {
        tokens.push("+");
    }
    if tokens.is_empty() || tokens.iter().any(|t| t.is_empty()) {
        return None;
    }

    let key_token = tokens.pop()?;
    let key = canonical_key(key_token)?;

    let mut primary = false;
    let mut ctrl = false;
    let mut alt = false;
    let mut shift = false;

    for m in tokens {
        match m.to_ascii_lowercase().as_str() {
            "primary" | "cmd" | "command" | "meta" | "super" => primary = true,
            "ctrl" | "control" => match platform {
                ShortcutPlatform::Mac => ctrl = true,
                ShortcutPlatform::Windows => primary = true,
            },
            "alt" | "opt" | "option" => alt = true,
            "shift" => shift = true,
            _ => return None,
        }
    }

    // On Windows, Ctrl IS Primary so `ctrl` flag is never distinct.
    if platform == ShortcutPlatform::Windows {
        ctrl = false;
    }

    Some(ParsedChord {
        primary,
        ctrl,
        alt,
        shift,
        key,
    })
}

impl ParsedChord {
    fn to_canonical(&self) -> String {
        let mut parts: Vec<&str> = Vec::with_capacity(5);
        if self.primary {
            parts.push("Primary");
        }
        if self.ctrl {
            parts.push("Ctrl");
        }
        if self.alt {
            parts.push("Alt");
        }
        if self.shift {
            parts.push("Shift");
        }
        parts.push(&self.key);
        parts.join("+")
    }

    fn has_command_modifier(&self) -> bool {
        self.primary || self.ctrl || self.alt
    }

    fn is_reserved(&self, platform: ShortcutPlatform) -> bool {
        // Basic text-editing / OS window-management shortcuts remain reserved across both platforms.
        if self.primary && !self.ctrl && !self.alt && !self.shift {
            if matches!(
                self.key.as_str(),
                "c" | "v" | "x" | "a" | "z" | "w" | "q" | "," | "h" | "m" | "o"
            ) {
                return true;
            }
        }
        if self.primary && !self.ctrl && !self.alt && self.shift && self.key == "z" {
            return true;
        }
        if platform == ShortcutPlatform::Windows
            && !self.primary
            && !self.ctrl
            && self.alt
            && !self.shift
            && self.key == "f4"
        {
            return true;
        }
        false
    }

    fn format_display(&self, platform: ShortcutPlatform) -> String {
        let key_label = match self.key.as_str() {
            "space" => "Space".to_string(),
            "up" => "↑".to_string(),
            "down" => "↓".to_string(),
            "left" => "←".to_string(),
            "right" => "→".to_string(),
            "pageup" => "PgUp".to_string(),
            "pagedown" => "PgDn".to_string(),
            "home" => "Home".to_string(),
            "end" => "End".to_string(),
            "return" => if platform == ShortcutPlatform::Mac { "↩".to_string() } else { "Enter".to_string() },
            "tab" => if platform == ShortcutPlatform::Mac { "⇥".to_string() } else { "Tab".to_string() },
            other if is_function_key(other) => other.to_ascii_uppercase(),
            other if other.len() == 1 && other.as_bytes()[0].is_ascii_lowercase() => {
                other.to_ascii_uppercase()
            }
            other => other.to_string(),
        };

        match platform {
            ShortcutPlatform::Mac => {
                let mut out = String::new();
                if self.ctrl {
                    out.push('⌃');
                }
                if self.alt {
                    out.push('⌥');
                }
                if self.shift {
                    out.push('⇧');
                }
                if self.primary {
                    out.push('⌘');
                }
                out.push_str(&key_label);
                out
            }
            ShortcutPlatform::Windows => {
                let mut parts: Vec<String> = Vec::with_capacity(4);
                if self.primary {
                    parts.push("Ctrl".to_string());
                }
                if self.alt {
                    parts.push("Alt".to_string());
                }
                if self.shift {
                    parts.push("Shift".to_string());
                }
                parts.push(key_label);
                parts.join("+")
            }
        }
    }
}

fn parse_overrides_map(overrides_json: &str) -> BTreeMap<String, String> {
    let trimmed = overrides_json.trim();
    if trimmed.is_empty() {
        return BTreeMap::new();
    }
    let Ok(serde_json::Value::Object(map)) = serde_json::from_str::<serde_json::Value>(trimmed)
    else {
        return BTreeMap::new();
    };
    let mut out = BTreeMap::new();
    for (k, v) in map {
        if let Some(s) = v.as_str() {
            out.insert(k, s.to_string());
        }
    }
    out
}

/// Returns the ordered shortcut catalog with defaults for the requested desktop platform.
#[uniffi::export]
pub fn shortcut_catalog(platform: ShortcutPlatform) -> Vec<ShortcutSpec> {
    ACTIONS
        .iter()
        .map(|a| ShortcutSpec {
            id: a.id.to_string(),
            category: a.category,
            allow_plain_key: a.allow_plain_key,
            default_chord: default_for(a, platform).to_string(),
        })
        .collect()
}

/// Normalizes a raw chord string into canonical form (`Primary+Alt+t`), or `None` if invalid.
/// Empty input returns `Some("")` (explicitly unbound).
#[uniffi::export]
pub fn shortcut_normalize_chord(raw: String, platform: ShortcutPlatform) -> Option<String> {
    if raw.trim().is_empty() {
        return Some(String::new());
    }
    parse_chord(&raw, platform).map(|p| p.to_canonical())
}

/// Formats a canonical chord string for native UI display (`⌘⌥T` on macOS, `Ctrl+Alt+T` on Windows).
#[uniffi::export]
pub fn shortcut_format_chord(chord: String, platform: ShortcutPlatform) -> String {
    if chord.trim().is_empty() {
        return String::new();
    }
    parse_chord(&chord, platform)
        .map(|p| p.format_display(platform))
        .unwrap_or_default()
}

/// Validates whether `chord` can be bound to `action_id` on `platform`.
/// Returns `None` when valid (including `""` for clearing a binding).
#[uniffi::export]
pub fn shortcut_validate_chord(
    action_id: String,
    chord: String,
    platform: ShortcutPlatform,
) -> Option<ShortcutValidationError> {
    let Some(def) = find_action(&action_id) else {
        return Some(ShortcutValidationError::InvalidFormat);
    };
    if chord.trim().is_empty() {
        return None;
    }
    let Some(parsed) = parse_chord(&chord, platform) else {
        return Some(ShortcutValidationError::InvalidFormat);
    };
    if parsed.is_reserved(platform) {
        return Some(ShortcutValidationError::ReservedSystem);
    }
    if !def.allow_plain_key && !parsed.has_command_modifier() && !is_function_key(&parsed.key) {
        return Some(ShortcutValidationError::ModifierRequired);
    }
    None
}

/// Resolves all effective bindings by merging `overrides_json` (`{action_id: chord}`) onto defaults.
#[uniffi::export]
pub fn shortcut_resolve_bindings(
    overrides_json: String,
    platform: ShortcutPlatform,
) -> Vec<ShortcutBinding> {
    let overrides = parse_overrides_map(&overrides_json);
    ACTIONS
        .iter()
        .map(|def| {
            let def_chord = default_for(def, platform);
            let effective = match overrides.get(def.id) {
                Some(raw) if raw.trim().is_empty() => String::new(),
                Some(raw) => {
                    if let Some(norm) = shortcut_normalize_chord(raw.clone(), platform) {
                        if shortcut_validate_chord(def.id.to_string(), norm.clone(), platform).is_none() {
                            norm
                        } else {
                            def_chord.to_string()
                        }
                    } else {
                        def_chord.to_string()
                    }
                }
                None => def_chord.to_string(),
            };
            let is_custom = effective != def_chord;
            let display_label = shortcut_format_chord(effective.clone(), platform);
            ShortcutBinding {
                id: def.id.to_string(),
                chord: effective,
                is_custom,
                display_label,
            }
        })
        .collect()
}

/// Checks if assigning `chord` to `action_id` conflicts with another action's effective binding.
#[uniffi::export]
pub fn shortcut_find_conflict(
    action_id: String,
    chord: String,
    overrides_json: String,
    platform: ShortcutPlatform,
) -> Option<ShortcutConflict> {
    let norm = shortcut_normalize_chord(chord, platform)?;
    if norm.is_empty() {
        return None;
    }
    let resolved = shortcut_resolve_bindings(overrides_json, platform);
    resolved
        .into_iter()
        .find(|b| b.id != action_id && !b.chord.is_empty() && b.chord == norm)
        .map(|b| ShortcutConflict {
            action_id: b.id,
            chord: b.chord,
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalizes_and_formats_mac_and_windows_chords() {
        assert_eq!(
            shortcut_normalize_chord("cmd+opt+t".into(), ShortcutPlatform::Mac).as_deref(),
            Some("Primary+Alt+t")
        );
        assert_eq!(
            shortcut_format_chord("Primary+Alt+t".into(), ShortcutPlatform::Mac),
            "⌥⌘T"
        );
        assert_eq!(
            shortcut_format_chord("Primary+Alt+t".into(), ShortcutPlatform::Windows),
            "Ctrl+Alt+T"
        );
        assert_eq!(
            shortcut_normalize_chord("ctrl+shift+g".into(), ShortcutPlatform::Windows).as_deref(),
            Some("Primary+Shift+g")
        );
        assert_eq!(
            shortcut_format_chord("Primary+Ctrl+f".into(), ShortcutPlatform::Mac),
            "⌃⌘F"
        );
        assert_eq!(
            shortcut_normalize_chord("Primary++".into(), ShortcutPlatform::Mac).as_deref(),
            Some("Primary++")
        );
        assert_eq!(
            shortcut_format_chord("Primary++".into(), ShortcutPlatform::Windows),
            "Ctrl++"
        );
        assert_eq!(
            shortcut_format_chord("right".into(), ShortcutPlatform::Mac),
            "→"
        );
    }

    #[test]
    fn validates_reserved_and_plain_key_rules() {
        assert_eq!(
            shortcut_validate_chord("book_search".into(), "Primary+c".into(), ShortcutPlatform::Mac),
            Some(ShortcutValidationError::ReservedSystem)
        );
        assert_eq!(
            shortcut_validate_chord("book_search".into(), "Alt+f4".into(), ShortcutPlatform::Windows),
            Some(ShortcutValidationError::ReservedSystem)
        );
        assert_eq!(
            shortcut_validate_chord("book_search".into(), "j".into(), ShortcutPlatform::Mac),
            Some(ShortcutValidationError::ModifierRequired)
        );
        assert_eq!(
            shortcut_validate_chord("book_search".into(), "f6".into(), ShortcutPlatform::Windows),
            None
        );
        assert_eq!(
            shortcut_validate_chord("next_page".into(), "j".into(), ShortcutPlatform::Mac),
            None
        );
        assert_eq!(
            shortcut_validate_chord("toggle_translate".into(), "".into(), ShortcutPlatform::Mac),
            None
        );
    }

    #[test]
    fn resolves_overrides_and_detects_conflicts() {
        let overrides = r#"{"toggle_companion":"Primary+l","toggle_bookmark":""}"#;
        let resolved = shortcut_resolve_bindings(overrides.into(), ShortcutPlatform::Mac);

        let comp = resolved.iter().find(|b| b.id == "toggle_companion").unwrap();
        assert_eq!(comp.chord, "Primary+l");
        assert!(comp.is_custom);
        assert_eq!(comp.display_label, "⌘L");

        let bm = resolved.iter().find(|b| b.id == "toggle_bookmark").unwrap();
        assert_eq!(bm.chord, "");
        assert!(bm.is_custom);
        assert_eq!(bm.display_label, "");

        let conflict = shortcut_find_conflict(
            "toggle_translate".into(),
            "Primary+l".into(),
            overrides.into(),
            ShortcutPlatform::Mac,
        );
        assert_eq!(
            conflict,
            Some(ShortcutConflict {
                action_id: "toggle_companion".into(),
                chord: "Primary+l".into(),
            })
        );

        // No self-conflict when checking the action's own chord.
        assert_eq!(
            shortcut_find_conflict(
                "toggle_companion".into(),
                "Primary+l".into(),
                overrides.into(),
                ShortcutPlatform::Mac,
            ),
            None
        );
    }

    #[test]
    fn default_catalog_has_no_internal_conflicts() {
        for platform in [ShortcutPlatform::Mac, ShortcutPlatform::Windows] {
            let defaults = shortcut_resolve_bindings("{}".into(), platform);
            assert!(defaults.len() >= 20);
            for b in &defaults {
                if !b.chord.is_empty() {
                    assert_eq!(
                        shortcut_validate_chord(b.id.clone(), b.chord.clone(), platform),
                        None,
                        "default chord invalid for {} on {:?}",
                        b.id,
                        platform
                    );
                    assert_eq!(
                        shortcut_find_conflict(b.id.clone(), b.chord.clone(), "{}".into(), platform),
                        None,
                        "default conflict for {} on {:?}",
                        b.id,
                        platform
                    );
                }
            }
        }
    }
}
