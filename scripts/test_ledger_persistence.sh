#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

swiftc -swift-version 6 -DDEBUG -parse-as-library \
  "$ROOT/Sources/MoneyNote/Models/Models.swift" \
  "$ROOT/Sources/MoneyNote/Models/Settings.swift" \
  "$ROOT/Sources/MoneyNote/Models/SavingsGoal.swift" \
  "$ROOT/Sources/MoneyNote/Models/RecurringRule.swift" \
  "$ROOT/Sources/MoneyNote/Core/LedgerDiskArchive.swift" \
  "$ROOT/Sources/MoneyNote/Core/LedgerDiskPolicy.swift" \
  "$ROOT/Sources/MoneyNote/Store/LedgerSnapshot.swift" \
  "$ROOT/Tests/LedgerPersistenceHarness/LedgerPersistenceSelfTest.swift" \
  "$ROOT/Tests/LedgerPersistenceHarness/HarnessMain.swift" \
  -o "$BUILD_DIR/LedgerPersistenceHarness"

INDIRECT_DIR="$BUILD_DIR/indirect"
mkdir -p "$INDIRECT_DIR"
env -i HOME="$INDIRECT_DIR" XDG_DATA_HOME="$BUILD_DIR/data" TZ="Asia/Shanghai" \
  "$BUILD_DIR/LedgerPersistenceHarness"
