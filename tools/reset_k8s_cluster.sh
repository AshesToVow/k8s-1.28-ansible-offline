#!/usr/bin/env bash
#
# 清理 Kubernetes 集群状态，便于从 0 到 1 重新部署 Ansible playbook。
#
# 用法:
#   bash tools/reset_k8s_cluster.sh              # 标准清理（保留 containerd 镜像）
#   bash tools/reset_k8s_cluster.sh --full         # 彻底清理（含 containerd 数据、CRI 容器、ipvs 等）
#   bash tools/reset_k8s_cluster.sh --ops-only     # 仅清理 deploy 机 join 脚本
#   bash tools/reset_k8s_cluster.sh --ops-k8s-bin  # 清理 ops 上误装的 k8s 二进制
#
# 环境变量（可由 Ansible reset-cluster.yml 注入）:
#   ETCD_DATA_DIR=/export/etcd
#   CONTAINERD_ROOT=/export/containerd
#   WIPE_CONTAINERD=false|true
#   WIPE_NFS_DATA=false|true
#   NODE_ROLE=auto|master|worker
#   DEPLOY_TMP_K8S=/export/k8s/tmp/k8s
#   FULL_RESET=false|true          等同 --full
#
set -euo pipefail

ETCD_DATA_DIR="${ETCD_DATA_DIR:-/export/etcd}"
CONTAINERD_ROOT="${CONTAINERD_ROOT:-/export/containerd}"
WIPE_CONTAINERD="${WIPE_CONTAINERD:-false}"
WIPE_NFS_DATA="${WIPE_NFS_DATA:-false}"
NODE_ROLE="${NODE_ROLE:-auto}"
DEPLOY_TMP_K8S="${DEPLOY_TMP_K8S:-/export/k8s/tmp/k8s}"
FULL_RESET="${FULL_RESET:-false}"
NFS_PATH="${NFS_PATH:-/export/nfs}"

log() { echo "[reset-k8s] $*"; }
warn() { echo "[reset-k8s][WARN] $*" >&2; }

is_master() {
  [[ -f /etc/kubernetes/admin.conf ]] || [[ "${NODE_ROLE}" == "master" ]]
}

clean_cri_containers() {
  if ! command -v crictl >/dev/null 2>&1; then
    return 0
  fi
  log "停止并删除 CRI 容器与 Pod sandbox..."
  crictl stopp $(crictl pods -q 2>/dev/null) 2>/dev/null || true
  crictl rmp $(crictl pods -q 2>/dev/null) 2>/dev/null || true
  crictl rm $(crictl ps -aq 2>/dev/null) 2>/dev/null || true
  crictl rmi --prune 2>/dev/null || true
}

