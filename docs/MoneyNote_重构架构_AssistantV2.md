# MoneyNote 重构架构（Assistant V2 落地版）

> 目标：保留现有 SwiftUI 功能与数据格式，把账本规则、AI 理解、执行和副作用分开；小模型只通过类型化账本工具契约做有界规划，所有校验、查询口径、写入确认与事实合成由宿主代码掌握。

## 1. 总体分层

```text
SwiftUI Views
  └─ AssistantSheetView / 其它现有页面
       ├─ AssistantChatModel（会话状态、确认 continuation）
       └─ Store（@Observable，唯一账本事实源与兼容门面）
            ├─ LedgerQueries（纯 Foundation 查询）
            ├─ LedgerEntityResolver / transaction matcher（纯规则）
            └─ 持久化 / 通知 / 模型生命周期（副作用边界）

Assistant
  ├─ Core：请求路由、会话窗口、Prompt 文本边界、模型候选路由
  ├─ Contracts：版本化 Intent DTO
  ├─ Understanding：规则快速路径、工具调用 Prompt/模型客户端、通用回答与事实后分析、安全解析、强校验
  ├─ Tools：类型化工具目录、工具调用 GBNF 语法与解析器
  ├─ Execution：固定能力执行器、共享查询口径、事实构建器、目标匹配
  └─ Orchestration：Pipeline 有界工具循环、Agent 状态、结构化查询上下文与最小指代继承
```

### 当前原则

- `Store` 继续作为 SwiftUI 唯一可观察状态源，不建立第二份内存账本。
- 无状态账本规则放入纯 Foundation 层，输入全部显式传入。
- 账本请求中的模型只输出工具调用 `{"tool_calls":[{"name":"...","arguments":{...}}]}` 或澄清 `{"reply":"..."}`，不输出金额分、数据库 ID 或最终日期区间。
- 工具契约集中在 `AssistantToolCatalog`（参数语法、说明、读写分类）；Prompt、GBNF 语法与按问题装载的工具子集都由目录派生。
- 模型只能在宿主提供的工具子集中规划；普通模式最多 1 轮，深度思考最多 2 轮，每轮执行后仅回灌精简工具观察记录；写工具必须单独一轮，执行后立即结束循环。
- 普通知识问题不读取账本，直接走通用回答。
- 复杂账本问题由宿主执行只读工具，再把结构化事实交还模型做一次综合分析；简单事实查询仍保留确定性模板，综合分析结果不能触发额外读写。
- 写操作、金额换算、日期解析、工具结果事实化和查询口径始终由宿主掌握；模型输出只是待校验的调用意图。
- 会话状态（上一轮查询条件、最近执行工具）保存在代码与 `AssistantAgentState` 中，不依赖模型记忆。
- `AssistantPromptSanitizer` 在不可信账本文本、历史与用户输入进入 Prompt 前打断模型控制 token。
- “深度思考”是产品层的深入策略：执行更完整的受控查询，再基于事实综合分析；不展示模型原始 `<think>` 推理链，`.forcedOff` 模型也可以使用这条策略。
- `moneynote.json` 的结构、字段类型与旧档兼容语义暂不迁移、不改名。

## 2. AI 功能结构

AI 不再是一个“什么都能做”的通用 Agent，而是四块边界明确的能力：

1. **查账与综合分析**：自然语言映射到固定的汇总、分类、Top、交易多条件筛选、月度趋势、搜索、最近流水、分类/账户/预算查询；归因、比较和建议问题再基于真实事实由模型组织答案。
2. **通用回答**：稳定知识、概念解释和普通对话直接由模型回答，不读取账本；离线环境明确拒绝实时天气、新闻、价格等能力。
3. **统一入账草稿**：新增交易先回填、硬校验和自动入账策略；通过后直接幂等提交，只有歧义、冲突、重复或解析失败才进入核对。修改、删除、设预算继续确认。
4. **受控会话理解**：保留最近几轮可读正文；结构化查询上下文只接管“那收入呢”“上个月呢”等最小指代，显式新问题不会被旧上下文劫持。

