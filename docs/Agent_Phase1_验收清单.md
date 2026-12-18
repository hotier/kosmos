# Agent 重构 Phase 1 验收清单

> 状态说明（2026-12-16 更新）：本文是旧 `AgentRuntime + LedgerTools` 阶段的历史验收记录，
> 已被 AssistantV2 + Entry Pipeline 架构取代。旧 Runtime、工具注册表、自由写入工具和
> Foundation 工具适配器均已移除；当前验收请以 `MoneyNote_后续待办路线图.md` 与
> `MoneyNote_AI记账链路改造_EntryPipeline.md` 为准。

> 2026-12-16。对应审查报告的「第一轮重构的验收目标」。
> 编译：`Build complete! (34.05 secs)` → `xtool/MoneyNote.ipa`。

## 验收任务（审查报告给的那条）

用户问：

> 帮我分析本月支出，找出前三个消费类别，并与上个月比较。如果餐饮超过 1000 元，告诉我超出了多少。

预期执行过程（现在由 AgentRuntime 走 AgentEventBus 记录，UI 的「过程」折叠块可以看到）：

1. 模型理解任务 →（systemPrompt 里带 TaskPlanner 的拆步提示）
2. `query_summary` 本月支出 → `toolResult`
3. `query_categories` 本月分类排行 → `toolResult`
4. `query_categories` 上月分类排行 → `toolResult`
5. 模型分析（识别「餐饮」、跟 1000 比）
6. 最终回答（自然语言）

通过标准：**不依赖云端，连续多个工具，金额来自真实账本**。

## 手动验收步骤（装 14:2x 的 ipa）

1. 打开 首页 → 底部输入条 → 记账查账面板
2. 输入上面那句
3. 看「过程 · N 步」折叠块：应依次出现
   `toolCall query_summary(...)` → `toolResult …` → `toolCall query_categories(...)` → … → `assistantMessage` → `completed`
4. 答完 `stepsExpanded` 自动收；可点开重看
5. 把同一句分别用 **Qwen3-1.7B**（ModelCatalog 里新增，ModelScope/HF 下载）与 **MiniCPM-V 4.7** 跑，记录：
   - 成功率 / 调用次数 / 推理耗时（diagLog 里有）/ 内存

## 本轮新增可验的机制

| 机制 | 怎么看 |
|---|---|
| RuntimeLimits | 单次任务 maxSteps 12 / maxToolCalls 24 / maxRetriesPerTool 2 / maxConsecutiveErrors 4 / maxRepeatedToolCalls 2 |
| LoopDetector | 模型反复调同一个 (name,args) → 立即 `.failed("检测到重复调用（loop）")` |
| 幂等 | 同 task 内同 (name,args) 已成功 → 不重复执行，回「同一调用已执行过」 |
| destructive 二次确认 | 删账要连续点两次确认 |
| 取消 | isSending 时输入条右边有红色「停止」按钮 → `chat.cancelRequested = true` |
| checkpoint | 每轮结束 `agent_checkpoint` 写一条；`agent.sqlite` 在 Application Support/MoneyNote/ |
| resume | 失败后出现「继续上次任务」条 → 从 checkpoint 接着跑（同 task id） |
| TaskPlanner | systemPrompt 里「任务建议分步做（供参考）」 |
| ResultValidator | 没工具数据就报数字 / 回答像 tool JSON → 打回重试 |
| Episodic memory | systemPrompt 里「以前问过的问题」段（最多 3 条） |

## 数据库（独立，不动 moneynote.json）

`Application Support/MoneyNote/agent.sqlite`：
- `agent_task` — id / question / status / createdAt / finishedAt / stepsUsed / toolCalls / answer / failureReason
- `agent_checkpoint` — id / taskId / step / messages(JSON) / createdAt
- `agent_episode` — id / taskId / question / answer / createdAt

## 还没做（下一步可选）

- TaskPlanner 还是启发式（按句读/连接词切分）；没做模型驱动的规划
- resume 只做「同 task 重新调用」；没有「中途自动续跑」
- 无 Xcode Test Target（SwiftPM/xtool 工程）→ 逻辑校验靠真机
