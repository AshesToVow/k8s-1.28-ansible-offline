#!/usr/bin/env bash
#
# 渡渡鸟（ddn-k8s）镜像集群多层次验收测试
#
# 用法（在 Master 节点、已配置 kubectl 时）:
#   cd /export/k8s
#   HARBOR_PASS='密码' bash tools/dodo_cluster_test.sh              # 部署 + 全量验证
#   HARBOR_PASS='密码' bash tools/dodo_cluster_test.sh --verify-only
#   bash tools/dodo_cluster_test.sh --cleanup
#   bash tools/dodo_cluster_test.sh --prepare-image               # 从渡渡鸟拉取并 push 到 Harbor
#
# 环境变量:
#   HARBOR_DOMAIN       默认 harbor.deploy.local
#   HARBOR_PROJECT      默认 registry
#   HARBOR_USER         默认 admin
#   HARBOR_PASS         Harbor 密码（私有项目必需）
#   DODO_DDN_IMAGE      渡渡鸟源镜像（prepare 用）
#   DODO_IMAGE          Harbor 中测试镜像（默认 ${HARBOR}/${PROJECT}/nginx-ddn:1.25-alpine）
#   INGRESS_HOST        Ingress 测试域名，默认 dodo.test.local
#   INGRESS_NODE_IP     curl NodePort 用的节点 IP（默认取首个 Ready 节点 InternalIP）
#   SKIP_INGRESS        true 时跳过 Ingress 测试
#   SKIP_NFS            true 时跳过 NFS PVC 测试
#   SKIP_METRICS        true 时跳过 metrics-server 测试
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NS=dodo-test
MANIFEST_SRC="${ROOT}/manifests/dodo-test.yaml"
RENDERED="/tmp/dodo-test-rendered.yaml"

HARBOR_DOMAIN="${HARBOR_DOMAIN:-harbor.deploy.local}"
HARBOR_PROJECT="${HARBOR_PROJECT:-registry}"
HARBOR_USER="${HARBOR_USER:-admin}"
DODO_DDN_IMAGE="${DODO_DDN_IMAGE:-swr.cn-north-4.myhuaweicloud.com/ddn-k8s/docker.io/library/nginx:1.25-alpine}"
DODO_IMAGE="${DODO_IMAGE:-${HARBOR_DOMAIN}/${HARBOR_PROJECT}/nginx-ddn:1.25-alpine}"
INGRESS_HOST="${INGRESS_HOST:-dodo.test.local}"
SKIP_INGRESS="${SKIP_INGRESS:-false}"
SKIP_NFS="${SKIP_NFS:-false}"
SKIP_METRICS="${SKIP_METRICS:-false}"

PASS=0
FAIL=0
SKIP_COUNT=0

log()  { echo "[dodo-test] $*"; }
ok()   { PASS=$((PASS + 1)); echo "[PASS] $*"; }
bad()  { FAIL=$((FAIL + 1)); echo "[FAIL] $*" >&2; }
skip() { SKIP_COUNT=$((SKIP_COUNT + 1)); echo "[SKIP] $*"; }

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || { echo "ERROR: 需要命令: $1" >&2; exit 1; }
}

usage() {
  sed -n '2,22p' "$0" | sed 's/^# \?//'
  exit 0
}

prepare_image() {
  need_cmd docker
  [[ -n "${HARBOR_PASS:-}" ]] || { echo "ERROR: prepare 需要 HARBOR_PASS" >&2; exit 1; }
  log "从渡渡鸟拉取: ${DODO_DDN_IMAGE}"
  docker pull "${DODO_DDN_IMAGE}"
  docker tag "${DODO_DDN_IMAGE}" "${DODO_IMAGE}"
  echo "${HARBOR_PASS}" | docker login "${HARBOR_DOMAIN}" -u "${HARBOR_USER}" --password-stdin
  log "推送到 Harbor: ${DODO_IMAGE}"
  docker push "${DODO_IMAGE}"
  ok "镜像已 push 到 Harbor: ${DODO_IMAGE}"
}

ensure_secret() {
  kubectl get namespace "${NS}" >/dev/null 2>&1 || kubectl create namespace "${NS}"
  if [[ -n "${HARBOR_PASS:-}" ]]; then
    kubectl create secret docker-registry harbor-registry \
      --namespace="${NS}" \
      --docker-server="${HARBOR_DOMAIN}" \
      --docker-username="${HARBOR_USER}" \
      --docker-password="${HARBOR_PASS}" \
      --dry-run=client -o yaml | kubectl apply -f -
    log "已确保 imagePullSecret harbor-registry"
  else
    log "未设置 HARBOR_PASS，跳过 Secret（公开 Harbor 项目可不需要）"
  fi
}

render_manifest() {
  [[ -f "${MANIFEST_SRC}" ]] || { echo "ERROR: 未找到 ${MANIFEST_SRC}" >&2; exit 1; }
  sed -e "s|__DODO_IMAGE__|${DODO_IMAGE}|g" \
      -e "s|__INGRESS_HOST__|${INGRESS_HOST}|g" \
      "${MANIFEST_SRC}" > "${RENDERED}"
  if [[ -z "${HARBOR_PASS:-}" ]]; then
    grep -v -E '^\s+imagePullSecrets:|^\s+- name: harbor-registry' "${RENDERED}" > "${RENDERED}.pub"
    mv "${RENDERED}.pub" "${RENDERED}"
  fi
}

