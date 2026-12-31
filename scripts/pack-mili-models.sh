#!/usr/bin/env bash
# Downloads and packs verified Mili (米粒) v0.3.1 Q8_0 weights (`kevinzhow/mili-tts`:
# frozen ZH-EN bilingual trunk + 3 FiLM voice adapters + `mili-yomi-zh` Q8_0)
# into a single zip archive (`mili-tts-0_3_1.zip`) for GitHub Releases (`models-1`)
# and ModelScope (`nowtin/yuyue-models`).
#
# Usage:
#   scripts/pack-mili-models.sh [out-dir]
set -euo pipefail

RAW_OUT_DIR="${1:-$(cd "$(dirname "$0")/.." && pwd)/dist/mili-models}"
mkdir -p "$RAW_OUT_DIR"
OUT_DIR="$(cd "$RAW_OUT_DIR" && pwd)"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "▸ Downloading verified Mili v0.3.1 Q8_0 files from kevinzhow/mili-tts ..."
python3 - "$WORK/mili" <<'PY'
import hashlib, os, sys, urllib.request

dst_root = sys.argv[1]
os.makedirs(dst_root, exist_ok=True)

FILES = [
    (
        "mili-tts-zh-en-v0.3.0-trunk-pn1p0-q8_0.gguf",
        "mili-tts-zh-en/mili-tts-zh-en-v0.3.0-trunk-pn1p0-q8_0.gguf",
        "v0.3.1",
        5_067_648,
        "7d906c8c849f80d1bec8a5b61e368c3bcbd0ac3d2d1cdcf8dfcf5fe550d3b5a6",
    ),
    (
        "mili-tts-zh-en-v0.3.0-suqing-pn1p0-q8_0.film.gguf",
        "mili-tts-zh-en/mili-tts-zh-en-v0.3.0-suqing-pn1p0-q8_0.film.gguf",
        "v0.3.1",
        128_992,
        "0bda8bbb64a0ef5a8d24eca13f08332145273f5da3faa57625a42e9263547c08",
    ),
    (
        "mili-tts-zh-en-v0.3.0-linxi-pn1p0-q8_0.film.gguf",
        "mili-tts-zh-en/mili-tts-zh-en-v0.3.0-linxi-pn1p0-q8_0.film.gguf",
        "v0.3.1",
        128_992,
        "7165b0314f631c36df56e6b89367e212087c939e13638d444d749d0fd1bae85b",
    ),
    (
        "mili-tts-zh-en-v0.3.0-luchuan-pn1p0-q8_0.film.gguf",
        "mili-tts-zh-en/mili-tts-zh-en-v0.3.0-luchuan-pn1p0-q8_0.film.gguf",
        "v0.3.1",
        128_992,
        "6e58988e787758a763e47332b47d80ca2c78d8492eabbaed4d6e4835bc118df6",
    ),
    (
        "mili-yomi-zh-q8_0.gguf",
        "mili-yomi-zh/mili-yomi-zh-q8_0.gguf",
        "v0.2.0",
        3_003_648,
        "3b0047ca00e52fbb7b19c74f8d8ccabff23720aa92dfbd1479df695614a54003",
    ),
]

class _Redirect308(urllib.request.HTTPRedirectHandler):
    def http_error_308(self, req, fp, code, msg, headers):
        return self.http_error_302(req, fp, code, msg, headers)

opener = urllib.request.build_opener(_Redirect308)

for rel, hf_path, gh_tag, expected_size, expected_sha in FILES:
    out_path = os.path.join(dst_root, rel)
    urls = [
        f"https://huggingface.co/kevinzhow/mili-tts/resolve/v0.3.1/{hf_path}",
        f"https://github.com/kevinzhow/mili-tts/releases/download/{gh_tag}/{rel}",
    ]
    last_err = None
    for url in urls:
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "yuyue-pack-mili/1.0"})
            h = hashlib.sha256()
            n = 0
            with opener.open(req, timeout=120) as r, open(out_path, "wb") as f:
                while True:
                    chunk = r.read(1 << 20)
                    if not chunk:
                        break
                    f.write(chunk)
                    h.update(chunk)
                    n += len(chunk)
            if n != expected_size:
                raise RuntimeError(f"size mismatch for {rel}: got {n}, want {expected_size}")
            if h.hexdigest() != expected_sha:
                raise RuntimeError(f"SHA-256 mismatch for {rel}: got {h.hexdigest()}, want {expected_sha}")
            print(f"✓ {rel} ({n} bytes)")
            last_err = None
            break
        except Exception as exc:
            last_err = exc
    if last_err is not None:
        raise SystemExit(f"Failed to download {rel}: {last_err}")
PY

ZIP_PATH="$OUT_DIR/mili-tts-0_3_1.zip"
rm -f "$ZIP_PATH"
(cd "$WORK/mili" && zip -qry "$ZIP_PATH" .)

bytes=$(stat -f%z "$ZIP_PATH" 2>/dev/null || stat -c%s "$ZIP_PATH")
sha=$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')
echo "=== Packed Mili v0.3.1 bundle ($OUT_DIR) ==="
printf "%-24s %12s bytes  sha256:%s\n" "$(basename "$ZIP_PATH")" "$bytes" "$sha"
