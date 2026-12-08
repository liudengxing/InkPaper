#!/usr/bin/env bash
# 一键安装本仓库的 git hooks（目前只有 pre-commit 格式门禁）。
# 用法：scripts/install-hooks.sh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

git config core.hooksPath .githooks
# 确保 hook 可执行（Windows 上 git 用 sh 执行，权限位可能丢失）
chmod +x .githooks/pre-commit 2>/dev/null || true

echo "✔ 已启用 git hooks：core.hooksPath=.githooks"
echo "  提交前会自动检查 Dart 文件格式（等同 CI 的 dart format 门禁）。"
echo "  如要跳过某次：git commit --no-verify"
