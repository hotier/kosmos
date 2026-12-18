#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

swiftc -swift-version 6 -DDEBUG -parse-as-library \
  "$ROOT/Sources/MoneyNote/AI/VisionRecognitionProgress.swift" \
  "$ROOT/Sources/MoneyNote/DebugBridge/DebugAITrace.swift" \
  "$ROOT/Tests/DebugAITraceHarness/DebugAITraceSelfTest.swift" \
  -o "$BUILD_DIR/DebugAITraceSelfTest"

"$BUILD_DIR/DebugAITraceSelfTest"
