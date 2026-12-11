import SwiftUI

// MARK: - 设置页
/// 全局设置：AI 记账 / 外观 / 通知 / 关于。
/// 通过 @Environment 注入的 Store 读写，所有写操作走 store 的公开契约方法。
struct SettingsView: View {
    @Environment(Store.self) private var store
    @State private var modelManager = ModelDownloadManager.shared

    var body: some View {
        Group {
            Form {
                aiSection
                appearanceSection
                notificationSection
                aboutSection
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
        }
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

            // 本地模式：引擎选择 + 已下载模型选择 + 离线模型管理
            if store.settings.ai.mode == .local || store.settings.ai.mode == .auto {
                Picker("本地引擎", selection: aiLocalEngineBinding) {
                    ForEach(LocalEngineKind.allCases) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }

                // 已下载（就绪）的离线模型：可直接在此选择使用
                let readyModels = ModelCatalog.builtin.filter { modelManager.isReady($0) }
                if readyModels.isEmpty {
                    LabeledContent {
                        Text("暂无已下载模型")
                            .foregroundStyle(.secondary)
                    } label: {
                        Label("离线模型", systemImage: "cpu")
                    }
                } else {
                    Picker("离线模型", selection: aiSelectedModelBinding) {
                        ForEach(readyModels) { model in
                            Text(model.displayName).tag(Optional(model.id))
                        }
                    }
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
                TextField("视觉模型", text: aiModelBinding)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
        } header: {
            Text("AI 记账")
        } footer: {
            Text("「本地」全部在设备端离线运行：规则引擎零下载即用；系统模型为 iOS 26 内置；离线小模型（如 VisionPsy2-850M / MiniCPM-V）需先在「下载/管理离线模型」中下载，就绪后可在「离线模型」选择器直接选用。「云端」调用下方配置的视觉大模型接口；「自动」有 Key 时云端优先、否则本地兜底；「关闭」不做识别。API Key 仅保存在本机。")
        }
    }

    /// 选择已就绪的离线模型 → 同步设置 selectedModelId 并把本地引擎切到离线小模型
    private var aiSelectedModelBinding: Binding<String?> {
        Binding(
            get: { store.settings.ai.selectedModelId },
            set: { id in
                var s = store.settings
                s.ai.selectedModelId = id
                if id != nil { s.ai.localEngine = .miniCPMV }
                store.updateSettings(s)
            }
        )
    }

    private var offlineModelStatusText: String {
        guard let model = ModelCatalog.model(store.settings.ai.selectedModelId)
                ?? ModelCatalog.builtin.first else { return "未配置" }
        return ModelDownloadManager.shared.isReady(model) ? "已就绪" : "未下载"
    }

    private var aiLocalEngineBinding: Binding<LocalEngineKind> {
        Binding(
            get: { store.settings.ai.localEngine },
            set: { kind in
                var s = store.settings
                s.ai.localEngine = kind
                store.updateSettings(s)
            }
        )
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
