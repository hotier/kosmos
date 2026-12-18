#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

swiftc -swift-version 6 -DDEBUG -parse-as-library \
  "$ROOT/Sources/MoneyNote/Assistant/Core/AgentConfirmation.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Core/AgentDateResolver.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Core/AgentTask.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Core/ToolSideEffect.swift" \
  "$ROOT/Sources/MoneyNote/Assistant/Persistence/LegacyAgentMessage.swift" \
  "$ROOT/Tests/AssistantCompatibilityHarness/LegacyCompatibilitySelfTest.swift" \
  "$ROOT/Tests/AssistantCompatibilityHarness/HarnessMain.swift" \
  -o "$BUILD_DIR/AssistantCompatibilityHarness"

HOME="$BUILD_DIR/home" \
TZ="Asia/Shanghai" \
"$BUILD_DIR/AssistantCompatibilityHarness"

RETIRED_DIR="$ROOT/Sources/MoneyNote/AI/Agent"
if [[ -d "$RETIRED_DIR" ]] && find "$RETIRED_DIR" -type f -print -quit | grep -q .; then
  echo "Retired Agent layer still contains source files: $RETIRED_DIR" >&2
  exit 1
fi

FORBIDDEN='\b(AgentRuntime|AgentToolRegistry|LedgerTools|FoundationModelAdapter|LocalModelAdapter|AgentModelAdapter|ModelFamily|LoopDetector|ResultValidator|TaskPlanner|AgentEvent|AgentEventBus|AgentTool|AgentToolDefinition|AgentToolSafety|AgentToolInvocation|ToolResult|NoArguments|RuntimeLimits|AgentModelTurn|WorkingMemory|EpisodicMemory|AgentPlan)\b'
if grep -R -n -E --include='*.swift' "$FORBIDDEN" "$ROOT/Sources/MoneyNote" "$ROOT/Tests"; then
  echo "Retired Agent write-tool or runtime symbol is still referenced." >&2
  exit 1
fi

echo "Assistant legacy compatibility and retirement checks passed."
