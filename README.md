# MoneyNote 开发文档

原生 SwiftUI 记账 App（iOS 26+ / Liquid Glass）。数据本地优先，支持多账本、手动记账、截图 AI 识别记账、预算超支预警、多维度统计与 CSV 导出。功能对齐 BeeCount，UI 采用 iOS 26 液态玻璃设计语言。

---

## 一、项目结构

```
MoneyNote/
├── Package.swift                      # SwiftPM 清单（iOS 26 部署目标）
├── xtool.yml                          # xtool 配置（bundleID）
├── scripts/
│   └── build_wsl.sh                   # WSL 构建 + 打包 ipa 脚本
├── xtool/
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
    │   └── Theme+GlassComponents.swift# 液态玻璃组件：GlassCard/GlassMenuButton/GlassCircleButton/GlassSegmented
    ├── AI/
    │   ├── AIExtractor.swift          # 本地 Vision OCR + 云端多模态 + 自动路由
    │   └── PromptBuilder.swift        # 云端 Prompt（多笔 / AA / 币种）
    └── Views/
        ├── Components.swift           # 共享组件：TransactionRow / CategoryChip / MonthPickerMenu / EmptyStateView
        ├── HomeView.swift             # 主页：大额卡+预算环+隐私眼、按天明细、悬浮记一笔胶囊（图1风格）
        ├── SidebarView.swift          # 左滑抽屉：头像/月历卡/更多功能九宫格/快捷记账（图2风格）
        ├── CalendarCard.swift         # 月历卡：本月日历 + 记录天数/总记录/连续天数
        ├── AddView.swift              # 记一笔 / 编辑（支出/收入/转账 + 账户 + 标签）
        ├── ScanView.swift             # 截图记账（多笔核对、单笔删除、票据落盘）
        ├── AssistantChatView.swift    # AI 助手：自然语言文字记账聊天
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
- **截图 AI 记账**：本地 Vision OCR / 云端多模态 / 自动路由，多笔识别 + 逐笔核对。
- **AI 助手**：自然语言文字记账（如「午饭25」→ 解析 → 确认入账）。
- **预算与超支预警**：月度总预算 + 进度环；**分类预算可编辑**；**本地通知超支推送**。
- **周期记账**：房租/订阅/工资等按每月/周/天自动生成。
- **攒钱计划**：设定目标金额与截止日，记录已攒进度。
- **统计**：按月切换、环形图 + 分类占比 + 日均；**近 6 月收支趋势折线**；**分类/账户/标签多维度**。
- **侧边栏抽屉**：头像 + 月历卡（记录天数/总记录/连续天数）+ 更多功能九宫格 + 快捷记账。
- **搜索**：当前账本或**跨账本**，按备注/标签/分类/金额。
- **数据**：CSV **导出 + 导入**；清空数据。
- **外观 / 通知**：跟随系统 / 浅色 / 深色；每日记账提醒（可设时间）+ 预算超支预警。
- **首页大额卡**：支出大数字 + 隐私遮挡（眼睛）+ 预算环 + 收入/结余，月预算一键设置。
- **首次启动**：自动生成示例流水。

---

## 二、构建环境

本项目使用 [xtool](https://github.com/xtool-org/xtool)（Linux 上的 Xcode 替代品）在 **WSL2** 中交叉编译 iOS App，无需 macOS。

### 环境要求

| 组件 | 版本 | 说明 |
|------|------|------|
| WSL2 发行版 | Ubuntu 26.04 | 发行版名 `Ubuntu-26.04` |
| xtool | 1.24.0 | 路径 `/usr/local/bin/xtool` |
| Swift | 6.4.3 | 由 swiftly 管理，路径 `~/.local/share/swiftly/bin` |
| Darwin SDK | 自动缓存 | 首次构建由 xtool 下载，缓存在 `~/.swiftpm/swift-sdks/` |
| 代理 | `127.0.0.1:7890` | 仅首次下载 SDK 需要，缓存后可去掉 |

### 前置检查

在 WSL 内执行：

```bash
xtool --version         # 应输出 xtool 1.24.0
swift --version         # 应输出 Swift 6.4.3
ls ~/.swiftpm/swift-sdks/darwin.artifactbundle   # Darwin SDK 是否已缓存
```

---

## 三、构建与打包

### 方式一：一键脚本（推荐）

在 **Windows 侧** PowerShell / Git Bash 调用：

```powershell
wsl.exe -d Ubuntu-26.04 -- env -i HOME=/home/moros `
  PATH=/home/moros/.local/share/swiftly/bin:/usr/local/bin:/usr/bin:/bin `
  http_proxy=http://127.0.0.1:7890 https_proxy=http://127.0.0.1:7890 `
  bash /mnt/d/my-project/MoneyNote/scripts/build_wsl.sh
