#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

swiftc -swift-version 6 -DDEBUG -parse-as-library \
  "$ROOT/Sources/MoneyNote/Core/DiagnosticReportBuilder.swift" \
  "$ROOT/Sources/MoneyNote/Core/DiagnosticJournalMetadataReader.swift" \
  "$ROOT/Tests/DiagnosticReportHarness/DiagnosticReportSelfTest.swift" \
  "$ROOT/Tests/DiagnosticReportHarness/HarnessMain.swift" \
  -o "$BUILD_DIR/DiagnosticReportHarness"

HOME="$BUILD_DIR/home" \
XDG_DATA_HOME="$BUILD_DIR/data" \
TZ="Asia/Shanghai" \
"$BUILD_DIR/DiagnosticReportHarness"
