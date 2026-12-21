# MoneyNote 开发文档

原生 SwiftUI 记账 App（iOS 26+ / Liquid Glass）。数据本地优先，支持多账本、手动记账、截图 AI 识别记账、AI 对话助手、预算超支预警、多维度统计与 CSV 导出。**AI 能力支持端侧离线运行**（llama.cpp/mtmd + 可下载视觉/文本模型 + 规则引擎，全离线可用），也可配置任意 OpenAI 兼容的云端模型同时服务截图识别与对话。功能对齐 BeeCount，UI 采用 iOS 26 液态玻璃设计语言。

---

## 一、项目结构

```
MoneyNote/
├── Package.swift                      # SwiftPM 清单（iOS 26 部署目标）
├── MoneyNote.xcodeproj/               # Xcode 工程（macOS 构建 / 云端 CI 使用）
├── Support/
│   ├── Info.plist                     # Xcode 工程 Info.plist（含相机/相册/定位权限描述）
│   └── Empty.c                        # 空源文件，用于让 Xcode App target 链接本地 SwiftPM 包
├── xtool.yml                          # xtool 配置（bundleID，本地开发/调试用）
├── .github/workflows/ios-ci.yml       # GitHub Actions：Linux 自测 + macOS Xcode 编译打包 + tag Release
├── scripts/
│   ├── build_xcode.sh                 # macOS / CI：xcodebuild 编译并打包
│   ├── build_ios.sh                   # 本地 xtool 构建 + 打包（macOS / WSL）
│   ├── build_wsl.sh                   # WSL 入口（注入 swiftly PATH / 自动检测本机代理）
│   ├── run_tests.sh                   # 运行全部纯 Foundation 自测脚本
│   └── test_*.sh                      # 各模块自测脚本
├── xtool/                             # 构建产物目录（已 gitignore）
│   ├── MoneyNote.app                  # 构建产物（.app）
│   └── MoneyNote.ipa                  # 打包后的 ipa
└── Sources/MoneyNote/
    ├── MoneyNoteApp.swift             # @main 入口 + RootView（主页 + 左滑抽屉 + NavigationStack 路由）
    ├── Models/
    │   ├── Models.swift               # TxType / Category / Account / Book / Budget / Transaction
    │   ├── BillInfo.swift             # AI 提取账单 + 容错解析 + 转换
    │   ├── RecurringRule.swift        # 周期记账规则
    │   ├── SavingsGoal.swift          # 攒钱计划目标
    │   ├── NavigationModels.swift     # SidebarDestination 侧边栏目的地枚举
    │   └── Settings.swift             # AIMode / AppTheme / NotificationSettings / AppSettings
    ├── Store/
    │   ├── Store.swift                # @Observable 全局状态：多账本/账户余额/预算/周期/攒钱/统计/搜索/持久化/CSV
    │   ├── NotificationManager.swift  # 本地通知（超支预警 + 每日提醒）
    │   └── ReceiptStore.swift         # 票据图片本地存取
    ├── Theme/
    │   ├── Theme.swift                # 设计系统（语义色/卡片/金额格式化）
    │   └── Theme+GlassComponents.swift# 液态玻璃组件：GlassCard/GlassMenuButton/GlassCircleButton
    ├── AI/
    │   ├── AIExtractor.swift          # 统一入口：本地引擎 / 云端多模态 / 自动路由
    │   ├── ImageBillNormalizer.swift  # 单图单笔归一：多笔合并最终金额、冲突/缺失兜底
    │   ├── BillFieldCatalog.swift     # 支出/收入/转账三场景字段模板与说明
    │   ├── BillOutputParser.swift     # 模型输出容错解析：平衡扫描/截断恢复/宽松 JSON 修复
    │   ├── CloudChatStreamDecoder.swift # OpenAI 兼容 SSE / JSON 响应解码
    │   ├── PromptBuilder.swift        # 云端 + 本地（按模型族）Prompt
    │   └── LocalAI/                   # 端侧离线 AI + 云端引擎适配
    │       ├── LocalAIEngine.swift    # 引擎协议 + 统一路由 + 降级链（识图链 / 问答链）
    │       ├── CloudChatEngine.swift  # 云端 OpenAI 兼容流式对话引擎（SSE）
    │       ├── MiniCPMVEngine.swift    # 离线小模型（经 llama.cpp/mtmd，多模态 + 流式问答）
    │       ├── RuleNLEngine.swift      # 规则引擎：Vision OCR + 正则/中文数字/日期 + 截图提取
    │       ├── LlamaBridge.swift       # 纯 C 桥接 llama/mtmd（import llama）
    │       ├── ModelCatalog.swift      # 离线模型清单（视觉/文本 GGUF，<2GB，魔搭镜像，全部锁定 revision + SHA-256）
    │       ├── ModelOutputStream.swift # 思考/正文通道解码、质量闸门与复读检测
    │       ├── ModelDownloadManager.swift # 下载/断点续传/校验/暂停/删除
    │       └── DiagnosticLog.swift     # 全局诊断日志（设置→关于→诊断日志）
    ├── Entries/                         # 统一入账管线：CaptureExtraction → DraftComposer → EntryValidator → AutoPostPolicy → EntryCommitter
    ├── Assistant/                       # Assistant V2：意图理解、受控查账执行、事实综合分析、对话问答
    ├── Core/                            # 跨进程文件锁、账本存档、云端凭证（Keychain）等基础设施
    ├── Ledger/                          # 纯 Foundation 账本查询与实体解析
    ├── Intents/                         # App Intent（Siri / 快捷指令）
    ├── DebugBridge/                     # 仅 DEBUG 的只读本地调试桥
    ├── llama/                          # 纯 C 桥接层（SwiftPM target「MNShim」）
    │   ├── mn_shim.cpp                 # llama.cpp + mtmd 的多模态推理封装
    │   └── include/                    # mn_shim.h + llama/ggml/mtmd 头 + module.modulemap
    └── Views/
        ├── Components.swift           # 共享组件：TransactionRow / CategoryChip / EmptyStateView
        ├── HomeView.swift             # 主页：大额卡+预算环+隐私眼、按天明细、悬浮记一笔胶囊（图1风格）
        ├── SidebarView.swift          # 左滑抽屉：头像/月历卡/更多功能九宫格/快捷记账（图2风格）
        ├── CalendarCard.swift         # 月历卡：本月热力图 + 累计天数/累计笔数/连续天数
        ├── AddView.swift              # 记一笔（支出/收入/转账 + 账户 + 标签）
        ├── ScanView.swift             # 截图记账（单图单笔、核对修正、票据落盘）
        ├── AssistantSheetView.swift   # AI 助手：查账/记账对话、流式回答、核对与撤销卡片
        ├── AssistantChatModel.swift   # AI 助手会话模型（消息、上下文、确认、待处理图片）
        ├── StatsView.swift            # 统计（趋势折线 + 环形图 + 分类/账户/标签多维度）
        ├── BudgetView.swift           # 预算（总预算进度环 + 分类预算可编辑 + 超支高亮）
        ├── AssetsView.swift           # 资产管理（账户余额 + 净资产 + 编辑）
        ├── SavingsGoalsView.swift     # 攒钱计划（目标进度 + 存入 + 新建/删除）
        ├── RecurringRulesView.swift   # 周期记账规则管理
        ├── SettingsView.swift         # 设置（AI/外观/通知/导入导出/分类/账户/清空）
        ├── BookListView.swift         # 多账本管理（新建/切换/删除）
        └── ...                        # 其余复用组件
```