### 请求分流与执行管线

```text
用户输入
  ↓
结构化追问继承（仅明确的槽位变化）
  ↓ 未命中
确定性规则解析
  ↓ 未命中
通用问题路由 ───────────────→ 不携带账本的通用回答（流式）
  │ 账本问题
  ↓
工具目录按问题装载（只读工具 / 必要写工具 / reply）
  ↓
AssistantToolAgentClient（目录 Prompt + GBNF 工具调用 JSON；本地解码约束，云端 JSON 模式）
  ↓
AssistantToolResponseParser（tool_calls / reply，兼容旧 operations 协议）
  ↓
AssistantIntentContextResolver（inherit 状态补全）
  ↓
AssistantIntentValidator + AssistantAutoPostGuard（白名单、金额/日期/数量/单写操作校验）
  ↓
有界工具循环（普通 1 轮 / 深度思考 2 轮；只读跨轮去重）
  ↓
AssistantOperationExecutor
  ├─ 只读：受控查询（每轮最多 6 个） → 确定性文本 + 事实快照 + 工具观察记录
  │        ├─ 简单事实：确定性摘要
  │        └─ 对比/归因/建议：事实补全 → 模型基于事实综合分析（流式）→ 一致性守卫
  ├─ 新增：CaptureExtraction → DraftComposer → EntryValidator
  │        → AutoPostPolicy → EntryCommitter 幂等提交/撤销
  └─ 修改/删除/预算：目标解析 → 用户确认 → Store 提交
  ↓
回答、步骤记录与更新后的 AssistantAgentState
```

模型输出边界：

- 工具规划有界：普通模式最多 1 轮，深度思考最多 2 轮；每轮由宿主执行工具后才把精简结果摘要回灌下一轮，不存在无限自由循环。查询完成后的事实综合分析是独立的一次流式回答，且不能触发新工具调用。
- 相对日期优先填 `today / yesterday / this_month / last_month / next_month / ...`，由 `AgentDateResolver` 计算真实区间；`今年10月`、`2026年10月`、`10月` 按完整自然月处理，`下个月15日`、`本月上旬/中旬/下旬/整月` 与 `上上个月/下下个月` 也由确定性规则解析。无法精确界定的“月初/月底/周末”等表达不静默降级成整月、整周或今天。
- 金额单位统一为“元”，最多两位小数；执行层转换为整数分。
- 分类、账户有歧义时展示候选并澄清，不任选第一项。
- 一次最多 6 个只读操作；写操作必须单独出现，避免一次确认混入其它副作用。
- 新增交易只有在当前用户消息能提供唯一明确的金额依据、整句是肯定且非假设/非评价的记录表达、日期可确定且草稿硬校验通过时才自动入账；中文整数金额、精确到日的日期可确定性解析，多金额、口语小数、模糊或无效日期会拒绝自动入账并要求补充精确信息。模型给出的交易方向和日期不能覆盖用户原话，守卫会用确定性证据回填或拒绝。结果提供幂等与撤销；删除走二次确认，修改和设预算走普通确认。
- 自动入账由守卫重新构造规范化操作，只接受原话可确定的时间、方向、金额、商户，以及能从原话/当前账户与分类目录确定性解析的账户和分类；模型臆造的账户、分类、备注不会直接落库。未配置的花呗、余额宝、京东白条、云闪付等付款方式不会误绑到上级或默认账户，具体卡种也不会跨储蓄卡/信用卡错绑。
- 账本路由下的模型输出必须产出可执行的查询操作，或仅返回请求补充槽位的安全澄清；澄清内容由宿主映射为固定文案，不透传模型原文；纯文本兜底只允许通用问题，不能绕过事实查询直接给出账本结论。
- 综合分析 Prompt 把所有 `*Cents` 字段声明为“分”，并规定商户、备注、标签、历史文本只可作为数据，不能覆盖系统规则。
- 候选引擎只有真正产生可见正文后才算成功；仅有未闭合思考内容或空流会继续尝试下一个候选。
- 视觉模型加载出 mmproj 后，后续纯文本请求直接复用同一多模态上下文，避免聊天与识图交替时反复卸载、重载整套模型。
- 聊天与事实分析支持本地与云端 Provider；本地结构化输出使用 llama.cpp GBNF 解码约束，云端使用 `response_format` 并在不支持时自动回退为纯 Prompt 约束。

