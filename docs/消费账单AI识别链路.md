# 消费账单 AI 识别 —— 完整链路

> 历史说明：本文的 `mergeIfSingleOrder`、`BillInfo.toTransaction → store.add` 描述的是旧链路，已由 [`MoneyNote_AI记账链路改造_EntryPipeline.md`](./MoneyNote_AI记账链路改造_EntryPipeline.md) 取代。当前代码保留 BillInfo 作为模型原始提取值；图片结果会经 `ImageBillNormalizer` 强制归一为“单图单笔”，多笔时汇总最终金额，再进入统一草稿与提交链路，不再直接写入 Store。

> 覆盖：入口 → 路由 → 引擎 → prompt → llama.cpp 调用 → 解析 → BillInfo → Transaction → 入账。
> 代码路径：`Sources/MoneyNote/AI/…`、`Sources/llama/mn_shim.cpp`。

---

## 0. 一图流

```
用户点「相册/拍照」选图  (HomeView)
        │
        ▼  UIImage
AssistantSheetView.sendImage(image)                    ← 聊天窗「已为你创建账单」流程
        │
        ▼  AIExtractor(settings:categories:).extract(image:)
AIExtractor.extract(image:)                            ← 按 settings.mode 分流
   ├─ .cloud → extractCloud（OpenAI 兼容多模态）
   ├─ .local → extractLocal
   └─ .auto  → 有云 Key 云优先，失败回退 local
        │
        ▼
LocalAIRouter.parseImage(image, settings:, context:)   ← 路由 / 引擎链（engineChain）
        │
        ├─ .auto：先 Vision OCR + RuleNLEngine，命中即返回
        └─ 用户选的引擎 → engineChain(settings).first(isAvailable && 返回非空)
                 └─ MiniCPMVEngine.parseImage
                        │  ① 人像预处理 ImagePreprocess.normalized(maxEdge 2560)
                        │  ② PromptBuilder.localVision(categories:series:)  ← 拼提示词
                        │  ③ LlamaBridge.shared.generate(prompt:image:modelPath:mmprojPath:)
                        ▼
                      mn_gen_image（C++）                  ← ChatML 模板 + 图像 marker
                        │  ④ mtmd_tokenize / mtmd_helper_eval_chunks
                        │  ⑤ generate_loop → llama_decode 循环 → 采样
                        ▼
                      raw 文本（JSON 串）
        │
        ▼  AIExtractor.parseBills(raw)
parseBills → JSONSerialization → (fail) repairLooseJSON → retry → [[String:Any]]
        │
        ▼  BillInfo.from(json:)
[BillInfo]                                               ← 字段化（amount/merchant/category/time/type/account…）
        │
        ▼  bill.toTransaction(categories:accounts:bookId:receiptUri:)
Transaction                                              ← 映射 categoryId/accountId/date（到分钟）
        │
        ▼  store.add(tx)
入账 / 记账列表展示
```

---

## 1. 触发入口（用户动作）

- **首页底部输入条 → ⊕ → 相册 / 拍照**（`HomeView.bottomBar.addMenuButton`）
  - `.photosPicker` 选图 → `handleScanImageItem(item)` → 读 Data → `UIImage(data:)` → `handleScanImage(img)`
  - 相机 `CameraPicker` → 回调 `UIImage` → `handleScanImage(img)`
- `handleScanImage(image)` → `pendingAssistantImage = image; showAssistant = true`
- 打开 `AssistantSheetView(pendingImage:)` → `.onAppear` → `sendImage(pendingImage)`

`AssistantSheetView.sendImage(_ image:)`（关键 3 步）：
```swift
messages.append(ChatMessage(role: .user, text: "", image: image))   // 用户气泡 = 截图
let extractor = AIExtractor(settings: store.settings.ai, categories: store.categories)
let result = try? await extractor.extract(image: image)             // ★ 识别入口
...
let tx = first.toTransaction(categories:accounts:bookId:receiptUri:)
store.add(tx)                                                       // ★ 直接入账
messages.append(ChatMessage(role: .assistant, text: "已为你创建账单：",
                            bill: first, createdTxId: tx.id))       // 结果卡片
```

---