### 功能清单（对齐 BeeCount / 一木记账）

- **多账本**：日常/旅行等账本隔离，独立流水与预算，随时切换（主页右上「总账本」切换）。
- **三类型交易**：支出 / 收入 / 转账（转账不计入收支、支持转入转出账户）。
- **账户与余额**：现金/银行卡/支付宝/微信，余额 = 初始余额 + 收支聚合；支持**多币种 + 汇率折算**；资产管理页看净资产。
- **标签**：每笔可多标签，支持搜索。
- **截图 AI 记账**：本地 Vision OCR / 云端多模态 / 自动路由；一张图只记一笔，多笔订单合并最终金额。
- **AI 助手**：查账（统计/分类/排行/趋势/预算/账户余额）、记账与修改删除、消费分析与建议；也能回答账本之外的通用问题（离线模型或云端模型），支持多轮上下文追问。
- **预算与超支预警**：月度总预算 + 进度环；**分类预算可编辑**；**本地通知超支推送**。
- **周期记账**：房租/订阅/工资等按每月/周/天自动生成。
- **攒钱计划**：设定目标金额与截止日，记录已攒进度。
- **统计**：按月切换、环形图 + 分类占比 + 日均；**近 6 月收支趋势折线**；**分类/账户/标签多维度**。
- **侧边栏抽屉**：头像 + 月历卡（累计天数/累计笔数/连续天数）+ 更多功能九宫格 + 快捷记账。
- **搜索**：当前账本或**跨账本**，按备注/标签/分类/金额。
- **数据**：CSV **导出 + 导入**；清空数据。
- **外观 / 通知**：跟随系统 / 浅色 / 深色；每日记账提醒（可设时间）+ 预算超支预警。
- **首页大额卡**：支出大数字 + 隐私遮挡（眼睛）+ 预算环 + 收入/结余，月预算一键设置。
- **首次启动**：自动生成示例流水。

