#!/usr/bin/env python3
"""Maintain and build 繁體中文 (Taiwan Traditional Chinese, zh-Hant) UI strings.

Sources of truth (curated translations, preserved on refresh):
  apple/Yuyue/Localizable.xcstrings               (localizations["zh-Hant"])
  android/app/src/main/l10n/extra-zh-Hant.json    (Android-only keys)
  windows/Yuyue/Assets/L10n/windows-zh-Hant.json  (Windows-only keys)

Generated runtime tables:
  android/app/src/main/assets/l10n/zh-Hant.json
  windows/Yuyue/Assets/L10n/zh-Hant.json

Usage:
  python3 scripts/l10n-zh-hant.py                 fill missing zh-Hant via `yuyue zhconv` and rebuild assets
  python3 scripts/l10n-zh-hant.py --missing       list active keys that do not yet have zh-Hant
  python3 scripts/l10n-zh-hant.py --import F.json import reviewed zh-Hans -> zh-Hant JSON and rebuild assets
  python3 scripts/l10n-zh-hant.py --force         re-run `yuyue zhconv` on all keys (overwrites curated entries)
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
core = os.path.join(root, "core")
xc_path = os.path.join(root, "apple/Yuyue/Localizable.xcstrings")
android_extra_en = os.path.join(root, "android/app/src/main/l10n/extra-en.json")
android_extra_hant = os.path.join(root, "android/app/src/main/l10n/extra-zh-Hant.json")
android_out = os.path.join(root, "android/app/src/main/assets/l10n/zh-Hant.json")
windows_en = os.path.join(root, "windows/Yuyue/Assets/L10n/en.json")
windows_extra_en = os.path.join(root, "windows/Yuyue/Assets/L10n/windows-en.json")
windows_extra_hant = os.path.join(root, "windows/Yuyue/Assets/L10n/windows-zh-Hant.json")
windows_out = os.path.join(root, "windows/Yuyue/Assets/L10n/zh-Hant.json")

# Exact context-dependent UI overrides when auto-converting new keys via yuyue zhconv.
EXACT_OVERRIDES: dict[str, str] = {
    "松": "鬆",
    "余 %lld 句未写明说话人": "餘 %lld 句未寫明說話人",
}

# Match windows/build-l10n.mjs: skip sample-book title collisions and Obj-C/Swift format keys
# that Windows never looks up directly.
WINDOWS_EXCLUDED_KEYS = {"背影", "故乡"}
WINDOWS_SKIP_TOKENS = ("%@", "%lld", "%1$", "%d", "%u")


def has_cjk(text: str) -> bool:
    return any("\u4e00" <= ch <= "\u9fff" or "\u3400" <= ch <= "\u4dbf" for ch in text)


def load_json_map(path: str) -> dict[str, str]:
    if not os.path.exists(path):
        return {}
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
    return {k: v for k, v in data.items() if isinstance(k, str) and isinstance(v, str)}


def save_json_map(path: str, data: dict[str, str], *, compact: bool = False) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        if compact:
            json.dump(data, f, ensure_ascii=False, separators=(",", ":"), sort_keys=True)
        else:
            json.dump(data, f, ensure_ascii=False, indent=2, sort_keys=True)
        f.write("\n")


def convert_all(texts: list[str]) -> list[str]:
    """One yuyue-cli process; stdin/stdout are JSON arrays of strings."""
    if not texts:
        return []
    cargo = os.path.expanduser("~/.cargo/env")
    cmd = [
        "bash", "-lc",
        (f"source {cargo} 2>/dev/null; " if os.path.exists(cargo) else "")
        + "cargo run -p yuyue-cli --quiet -- zhconv",
    ]
    proc = subprocess.run(
        cmd,
        cwd=core,
        input=json.dumps(texts, ensure_ascii=False).encode("utf-8"),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if proc.returncode != 0:
        sys.stderr.write(proc.stderr.decode("utf-8", "replace"))
        raise SystemExit(f"yuyue zhconv failed (exit {proc.returncode})")
    out = json.loads(proc.stdout.decode("utf-8"))
    if not isinstance(out, list) or len(out) != len(texts):
        raise SystemExit("yuyue zhconv returned a list of unexpected length")
    return out


def source_zh(key: str, entry: dict) -> str | None:
    """The Simplified string this key shows, or None if there is nothing to convert."""
    hans = (entry.get("localizations") or {}).get("zh-Hans") or {}
    unit = hans.get("stringUnit") or {}
    val = unit.get("value")
    if isinstance(val, str) and val and has_cjk(val):
        return val
    if key and has_cjk(key):
        return key
    return None


def main() -> None:
    parser = argparse.ArgumentParser(description="Maintain and build 繁體中文 UI catalogs.")
    parser.add_argument("--missing", action="store_true", help="Print keys missing zh-Hant as JSON and exit")
    parser.add_argument("--import", dest="import_path", help="Import reviewed zh-Hans -> zh-Hant JSON map")
    parser.add_argument("--force", action="store_true", help="Re-convert all keys with yuyue zhconv")
    args = parser.parse_args()

    cat = json.load(open(xc_path, encoding="utf-8"))
    strings = cat["strings"]

    and_curated = load_json_map(android_extra_hant)
    win_curated = load_json_map(windows_extra_hant)
    imported = load_json_map(args.import_path) if args.import_path else {}

    xc_jobs: list[tuple[str, str]] = []  # (key, source)
    for key, entry in strings.items():
        if entry.get("shouldTranslate") is False:
            continue
        src = source_zh(key, entry)
        if src is None:
            continue
        xc_jobs.append((key, src))

    xc_key_set = {k for k, _ in xc_jobs}

    # Platform-specific keys not already in Apple's catalog.
    and_extra_keys = [
        k for k in json.load(open(android_extra_en, encoding="utf-8"))
        if k and has_cjk(k) and k not in xc_key_set
    ] if os.path.exists(android_extra_en) else []

    win_extra_set: set[str] = set()
    for p in (windows_extra_en, windows_en):
        if not os.path.exists(p):
            continue
        for k in json.load(open(p, encoding="utf-8")):
            if k and has_cjk(k) and k not in xc_key_set:
                win_extra_set.add(k)
    win_extra_keys = sorted(win_extra_set)

    if args.missing:
        missing: dict[str, str] = {}
        for key, src in xc_jobs:
            entry = strings[key]
            if entry.get("extractionState") == "stale":
                continue
            prev = (((entry.get("localizations") or {}).get("zh-Hant") or {}).get("stringUnit") or {}).get("value")
            if not prev:
                missing[src] = ""
        for k in and_extra_keys:
            if k not in and_curated:
                missing[k] = ""
        for k in win_extra_keys:
            if k not in win_curated and k not in and_curated:
                missing[k] = ""
        print(json.dumps(dict(sorted(missing.items())), ensure_ascii=False, indent=2))
        return

    # Determine which strings actually need yuyue zhconv.
    to_convert: list[str] = []
    conv_index: dict[str, int] = {}

    def need(s: str) -> None:
        if s not in conv_index:
            conv_index[s] = len(to_convert)
            to_convert.append(s)

    for key, src in xc_jobs:
        prev = (((strings[key].get("localizations") or {}).get("zh-Hant") or {}).get("stringUnit") or {}).get("value")
        if args.force or (not prev and key not in imported and src not in imported):
            need(src)

    for k in and_extra_keys:
        if args.force or (k not in and_curated and k not in imported):
            need(k)

    for k in win_extra_keys:
        if args.force or (k not in win_curated and k not in and_curated and k not in imported):
            need(k)

    if to_convert:
        print(f"converting {len(to_convert)} string(s) via yuyue zhconv…", file=sys.stderr)
        converted = convert_all(to_convert)
    else:
        converted = []

    def fallback_hant(s: str) -> str:
        return EXACT_OVERRIDES.get(s, converted[conv_index[s]])

    # 1. Update Apple Localizable.xcstrings
    xc_updated = 0
    for key, src in xc_jobs:
        entry = strings[key]
        locs = entry.setdefault("localizations", {})
        prev = ((locs.get("zh-Hant") or {}).get("stringUnit") or {}).get("value")
        if src in imported:
            value = imported[src]
        elif key in imported:
            value = imported[key]
        elif args.force or not prev:
            value = EXACT_OVERRIDES.get(key, fallback_hant(src))
        else:
            value = prev
        locs["zh-Hant"] = {"stringUnit": {"state": "translated", "value": value}}
        if prev != value:
            xc_updated += 1

    with open(xc_path, "w", encoding="utf-8") as f:
        json.dump(cat, f, ensure_ascii=False, indent=2, separators=(",", " : "))
        f.write("\n")
    print(f"xcstrings: {xc_updated} zh-Hant values written or changed, {len(xc_jobs)} total")

    # 2. Update Android extra-zh-Hant.json (curated Android-only keys, including script-invariant ones)
    new_and_curated: dict[str, str] = {}
    for k in sorted(set(and_extra_keys) | set(and_curated)):
        if k in imported:
            val = imported[k]
        elif args.force or k not in and_curated:
            val = fallback_hant(k) if k in conv_index else and_curated.get(k, k)
        else:
            val = and_curated[k]
        new_and_curated[k] = val
    save_json_map(android_extra_hant, new_and_curated)
    print(f"android curated extra: {len(new_and_curated)} entries → {os.path.relpath(android_extra_hant, root)}")

    # 3. Update Windows windows-zh-Hant.json (curated Windows-only keys, including script-invariant ones)
    new_win_curated: dict[str, str] = {}
    for k in sorted(set(win_extra_keys) | set(win_curated)):
        if k in WINDOWS_EXCLUDED_KEYS or any(tok in k for tok in WINDOWS_SKIP_TOKENS):
            continue
        if k in imported:
            val = imported[k]
        elif args.force or k not in win_curated:
            if k in new_and_curated:
                val = new_and_curated[k]
            elif k in conv_index:
                val = fallback_hant(k)
            else:
                val = win_curated.get(k, k)
        else:
            val = win_curated[k]
        new_win_curated[k] = val
    save_json_map(windows_extra_hant, new_win_curated)
    print(f"windows curated extra: {len(new_win_curated)} entries → {os.path.relpath(windows_extra_hant, root)}")

    # 4. Build generated Android runtime table (keyed by xcstrings `key` so multi-arg t(...) hits!)
    android_table: dict[str, str] = {}
    for key, _src in xc_jobs:
        val = (((strings[key].get("localizations") or {}).get("zh-Hant") or {}).get("stringUnit") or {}).get("value")
        if val and val != key:
            android_table[key] = val
    for k, val in new_and_curated.items():
        if val != k:
            android_table[k] = val
    save_json_map(android_out, android_table, compact=True)
    print(f"android runtime: {len(android_table)} entries → {os.path.relpath(android_out, root)}")

    # 5. Build generated Windows runtime table (static keys only; Windows extra wins on overlap)
    windows_table: dict[str, str] = {}
    for k, val in android_table.items():
        if val != k and k not in WINDOWS_EXCLUDED_KEYS and not any(tok in k for tok in WINDOWS_SKIP_TOKENS):
            windows_table[k] = val
    for k, val in new_win_curated.items():
        if val != k and k not in WINDOWS_EXCLUDED_KEYS and not any(tok in k for tok in WINDOWS_SKIP_TOKENS):
            windows_table[k] = val
    save_json_map(windows_out, windows_table)
    print(f"windows runtime: {len(windows_table)} entries → {os.path.relpath(windows_out, root)}")


if __name__ == "__main__":
    main()
