#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

swiftc -swift-version 6 -DDEBUG -parse-as-library \
  "$ROOT/Sources/MoneyNote/Models/Models.swift" \
  "$ROOT/Sources/MoneyNote/Core/LedgerFormatting.swift" \
  "$ROOT/Sources/MoneyNote/Ledger/LedgerEntityResolver.swift" \
  "$ROOT/Sources/MoneyNote/AI/VisionRecognitionProgress.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Contracts/AssistantIntent.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Core/AgentDateResolver.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Core/AssistantConversationTurn.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Core/AssistantChineseNumberParser.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Core/AssistantDatePhraseParser.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Core/AssistantPromptSanitizer.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Core/AssistantProcessPresentation.swift" \
  "$ROOT/Sources/MoneyNote/AI/LocalAI/ModelOutputStream.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Understanding/AssistantAnswerOutputSanitizer.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Understanding/AssistantAnswerStreamAccumulator.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Core/AssistantRequestRouter.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Core/AssistantAutoPostGuard.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Understanding/AssistantRuleIntentParser.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Understanding/AssistantPromptBuilder.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Understanding/AssistantIntentGrammar.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Understanding/AssistantIntentParser.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Understanding/AssistantIntentValidator.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Tools/AssistantToolCatalog.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Tools/AssistantToolProtocol.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Understanding/AssistantToolPromptBuilder.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Orchestration/AssistantQueryContext.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Orchestration/AssistantContextResolver.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Orchestration/AssistantAgentState.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Orchestration/AssistantSynthesisEnricher.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Understanding/AssistantAnswerConsistencyGuard.swift" \
  "$ROOT/Tests/AssistantV2Harness/AssistantV2SelfTest.swift" \
  "$ROOT/Tests/AssistantV2Harness/HarnessMain.swift" \
  -o "$BUILD_DIR/AssistantV2Harness"

HOME="$BUILD_DIR/home" \
TZ="Asia/Shanghai" \
"$BUILD_DIR/AssistantV2Harness"