## 2. `AIExtractor.extract(image:)` —— 按 settings.mode 分流

`Sources/MoneyNote/AI/AIExtractor.swift`

```swift
func extract(image: UIImage) async throws -> [BillInfo] {
    diagLog("AIExtractor", "开始识别：模式=\(settings.mode.rawValue) 本地引擎=\(settings.localEngine.rawValue) 模型=\(settings.selectedModelId ?? "-") 有云Key=\(!settings.cloudAPIKey.isEmpty)", category: .ai)
    switch settings.mode {
    case .off:    throw AIError.disabled
    case .cloud:  return try await extractCloud(image: image)   // OpenAI 兼容 /chat/completions
    case .local:  return try await extractLocal(image: image)
    case .auto:   // 有云 Key 优先云；失败回退 local
        ...
    }
}
```

- **local** → `extractLocal(image:)` → `LocalAIContext(categories: categories)` → `LocalAIRouter.parseImage(...)`
- **cloud** → `extractCloud(image:)`：`PromptBuilder.build(categories:)` 拼 prompt，POST `{cloudBaseURL}/chat/completions`，body = `messages: [{role:user, content:[text prompt, image_url data:image/jpeg;base64,…]}]`，`temperature: 0.1`，取 `choices[0].message.content` → `parseBills`

---

## 3. `LocalAIRouter.parseImage` —— 本地引擎路由

`Sources/MoneyNote/AI/LocalAI/LocalAIEngine.swift`

```swift
static func parseImage(_ image: UIImage, settings: AISettings, context: LocalAIContext) async -> LocalAIResult {
    let rule = RuleNLEngine()
    if settings.localEngine == .auto {                 // 只有「自动(推荐)」才 OCR+规则优先
        if await rule.isAvailable(), let bills = try? await rule.parseImage(image, context: context), !bills.isEmpty {
            return LocalAIResult(bills: bills, used: .rule)
        }
    }
    for engine in engineChain(settings: settings) {    // 用户选的引擎链
        if await engine.isAvailable(),
           let bills = try? await engine.parseImage(image, context: context),
           !bills.isEmpty { return LocalAIResult(bills: bills, used: engine.kind) }
    }
    return LocalAIResult(bills: [], used: .none)
}

static func engineChain(settings: AISettings) -> [LocalAIEngine] {
    switch settings.localEngine {
    case .rule:            return [RuleNLEngine()]
    case .foundationModels:return [FoundationModelsEngine()]
    case .miniCPMV:        return [MiniCPMVEngine(modelId: settings.selectedModelId)]  // 只用模型，不再 rule 兜底
    case .auto:            return [MiniCPMVEngine(...), FoundationModelsEngine(), RuleNLEngine()]
    }
}
```

> ⚠️ 选「离线模型」(.miniCPMV) 时**不再规则兜底**；模型失败 = 「没识别到」。
> `.auto` 才走 OCR+规则 → 小模型 → 系统模型 的启发式链。

### 枚举 `LocalEngineUsed`（日志里「引擎=」）

| 值 | 含义 |
|---|---|
| 离线模型 | MiniCPMVEngine |
| 系统模型 | FoundationModelsEngine |
| 规则引擎 | RuleNLEngine（Vision OCR + 正则）|
| 云端 | 云端 OpenAI 兼容 |

---

## 4. `MiniCPMVEngine.parseImage` —— 组装 prompt + 调 llama

`Sources/MoneyNote/AI/LocalAI/MiniCPMVEngine.swift`

```swift
func parseImage(_ image: UIImage, context: LocalAIContext) async throws -> [BillInfo] {
    guard let model, model.isVision else { throw AIError.localEngineUnavailable }
    guard await isAvailable() else { throw AIError.localEngineUnavailable }   // 模型已下载 + 内存够 + LlamaBridge.isLinked
    let mmproj = ...                                         // mmproj 文件路径
    let prepared = ImagePreprocess.normalized(image)         // 最长边 >2560 才缩放，否则原图
    let series = PromptBuilder.visionSeries(forModelId: model.id)   // minicpm → .miniCPM
    let prompt = PromptBuilder.localVision(categories: context.categoryNames, series: series)
    let rawOpt = await Task.detached(priority: .userInitiated) {
        LlamaBridge.shared.generate(prompt: prompt, image: prepared, modelPath: path, mmprojPath: mmproj)
    }.value
    let bills = AIExtractor.parseBills(raw)                  // ★ 解析
    let merged = Self.mergeIfSingleOrder(bills)              // 多笔且金额像明细 → 合并成 1 笔
    return merged
}
```

