#!/usr/bin/env bash
#
# MoneyNote — WSL 构建入口（兼容旧用法）
#
# 实际构建逻辑在 scripts/build_ios.sh（macOS / WSL 共用），本脚本只负责：
#   1. 把 swiftly 管理的 Swift 工具链加入 PATH
#   2. 未显式配置代理时，如果本机 7890 端口有代理则自动启用
#   3. 调用通用构建脚本
#
# 用法（在 WSL 内）：
#   bash scripts/build_wsl.sh
#
# 用法（在 Windows 侧调用）：
#   wsl.exe -d Ubuntu-26.04 -- bash /mnt/d/my-project/MoneyNote/scripts/build_wsl.sh
#
set -euo pipefail

# Swift 工具链由 swiftly 管理
export PATH="$HOME/.local/share/swiftly/bin:$PATH"

# 兼容本机代理环境：仅在未设置代理且本机 7890 端口可连接时启用
if [ -z "${http_proxy:-}" ] && [ -z "${https_proxy:-}" ]; then
  if (exec 3<>/dev/tcp/127.0.0.1/7890) 2>/dev/null; then
    export http_proxy="http://127.0.0.1:7890"
    export https_proxy="http://127.0.0.1:7890"
  fi
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec bash "$SCRIPT_DIR/build_ios.sh" "$@"
