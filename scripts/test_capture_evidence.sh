#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

swiftc -swift-version 6 -DDEBUG -parse-as-library \
  "$ROOT/Sources/MoneyNote/Models/Models.swift" \
  "$ROOT/Sources/MoneyNote/Models/CategoryGuesser.swift" \
  "$ROOT/Sources/MoneyNote/Models/BillInfo.swift" \
  "$ROOT/Sources/MoneyNote/AI/LocalAI/ModelOutputStream.swift" \
  "$ROOT/Sources/MoneyNote/AI/BillOutputParser.swift" \
  "$ROOT/Sources/MoneyNote/AI/BillFieldCatalog.swift" \
  "$ROOT/Sources/MoneyNote/AI/ImageBillNormalizer.swift" \
  "$ROOT/Sources/MoneyNote/Core/LedgerFormatting.swift" \
  "$ROOT/Sources/MoneyNote/Ledger/LedgerEntityResolver.swift" \
  "$ROOT/Sources/MoneyNote/Entries/EntryDate.swift" \
  "$ROOT/Sources/MoneyNote/Entries/EntryDomainTypes.swift" \
  "$ROOT/Sources/MoneyNote/Entries/EntryValidator.swift" \
  "$ROOT/Sources/MoneyNote/Entries/DraftComposer.swift" \
  "$ROOT/Sources/MoneyNote/Entries/CaptureEvidenceReview.swift" \
  "$ROOT/Tests/EvidenceHarness/EvidenceSelfTest.swift" \
  "$ROOT/Tests/EvidenceHarness/HarnessMain.swift" \
  -o "$BUILD_DIR/EvidenceHarness"

HOME="$BUILD_DIR/home" \
XDG_DATA_HOME="$BUILD_DIR/data" \
TZ="Asia/Shanghai" \
"$BUILD_DIR/EvidenceHarness"
