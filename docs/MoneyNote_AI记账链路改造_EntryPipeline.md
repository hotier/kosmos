# MoneyNote AI 记账链路改造（Entry Pipeline）

## 1. 产品目标

AI 记账以自动化为默认路径，而不是把人工确认放在每次成功识别的必经路上。

```text
文字 / 图片 / 截图记账 / Siri / QuickAdd
  → 原始提取（只承载语义和证据）
  → DraftComposer（结合保存的账本数据回填）
  → EntryValidator（硬校验）
  → AutoPostPolicy（自动入账 / 人工核对分流）
  → EntryCommitter（幂等、日志、撤销）
  → Store（唯一账本事实源）
```

硬校验通过就自动入账，结果提供“撤销”；字段有歧义、实体冲突、可能重复或无法解析时才展示核对界面。

明确选择离线视觉模型时，图片直接交给该模型做视觉理解，不先运行 OCR、规则提取或其他引擎；模型不可用或解析失败会明确报错，不静默降级。

## 2. 数据职责

### 账本事实

`Store` 仍拥有唯一的 `transactions/categories/accounts/books/budgets`，不建立第二份账本。

`Store.revision` 在每次账本状态变更时递增，用于提交时检测草稿是否已过期。`moneynote.json` 继续使用旧字段，新增 revision 为可选兼容字段。

### 草稿与证据

`CaptureExtraction` 是模型或结构化入口输出的原始语义，不包含数据库 ID、金额分或统计结果。

`TransactionDraft` 是宿主回填后的结果，记录：

- 元文本解析得到的整数分金额；
- `Date + day/minute 精度 + 时区` 的交易时间；
- 分类、账户、账本等已解析 ID；
- 每个字段的来源、状态、候选、证据和失败原因；
- 软警告以及是否允许自动入账。

字段优先级为：

```text
用户明确输入
  > 票据/文字提取
  > 唯一目录匹配
  > 用户配置的默认值
  > 高一致历史偏好
```

历史偏好限定在当前账本、同交易类型、同商户，至少两笔且一致性达到阈值。新用户没有配置默认值且没有可靠历史时，缺失分类按显式受控兜底归入“其他”并留下警告；账户不会被擅自回填，找不到时会进入核对。

设置页可配置默认账户、默认支出分类和默认收入分类；这些是用户明确配置的默认值。未配置时，Store 只使用同商户的历史样本回填，不会把一个全局高频账户误当成商户偏好。

### 幂等与审计 sidecar

提交记录保存在独立 `ApplicationSupport/entry-journal.json`，不向账本主 JSON 增加草稿或日志字段。

每次提交记录：

- `idempotencyKey` 与规范化内容指纹；
- 来源指纹（图片 SHA-256 + 图片内序号）；
- 预期 revision、提交后 revision；
- 预计写入的唯一交易 ID；
- pending / committed / failed / undoing / undone 状态；
- 撤销时间。

提交顺序为：写 pending → 创建交易 → `await Store.flush()` → 写 committed。账本或日志任一步落盘失败都不会对外返回成功：账本写入失败时撤销内存交易；交易已落盘但 committed 日志写入失败时尽力回滚交易并返回失败。`pending` 或 `failed` 记录可在同一来源修订后重试；`committed` 记录不适用这一自动重试规则。

相同 key 重放返回原回执，不同内容复用 key 返回冲突；同一图片来源指纹只消费一次。图片先经截图表单、后经 AI 对话重传时，即使入口和幂等键不同，只要来源指纹已对应一笔仍存在的已提交交易，就返回原回执，不重复写账。快速重放只接受 `committed` 记录；`pending`、`failed`、`undoing`、`undone` 以及账本中已不存在的交易都不会被误报为成功。若 `committed` 日志对应的交易被用户删除，普通重传会进入核对；只有用户在核对卡明确确认后，失效日志才会被归档为 `failed` 并允许重新提交。撤销只删除仍与提交内容一致的自动新增交易，用户后续修改过该交易时拒绝误删。

## 3. 自动入账边界

硬错误会进入核对：

- 金额缺失、非法、非正、越界或方向冲突；
- 日期非法、未来或超出范围；
- 交易类型缺失/冲突；
- 账本或账户不存在、分类/账户有多个候选；
- 分类与收支类型不匹配；
- 转账缺少双账户、同账户或币种不一致。

以下只产生软提示，不阻挡自动入账：

- 缺少商户或备注；
- 未识别到时间，使用当前时间；
- 分类提示缺失或未命中，受控归入该类型的“其他”分类；
- 提取置信度偏低但没有硬冲突；
- 使用了明确默认分类/账户或高一致历史偏好。

可能重复或与已有近时交易冲突时进入人工核对，不自动写入。

## 4. 入口统一