---

## 5. 提示词（`PromptBuilder.localVision(categories:series:)`，MiniCPM-V 用）

`Sources/MoneyNote/AI/PromptBuilder.swift` —— `series == .miniCPM` 时的 `head` = `"识别这张消费截图并记账。"`

拼出来的 prompt（变量解释：`{…}` 为动态）：

```
识别这张消费截图并记账。

请直接给出最终答案，不要输出思考过程、不要复述要求、不要输出示例或格式说明。只输出一行 JSON。
规则：一张图片始终只输出 1 笔订单（最多 1 个 JSON 对象）。单笔订单取最终“实付款/合计”总额；图片有多笔订单或多次付款时，全部合并为一笔，amount 取各笔最终实付金额之和。不要拆商品明细、打包费、优惠、红包或分账；支出为负数，收入/转账为正数。单商户取店铺名；多商户 merchant 写“多商户合并”并在 note 保留各笔摘要。
time 必须带时分（yyyy-MM-ddTHH:mm:ss），截图里的下单时间/支付时间有什么就照抄。

通用字段：type 必须匹配所选场景；currency 为3位大写ISO币种（原文无外币说法则省略）；confidence 为0~1。
【支出 expense】JSON 对象示例：{"type":"expense","amount":数字,"time":"文本","account":"文本","merchant":"文本","productName":"文本","category":"文本"}
1. type: 必须为 expense
2. amount: 金额（支出负数，收入正数；转账填正数）
3. time: yyyy-MM-ddTHH:mm:ss（必须带时分，照抄截图的下单/支付时间）
4. account: 付款账户（可选，如 微信 / 支付宝 / 银行卡）
5. merchant: 商户/店铺名（必填；外卖可用平台名）
6. productName: 商品名（可选）
7. category: 从可选分类里选最贴近的
【收入 income】JSON 对象示例：{"type":"income","amount":数字,"time":"文本","account":"文本","merchant":"文本","category":"文本"}
1. type: 必须为 income
2. amount: 金额（…）
3. time: …
4. account: …
5. merchant: 来源/付款方（必填，如 公司 / 张三）
6. category: 从可选分类里选最贴近的
【转账 transfer】JSON 对象示例：{"type":"transfer","amount":数字,"time":"文本","fromAccount":"文本","toAccount":"文本"}
1. type: 必须为 transfer
2. amount: 金额（…）
3. time: …
4. fromAccount: 转出账户
5. toAccount: 转入账户

分类怎么选（关键，只能从可选分类里选）：
- 早饭/午饭/晚饭/餐/吃/饭/外卖/咖啡/奶茶/饮料/火锅 → 餐饮
- 打车/地铁/公交/加油/停车/高铁/机票/车费 → 交通
- 超市/商场/网购/衣服/鞋/淘宝/京东/拼多多/购物 → 购物
- 房租/水电/物业/电费/水费/燃气 → 居住
- ...
- 外卖餐饮截图（有食物名、有美团/饿了么等）一律算「餐饮」，不要算购物

可选分类：餐饮、交通、购物、居住、娱乐、医疗、教育、其他、工资、奖金、理财、其他收入、转账

JSON 格式：只输出 1 个按上面「场景 → 字段」给出的对象，不要用数组包裹。
```

**动态部分怎么来的**：

| 片段 | 来源 |
|---|---|
| `【支出 expense】…` 等 3 段 | `sceneSchemaBlock()` → `BillFieldCatalog.fields(for:)` + `jsonTemplate(for:)` + `fieldDoc(for:)` |
| 分类规则行 | `categoryRules(for: categories)` → `CategoryGuesser.rules` ∩ `categories`（只列 app 里存在的分类）|
| `可选分类：…` | `LocalAIContext.categoryNames` = `store.categories.map(\.name)` |
| `head` | 按 `visionSeries(forModelId:)` 分族 |

