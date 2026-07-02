#!/usr/bin/env bash
# 从国内镜像下载 kubernetes RPM + 提取二进制，重新打包 kube RPM tar
# 用法: K8S_VERSION=1.28.15 bash tools/prepare_kube_bin.sh
# 镜像: KUBE_MIRROR=aliyun（默认）| aliyun-ecs | tsinghua
# 完成后: bash tools/generate_manifest.sh && bash tools/verify_manifest.sh
set -euo pipefail

K8S_VERSION="${K8S_VERSION:-1.28.15}"
K8S_MINOR="${K8S_VERSION%.*}"
KUBE_MIRROR="${KUBE_MIRROR:-aliyun}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FILES_DIR="${ROOT}/roles/kube-bin/files"
KUBE_DIR="${FILES_DIR}/kube"
TAR_OUT="${FILES_DIR}/kube${K8S_VERSION}.tar.gz"
LEGACY_TAR="${FILES_DIR}/kube1.28.2.tar.gz"

log() { echo "==> $*"; }

resolve_mirror() {
  case "${KUBE_MIRROR}" in
    aliyun)
      RPM_REPO="https://mirrors.aliyun.com/kubernetes-new/core/stable/v${K8S_MINOR}/rpm"
      ;;
    aliyun-ecs)
      # 阿里云 ECS 内网镜像（同机房下载更快）
      RPM_REPO="http://mirrors.cloud.aliyuncs.com/kubernetes-new/core/stable/v${K8S_MINOR}/rpm"
      ;;
    tsinghua)
      RPM_REPO="https://mirrors.tuna.tsinghua.edu.cn/kubernetes/core:/stable:/v${K8S_MINOR}/rpm"
      ;;
    *)
      echo "ERROR: unknown KUBE_MIRROR=${KUBE_MIRROR} (use aliyun|aliyun-ecs|tsinghua)" >&2
      exit 1
      ;;
  esac
  RPM_BASE="${RPM_REPO}/x86_64"
  log "Mirror: ${KUBE_MIRROR} -> ${RPM_BASE}/"
}

prepare_kube_dir() {
  local tmp
  tmp="$(mktemp -d)"
  trap 'rm -rf "${tmp}"' RETURN

  if [[ -d "${KUBE_DIR}" ]]; then
    log "Use existing ${KUBE_DIR}"
  elif [[ -f "${LEGACY_TAR}" ]]; then
    log "Extract legacy ${LEGACY_TAR} for dependency RPMs"
    tar -xzf "${LEGACY_TAR}" -C "${tmp}"
    mkdir -p "${KUBE_DIR}"
    cp -a "${tmp}/kube/." "${KUBE_DIR}/"
  else
    echo "ERROR: ${KUBE_DIR} missing and ${LEGACY_TAR} not found." >&2
    echo "Place kube/ (with install.sh + dependency RPMs) or legacy kube1.28.2.tar.gz first." >&2
    exit 1
  fi

  log "Remove old kubectl/kubeadm/kubelet RPMs"
  find "${KUBE_DIR}" -maxdepth 1 -type f \( \
    -name '*kubectl-*' -o -name '*kubeadm-*' -o -name '*kubelet-*' \
  \) -delete

  if ! [[ -f "${KUBE_DIR}/install.sh" ]]; then
    cp "${ROOT}/roles/kube-bin/files/kube/install.sh" "${KUBE_DIR}/install.sh"
  fi
}

download_rpms() {
  log "Download RPMs from ${RPM_BASE}/"
  for pkg in kubeadm kubectl kubelet; do
    local name
    name="$(curl -fsSL "${RPM_BASE}/" | grep -oE "${pkg}-${K8S_VERSION}[^\"<>]*\\.x86_64\\.rpm" | sort -V | tail -1)"
    if [[ -z "${name}" ]]; then
      echo "ERROR: RPM not found: ${pkg}-${K8S_VERSION} at ${RPM_BASE}/" >&2
      echo "Try KUBE_MIRROR=tsinghua or check kubernetes_version." >&2
      exit 1
    fi
    curl -fsSL "${RPM_BASE}/${name}" -o "${KUBE_DIR}/${name}"
    log "  ${name}"
  done
}

extract_bin_from_rpm() {
  local rpm_path="$1"
  local bin_name="$2"
  local dest="$3"
  local tmp
  tmp="$(mktemp -d)"

  if command -v rpm2cpio >/dev/null 2>&1; then
    (cd "${tmp}" && rpm2cpio "${rpm_path}" | cpio -idmv "./usr/bin/${bin_name}" 2>/dev/null)
  elif command -v bsdtar >/dev/null 2>&1; then
    bsdtar -xf "${rpm_path}" -C "${tmp}" "usr/bin/${bin_name}" 2>/dev/null || true
  else
    echo "ERROR: need rpm2cpio (rpm package) or bsdtar to extract binaries from RPM" >&2
    exit 1
  fi

  if [[ ! -f "${tmp}/usr/bin/${bin_name}" ]]; then
    echo "ERROR: ${bin_name} not found inside ${rpm_path}" >&2
    exit 1
  fi

  cp "${tmp}/usr/bin/${bin_name}" "${dest}"
  chmod +x "${dest}"
  rm -rf "${tmp}"
}

extract_binaries() {
  log "Extract kubeadm/kubectl/kubelet binaries from RPM (same version as tar)"
  for pkg in kubeadm kubectl kubelet; do
    local rpm_path
    rpm_path="$(ls "${KUBE_DIR}/${pkg}-${K8S_VERSION}"*.x86_64.rpm | head -1)"
    extract_bin_from_rpm "${rpm_path}" "${pkg}" "${FILES_DIR}/${pkg}"
    log "  ${FILES_DIR}/${pkg}"
  done

  "${FILES_DIR}/kubeadm" version -o short | grep -q "v${K8S_VERSION}"
  "${FILES_DIR}/kubectl" version --client -o short | grep -q "v${K8S_VERSION}"
  "${FILES_DIR}/kubelet" --version | grep -q "v${K8S_VERSION}"
}

pack_tar() {
  log "Pack ${TAR_OUT}"
  tar -czf "${TAR_OUT}" -C "${FILES_DIR}" kube
  log "Done: ${TAR_OUT}"
  log "Next: bash tools/generate_manifest.sh && bash tools/verify_manifest.sh"
}

resolve_mirror
prepare_kube_dir
download_rpms
extract_binaries
pack_tar