---

## 一·五、端侧离线 AI（实现要点）

### 推理后端：官方 llama.xcframework
- `Package.swift` 用 `.binaryTarget` 远程拉取官方 `llama-*.xcframework`（含 Metal，真机 GPU offload、模拟器 CPU）。
- 换版本只改 `url` 与 `checksum`（checksum = 下载 zip 的 SHA256；需 ≥ b9049 以支持 mtmd/MiniCPM-V）。
- `Sources/llama/mn_shim.cpp` 把 llama.cpp + mtmd 的多模态推理封装为纯 C 接口（`mn_load / mn_load_ex / mn_gen_text_ex / mn_gen_image_ex / mn_free`，含 6 个模板族 renderer 与流式生成），Swift 通过 `import llama` 调用，屏蔽版本差异。

### 模型下载（不进安装包）
- 清单见 `ModelCatalog.swift`：6 个视觉 GGUF + 1 个纯文本 GGUF（Qwen3-1.7B），下载体积 <2GB，全部走 ModelScope 魔搭镜像（国内可达）。
- 每个文件都锁定到具体 revision 并带 SHA-256 校验值；下载完成后 `ModelDownloadManager` 做大小与哈希双重校验，支持断点续传、暂停/续传/删除。
- 用户「设置 → 离线模型」手动下载到 `Application Support/Models/<id>/`。
- 未下载/未启用时本地模式自动降级到规则引擎；对话的模型理解/综合分析则需要先下载离线模型或配置云端 API Key。

### 截图识别策略
- 「本地引擎 = 自动」时优先 **Vision OCR + 规则提取**（`RuleNLEngine`）：读数字准、快、跨 App。
- OCR 无结果再降级到视觉小模型（`MiniCPMVEngine`，经 `LlamaBridge` → `mn_gen_image_ex`）；显式选择离线模型时不静默降级到规则引擎。
- 云端模式（或自动模式配了 Key 且云端优先时）用 OpenAI 兼容多模态接口识别；云端失败或未解析出账单时，自动模式会回退到本地引擎。

### 云端模型与 AI 对话
- 云端使用同一个 OpenAI 兼容端点（`/chat/completions`）：
  - 截图识别：`AIExtractor.extractCloud` 发送 `image_url`（base64 JPEG）。
  - 对话/意图理解/综合分析：`CloudChatEngine` 以流式（SSE）接入 `AgentModelProvider`，与本地模型共用空输出降级、超长恢复、取消和诊断链路。
- 路由：`local` 只用本地引擎；`cloud` 只用云端；`auto` 配了 Key 时云端优先、失败自动回退本地；`off` 不调用任何模型。
- API Key 只保存在本机钥匙串（`CloudCredentialStore`），不写入 `moneynote.json`；旧版明文配置会在读取时自动迁移进钥匙串。