apply_manifest() {
  render_manifest
  ensure_secret
  kubectl apply -f "${RENDERED}"
  log "已 apply 测试资源 -> ${NS}"
}

wait_workloads() {
  kubectl wait --for=condition=available deployment/dodo-web -n "${NS}" --timeout=180s
  kubectl wait --for=condition=available deployment/dodo-master -n "${NS}" --timeout=120s
  kubectl wait --for=condition=available deployment/dodo-worker -n "${NS}" --timeout=120s
  if [[ "${SKIP_NFS}" != "true" ]]; then
    kubectl wait --for=condition=available deployment/dodo-nfs -n "${NS}" --timeout=180s 2>/dev/null || true
  fi
}

run_test_pod() {
  local name="$1"
  shift
  local cmd="$*"
  local args=(run "${name}" -n "${NS}" --rm -i --restart=Never --image="${DODO_IMAGE}")
  if kubectl get secret harbor-registry -n "${NS}" >/dev/null 2>&1; then
    args+=(--overrides='{"spec":{"imagePullSecrets":[{"name":"harbor-registry"}]}}')
  fi
  args+=(--command -- sh -c "${cmd}")
  kubectl "${args[@]}" 2>/dev/null
}

check_nodes() {
  local not_ready
  not_ready=$(kubectl get nodes --no-headers | grep -cv ' Ready ' || true)
  if [[ "${not_ready}" -eq 0 ]]; then
    ok "T01 所有节点 Ready"
  else
    bad "T01 存在 NotReady 节点"
    kubectl get nodes
  fi
}

check_system_pods() {
  local lines
  lines=$(kubectl get pods -A --no-headers 2>/dev/null | awk '$4!="Running" && $4!="Completed" && $4!="Succeeded"' | wc -l)
  if [[ "${lines}" -eq 0 ]]; then
    ok "T02 系统 Pod 无异常状态"
  else
    bad "T02 存在异常 Pod"
    kubectl get pods -A | awk 'NR==1 || $4!="Running" && $4!="Completed" && $4!="Succeeded"'
  fi
}

check_dodo_pods() {
  local bad_pods
  bad_pods=$(kubectl get pods -n "${NS}" --no-headers 2>/dev/null | grep -cv Running || true)
  if [[ "${bad_pods}" -eq 0 ]]; then
    ok "T04 渡渡鸟业务 Pod 全部 Running（Harbor 拉取正常）"
  else
    bad "T04 业务 Pod 未全部 Running"
    kubectl get pods -n "${NS}" -o wide
  fi
}

check_scheduling() {
  local master_node worker_node
  master_node=$(kubectl get pod -n "${NS}" -l app=dodo-master -o jsonpath='{.items[0].spec.nodeName}' 2>/dev/null || true)
  worker_node=$(kubectl get pod -n "${NS}" -l app=dodo-worker -o jsonpath='{.items[0].spec.nodeName}' 2>/dev/null || true)
  if [[ -n "${master_node}" ]] && kubectl get node "${master_node}" -o jsonpath='{.metadata.labels}' | grep -q control-plane; then
    ok "T05 dodo-master 调度在 control-plane: ${master_node}"
  else
    bad "T05 dodo-master 未调度在 control-plane"
  fi
  if [[ -n "${worker_node}" ]] && ! kubectl get node "${worker_node}" -o jsonpath='{.metadata.labels}' | grep -q control-plane; then
    ok "T06 dodo-worker 调度在 worker: ${worker_node}"
  else
    bad "T06 dodo-worker 未调度在 worker 节点"
  fi
}

check_service_dns() {
  local out
  out=$(run_test_pod "dodo-curl-$RANDOM" "wget -qO- http://dodo-web.${NS}.svc.cluster.local 2>/dev/null | head -1" || true)
  if echo "${out}" | grep -qiE 'html|<!DOCTYPE'; then
    ok "T07 ClusterIP Service 访问成功"
  else
    bad "T07 ClusterIP Service 访问失败"
  fi

  if run_test_pod "dodo-dns-$RANDOM" \
      "nslookup dodo-web.${NS}.svc.cluster.local >/dev/null 2>&1 && nslookup kubernetes.default.svc.cluster.local >/dev/null 2>&1"; then
    ok "T08 CoreDNS 解析正常"
  else
    bad "T08 CoreDNS 解析失败"
  fi
}

