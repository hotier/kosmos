#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

swiftc -swift-version 6 -DDEBUG -parse-as-library \
  "$ROOT/Sources/MoneyNote/Models/Models.swift" \
  "$ROOT/Sources/MoneyNote/Core/LedgerFormatting.swift" \
  "$ROOT/Sources/MoneyNote/Core/StatsTrendAxis.swift" \
  "$ROOT/Sources/MoneyNote/Ledger/LedgerQueries.swift" \
  "$ROOT/Tests/LedgerStatsHarness/LedgerStatsSelfTest.swift" \
  "$ROOT/Tests/LedgerStatsHarness/HarnessMain.swift" \
  -o "$BUILD_DIR/LedgerStatsHarness"

HOME="$BUILD_DIR/home" \
TZ="Asia/Shanghai" \
"$BUILD_DIR/LedgerStatsHarness"