### 构建时框架嵌入与权限（重要）
- **Xcode 工程（`scripts/build_xcode.sh`）**：`xcodebuild` 会链接并嵌入 `llama.xcframework`；脚本仍会检查 `MoneyNote.app/Frameworks/llama.framework/llama`，缺失时从 DerivedData 兜底拷贝（否则真机 dyld 找不到 `@rpath/llama.framework/llama`）。相机 / 相册 / 定位三项权限描述写在 `Support/Info.plist` 中，脚本用 `plutil` 校验。
- **xtool 本地链路（`scripts/build_ios.sh`）**：在 `xtool dev build` 之后、打包 ipa 之前，把 `.build/.../llama.framework` 拷入 `xtool/MoneyNote.app/Frameworks/`，并用 `plutil` 向 `Info.plist` 注入 `NSCameraUsageDescription` / `NSPhotoLibraryUsageDescription` / `NSLocationWhenInUseUsageDescription`。

---

## 二、构建环境

项目同时提供 **Xcode 工程** 与 **xtool** 两条构建链路：

- **Xcode 工程（`MoneyNote.xcodeproj` + `scripts/build_xcode.sh`）**：用于 macOS 本地构建、云端 CI 编译打包，直接使用 Xcode 工具链与 iOS SDK。
- **xtool（`scripts/build_ios.sh`）**：只用于本地开发和调试（WSL / macOS 均可），与 `xtool dev run` 真机调试链路保持一致。

| 环境 | 适用场景 | 依赖 |
|------|----------|------|
| **macOS（推荐）** | 本地开发、Xcode 构建、`xtool dev run` 真机调试 | Xcode 26+（含 iOS 26 SDK）；xtool 可选（仅真机调试/本地 xtool 构建需要） |
| **WSL2 / Ubuntu 26.04** | 无 Mac 设备时的本地开发与 xtool 构建 | Swift 6.4.3（swiftly）、xtool 1.24+、Darwin SDK（首次自动下载） |

**云端 CI** 使用 GitHub Actions 托管的 `macos-latest` + Xcode，无需自备 Mac 即可完成自测和编译打包，见下一节。

### 2.1 新设备快速开始（macOS）

```bash
# 1. 克隆仓库（默认开发分支为 main）
git clone https://github.com/hotier/kosmos.git
cd kosmos

# 2. 安装 Xcode（App Store 或 developer.apple.com 下载），首次启动并同意协议
#    确认 iOS SDK 与 Swift 可用
xcrun --sdk iphoneos --show-sdk-path
swift --version

# 3. 运行纯 Foundation 自测
bash scripts/run_tests.sh

# 4. 用 Xcode 编译并打包（生成 xtool/MoneyNote.app 与 xtool/MoneyNote.ipa）
bash scripts/build_xcode.sh

# 5. （可选）仅真机调试 / 本地 xtool 构建时安装 xtool
brew install xtool-org/tap/xtool
xtool --version
```

说明：
- 可直接用 Xcode 打开 `MoneyNote.xcodeproj`（共享 Scheme `MoneyNote`）。
- `xcodebuild` / `xtool dev build` 的普通构建都不需要登录 Apple 账号；只有 `xtool dev run` / 签名安装才需要 `xtool auth login`。
- 需要 Release 配置时：`MONEYNOTE_CONFIGURATION=release bash scripts/build_xcode.sh`（xtool 链路同理）。
- SwiftPM / Xcode 首次构建会自动拉取 `Package.swift` 中声明的官方 `llama.xcframework`（含 checksum 校验）。

### 2.2 WSL2 / Linux（可选）

环境要求：

