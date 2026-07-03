#!/usr/bin/env bash
# 在控制机（部署机）生成 Ansible 用的 SSH 密钥，并分发到 inventory 各节点
# 用法（在项目根目录，如 /export/k8s）：
#   bash tools/setup_control_ssh.sh
#   bash tools/setup_control_ssh.sh --generate-only   # 只生成 id_rsa，不分发
#
# 前置：yum install -y sshpass；hosts 中已配置 ansible_ssh_user / ansible_ssh_pass

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

GENERATE_ONLY=false
[[ "${1:-}" == "--generate-only" ]] && GENERATE_ONLY=true

KEY="$ROOT/id_rsa"
PUB="$ROOT/id_rsa.pub"

if [[ ! -f hosts ]]; then
  echo "ERROR: 未找到 $ROOT/hosts，请先 cp hosts_single hosts 并编辑 IP/密码"
  exit 1
fi

if ! command -v ssh-keygen &>/dev/null; then
  echo "ERROR: 未找到 ssh-keygen"
  exit 1
fi

if [[ ! -f "$KEY" ]]; then
  echo "==> 生成 SSH 密钥对: $KEY"
  ssh-keygen -t rsa -b 4096 -f "$KEY" -N "" -C "ansible-control@$(hostname -f 2>/dev/null || hostname)"
  chmod 600 "$KEY"
  chmod 644 "$PUB"
  echo "    公钥: $PUB"
else
  echo "==> 已存在 $KEY，跳过生成"
fi

if $GENERATE_ONLY; then
  echo "完成（仅生成密钥）。分发公钥请执行: bash tools/setup_control_ssh.sh"
  exit 0
fi

if ! command -v sshpass &>/dev/null; then
  echo "ERROR: 未安装 sshpass，无法自动分发公钥"
  echo "  yum install -y sshpass"
  echo "或手动: ssh-copy-id -i $PUB root@<节点IP>"
  exit 1
fi

echo "==> 从 hosts 读取节点并分发公钥（首次需密码，来自 ansible_ssh_pass）"

# 解析 [all_hosts] 段中的 IP 与密码（简单 inventory 格式）
in_all_hosts=false
ok=0
fail=0

while IFS= read -r line || [[ -n "$line" ]]; do
  line="${line%%#*}"
  line="$(echo "$line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  [[ -z "$line" ]] && continue

  if [[ "$line" =~ ^\[all_hosts\] ]]; then
    in_all_hosts=true
    continue
  fi
  if [[ "$line" =~ ^\[ ]]; then
    in_all_hosts=false
    continue
  fi
  $in_all_hosts || continue

  ip="$(echo "$line" | awk '{print $1}')"
  [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue

  pass="$(echo "$line" | sed -n 's/.*ansible_ssh_pass="\([^"]*\)".*/\1/p')"
  if [[ -z "$pass" ]]; then
    pass="$(echo "$line" | sed -n "s/.*ansible_ssh_pass='\([^']*\)'.*/\1/p")"
  fi
  if [[ -z "$pass" ]]; then
    echo "WARN: $ip 未找到 ansible_ssh_pass，跳过"
    ((fail++)) || true
    continue
  fi

  echo "---- $ip"
  if sshpass -p "$pass" ssh-copy-id -i "$PUB" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
      "root@${ip}" 2>/dev/null; then
    ((ok++)) || true
  else
    echo "FAIL: 无法向 $ip 写入公钥，请检查密码与 root SSH 是否允许"
    ((fail++)) || true
  fi
done < hosts

echo ""
echo "==> 分发完成: 成功 $ok，失败 $fail"
echo "==> 测试: ansible all -m ping --ask-vault-pass"

if [[ $fail -gt 0 ]]; then
  exit 1
fi