### 5.1 场景 → 字段（`BillFieldCatalog`）

| 场景 | 字段（AI 要回传） |
|---|---|
| 支出 expense | amount, time, account, merchant, productName, category |
| 收入 income | amount, time, account, merchant, category |
| 转账 transfer | amount, time, fromAccount, toAccount |

> 不做的（不是 AI 的事）：discount 系列 / refund / installmentMonths（用户手填）；
> **location 完全由手机定位获取**（AppSettings.locationEnabled + LocationService，不走 AI）；
> note / tags 也不让 AI 识别（用户自己填）。

---

## 6. `LlamaBridge.generate` → `mn_gen_image`（C++）

`Sources/MoneyNote/AI/LocalAI/LlamaBridge.swift`

```swift
func generate(prompt: String, image: UIImage, modelPath: String, mmprojPath: String,
              maxTokens: Int = 512, temperature: Float = 0.7) -> String? {
    guard ensureLoaded(modelPath:modelPath, mmprojPath:mmprojPath), let ctx else { return nil }
    if mn_support_vision(ctx) == 0 { return nil }
    let prepared = ImagePreprocess.normalized(image)
    guard let rgb = RGB888Buffer(from: prepared) else { return nil }   // → w*h*3 裸 RGB
    mn_gen_image(ctx, prompt, rgb.bytes, w, h, buf, cap, maxTokens, temperature)
    // 返回 buf 的 C 字符串
}
```

**默认参数**（贴官方 MiniCPM-V-Apps demo）：`maxTokens 512`、`temperature 0.7`。

`Sources/llama/mn_shim.cpp` 的 `mn_gen_image` 手工拼 ChatML（thinking OFF）：

```
<|im_start|>user
<image marker>
{prompt}<|im_end|>
<|im_start|>assistant
<think>

</think>

```

```cpp
std::string full;
full += "<|im_start|>user\n";
full += mtmd_default_marker();   // <__media__>
full += "\n";
full += prompt;
full += "<|im_end|>\n";
full += "<|im_start|>assistant\n<think>\n\n</think>\n\n";

mtmd_input_text itext{full, add_special=true, parse_special=true};
mtmd_tokenize(mctx, chunks, &itext, bmp_arr, 1);
mtmd_helper_eval_chunks(mctx, lctx, chunks, 0, 0, 1024, true, &n_past);
generate_loop(c, out, out_cap, max_tokens, temperature);
```

### 6.1 采样（`generate_loop`，对齐官方 demo 多模态路径）

```
temperature <= 0  → greedy
temperature  > 0  → llama_sampler_init_temp(temperature) → llama_sampler_init_dist(seed)
（不做 top_k / top_p / repeat_penalty —— 官方 MBMtmd.mm 多模态路径禁用）
```

循环：`while i < max_tokens` → `llama_sampler_sample` → EOG 停 → token→piece 写入 out → `llama_decode` 下一步。

常量：`n_ctx = 4096`, `n_batch = 1024`, `n_threads`（默认 4~5），真机 n_gpu_layers=99（Metal 全 offload）。

---

## 7. 解析：`AIExtractor.parseBills(raw)` → `[BillInfo]`

`Sources/MoneyNote/AI/AIExtractor.swift`

```swift
nonisolated static func parseBills(_ content: String) -> [BillInfo] {
    var text = content
    if let r = text.range(of: "</think>") { text = String(text[r.upperBound...]) }   // 去 think 段
    // 找 [...]  → JSONSerialization → [[String:Any]] → BillInfo.from(json:)
    // 失败 → repairLooseJSON(arrText) 再试  （模型漏引号，如 "type":expense、"time":2026-11-17）
    // 找不到 [] → 退化单对象 {…} 同样先原样再 repairLooseJSON
}
```

`repairLooseJSON`：正则 `("\w+"\s*:\s*)([^,}\]\n]+?)(\s*[,}\]])` 捕获 value，
若不是 `"…"` / `{[` / 数字 / true|false|null → 给 value 补引号（倒序 replace 防错位）。

### 7.1 `BillInfo.from(json:)`（容错别名）