| 组件 | 版本 | 说明 |
|------|------|------|
| WSL2 发行版 | Ubuntu 26.04 | 发行版名 `Ubuntu-26.04` |
| xtool | 1.24.0+ | 路径 `/usr/local/bin/xtool` |
| Swift | 6.4.3 | 由 swiftly 管理，路径 `~/.local/share/swiftly/bin` |
| Darwin SDK | 自动缓存 | 首次构建由 xtool 下载，缓存在 `~/.swiftpm/swift-sdks/` |
| 代理 | 按需 | 首次下载 SDK / 模型依赖时需要；脚本会自动检测本机 `127.0.0.1:7890` |

在 WSL 内直接运行：

```bash
bash scripts/build_wsl.sh
```

`build_wsl.sh` 会自动把 swiftly 加入 `PATH`、在未配置代理时探测本机 7890 代理，然后调用 `scripts/build_ios.sh`；也支持原样传入 `MONEYNOTE_CONFIGURATION` / `MONEYNOTE_LLAMA_FRAMEWORK` 环境变量。在 Windows 侧调用示例：

```powershell
# 路径按 Windows 仓库位置对应的 /mnt 路径替换；或在 WSL 内直接运行上面的命令
wsl.exe -d Ubuntu-26.04 -- bash /mnt/<盘符>/<仓库路径>/MoneyNote/scripts/build_wsl.sh
```

---

## 三、构建、测试与打包

### 3.1 一键构建脚本

**Xcode 工程（macOS / 云端 CI 使用）：**

```bash
bash scripts/build_xcode.sh
```

脚本会依次：
1. 用 `xcodebuild -project MoneyNote.xcodeproj -scheme MoneyNote -sdk iphoneos` 未签名编译；
2. 把 `DerivedData/Build/Products/<Configuration>-iphoneos/MoneyNote.app` 整理到 `xtool/MoneyNote.app`；
3. 确认 `llama.framework/llama` 位于 `MoneyNote.app/Frameworks/`（缺失时从 DerivedData 兜底拷贝）；
4. 用 `plutil` 校验 `Support/Info.plist` 中的相机 / 相册 / 定位权限描述；
5. 打包 `Payload/MoneyNote.app` 为 `xtool/MoneyNote.ipa`。

**xtool 本地链路（本地开发 / WSL）：**

```bash
bash scripts/build_ios.sh
# 或 WSL 入口（多一层环境初始化）
bash scripts/build_wsl.sh
```

脚本会依次：
1. 执行 `xtool dev build` 生成 `xtool/MoneyNote.app`；
2. 找到 SwiftPM 产出的 `llama.framework` 并嵌入 `xtool/MoneyNote.app/Frameworks/`；
3. 用 `plutil` 注入相机 / 相册 / 定位权限描述到 `Info.plist`；
4. 打包 `Payload/MoneyNote.app` 为 `xtool/MoneyNote.ipa`。

产物（两条链路相同）：
- `xtool/MoneyNote.app` —— 未签名 `.app`，可用于模拟器 / 后续自行签名
- `xtool/MoneyNote.ipa` —— 未签名 `.ipa`，用于分发或重签名（仓库不保存签名证书）

只做编译类型检查：xtool 链路执行到 `xtool dev build` 输出 `Build complete!`，Xcode 链路执行到 `xcodebuild` 输出 `** BUILD SUCCEEDED **` 即可。

### 3.2 本地自测

```bash
bash scripts/run_tests.sh
```

该脚本依次运行 `scripts/test_*.sh` 中全部纯 Foundation 测试（Assistant V2、兼容性、记账管线、账本统计、模型下载队列、云端流式等）。
`scripts/test_entry_runtime.sh` 需要显式传入包含 `Stubs.swift` 和 `Tests.swift` 的测试目录，因此不在批量脚本中运行，单独执行：

```bash
bash scripts/test_entry_runtime.sh <测试目录>
```

### 3.3 GitHub Actions 云端 CI 与编译打包

工作流文件：[`.github/workflows/ios-ci.yml`](.github/workflows/ios-ci.yml)

