#!/usr/bin/env bash
#
# MoneyNote — Xcode 构建与打包脚本（macOS / GitHub Actions）
#
# 依赖：Xcode 26+（含 iOS 26 SDK）、xcodebuild、plutil、zip
#
# 用法：
#   bash scripts/build_xcode.sh
#   MONEYNOTE_CONFIGURATION=release bash scripts/build_xcode.sh
#
# 产物：
#   xtool/MoneyNote.app
#   xtool/MoneyNote.ipa
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

CONFIG_INPUT="${MONEYNOTE_CONFIGURATION:-debug}"
case "$CONFIG_INPUT" in
  debug|Debug)
    CONFIGURATION="Debug"
    ;;
  release|Release)
    CONFIGURATION="Release"
    ;;
  *)
    echo "错误：MONEYNOTE_CONFIGURATION 仅支持 debug 或 release（当前：${CONFIG_INPUT}）" >&2
    exit 2
    ;;
esac

for tool in xcodebuild plutil zip; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "错误：未找到 ${tool}，请在装有 Xcode 的 macOS 上运行。" >&2
    exit 1
  fi
done

PROJECT="$ROOT/MoneyNote.xcodeproj"
if [ ! -d "$PROJECT" ]; then
  echo "错误：未找到 Xcode 工程 ${PROJECT}" >&2
  exit 1
fi

DERIVED_DATA="${MONEYNOTE_DERIVED_DATA:-$ROOT/DerivedData}"

echo "=== 环境 ==="
xcodebuild -version | head -n 2
swift --version 2>&1 | head -n 1 || true
echo "构建配置：${CONFIGURATION}"

echo "=== 编译（xcodebuild，未签名）==="
xcodebuild \
  -project "$PROJECT" \
  -scheme MoneyNote \
  -configuration "$CONFIGURATION" \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

APP_BUILT="$DERIVED_DATA/Build/Products/${CONFIGURATION}-iphoneos/MoneyNote.app"
if [ ! -d "$APP_BUILT" ]; then
  echo "错误：未找到 Xcode 构建产物 ${APP_BUILT}" >&2
  exit 1
fi

echo "=== 整理产物到 xtool/（未签名 app 与 ipa）==="
mkdir -p xtool
APP_DIR="$ROOT/xtool/MoneyNote.app"
rm -rf "$APP_DIR"
cp -R "$APP_BUILT" "$APP_DIR"

# 确保动态 llama.framework 位于 app/Frameworks（否则真机 dyld 找不到 @rpath/llama.framework/llama）
if [ ! -f "$APP_DIR/Frameworks/llama.framework/llama" ]; then
  FW_SRC=""
  for candidate in \
    "$DERIVED_DATA/Build/Products/${CONFIGURATION}-iphoneos/llama.framework" \
    "$DERIVED_DATA/Build/Products/llama.framework"; do
    if [ -d "$candidate" ]; then
      FW_SRC="$candidate"
      break
    fi
  done
  if [ -z "$FW_SRC" ]; then
    FW_SRC="$(find "$DERIVED_DATA" -type d -name llama.framework \( -path '*iphoneos*' -o -path '*ios-arm64*' \) -print 2>/dev/null | head -n 1 || true)"
  fi
  if [ -z "$FW_SRC" ] || [ ! -d "$FW_SRC" ]; then
    echo "错误：未找到 llama.framework（请确认 SwiftPM 已拉取 binaryTarget 并完成链接）" >&2
    exit 1
  fi
  mkdir -p "$APP_DIR/Frameworks"
  rm -rf "$APP_DIR/Frameworks/llama.framework"
  cp -R "$FW_SRC" "$APP_DIR/Frameworks/"
  echo "已补充嵌入 llama.framework（来源：${FW_SRC}）"
fi

if [ ! -f "$APP_DIR/Frameworks/llama.framework/llama" ]; then
  echo "错误：app 内缺少 llama.framework 二进制" >&2
  exit 1
fi

echo "=== 校验 Info.plist 权限描述 ==="
PLIST="$APP_DIR/Info.plist"
if [ ! -f "$PLIST" ]; then
  echo "错误：未找到 ${PLIST}" >&2
  exit 1
fi
for key in NSCameraUsageDescription NSPhotoLibraryUsageDescription NSLocationWhenInUseUsageDescription; do
  value="$(plutil -extract "$key" raw "$PLIST" 2>/dev/null || true)"
  if [ -z "$value" ]; then
    echo "错误：Info.plist 缺少 ${key}" >&2
    exit 1
  fi
done
echo "Info.plist 权限描述校验通过"

echo "=== 打包 ipa ==="
cd xtool
rm -rf Payload MoneyNote.ipa
mkdir -p Payload
cp -R MoneyNote.app Payload/
zip -qry MoneyNote.ipa Payload
rm -rf Payload

echo "=== 完成 ==="
ls -lh MoneyNote.app/MoneyNote MoneyNote.ipa
