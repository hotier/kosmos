#!/usr/bin/env bash
#
# MoneyNote — WSL 构建脚本
#
# 用法（在 Windows 侧调用）：
#   wsl.exe -d Ubuntu-26.04 -- env -i HOME=/home/moros \
#     PATH=/home/moros/.local/share/swiftly/bin:/usr/local/bin:/usr/bin:/bin \
#     http_proxy=http://127.0.0.1:7890 https_proxy=http://127.0.0.1:7890 \
#     bash /mnt/d/my-project/MoneyNote/scripts/build_wsl.sh
#
# 或在 WSL 内直接：
#   bash /mnt/d/my-project/MoneyNote/scripts/build_wsl.sh
#
set -euo pipefail

# Swift 工具链由 swiftly 管理
export PATH="$HOME/.local/share/swiftly/bin:$PATH"

# 代理（xtool 首次需要联网下载 Darwin SDK；已缓存可去掉）
export http_proxy="${http_proxy:-http://127.0.0.1:7890}"
export https_proxy="${https_proxy:-http://127.0.0.1:7890}"

PROJECT_DIR="/mnt/d/my-project/MoneyNote"
cd "$PROJECT_DIR"

echo "=== 环境 ==="
swift --version | head -1
xtool --version | head -1

echo "=== 编译（xtool dev build，生成 xtool/MoneyNote.app）==="
xtool dev build

echo "=== 嵌入动态 llama.framework（SwiftPM binaryTarget 产物）==="
FW_SRC="$PROJECT_DIR/.build/out/Products/Debug-iphoneos/llama.framework"
if [ -d "$FW_SRC" ]; then
  mkdir -p xtool/MoneyNote.app/Frameworks
  rm -rf xtool/MoneyNote.app/Frameworks/llama.framework
  cp -R "$FW_SRC" xtool/MoneyNote.app/Frameworks/
  echo "已嵌入 llama.framework"
else
  echo "警告：未找到 $FW_SRC（首次构建先跑一次让 SwiftPM 拉取）"
fi

echo "=== 注入 Info.plist 权限（相机/相册）==="
PLIST="xtool/MoneyNote.app/Info.plist"
if [ -f "$PLIST" ]; then
  plutil -replace NSCameraUsageDescription -string "用于拍摄消费小票/账单照片，在设备端离线识别记账。" "$PLIST" 2>/dev/null \
    || plutil -insert NSCameraUsageDescription -string "用于拍摄消费小票/账单照片，在设备端离线识别记账。" "$PLIST"
  plutil -replace NSPhotoLibraryUsageDescription -string "用于从相册选择消费截图，在设备端离线识别记账。" "$PLIST" 2>/dev/null \
    || plutil -insert NSPhotoLibraryUsageDescription -string "用于从相册选择消费截图，在设备端离线识别记账。" "$PLIST"
  plutil -replace NSLocationWhenInUseUsageDescription -string "用于在记账时读取当前位置作为「记录地点」。" "$PLIST" 2>/dev/null \
    || plutil -insert NSLocationWhenInUseUsageDescription -string "用于在记账时读取当前位置作为「记录地点」。" "$PLIST"
  echo "权限注入完成"
else
  echo "警告：未找到 $PLIST"
fi

echo "=== 打包 ipa ==="
cd xtool
rm -rf Payload MoneyNote.ipa
mkdir -p Payload
cp -r MoneyNote.app Payload/
zip -qry MoneyNote.ipa Payload
rm -rf Payload

echo "=== 完成 ==="
ls -lh MoneyNote.app/MoneyNote MoneyNote.ipa
