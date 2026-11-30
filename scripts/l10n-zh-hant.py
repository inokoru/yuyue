#!/usr/bin/env python3
"""Refresh 繁體中文 UI strings from the Simplified source, using the same ZhHant
tables the books use (yuyue zhconv → zhconv crate, OpenCC Hans/Hant).

  python3 scripts/l10n-zh-hant.py

Updates:
  apple/Yuyue/Localizable.xcstrings     adds/refreshes zh-Hant localizations
  android/app/src/main/assets/l10n/zh-Hant.json
  windows/Yuyue/Assets/L10n/zh-Hant.json

Run this after adding new zh-Hans keys (and after filling English with
l10n-apple.py / l10n-android.py / windows/build-l10n.mjs, if those apply).
Do not edit the generated zh-Hant files by hand; they will be overwritten.
"""
from __future__ import annotations

import json, os, subprocess, sys

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
core = os.path.join(root, "core")
xc_path = os.path.join(root, "apple/Yuyue/Localizable.xcstrings")
android_out = os.path.join(root, "android/app/src/main/assets/l10n/zh-Hant.json")
windows_en = os.path.join(root, "windows/Yuyue/Assets/L10n/en.json")
windows_extra = os.path.join(root, "windows/Yuyue/Assets/L10n/windows-en.json")
windows_out = os.path.join(root, "windows/Yuyue/Assets/L10n/zh-Hant.json")
android_extra = os.path.join(root, "android/app/src/main/l10n/extra-en.json")


def convert_all(texts: list[str]) -> list[str]:
    """One yuyue-cli process; stdin/stdout are JSON arrays of strings."""
    if not texts:
        return []
    env = os.environ.copy()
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
    if not key or not any("\u4e00" <= ch <= "\u9fff" or "\u3400" <= ch <= "\u4dbf" for ch in key):
        # Still convert keys that have CJK punctuation only? Rare. Skip empty / non-CJK keys
        # unless zh-Hans provides a Chinese value.
        hans = (entry.get("localizations") or {}).get("zh-Hans") or {}
        unit = hans.get("stringUnit") or {}
        val = unit.get("value")
        if isinstance(val, str) and val:
            return val
        return None
    hans = (entry.get("localizations") or {}).get("zh-Hans") or {}
    unit = hans.get("stringUnit") or {}
    val = unit.get("value")
    if isinstance(val, str) and val:
        return val
    return key


def main() -> None:
    cat = json.load(open(xc_path, encoding="utf-8"))
    strings = cat["strings"]

    jobs: list[tuple[str, str]] = []  # (key, source)
    for key, entry in strings.items():
        if entry.get("shouldTranslate") is False:
            continue
        src = source_zh(key, entry)
        if src is None:
            continue
        jobs.append((key, src))

    # Android / Windows keys that may not be in the catalog.
    extra_keys: list[str] = []
    for path in (android_extra, windows_en, windows_extra):
        if not os.path.exists(path):
            continue
        data = json.load(open(path, encoding="utf-8"))
        for k in data:
            if k and any("\u4e00" <= ch <= "\u9fff" for ch in k):
                extra_keys.append(k)

    unique_src: list[str] = []
    index: dict[str, int] = {}
    for _, src in jobs:
        if src not in index:
            index[src] = len(unique_src)
            unique_src.append(src)
    for k in extra_keys:
        if k not in index:
            index[k] = len(unique_src)
            unique_src.append(k)

    print(f"converting {len(unique_src)} unique strings…", file=sys.stderr)
    converted = convert_all(unique_src)

    def hant(src: str) -> str:
        return converted[index[src]]

    # xcstrings
    updated = 0
    for key, src in jobs:
        value = hant(src)
        entry = strings[key]
        locs = entry.setdefault("localizations", {})
        prev = ((locs.get("zh-Hant") or {}).get("stringUnit") or {}).get("value")
        locs["zh-Hant"] = {"stringUnit": {"state": "translated", "value": value}}
        if prev != value:
            updated += 1
    with open(xc_path, "w", encoding="utf-8") as f:
        json.dump(cat, f, ensure_ascii=False, indent=2, separators=(",", " : "))
        f.write("\n")
    print(f"xcstrings: {updated} zh-Hant values written or changed, {len(jobs)} total")

    # Android / Windows: Simplified key → Traditional value
    table = {src: hant(src) for src in unique_src if src != hant(src)}
    # Always include identity mappings? Skip identical to keep the file smaller;
    # lookup falls back to the key (already Traditional or script-invariant).
    os.makedirs(os.path.dirname(android_out), exist_ok=True)
    with open(android_out, "w", encoding="utf-8") as f:
        json.dump(table, f, ensure_ascii=False, separators=(",", ":"), sort_keys=True)
        f.write("\n")
    print(f"android: {len(table)} entries → {os.path.relpath(android_out, root)}")

    os.makedirs(os.path.dirname(windows_out), exist_ok=True)
    with open(windows_out, "w", encoding="utf-8") as f:
        json.dump(table, f, ensure_ascii=False, indent=2, sort_keys=True)
        f.write("\n")
    print(f"windows: {len(table)} entries → {os.path.relpath(windows_out, root)}")


if __name__ == "__main__":
    main()