- **触发**：推送到 `main`、推送 `v*` 标签、针对 `main` 的 Pull Request、或手动 `workflow_dispatch`；仅修改 `docs/`、根目录 `*.md`、`.gitignore`、`.gitattributes` 时不触发。同一分支新推送会取消旧运行。
- **Job 1 `harness-tests`**（`ubuntu-24.04`，Swift 6.1）：执行 `bash scripts/run_tests.sh` 校验全部纯 Foundation 自测。
- **Job 2 `build-ipa`**（`macos-latest`，与 Job 1 并行）：选择最新稳定 Xcode，执行 `bash scripts/build_xcode.sh`，校验 IPA、`llama.framework` 与三项 `Info.plist` 权限后上传产物。
- **产物下载**：在 Actions 运行详情页下载 Artifacts，或使用 CLI：
  ```bash
  gh run download --repo hotier/kosmos --name MoneyNote-ipa-<commit-sha>
  ```
  产物保留 14 天：`MoneyNote-ipa-<sha>`（`.ipa`）与 `MoneyNote-app-<sha>`（`.app.zip`）。
- **GitHub Release**：推送 `v*` 标签（如 `v1.0.0`）时，两个 Job 通过后由 `publish-release` Job 自动创建 Release，使用 Release 配置编译并上传：
  - `MoneyNote-<tag>.ipa`
  - `MoneyNote-<tag>-app.zip`
  - `SHA256SUMS.txt`
  标签含 `-`（如 `v1.0.0-beta.1`）时自动标记为 prerelease；重复运行会更新已有 Release 的附件。
  ```bash
  git tag -a v1.0.0 -m "MoneyNote v1.0.0"
  git push origin v1.0.0
  ```
- **签名说明**：CI 中不保存 Apple 开发者证书，产出为未签名包；真机安装需自行重签名或通过 `xtool auth login && xtool dev run` 部署。

> 开发约定：后续开发直接在主分支 `main` 进行；构建产物（`.build/`、`xtool/`）、模型权重（`*.gguf`、`Models/`）和临时文件不入库。

---

## 四、运行到真机（可选）

xtool 的 `xtool dev run` 可部署到连接的 iOS 设备，需要 Apple Developer 账号完成签名：

```bash
xtool auth login        # 登录开发者账号
xtool devices           # 查看已连接设备
xtool dev run           # 构建并部署
```

Debug 构建还提供默认关闭的只读 Loopback 调试桥，可在 Windows 浏览器查看真机界面、
账本状态、日志与 AI 调用追踪。使用方法和安全边界见
[`docs/Debug只读调试桥.md`](docs/Debug只读调试桥.md)。

---

## 五、关键约定

### 数据模型
- 金额一律以 **分（Int）** 存储，避免浮点误差；展示时 `Money.display` 转元。
- 交易三类型：`expense` / `income` / `transfer`。**转账不计入收支统计**（`signedCents == 0`）。
- "转账" 使用独立分类池（`trf_default`），不会误归到支出/收入分类。

### 持久化
- 全量快照存 `ApplicationSupport/moneynote.json`，采用 **200ms 去抖**合并写盘；切后台时 `flush()` 立即落盘。
- 票据图片存 `ApplicationSupport/Receipts/`，交易只保存相对文件名。

### AI 识别与对话
- 四模式：`本地` / `云端`（OpenAI 兼容多模态）/ `自动`（有 Key 云端优先，否则本地）/ `关闭`；同一模式同时约束截图识别与 AI 对话。
- 本地引擎选择：`自动(推荐)` / `离线模型` / `系统模型` / `规则引擎`。`自动` 识图先跑「Vision OCR + 规则提取」，无结果再降级到 **离线小模型 → 规则**；`系统模型` 选项当前由规则引擎兜底；显式选择离线模型时只使用该模型。
- 离线小模型（视觉模型识图 + 流式问答，纯文本模型仅问答）经官方 `llama.xcframework`（llama.cpp + mtmd）端侧推理；**模型权重不进安装包**，由用户在「设置 → 离线模型」按需下载到沙盒。
- 默认云端模型为智谱 `glm-4v-flash`，可换任意 OpenAI 兼容服务（Base URL / API Key / 模型名均在「设置 → AI 记账」）。API Key 存钥匙串，不写账本文件。
- 识别明细（OCR 全文 / 模型原始输出 / 笔数 / 耗时 / 模型名）可在 **设置 → 关于 → 诊断日志** 查看与复制。

