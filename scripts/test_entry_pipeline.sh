#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

swiftc -swift-version 6 -DDEBUG -parse-as-library \
  "$ROOT/Sources/MoneyNote/Models/Models.swift" \
  "$ROOT/Sources/MoneyNote/Core/CrossProcessFileLock.swift" \
  "$ROOT/Sources/MoneyNote/Core/LedgerFormatting.swift" \
  "$ROOT/Sources/MoneyNote/Ledger/LedgerEntityResolver.swift" \
  "$ROOT/Sources/MoneyNote/Entries/AutoPostPolicy.swift" \
  "$ROOT/Sources/MoneyNote/Entries/DraftComposer.swift" \
  "$ROOT/Sources/MoneyNote/Entries/EntryCommitter.swift" \
  "$ROOT/Sources/MoneyNote/Entries/EntryCoordinator.swift" \
  "$ROOT/Sources/MoneyNote/Entries/EntryDate.swift" \
  "$ROOT/Sources/MoneyNote/Entries/EntryDomainTypes.swift" \
  "$ROOT/Sources/MoneyNote/Entries/EntryJournalStore.swift" \
  "$ROOT/Tests/EntryPipelineHarness/EntryPipelineSelfTest.swift" \
  "$ROOT/Sources/MoneyNote/Entries/EntrySubmissionPlan.swift" \
  "$ROOT/Sources/MoneyNote/Entries/EntryValidator.swift" \
  "$ROOT/Tests/EntryPipelineHarness/DiagnosticsStub.swift" \
  "$ROOT/Tests/EntryPipelineHarness/Support.swift" \
  "$ROOT/Tests/EntryPipelineHarness/PersistenceSelfTest.swift" \
  "$ROOT/Tests/EntryPipelineHarness/HarnessMain.swift" \
  -o "$BUILD_DIR/EntryPipelineHarness"

HOME="$BUILD_DIR/home" \
XDG_DATA_HOME="$BUILD_DIR/data" \
TZ="Asia/Shanghai" \
"$BUILD_DIR/EntryPipelineHarness"
