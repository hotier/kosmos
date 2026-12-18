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
  "$ROOT/Sources/MoneyNote/Entries/EntrySubmissionPlan.swift" \
  "$ROOT/Sources/MoneyNote/Entries/EntryValidator.swift" \
  "$ROOT/Sources/MoneyNote/Entries/QuickAddInboxStore.swift" \
  "$ROOT/Sources/MoneyNote/Entries/QuickAddInboxProcessor.swift" \
  "$ROOT/Tests/EntryPipelineHarness/DiagnosticsStub.swift" \
  "$ROOT/Tests/EntryPipelineHarness/Support.swift" \
  "$ROOT/Tests/QuickAddInboxHarness/InboxTestSupport.swift" \
  "$ROOT/Tests/QuickAddInboxHarness/QuickAddInboxSelfTest.swift" \
  "$ROOT/Tests/QuickAddInboxHarness/HarnessMain.swift" \
  -o "$BUILD_DIR/QuickAddInboxHarness"

HOME="$BUILD_DIR/home" \
XDG_DATA_HOME="$BUILD_DIR/data" \
TZ="Asia/Shanghai" \
"$BUILD_DIR/QuickAddInboxHarness"