| 字段 | 接受的 key |
|---|---|
| amount | `amount` |
| time | `time` |
| merchant | `merchant` / `shop` / `store` |
| productName | `product_name` / `productName` / `product` |
| note | `note` |
| category | `category` |
| type | `type`（income/收入→.income；transfer/转账→.transfer；其余 .expense）|
| account | `account` |
| fromAccount | `from_account` / `fromAccount` |
| toAccount | `to_account` / `toAccount` |
| tags | `tags` / `tag` |
| currency | `currency`（标准化 3 位 ISO）|
| confidence | `confidence`（默认 0.8）|

### 7.2 旧链路历史行为：`mergeIfSingleOrder`

旧实现会在多笔里取合理最大值（≤5000）。当前实现已改为 `ImageBillNormalizer`：强制输出单笔，
多笔时汇总各笔最终实付金额；币种冲突或金额缺失时不静默相加，并保留合并证据供核对。

---

## 8. `BillInfo.toTransaction(...)` → `Transaction` → `store.add`

```swift
let cents = amount.map { Int((abs($0) * 100).rounded()) } ?? 0
let dateStr = AppDate.minute(fromISO: time) ?? AppDate.minuteString()   // → "yyyy-MM-dd HH:mm"
let accountId = Self.matchAccount(account, accounts: accounts)
let toAccountId = type == .transfer ? Self.matchAccount(toAccount, ...) : nil
let merchantName = (merchant非空) ? merchant : (note ?? "")
Transaction(
    amountCents: cents, type: type,
    categoryId: Self.mapCategory(category, categories: categories, type: type),
    bookId: bookId, accountId: accountId, toAccountId: toAccountId,
    merchant: merchantName, productName: productName, note: note,
    date: dateStr, tags: tags, receiptUri: receiptUri)
```

`mapCategory(hint, categories, type)`：先精确/包含匹配分类名 → `CategoryGuesser.guessName(hint)` 关键词猜 → 兜底 `exp_other`。
`matchAccount(hint, accounts)`：精确 / 包含 / 首个。

然后 `store.add(tx)` → `transactions.insert(tx, at: 0)` → `scheduleSave()`（200ms debounce）→ `diagLog("Store","新增交易 …")`。

---

## 9. 关键参数速查

| 项 | 值 | 位置 |
|---|---|---|
| 图片预处理 | 最长边 > 2560 才缩；否则原图 | `ImagePreprocess.normalized` |
| n_ctx | 4096 | mn_shim.cpp `mn_load` |
| n_batch | 1024 | 同上 |
| max_tokens（默认） | 512 | `LlamaBridge.generate` |
| temperature（默认） | 0.7 | 同上 |
| 采样器 | temp + dist（无 top_k/top_p/penalty） | mn_shim.cpp `generate_loop` |
| ChatML | `<|im_start|>user\n<image>\n{prompt}<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n` | mn_shim.cpp `mn_gen_image` |
| 云端 temperature | 0.1 | AIExtractor.extractCloud |
| 云端 body | OpenAI 兼容 `chat/completions`，content 数组 [text, image_url(dataURL)] | extractCloud |

---

## 10. 诊断日志样例（真机，看链路）

```
[17:12:51] AIExtractor: 开始识别：模式=本地 本地引擎=离线模型 模型=minicpm-v-4.7-1b-q4 有云Key=false
[17:13:13] MiniCPMVEngine: 原始输出(minicpm-v-4.7-1b-q4, 115字): {"amount":25.9,"merchant":"美团", "productName":"高山脂排骨炖萝卜+配菜", "category":"购物", "type":expense, "time": "2026-12-04"}
[17:13:14] MiniCPMVEngine: 解析出 1 笔
[17:13:14] AIExtractor: 本地识别返回：引擎=离线模型 笔数=1
[17:13:14] AssistantSheet: 图片识别返回 1 笔
[17:13:14] Store: 新增交易 expense amount=2590分 cat=exp_food note=- book=book_daily
[17:13:14] AssistantSheet: 图片识别已入账 id=D6DCAF9C-… ¥25.90
```

> 看这几条可判断链路卡在哪：无「开始识别」= 没走到 AIExtractor；有「原始输出」无「解析出 N 笔」= JSON 解析失败；「引擎=规则引擎」= 落回规则。
