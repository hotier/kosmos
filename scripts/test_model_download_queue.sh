#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

swiftc -swift-version 6 -DDEBUG -parse-as-library \
  "$ROOT/Sources/MoneyNote/AI/LocalAI/ModelDownloadQueueState.swift" \
  "$ROOT/Tests/ModelDownloadHarness/ModelDownloadQueueSelfTest.swift" \
  "$ROOT/Tests/ModelDownloadHarness/HarnessMain.swift" \
  -o "$BUILD_DIR/ModelDownloadQueueHarness"

"$BUILD_DIR/ModelDownloadQueueHarness"