| 入口 | 采集 | 后续路径 |
|---|---|---|
| 文字记账 | `AssistantOperationExecutor` 构造 `CaptureExtraction` | 稳定 `assistant:<taskID>:<opIndex>` 幂等键 → 自动入账或追问 |
| AI 对话图片 | `AIExtractor.extractBatch` | 内容寻址图片、单笔草稿 → 自动入账；异常项内嵌可编辑核对卡 |
| 截图记账 | `ScanView` + `extractBatch` | 自动入账项显示结果与撤销；异常项进入 `BillCard` 补全后重新校验提交 |
| Siri / QuickAdd | 结构化备注、金额、类型 | 同一草稿/偏好/校验/提交器；待核对、失败、冲突和重试写入跨进程收件箱，打开 App 补全后以稳定幂等键提交 |
| 手动记账 | `AddView` | 保留原有扩展字段与直接编辑体验 |

图片链路遵循“一张图只记一笔订单”：视觉提示词要求直接输出单笔，`AIExtractor.extractBatch` 在统一出口调用 `ImageBillNormalizer` 做确定性兜底。模型若仍返回多笔，就汇总各笔最终实付金额为一笔；同类型按该场景符号归正，支出与收入混合时按净额合并。币种不一致或部分未注明、金额缺失或为零、转账与其他类型混合时不会静默相加，而是取消合并金额并保留说明，交回核对补全。商户、分类、账户等字段仅在唯一时保留，多商户记为“多商户合并”；多笔摘要优先保留备注，缺失时依次回退商品名或商户名，并用分号合并。

## 5. 代码结构

| 文件 | 职责 |
|---|---|
| `Entries/EntryDomainTypes.swift` | 草稿、来源、证据、候选、警告和账本快照 |
| `Entries/EntryDate.swift` | 精确金额文本解析、日期解析和旧格式转换 |
| `Entries/DraftComposer.swift` | 纯函数式回填与来源标注 |
| `Entries/EntryValidator.swift` | 硬校验和面向用户错误 |
| `Entries/AutoPostPolicy.swift` | 自动入账门槛与近时重复/冲突 |
| `Entries/EntrySubmissionPlan.swift` | 自动入账、待核对、需修正三种计划 |
| `Entries/EntryCommitter.swift` | 幂等提交、恢复、撤销 |
| `Entries/EntryJournalStore.swift` | 独立 JSON sidecar 与原子写 |
| `Entries/EntryCoordinator.swift` | 各入口共用的提交编排、图片批次处理 |
| `Entries/QuickAddInboxStore.swift` / `QuickAddInboxProcessor.swift` | QuickAdd 跨进程收件箱、领取租约、状态机、重试与撤销编排 |
| `Entries/CaptureEvidenceReview.swift` | 字段证据筛选、来源/置信度/候选展示模型 |
| `Entries/Store+EntryCapture.swift` | Store 快照与默认偏好推导 |
| `Core/CrossProcessFileLock.swift` / `LedgerDiskArchive.swift` | 主账本与 sidecar 的文件锁、严格磁盘读取、内容指纹和损坏备份 |
| `AI/ImageBillNormalizer.swift` | 图片结果强制归一为单笔；多笔汇总最终金额并处理缺失、冲突与字段归并 |
| `AI/LocalAI/LocalAIEngine.swift` | 按设置选择引擎；显式离线模型只调用模型 |
| `AI/LocalAI/MiniCPMVEngine.swift` | 从 ModelDescriptor 读取模型配置，做视觉/文本推理与 JSON 解析；图片结果由 `AIExtractor` 统一归一 |
| `Store/ReceiptStore.swift` | JPEG 内容哈希与内容寻址存储 |

## 6. 当前边界与下一步

- `Store` 与 `EntryJournalStore` 已使用跨进程 `flock`、原子写和严格读取；主账本用 generation + 内容指纹检测外部更新，本地有未保存修改时停止覆盖并提示重新载入。读取/解码失败不会被当作空文件，损坏存档需用户确认后先保留唯一备份再重建；非协作的旧版本写入者不在锁保护范围内。
- 提交日志损坏时先移动到唯一备份，归档按幂等键/来源指纹/commitID 分片并兼容迁移旧聚合归档；重放、来源去重、退役与撤销都会查询归档，不再因日志超出活动上限而失效。
- 模型模板、thinking、BOS、采样与上下文由 `ModelDescriptor` 声明，C shim 提供六个内置模型族的精确 renderer；加载后读取 GGUF 内嵌模板只用于诊断与签名校验，不执行任意 Jinja。当前 renderer 覆盖离线链路实际使用的单轮文本/单图，真实 GGUF/图片切片仍待真机回归。
- 当前自动入账只覆盖新增交易；用户明确确认后的修改、删除、预算变更仍直接提交 Store，后续若需统一审计/幂等再迁移到统一变更计划。
- `CaptureEvidence` 已支持字段原文片段、可用时的 OCR 文本行/归一化区域、置信度与来源；用户编辑的字段最终标为 `.userInput` 并覆盖旧模型证据。模型本身不提供可靠像素坐标时不伪造区域。
