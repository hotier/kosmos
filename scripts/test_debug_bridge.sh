#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

swiftc -swift-version 6 -DDEBUG -parse-as-library \
  "$ROOT/Sources/MoneyNote/DebugBridge/DebugBridgeHTTPTypes.swift" \
  "$ROOT/Sources/MoneyNote/DebugBridge/DebugBridgeAuthPage.swift" \
  "$ROOT/Sources/MoneyNote/DebugBridge/DebugBridgeServer.swift" \
  "$ROOT/Tests/DebugBridgeHarness/DebugBridgeSelfTest.swift" \
  "$ROOT/Tests/DebugBridgeHarness/HarnessMain.swift" \
  -o "$BUILD_DIR/DebugBridgeHarness"

"$BUILD_DIR/DebugBridgeHarness"
