#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

swiftc -swift-version 6 -DDEBUG -parse-as-library \
  "$ROOT/Sources/MoneyNote/Models/Settings.swift" \
  "$ROOT/Sources/MoneyNote/AI/CloudChatStreamDecoder.swift" \
  "$ROOT/Tests/CloudChatHarness/CloudChatSelfTest.swift" \
  "$ROOT/Tests/CloudChatHarness/HarnessMain.swift" \
  -o "$BUILD_DIR/CloudChatHarness"

"$BUILD_DIR/CloudChatHarness"
