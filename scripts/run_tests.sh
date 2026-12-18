#!/usr/bin/env bash
#
# MoneyNote — 运行全部纯 Foundation 自测脚本（macOS / Linux / WSL 通用）
#
# 用法：
#   bash scripts/run_tests.sh
#
# 注意：scripts/test_entry_runtime.sh 需要显式传入测试目录，不在此脚本中运行。
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

echo "=== 环境 ==="
swift --version 2>&1 | head -n 1 || true

PASS_COUNT=0
FAIL_COUNT=0
FAILED_LIST=""

for script in "$ROOT"/scripts/test_*.sh; do
  [ -f "$script" ] || continue
  name="${script##*/}"

  # 需要额外目录参数，手动单独运行
  if [ "$name" = "test_entry_runtime.sh" ]; then
    echo "=== 跳过 ${name}（需要显式传入测试目录）==="
    continue
  fi

  echo ""
  echo "=== 运行 $name ==="
  if bash "$script"; then
    PASS_COUNT=$((PASS_COUNT + 1))
    echo "--- PASS: $name ---"
  else
    status=$?
    FAIL_COUNT=$((FAIL_COUNT + 1))
    FAILED_LIST="$FAILED_LIST\n  - $name (exit $status)"
    echo "--- FAIL: $name (exit $status) ---" >&2
  fi
done

echo ""
echo "=== 测试汇总 ==="
echo "通过: ${PASS_COUNT}，失败: ${FAIL_COUNT}"
if [ "$FAIL_COUNT" -ne 0 ]; then
  printf '失败列表:%b\n' "$FAILED_LIST" >&2
  exit 1
fi
