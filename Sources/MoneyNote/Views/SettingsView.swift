import SwiftUI

// MARK: - 设置页
/// 全局设置：AI 记账 / 外观 / 通知 / 关于。
/// 通过 @Environment 注入的 Store 读写，所有写操作走 store 的公开契约方法。
struct SettingsView: View {
    @Environment(Store.self) private var store
    @State private var modelManager = ModelDownloadManager.shared
    @State private var showOfflineModelRequired = false
    @State private var openLocalModels = false

    var body: some View {
        Group {
            Form {
                aiSection
                entryDefaultsSection
                appearanceSection
                notificationSection
                locationSection
#if DEBUG
                DebugBridgeSettingsSection()
#endif
                aboutSection
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(isPresented: $openLocalModels) {
                LocalModelView()
            }
        }
        .alert("还没有可用的离线模型", isPresented: $showOfflineModelRequired) {
            Button("去管理") {
                openLocalModels = true
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("请先在「下载/管理离线模型」中下载并启用一款适配本机的模型。")
        }
    }

    // MARK: - 自动记账回填
    private var entryDefaultsSection: some View {
        Section {
            Picker("默认账户", selection: defaultAccountBinding) {
                Text("不设置").tag(Optional<String>.none)
                ForEach(store.accounts) { account in
                    Text(account.name).tag(Optional(account.id))
                }
            }
            Picker("默认支出分类", selection: defaultExpenseCategoryBinding) {
                Text("不设置").tag(Optional<String>.none)
                ForEach(store.categories(of: .expense)) { category in
                    Text(category.name).tag(Optional(category.id))
                }
            }
            Picker("默认收入分类", selection: defaultIncomeCategoryBinding) {
                Text("不设置").tag(Optional<String>.none)
                ForEach(store.categories(of: .income)) { category in
                    Text(category.name).tag(Optional(category.id))
                }
            }
        } header: {
            Text("自动记账回填")
        } footer: {
            Text(
                "AI 只在用户明确输入、票据提取或高一致历史偏好都无法确定账户/分类时使用这里的默认值；"
                    + "未设置且无法唯一确定时会进入核对，不会擅自选择第一个账户或「其他」分类。"
            )
        }
    }

    private var defaultAccountBinding: Binding<String?> {
        Binding(
            get: { store.settings.defaultAccountId },
            set: { value in
                var settings = store.settings
                settings.defaultAccountId = value
                store.updateSettings(settings)
            }
        )
    }

    private var defaultExpenseCategoryBinding: Binding<String?> {
        Binding(
            get: { store.settings.defaultExpenseCategoryId },
            set: { value in
                var settings = store.settings
                settings.defaultExpenseCategoryId = value
                store.updateSettings(settings)
            }
        )
    }

    private var defaultIncomeCategoryBinding: Binding<String?> {
        Binding(
            get: { store.settings.defaultIncomeCategoryId },
            set: { value in
                var settings = store.settings
                settings.defaultIncomeCategoryId = value
                store.updateSettings(settings)
            }
        )
    }

    // MARK: - AI 记账
    private var aiSection: some View {
        Section {
            Picker("记账模式", selection: aiModeBinding) {
                ForEach(AIMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            // 本地模式：本地引擎（固定 4 项）+ 下方「离线模型」选择具体已下载模型 + 离线模型管理
            if store.settings.ai.mode == .local || store.settings.ai.mode == .auto {
                let availableModels = selectableOfflineModels

                Picker("本地引擎", selection: aiLocalEngineBinding) {
                    ForEach(LocalEngineKind.allCases) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }

                // 选具体离线模型（已下载的）：仅当本地引擎=离线模型，或已选过模型时显示
                if store.settings.ai.localEngine == .miniCPMV || store.settings.ai.selectedModelId != nil {
                    if availableModels.isEmpty {
                        LabeledContent {
                            Text("暂无可用模型")
                                .foregroundStyle(.secondary)
                        } label: {
                            Label("离线模型", systemImage: "cpu")
                        }
                    } else {
                        Picker("离线模型", selection: availableOfflineModelPickerBinding) {
                            if normalizedOfflineModelId == nil {
                                Text("请选择可用模型").tag(Optional<String>.none)
                            }
                            ForEach(availableModels) { model in
                                Text(offlineModelLabel(model))
                                    .tag(Optional(model.id))
                            }
                        }
                        if let warning = selectedOfflineModelWarning {
                            Label(warning, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(Theme.danger)
                        }
                    }
                }
                if store.settings.ai.localEngine == .miniCPMV,
                   availableModels.isEmpty {
                    Label("离线模型引擎暂不可用，请下载模型或改选其他引擎", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                }

                NavigationLink {
                    LocalModelView()
                } label: {
                    LabeledContent {
                        Text(offlineModelStatusText)
                            .foregroundStyle(.secondary)
                    } label: {
                        Label("下载/管理离线模型", systemImage: "arrow.down.circle")
                    }
                }
            }

            if store.settings.ai.mode == .cloud || store.settings.ai.mode == .auto {
                SecureField("API Key", text: aiAPIKeyBinding)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Base URL", text: aiBaseURLBinding)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("云端模型", text: aiModelBinding)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
        } header: {
            Text("AI 记账")
        } footer: {
            Text("「本地」全部在设备端离线运行：规则引擎零下载即用；系统模型为 iOS 26 内置；离线模型需先下载并适配本机，标有「仅文字」的模型不能识别截图。固定选择「离线模型」时只使用所选模型；未就绪时请改选「自动(推荐)」、系统模型或规则引擎。「云端」调用下方配置的 OpenAI 兼容多模态接口，同时用于截图识别与 AI 对话；「自动」有 Key 时云端优先、否则本地兜底；「关闭」不做识别也不调用模型。API Key 只保存在本机钥匙串，不写入账本文件。")
        }
    }

    private var aiLocalEngineBinding: Binding<LocalEngineKind> {
        Binding(
            get: { store.settings.ai.localEngine },
            set: { kind in
                var s = store.settings
                if kind == .miniCPMV {
                    guard let model = preferredOfflineModel else {
                        showOfflineModelRequired = true
                        return
                    }
                    s.ai.selectedModelId = model.id
                }
                s.ai.localEngine = kind
                store.updateSettings(s)
            }
        )
    }

    private var offlineModelStatusText: String {
        if let selectedId = store.settings.ai.selectedModelId {
            guard let model = ModelCatalog.model(selectedId) else {
                return "当前模型已失效"
            }
            guard modelManager.isReady(model) else { return "当前模型未就绪" }
            guard ModelCatalog.isCompatibleWithThisDevice(model) else { return "当前模型内存不足" }
            return offlineModelLabel(model)
        }
        let readyCount = ModelCatalog.builtin.filter {
            modelManager.isReady($0) && ModelCatalog.isCompatibleWithThisDevice($0)
        }.count
        return readyCount == 0 ? "未下载" : "已下载 \(readyCount) 个"
    }

    private var selectableOfflineModels: [ModelDescriptor] {
        let selectedId = store.settings.ai.selectedModelId
        return ModelCatalog.builtin.filter { model in
            guard modelManager.isReady(model),
                  ModelCatalog.isCompatibleWithThisDevice(model) else {
                return false
            }
            return model.isVision || model.id == selectedId
        }
    }

    private var preferredOfflineModel: ModelDescriptor? {
        if let selected = selectableOfflineModels.first(where: {
            $0.id == store.settings.ai.selectedModelId
        }) {
            return selected
        }
        return selectableOfflineModels.first { $0.isVision && !$0.isCandidate }
            ?? selectableOfflineModels.first { $0.isVision }
    }

    private func offlineModelLabel(_ model: ModelDescriptor) -> String {
        var label = model.isVision ? model.displayName : "\(model.displayName)（仅文字）"
        if model.isCandidate {
            label += "（候选）"
        }
        return label
    }

    private var normalizedOfflineModelId: String? {
        let selectedId = store.settings.ai.selectedModelId
        return selectableOfflineModels.contains { $0.id == selectedId } ? selectedId : nil
    }

    private var availableOfflineModelPickerBinding: Binding<String?> {
        Binding(
            get: { normalizedOfflineModelId },
            set: { id in
                var s = store.settings
                s.ai.selectedModelId = id
                if id != nil { s.ai.localEngine = .miniCPMV }
                store.updateSettings(s)
            }
        )
    }

    private var selectedOfflineModelWarning: String? {
        if let selectedId = store.settings.ai.selectedModelId {
            guard let model = ModelCatalog.model(selectedId) else {
                return "当前所选模型已失效，请重新选择"
            }
            guard modelManager.isReady(model) else {
                return "当前所选模型尚未就绪，请重新选择或等待下载完成"
            }
            guard ModelCatalog.isCompatibleWithThisDevice(model) else {
                return "当前所选模型内存不足，请重新选择"
            }
            return nil
        }
        return store.settings.ai.localEngine == .miniCPMV ? "请选择一款可用模型" : nil
    }

    private var aiModeBinding: Binding<AIMode> {
        Binding(
            get: { store.settings.ai.mode },
            set: { newMode in
                var s = store.settings
                s.ai.mode = newMode
                store.updateSettings(s)
            }
        )
    }

    private var aiAPIKeyBinding: Binding<String> {
        Binding(
            get: { store.settings.ai.cloudAPIKey },
            set: { value in
                var s = store.settings
                s.ai.cloudAPIKey = value
                store.updateSettings(s)
            }
        )
    }

    private var aiBaseURLBinding: Binding<String> {
        Binding(
            get: { store.settings.ai.cloudBaseURL },
            set: { value in
                var s = store.settings
                s.ai.cloudBaseURL = value
                store.updateSettings(s)
            }
        )
    }

    private var aiModelBinding: Binding<String> {
        Binding(
            get: { store.settings.ai.cloudModel },
            set: { value in
                var s = store.settings
                s.ai.cloudModel = value
                store.updateSettings(s)
            }
        )
    }

    // MARK: - 外观
    private var appearanceSection: some View {
        Section {
            Picker("主题", selection: themeBinding) {
                ForEach(AppTheme.allCases) { theme in
                    Text(theme.rawValue).tag(theme)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("外观")
        } footer: {
            Text("「跟随系统」随 iOS 深浅色自动切换；也可强制浅色或深色。")
        }
    }

    private var themeBinding: Binding<AppTheme> {
        Binding(
            get: { store.settings.theme },
            set: { newTheme in
                var s = store.settings
                s.theme = newTheme
                store.updateSettings(s)
            }
        )
    }

    // MARK: - 通知
    private var notificationSection: some View {
        Section {
            Toggle("每日记账提醒", isOn: dailyReminderBinding)
                .tint(Theme.accent)

            if store.settings.notifications.dailyReminderEnabled {
                DatePicker(
                    "提醒时间",
                    selection: reminderTimeBinding,
                    displayedComponents: .hourAndMinute
                )
            }

            Toggle("预算超支预警", isOn: budgetAlertsBinding)
                .tint(Theme.accent)
        } header: {
            Text("通知")
        } footer: {
            Text("每日提醒会在设定时间提示你记账；预算超支预警在某月支出超过预算时发送一次本地通知。开启提醒需授予通知权限。")
        }
    }

    private var dailyReminderBinding: Binding<Bool> {
        Binding(
            get: { store.settings.notifications.dailyReminderEnabled },
            set: { enabled in
                var s = store.settings
                s.notifications.dailyReminderEnabled = enabled
                store.updateSettings(s)
                if enabled {
                    Task {
                        let granted = await NotificationManager.shared.requestAuthorization()
                        if granted {
                            await NotificationManager.shared.scheduleDailyReminder(
                                hour: s.notifications.dailyReminderHour,
                                minute: s.notifications.dailyReminderMinute
                            )
                        }
                    }
                } else {
                    NotificationManager.shared.cancelDailyReminder()
                }
            }
        )
    }

    private var reminderTimeBinding: Binding<Date> {
        Binding(
            get: {
                var comps = DateComponents()
                comps.hour = store.settings.notifications.dailyReminderHour
                comps.minute = store.settings.notifications.dailyReminderMinute
                return Calendar.current.date(from: comps) ?? Date()
            },
            set: { newDate in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: newDate)
                var s = store.settings
                s.notifications.dailyReminderHour = parts.hour ?? 21
                s.notifications.dailyReminderMinute = parts.minute ?? 0
                store.updateSettings(s)
                if s.notifications.dailyReminderEnabled {
                    Task {
                        await NotificationManager.shared.scheduleDailyReminder(
                            hour: s.notifications.dailyReminderHour,
                            minute: s.notifications.dailyReminderMinute
                        )
                    }
                }
            }
        )
    }

    private var budgetAlertsBinding: Binding<Bool> {
        Binding(
            get: { store.settings.notifications.budgetAlertsEnabled },
            set: { enabled in
                var s = store.settings
                s.notifications.budgetAlertsEnabled = enabled
                store.updateSettings(s)
                if enabled {
                    Task { _ = await NotificationManager.shared.requestAuthorization() }
                }
            }
        )
    }

    // MARK: - 记录地点
    private var locationSection: some View {
        Section {
            Toggle("记账时自动记录地点", isOn: locationEnabledBinding)
                .tint(Theme.accent)
        } header: {
            Text("记录地点")
        } footer: {
            Text("开启后，记账时会读取手机定位并反地理编码成地名，填入该笔「记录地点」。首次使用会请求定位权限，只在记账那一刻取一次。")
        }
    }

    private var locationEnabledBinding: Binding<Bool> {
        Binding(
            get: { store.settings.locationEnabled },
            set: { enabled in
                var s = store.settings
                s.locationEnabled = enabled
                store.updateSettings(s)
                if enabled {
                    // 提前按需请求定位权限（拒绝也不影响，save 时取不到就留空）
                    Task { _ = await LocationService.shared.currentPlaceName() }
                }
            }
        )
    }

    // MARK: - 关于
    private var aboutSection: some View {
        Section {
            LabeledContent("应用", value: "MoneyNote")
            LabeledContent("版本", value: Self.appVersion)
            LabeledContent("构建", value: Self.buildNumber)
            NavigationLink {
                DiagnosticLogView()
            } label: {
                Label("诊断日志", systemImage: "doc.text.magnifyingglass")
            }
        } header: {
            Text("关于")
        } footer: {
            Text("MoneyNote · 简洁的本地记账应用。识别异常时可进「诊断日志」查看 AI 识别明细（模型输出/笔数/耗时），便于反馈排查。")
        }
    }

    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    private static var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }
}
