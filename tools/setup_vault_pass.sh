#!/usr/bin/env bash
# 生成 Ansible Vault 密码文件（可选，避免每次 --ask-vault-pass）
# 用法：
#   bash tools/setup_vault_pass.sh
#   bash tools/setup_vault_pass.sh '你的Vault密码'
#
# 生成后 playbook 可加：--vault-password-file .vault_pass
# 或取消 ansible.cfg 中 vault_password_file 注释

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/.vault_pass"

if [[ -n "${1:-}" ]]; then
  printf '%s' "$1" > "$OUT"
else
  echo "请输入 Vault 密码（与 ansible-vault encrypt 时一致，不回显）:"
  read -rs vault_pw
  echo
  echo "请再输入一次确认:"
  read -rs vault_pw2
  echo
  if [[ "$vault_pw" != "$vault_pw2" ]]; then
    echo "ERROR: 两次输入不一致"
    exit 1
  fi
  printf '%s' "$vault_pw" > "$OUT"
fi

chmod 600 "$OUT"
echo "已写入 $OUT（权限 600）"
echo "示例: ansible-playbook playbook/preflight.yml --vault-password-file .vault_pass"
echo "注意: .vault_pass 勿提交 Git（已在 .gitignore）"