---

## 六、UI 设计规范

本项目遵循 Apple Human Interface Guidelines、`ios-application-dev`、`swiftui-pro`、`coding-best-practices` 技能规范：

- **导航**：主页 `HomeView` + 左侧抽屉 `SidebarView`（头像/月历卡/功能宫格/快捷记账/设置/AI 助手）+ `NavigationStack` 原生功能页与返回按钮；AI 助手与手动记账用 `.sheet` 呈现。
- **液态玻璃（iOS 26 Liquid Glass）**：功能层（浮层、卡片、FAB）使用原生 `.glassEffect(.regular.tint(...).interactive(), in:)`；内容卡片用 `Color(.secondarySystemGroupedBackground)` 保持可读性，避免全场玻璃噪音。已用 `GlassEffectContainer` / `glassEffectUnion` 支持合并。低版本自动回退 `ultraThinMaterial`（`GlassCard` 封装统一处理）。
- **字体**：全部使用语义文本样式（`.largeTitle` / `.body` / `.caption` 等），支持 Dynamic Type 至无障碍字号。
- **配色**：以语义系统色为主（`.primary` / `.secondary` / `Color(.systemBackground)` 等）；自定义品牌色提供明暗两套变体（`Color(light:dark:)`），自动适配深色模式。沿用 `swiftui-pro` 规范：`.foregroundStyle` 而非 `.foregroundColor`。
- **触控**：可点击元素 ≥ 44pt；主操作放在拇指区。
- **无障碍**：所有图标按钮带 `.accessibilityLabel`；列表行 `.accessibilityElement(children: .combine)` 合并朗读；金额使用等宽数字 `.monospacedDigit()`。
- **删除确认**：破坏性操作使用 `.destructive` 角色 + `.alert` / `.confirmationDialog`。
- **并发**：`@Observable @MainActor` 的 Store 单源，遵循 `swift-concurrency` 规范；模型 `Sendable`。

### 已核验的液态玻璃 API（iPhoneOS27.1 SDK 实测编译通过）

```swift
// 基础玻璃形状
Shape().fill(.clear).glassEffect(.regular, in: shape)
// 带色 + 交互
Shape().fill(.clear).glassEffect(.regular.tint(.orange).interactive(), in: shape)
// 合并多个玻璃元素
GlassEffectContainer(spacing: 20) { /* ... */ }
```

---

## 七、常见问题

| 现象 | 原因 | 处理 |
|------|------|------|
| `Failed to obtain Swift version` | Linux/WSL 下 xtool 找不到 swift | 确保 `~/.local/share/swiftly/bin` 在 PATH 中（`build_wsl.sh` 已处理） |
| 首次构建卡住 | WSL 下正在下载 Darwin SDK | 配置代理 `http_proxy/https_proxy` 后重试；macOS 直接使用 Xcode SDK |
| `wsl: Failed to translate '\WINDOWS'` | Windows PATH 泄漏进 WSL | 用 `env -i` 清空环境再进 WSL，或直接调用 `scripts/build_wsl.sh` |
| macOS 报找不到 iOS SDK | 未安装或未选择 Xcode | 安装 Xcode 26+ 并确认 `xcrun --sdk iphoneos --show-sdk-path` 有输出 |
| CI 找不到 Xcode / iOS 26 SDK | runner 或 `setup-xcode` 选择的 Xcode 过旧 | 工作流已选择 `latest-stable`；本地确认 `xcodebuild -version` 与 `xcrun --sdk iphoneos --show-sdk-version` ≥ 26 |
| CI Linux 自测 `Setup Swift` 报 Ubuntu 版本不支持 | `ubuntu-latest` 镜像版本过新 | 工作流已固定 `runs-on: ubuntu-24.04` |
| 引号语法错误 | 内联命令里含特殊字符 | 使用 `scripts/build_wsl.sh` / `scripts/build_ios.sh` 脚本文件而非内联 |
