#!/usr/bin/env python3
"""为 manifest.json 补充 component_versions 元数据（generate_manifest 之后调用）"""
import json
import os
import re
import sys
from datetime import datetime, timezone

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MANIFEST = os.path.join(ROOT, "manifest.json")
VARS = os.path.join(ROOT, "group_vars", "all", "vars.yml")


def read_vars(path):
    gv = {}
    if not os.path.exists(path):
        return gv
    text = open(path, encoding="utf-8").read()
    for key in (
        "kubernetes_version",
        "containerd_version",
        "containerd_root",
        "calico_version",
        "calico_operator_version",
        "cni_plugins_version",
        "ingress_nginx_version",
        "deploy_base_dir",
    ):
        m = re.search(rf"^{key}:\s*[\"']?([^\"'\n#]+)", text, re.M)
        if m:
            gv[key] = m.group(1).strip().strip('"')
    return gv


def main():
    with open(MANIFEST, encoding="utf-8") as f:
        data = json.load(f)

    gv = read_vars(VARS)
    data["component_versions"] = {
        "kubernetes": gv.get("kubernetes_version", "1.28.15"),
        "containerd": gv.get("containerd_version", "1.7.22"),
        "containerd_root": gv.get("containerd_root", "/export/containerd"),
        "runc": "1.2.0",
        "calico": gv.get("calico_version", "v3.25.0"),
        "calico_operator": gv.get("calico_operator_version", "v1.29.3"),
        "cni_plugins": gv.get("cni_plugins_version", "v1.6.2"),
        "ingress_nginx": gv.get("ingress_nginx_version", "v1.9.6"),
        "etcd": "3.5.9-0",
        "pause": "3.9",
        "coredns": "v1.10.1",
        "metrics_server": "v0.7.2",
    }
    data["notes"] = [
        "CNI plugins 仅保留于 roles/add-cniPlugin-on/files/",
        "Calico 离线 tar 文件名可为 v3.25.1，Harbor push tag 由 calico_version 决定",
        "kube-bin: kube{{ kubernetes_version }}.tar.gz 提供 systemd/RPM；files/kubeadm|kubectl|kubelet 二进制覆盖为 kubernetes_version",
    ]
    data["generated_at"] = datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds")

    with open(MANIFEST, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")

    print(f"Enriched {MANIFEST} ({data['package_count']} packages)")


if __name__ == "__main__":
    main()