clean_cni() {
  log "清理 CNI 网桥与状态..."
  for dev in cni0 flannel.1 cbr0 tunl0 vxlan.calico dummy0; do
    ip link set "$dev" down 2>/dev/null || true
    ip link del "$dev" 2>/dev/null || true
  done
  rm -rf /var/lib/cni /run/flannel /run/calico
  rm -rf /etc/cni/net.d/* /opt/cni/bin/* 2>/dev/null || true
}

clean_network_rules() {
  log "清理 kube-proxy ipvs / iptables 残留..."
  if command -v ipvsadm >/dev/null 2>&1; then
    ipvsadm -C 2>/dev/null || true
  fi
  if command -v iptables-save >/dev/null 2>&1 && command -v iptables-restore >/dev/null 2>&1; then
    iptables-save | grep -vE 'KUBE|CNI' | iptables-restore 2>/dev/null || true
  fi
}

clean_kubelet_systemd() {
  log "清理 kubelet systemd 配置..."
  if [[ -f /usr/lib/systemd/system/kubelet.service ]]; then
    sed -i '/ExecStartPre=\/usr\/bin\/mkdir -p \/sys\/fs\/cgroup/d' /usr/lib/systemd/system/kubelet.service || true
  fi
  rm -rf /etc/systemd/system/kubelet.service.d
  systemctl daemon-reload 2>/dev/null || true
  systemctl reset-failed kubelet 2>/dev/null || true
}

reset_kubeadm() {
  if command -v kubeadm >/dev/null 2>&1; then
    log "执行 kubeadm reset..."
    kubeadm reset -f --cri-socket=unix:///var/run/containerd/containerd.sock 2>/dev/null || \
      kubeadm reset -f 2>/dev/null || true
  else
    warn "未找到 kubeadm，跳过 kubeadm reset"
  fi
}

clean_k8s_dirs() {
  log "删除 Kubernetes 本地目录与渲染产物..."
  rm -rf /etc/kubernetes
  rm -rf /var/lib/kubelet
  rm -rf /var/lib/etcd
  rm -rf /root/.kube
  rm -rf /root/sshm/*.yaml /root/sshm/*.yml 2>/dev/null || true
  rm -f /root/init.default.yaml 2>/dev/null || true
}

clean_etcd_data() {
  if is_master || [[ "${NODE_ROLE}" == "master" ]]; then
    log "清空 etcd 数据: ${ETCD_DATA_DIR}"
    rm -rf "${ETCD_DATA_DIR:?}"/*
  fi
}

clean_containerd_data() {
  if [[ "${WIPE_CONTAINERD}" != "true" ]]; then
    return 0
  fi
  log "清空 containerd 数据: ${CONTAINERD_ROOT}"
  systemctl stop kubelet 2>/dev/null || true
  systemctl stop containerd 2>/dev/null || true
  rm -rf "${CONTAINERD_ROOT:?}"/*
  rm -rf /var/lib/containerd/* 2>/dev/null || true
}

clean_nfs_data() {
  if [[ "${WIPE_NFS_DATA}" != "true" ]]; then
    return 0
  fi
  if is_master || [[ "${NODE_ROLE}" == "master" ]]; then
    log "清空 NFS 导出目录: ${NFS_PATH}"
    rm -rf "${NFS_PATH:?}"/*
  fi
}

clean_kubectl_completion() {
  rm -f /etc/bash_completion.d/kubectl /etc/profile.d/kubectl-completion.sh 2>/dev/null || true
}

restart_services() {
  log "重置 containerd / kubelet 服务状态..."
  systemctl disable kubelet 2>/dev/null || true
  systemctl stop kubelet 2>/dev/null || true
  systemctl restart containerd 2>/dev/null || true
}

clean_ops_artifacts() {
  log "清理部署机 join/init 脚本: ${DEPLOY_TMP_K8S}"
  rm -rf "${DEPLOY_TMP_K8S:?}"/* 2>/dev/null || true
}

clean_ops_k8s_binaries() {
  log "清理 ops 节点误装的 Kubernetes/containerd 组件..."
  systemctl stop kubelet containerd 2>/dev/null || true
  systemctl disable kubelet containerd 2>/dev/null || true
  rm -f /usr/bin/kubectl /usr/bin/kubeadm /usr/bin/kubelet /usr/bin/crictl /usr/bin/ctr /usr/bin/runc
  rm -rf /etc/kubernetes /var/lib/kubelet /root/.kube /etc/containerd 2>/dev/null || true
}

verify_clean() {
  log "验证..."
  local ok=1
  if [[ -f /etc/kubernetes/admin.conf || -f /etc/kubernetes/kubelet.conf ]]; then
    warn "仍存在 /etc/kubernetes 配置"
    ok=0
  fi
  if ip link show 2>/dev/null | grep -qE 'cni0|flannel|calico|tunl0'; then
    warn "仍存在 CNI/Calico 网桥"
    ok=0
  fi
  if [[ $ok -eq 1 ]]; then
    log "节点清理完成，可重新运行 ansible-playbook"
  else
    warn "部分残留未清干净，请检查上述警告"
    exit 1
  fi
}

usage() {
  sed -n '2,22p' "$0" | sed 's/^# \?//'
  exit "${1:-0}"
}

main() {
  case "${1:-}" in
    -h|--help) usage 0 ;;
    --ops-only)
      clean_ops_artifacts
      log "ops 部署产物清理完成"
      exit 0
      ;;
    --ops-k8s-bin)
      clean_ops_k8s_binaries
      log "ops K8s 二进制清理完成"
      exit 0
      ;;
    --full)
      FULL_RESET=true
      WIPE_CONTAINERD=true
      WIPE_NFS_DATA=true
      shift
      ;;
  esac

  if [[ "${FULL_RESET}" == "true" ]]; then
    WIPE_CONTAINERD=true
    WIPE_NFS_DATA="${WIPE_NFS_DATA:-true}"
  fi

  if [[ "$(id -u)" -ne 0 ]]; then
    echo "请使用 root 执行" >&2
    exit 1
  fi

  log "开始清理节点 (NODE_ROLE=${NODE_ROLE}, FULL=${FULL_RESET}, WIPE_CONTAINERD=${WIPE_CONTAINERD})..."
  systemctl stop kubelet 2>/dev/null || true
  clean_cri_containers
  reset_kubeadm
  clean_k8s_dirs
  clean_cni
  clean_network_rules
  clean_kubelet_systemd
  clean_etcd_data
  clean_containerd_data
  clean_nfs_data
  clean_kubectl_completion
  restart_services
  verify_clean
}

main "$@"
