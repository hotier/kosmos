#!/usr/bin/env bash
#
# MoneyNote — iOS 构建与打包脚本（macOS / WSL 通用）
#
# 依赖：
#   - xtool（macOS: brew install xtool-org/tap/xtool；WSL: 见 README）
#   - Xcode + iOS SDK（macOS）或已安装 Darwin SDK（WSL/Linux）
#   - plutil、zip
#
# 用法：
#   bash scripts/build_ios.sh
#   MONEYNOTE_CONFIGURATION=release bash scripts/build_ios.sh
#
# 产物：
#   xtool/MoneyNote.app
#   xtool/MoneyNote.ipa
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

CONFIGURATION="${MONEYNOTE_CONFIGURATION:-debug}"
case "$CONFIGURATION" in
  debug)
    CONFIG_CAP="Debug"
    ;;
  release)
    CONFIG_CAP="Release"
    ;;
  *)
    echo "错误：MONEYNOTE_CONFIGURATION 仅支持 debug 或 release（当前：${CONFIGURATION}）" >&2
    exit 2
    ;;
esac

for tool in xtool plutil zip; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "错误：未找到 ${tool}，请先安装构建依赖（见 README「构建环境」）。" >&2
    exit 1
  fi
done

echo "=== 环境 ==="
xtool --version 2>&1 | head -n 1 || true
if command -v swift >/dev/null 2>&1; then
  swift --version 2>&1 | head -n 1 || true
fi
echo "构建配置：$CONFIGURATION"

echo "=== 编译（xtool dev build，生成 xtool/MoneyNote.app）==="
if [ "$CONFIGURATION" = "release" ]; then
  xtool dev build -c release
else
  xtool dev build
fi

APP_DIR="xtool/MoneyNote.app"
if [ ! -d "$APP_DIR" ]; then
  echo "错误：未找到构建产物 $APP_DIR" >&2
  exit 1
fi

echo "=== 嵌入动态 llama.framework（SwiftPM binaryTarget 产物）==="
FW_SRC="${MONEYNOTE_LLAMA_FRAMEWORK:-}"
if [ -z "$FW_SRC" ]; then
  for candidate in \
    ".build/out/Products/${CONFIG_CAP}-iphoneos/llama.framework" \
    ".build/Products/${CONFIG_CAP}-iphoneos/llama.framework" \
    ".build/${CONFIGURATION}-iphoneos/llama.framework"; do
    if [ -d "$candidate" ]; then
      FW_SRC="$candidate"
      break
    fi
  done
fi
if [ -z "$FW_SRC" ]; then
  FW_SRC="$(find .build -type d -name llama.framework -path '*iphoneos*' -print 2>/dev/null | head -n 1 || true)"
fi
if [ -z "$FW_SRC" ] || [ ! -d "$FW_SRC" ]; then
  echo "错误：未找到 llama.framework（请确认 SwiftPM 已拉取 binaryTarget，且 xtool dev build 已成功）" >&2
  exit 1
fi

mkdir -p "$APP_DIR/Frameworks"
rm -rf "$APP_DIR/Frameworks/llama.framework"
cp -R "$FW_SRC" "$APP_DIR/Frameworks/"
if [ ! -f "$APP_DIR/Frameworks/llama.framework/llama" ]; then
  echo "错误：嵌入 llama.framework 后未找到二进制文件" >&2
  exit 1
fi
echo "已嵌入 llama.framework（来源：${FW_SRC}）"

echo "=== 注入 Info.plist 权限（相机/相册/定位）==="
PLIST="$APP_DIR/Info.plist"
if [ ! -f "$PLIST" ]; then
  echo "错误：未找到 $PLIST" >&2
  exit 1
fi

inject_plist_string() {
  key="$1"
  value="$2"
  if ! plutil -replace "$key" -string "$value" "$PLIST" 2>/dev/null; then
    plutil -insert "$key" -string "$value" "$PLIST"
  fi
}

inject_plist_string NSCameraUsageDescription "用于拍摄消费小票/账单照片，在设备端离线识别记账。"
inject_plist_string NSPhotoLibraryUsageDescription "用于从相册选择消费截图，在设备端离线识别记账。"
inject_plist_string NSLocationWhenInUseUsageDescription "用于在记账时读取当前位置作为「记录地点」。"
echo "权限注入完成"

echo "=== 打包 ipa ==="
cd xtool
rm -rf Payload MoneyNote.ipa
mkdir -p Payload
cp -R MoneyNote.app Payload/
zip -qry MoneyNote.ipa Payload
rm -rf Payload

echo "=== 完成 ==="
ls -lh MoneyNote.app/MoneyNote MoneyNote.ipa
