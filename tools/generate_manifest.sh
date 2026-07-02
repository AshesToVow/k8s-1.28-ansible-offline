#!/usr/bin/env bash
# 根据 roles/*/files 下的离线包生成 manifest.json
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MANIFEST="${ROOT}/manifest.json"

mapfile -t files < <(
  find "${ROOT}/roles" -type f \( \
      -name '*.tar' -o -name '*.tar.gz' -o -name '*.tgz' -o -name '*.rpm' \
      -o -path '*/kube-bin/files/kubeadm' \
      -o -path '*/kube-bin/files/kubectl' \
      -o -path '*/kube-bin/files/kubelet' \
    \) \
    | grep '/files/' \
    | sort
)

python3 - <<'PY' "${MANIFEST}" "${ROOT}" "${files[@]}"
import hashlib, json, os, sys
from datetime import datetime, timezone

manifest_path = sys.argv[1]
root = sys.argv[2]
files = sys.argv[3:]

packages = []
for path in files:
    rel = os.path.relpath(path, root).replace(os.sep, '/')
    size = os.path.getsize(path)
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b''):
            h.update(chunk)
    packages.append({"path": rel, "size": size, "sha256": h.hexdigest()})

data = {
    "generated_at": datetime.now(timezone.utc).astimezone().isoformat(timespec='seconds'),
    "deploy_base_dir": "/export/ops/k8s",
    "package_count": len(packages),
    "packages": packages,
}

with open(manifest_path, 'w', encoding='utf-8') as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
    f.write('\n')

print(f"Generated {manifest_path} with {len(packages)} packages")
PY

python3 "${ROOT}/tools/enrich_manifest.py"