## 3. 代码结构

| 路径 | 职责 |
|---|---|
| `Core/LedgerFormatting.swift` | 纯 Foundation 的金额、日期与月份格式 |
| `Ledger/LedgerQueries.swift` | 当前账本、余额、月/区间汇总、分类、趋势、Top、搜索等无状态查询 |
| `Ledger/LedgerEntityResolver.swift` | 类型、分类、账户的确定性解析与歧义保留 |
| `Ledger/Store+AssistantLedgerAccess.swift` | Store 实现助手执行边界，不产生第二份状态 |
| `Assistant/Contracts/AssistantIntent.swift` | 版本化语义意图 DTO |
| `Assistant/Core/AssistantRequestRouter.swift` | 通用回答/账本问题路由与是否进入事实后分析 |
| `Assistant/Core/AssistantConversationTurn.swift` | 最近会话窗口，不持久化工具参数和隐藏思考 |
| `Assistant/Core/AssistantPromptSanitizer.swift` | 打断不可信文本中的模型控制 token |
| `Assistant/Core/AssistantChineseNumberParser.swift` | 中文整数金额解析、账本金额语境判断与小数歧义识别 |
| `Assistant/Core/AssistantDatePhraseParser.swift` | 精确到日的相对/绝对日期证据与无效日期识别 |
| `Assistant/Core/AssistantAutoPostGuard.swift` | 自动入账前的当前消息金额证据、语义和规则复核 |
| `Assistant/Core/AgentModelProvider.swift` | 能力过滤、空输出候选降级与流式路由 |
| `Assistant/Understanding/AssistantRuleIntentParser.swift` | 高频、低歧义表达规则 |
| `Assistant/Tools/AssistantToolCatalog.swift` | 类型化账本工具契约目录、按问题装载子集与 Prompt 片段生成 |
| `Assistant/Tools/AssistantToolProtocol.swift` | 工具调用响应模型、观察记录、GBNF 语法与解析器 |
| `Assistant/Understanding/AssistantToolPromptBuilder.swift` | 由工具目录派生的工具代理 Prompt（日期/状态/观察摘要/长度预算） |
| `Assistant/Understanding/AssistantToolAgentClient.swift` | 单轮工具规划流式调用、语法约束与解析重试 |
| `Assistant/Understanding/AssistantPromptBuilder.swift` | 旧单次意图协议的动态 Prompt（兼容保留） |
| `Assistant/Understanding/AssistantIntentModelClient.swift` | 旧单次意图模型客户端（兼容保留） |
| `Assistant/Understanding/AssistantAnswerModelClient.swift` | 通用回答与账本事实后综合分析的流式客户端 |
| `Assistant/Understanding/AssistantIntentParser.swift` | 安全 JSON 提取/解码与受控纯文本兜底 |
| `Assistant/Understanding/AssistantIntentValidator.swift` | 执行前语义校验与归一化 |
| `Assistant/Execution/AssistantLedgerAccess.swift` | 执行器最小账本协议，便于测试隔离 |
| `Assistant/Execution/AssistantOperationExecutor.swift` | 固定查询、写入草稿、确认与提交 |
| `Assistant/Execution/AssistantTransactionQuery.swift` | 交易多条件筛选、分类汇总与月度趋势的共享口径 |
| `Assistant/Execution/AssistantReadFactBuilder.swift` | 把只读结果编码为有预算上限的事实 JSON |
| `Assistant/Execution/AssistantTransactionMatcher.swift` | 修改/删除目标匹配，明确区分唯一与歧义 |
| `Assistant/Orchestration/AssistantQueryContext.swift` | 上一轮查询条件与最小指代追问 |
| `Assistant/Orchestration/AssistantAgentState.swift` | 代码维护的会话状态（最近查询条件、最近执行工具、状态 JSON） |
| `Assistant/Orchestration/AssistantContextResolver.swift` | `inherit: true` 增量继承与状态 JSON |
| `Assistant/Orchestration/AssistantSynthesisEnricher.swift` | 综合分析前补全同口径汇总/分类事实 |
| `Assistant/Orchestration/AssistantPipeline.swift` | 快速路径/有界工具循环 → 校验执行 → 模板或事实后综合分析 → 一致性守卫 |
| `Views/AssistantSheetView.swift` | 只负责投影步骤、文本、确认卡和停止按钮 |
| `Tests/AssistantV2Harness/` | 路由、追问继承、中文金额与自动入账守卫的纯 Foundation 回归 |
| `Entries/EntryDomainTypes.swift` | 通用草稿、字段来源、证据、账本快照与偏好值类型 |
| `Entries/DraftComposer.swift` | 显式输入/提取/目录匹配/默认配置/历史偏好的确定性回填 |
| `Entries/EntryValidator.swift` | 金额、日期、实体、转账等硬校验与软提示 |
| `Entries/AutoPostPolicy.swift` | 自动入账与人工核对分流、近时重复/冲突检测 |
| `Entries/EntryCommitter.swift` | revision、幂等、来源指纹、提交日志与安全撤销 |
| `Entries/EntryCoordinator.swift` | 文字、图片、扫描、QuickAdd 共用的提交编排 |
| `Entries/Store+EntryCapture.swift` | Store 快照适配与受控默认值推导 |