check_nfs() {
  if [[ "${SKIP_NFS}" == "true" ]]; then
    skip "T09/T10 NFS 测试（SKIP_NFS=true）"
    return
  fi
  if ! kubectl get pvc dodo-data -n "${NS}" >/dev/null 2>&1; then
    skip "T09/T10 NFS 资源未部署"
    return
  fi
  local pvc_status
  pvc_status=$(kubectl get pvc dodo-data -n "${NS}" -o jsonpath='{.status.phase}' 2>/dev/null || echo "Missing")
  if [[ "${pvc_status}" == "Bound" ]]; then
    ok "T09 NFS PVC Bound"
  else
    bad "T09 NFS PVC 未 Bound: ${pvc_status}"
    return
  fi
  local pod
  pod=$(kubectl get pod -n "${NS}" -l app=dodo-nfs -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
  if [[ -z "${pod}" ]]; then
    bad "T10 NFS 读写：找不到 dodo-nfs Pod"
    return
  fi
  kubectl exec -n "${NS}" "${pod}" -- sh -c 'echo "<h1>Dodo NFS OK</h1>" > /usr/share/nginx/html/index.html'
  if kubectl exec -n "${NS}" "${pod}" -- grep -q 'Dodo NFS OK' /usr/share/nginx/html/index.html; then
    ok "T10 NFS 读写成功"
  else
    bad "T10 NFS 读写失败"
  fi
}

check_ingress() {
  if [[ "${SKIP_INGRESS}" == "true" ]]; then
    skip "T11 Ingress 测试（SKIP_INGRESS=true）"
    return
  fi
  if ! kubectl get ingress dodo-ingress -n "${NS}" >/dev/null 2>&1; then
    skip "T11 Ingress 资源未部署"
    return
  fi
  if ! kubectl get svc ingress-nginx-controller -n ingress-nginx >/dev/null 2>&1; then
    skip "T11 ingress-nginx 未安装（install_ingress=false?）"
    return
  fi
  local np ip
  np=$(kubectl get svc ingress-nginx-controller -n ingress-nginx -o jsonpath='{.spec.ports[?(@.name=="http")].nodePort}' 2>/dev/null || true)
  if [[ -z "${np}" ]]; then
    bad "T11 未找到 ingress-nginx NodePort"
    return
  fi
  ip="${INGRESS_NODE_IP:-$(kubectl get nodes -o jsonpath='{range .items[*]}{range .status.addresses[?(@.type=="InternalIP")]}{.address}{"\n"}{end}{end}' | head -1)}"
  if curl -sf -H "Host: ${INGRESS_HOST}" "http://${ip}:${np}/" | head -1 | grep -qiE 'html|<!DOCTYPE'; then
    ok "T11 Ingress HTTP 访问成功 (${ip}:${np})"
  else
    bad "T11 Ingress HTTP 访问失败 (${ip}:${np})，可检查防火墙或 INGRESS_NODE_IP"
  fi
}

check_metrics() {
  if [[ "${SKIP_METRICS}" == "true" ]]; then
    skip "T12 Metrics 测试（SKIP_METRICS=true）"
    return
  fi
  if kubectl top nodes >/dev/null 2>&1; then
    ok "T12 metrics-server 可用（kubectl top nodes）"
  else
    bad "T12 metrics-server 不可用"
  fi
}

check_resilience() {
  kubectl delete pod -n "${NS}" -l app=dodo-web --field-selector=status.phase=Running --wait=false 2>/dev/null || true
  sleep 20
  if kubectl wait --for=condition=available deployment/dodo-web -n "${NS}" --timeout=120s >/dev/null 2>&1; then
    local after
    after=$(kubectl get pods -n "${NS}" -l app=dodo-web --no-headers 2>/dev/null | grep -c Running || true)
    if [[ "${after}" -ge 2 ]]; then
      ok "T13 Pod 自愈：dodo-web 副本恢复 (${after} Running)"
    else
      bad "T13 Pod 自愈失败"
    fi
  else
    bad "T13 dodo-web Deployment 未在超时内恢复"
  fi
}

cleanup() {
  kubectl delete namespace "${NS}" --ignore-not-found=true
  log "已删除 namespace ${NS}"
}

run_verify() {
  log "======== L0 集群基础 ========"
  check_nodes
  check_system_pods

  log "======== L1-L2 渡渡鸟业务 Pod ========"
  check_dodo_pods
  check_scheduling

  log "======== L3 网络 / DNS ========"
  check_service_dns

  log "======== L4 NFS ========"
  check_nfs

  log "======== L5 Ingress ========"
  check_ingress

  log "======== L6 Metrics ========"
  check_metrics

  log "======== L7 自愈 ========"
  check_resilience

  echo ""
  log "======== 汇总: PASS=${PASS} FAIL=${FAIL} SKIP=${SKIP_COUNT} ========"
  if [[ "${FAIL}" -gt 0 ]]; then
    exit 1
  fi
}

main() {
  local mode="${1:-all}"
  case "${mode}" in
    -h|--help) usage ;;
    --prepare-image) prepare_image ;;
    --apply-only)
      need_cmd kubectl
      apply_manifest
      wait_workloads
      ;;
    --verify-only)
      need_cmd kubectl
      run_verify
      ;;
    --cleanup) cleanup ;;
    all|--all|"")
      need_cmd kubectl
      apply_manifest
      wait_workloads
      run_verify
      ;;
    *)
      echo "未知参数: ${mode}" >&2
      usage
      ;;
  esac
}

main "${@:-all}"
