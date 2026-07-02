#!/usr/bin/env bash
# 校验 manifest.json 中的离线包是否完整且 SHA256 一致
# 用法: bash tools/verify_manifest.sh [manifest.json路径]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MANIFEST="${1:-${ROOT}/manifest.json}"

if [[ ! -f "${MANIFEST}" ]]; then
  echo "ERROR: manifest 不存在: ${MANIFEST}" >&2
  exit 1
fi

python3 - <<'PY' "${ROOT}" "${MANIFEST}"
import hashlib, json, os, sys

root, manifest_path = sys.argv[1], sys.argv[2]
with open(manifest_path, encoding='utf-8') as f:
    data = json.load(f)

missing = []
mismatch = []
ok = 0

for item in data.get('packages', []):
    rel = item['path']
    expect_size = item.get('size')
    expect_sha = item.get('sha256', '').lower()
    full = f"{root}/{rel}"

    if not os.path.exists(full):
        missing.append(rel)
        continue

    size = os.path.getsize(full)
    h = hashlib.sha256()
    with open(full, 'rb') as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b''):
            h.update(chunk)
    actual_sha = h.hexdigest()

    if expect_size is not None and size != expect_size:
        mismatch.append((rel, 'size', expect_size, size))
    elif expect_sha and actual_sha != expect_sha:
        mismatch.append((rel, 'sha256', expect_sha, actual_sha))
    else:
        ok += 1

print(f"manifest : {manifest_path}")
print(f"generated: {data.get('generated_at', 'unknown')}")
print(f"total    : {len(data.get('packages', []))}")
print(f"ok       : {ok}")

if missing:
    print(f"\nMISSING ({len(missing)}):")
    for p in missing:
        print(f"  - {p}")

if mismatch:
    print(f"\nMISMATCH ({len(mismatch)}):")
    for rel, kind, expect, actual in mismatch:
        print(f"  - {rel} [{kind}] expect={expect} actual={actual}")

if missing or mismatch:
    sys.exit(1)

print("\nAll offline packages verified.")
PY