```

脚本会依次：编译 → 生成 `xtool/MoneyNote.app` → 打包 `xtool/MoneyNote.ipa`。

### 方式二：手动分步

```bash
# 进入 WSL
wsl -d Ubuntu-26.04

# 配置环境
export PATH="$HOME/.local/share/swiftly/bin:$PATH"
export http_proxy=http://127.0.0.1:7890 https_proxy=http://127.0.0.1:7890
cd /mnt/d/my-project/MoneyNote

# 编译（生成 xtool/MoneyNote.app）
xtool dev build

# 打包 ipa（ipa = Payload/MoneyNote.app 的 zip）
cd xtool
rm -rf Payload MoneyNote.ipa
mkdir -p Payload && cp -r MoneyNote.app Payload/
zip -qry MoneyNote.ipa Payload
rm -rf Payload
```

产物：
- `xtool/MoneyNote.app` —— 可直接用于模拟器 / 侧载
- `xtool/MoneyNote.ipa` —— 安装包

### 只做编译类型检查

`xtool dev build` 本身即完整的 SwiftPM 编译（针对 iOS Darwin SDK），任何类型错误都会在此之前报出。若只想验证代码能否编译，执行到 `xtool dev build` 输出 `Build complete!` 即可。

---

## 四、运行到真机（可选）

xtool 的 `xtool dev run` 可部署到连接的 iOS 设备，需要 Apple Developer 账号完成签名：

```bash
xtool auth login        # 登录开发者账号
xtool devices           # 查看已连接设备
xtool dev run           # 构建并部署
```

---

## 五、关键约定

### 数据模型
- 金额一律以 **分（Int）** 存储，避免浮点误差；展示时 `Money.display` 转元。
- 交易三类型：`expense` / `income` / `transfer`。**转账不计入收支统计**（`signedCents == 0`）。
- "转账" 使用独立分类池（`trf_default`），不会误归到支出/收入分类。

### 持久化
- 全量快照存 `ApplicationSupport/moneynote.json`，采用 **200ms 去抖**合并写盘；切后台时 `flush()` 立即落盘。
- 票据图片存 `ApplicationSupport/Receipts/`，交易只保存相对文件名。

### AI 识别
- 三模式：`本地`（Vision OCR + 正则兜底）/ `云端`（OpenAI 兼容多模态）/ `自动`（本地优先，失败转云端）。
- 默认云端为智谱 GLM-4V，可换任意 OpenAI 兼容服务。API Key 存本地设置。

---

## 六、UI 设计规范

本项目遵循 Apple Human Interface Guidelines、`ios-application-dev`、`swiftui-pro`、`coding-best-practices` 技能规范：

- **导航**：标准 `TabView` 四 Tab（流水 / 统计 / 预算 / 设置）+ `NavigationStack` 大标题；不使用自绘导航或汉堡菜单。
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
| `Failed to obtain Swift version` | xtool 找不到 swift | 确保 `~/.local/share/swiftly/bin` 在 PATH 中 |
| 首次构建卡住 | 正在下载 Darwin SDK | 配置代理 `http_proxy/https_proxy` 后重试 |
| `wsl: Failed to translate '\WINDOWS'` | Windows PATH 泄漏进 WSL | 用 `env -i` 清空环境再进 WSL（见一键脚本） |
| 引号语法错误 | 内联命令里含特殊字符 | 使用 `scripts/build_wsl.sh` 脚本文件而非内联 |