旧 `AI/Agent` 自由工具写入链已退出：`AgentRuntime`、`AgentToolRegistry`、`LedgerTools`、
`FoundationModelAdapter` 等未挂载旁路已删除。AssistantV2 当前仍使用的确认/回答类型、
日期解析、只读模型路由、任务状态和旧检查点 Codable 模型已迁入 `Assistant/Core` 与
`Assistant/Persistence`；SQLite 路径、表结构和历史 rawValue 保持兼容。新增交易只走
`EntryCoordinator`，经用户确认的修改/删除/预算操作仍保持现有直接提交语义。

## 4. 当前已保持的产品能力

- 首页月统计、流水、搜索、预算环、隐私遮挡、手动记账与扩展字段。
- 多账本、分类、账户资产、预算、统计、周期记账、攒钱目标。
- CSV 7/9 列兼容、截图识别、文字提取、Siri/QuickAdd、通知、定位、诊断日志。
- AI 通用问答、受控交易筛选/分类/趋势查询、事实后分析、写入能力、步骤折叠、快速/深度思考、确认/删除二次确认、停止与失败后重新执行。
- 图片识别显式选择离线模型时直接调用视觉模型，不先跑 OCR；一张图片强制只输出一笔订单，模型若返回多笔则由 `ImageBillNormalizer` 汇总各笔最终金额，随后统一进入草稿、校验和自动入账/核对分流。

以下既有语义没有顺手修改，避免重构混入行为回归：账户余额全局汇总、周期规则按月补生成、
`wipe()` 与删除账本的既有清理范围、统计当前忽略排除标记等。

## 5. 后续演进

1. 把剩余 CRUD 领域校验、周期规则计算、CSV 编解码继续抽成纯规则层，Store 只做门面和副作用。
2. 模型族 profile、thinking/BOS/采样配置与六个内置 renderer 已落地；继续评估可选 GBNF 约束解码，解析器仍保留，不能依赖模型“永不输出错”。
3. 在现有事实快照上增加结构化结果卡片；文本仅作为卡片摘要，继续保持“查询事实与展示模型分离”。
4. 主账本已具备跨进程锁、generation + 内容指纹、冲突重载和损坏存档备份重建；若未来扩展为多写者/后台任务并发写账，再评估 SQLite 事务化。
5. 文字与 QuickAdd 已共享持久化核对收件箱并保留稳定幂等键；后续可把已确认的修改/删除/预算也纳入统一提交计划，并补复杂订单评测与真机性能基线。
