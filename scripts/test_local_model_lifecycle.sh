#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

swiftc -swift-version 6 -DDEBUG -parse-as-library \
  "$ROOT/Sources/MoneyNote/Models/Settings.swift" \
  "$ROOT/Sources/MoneyNote/AI/LocalAI/ModelCatalog.swift" \
  "$ROOT/Sources/MoneyNote/AI/LocalAI/LocalModelLifecyclePolicy.swift" \
  "$ROOT/Tests/LocalModelHarness/LocalModelSelfTest.swift" \
  "$ROOT/Tests/LocalModelHarness/HarnessMain.swift" \
  -o "$BUILD_DIR/LocalModelHarness"

TMPDIR="$BUILD_DIR/tmp" \
"$BUILD_DIR/LocalModelHarness"
