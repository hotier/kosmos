import Foundation

// MARK: - AI 配置（本地 / 云端 / 自动 / 关闭）
enum AIMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case local = "本地"
    case cloud = "云端"
    case auto = "自动"
    case off = "关闭"

    var id: String { rawValue }
}

// MARK: - 本地引擎选择
// 「本地」模式下的具体引擎。auto 会按 离线小模型(MiniCPM-V) > 系统模型 > 规则引擎 的顺序逐级降级。
enum LocalEngineKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto = "自动(推荐)"
    case miniCPMV = "离线模型"
    case foundationModels = "系统模型"
    case rule = "规则引擎"

    var id: String { rawValue }
}

struct AISettings: Codable, Sendable {
    var mode: AIMode = .auto
    var cloudBaseURL: String = "https://open.bigmodel.cn/api/paas/v4"
    var cloudAPIKey: String = ""
    var cloudModel: String = "glm-4v-flash"

    /// 本地模式下使用的引擎（向后兼容：旧数据缺此字段时用默认值 .auto）
    var localEngine: LocalEngineKind = .auto
    /// 已下载并选用中的离线模型 id（对应 ModelCatalog 中的模型组）
    var selectedModelId: String? = nil

    // 手写 decode：新增字段全部 decodeIfPresent + 默认值，保证旧 JSON 无损升级。
    init() {}

    enum CodingKeys: String, CodingKey {
        case mode, cloudBaseURL, cloudAPIKey, cloudModel, localEngine, selectedModelId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(AIMode.self, forKey: .mode) ?? .auto
        cloudBaseURL = try c.decodeIfPresent(String.self, forKey: .cloudBaseURL) ?? "https://open.bigmodel.cn/api/paas/v4"
        cloudAPIKey = try c.decodeIfPresent(String.self, forKey: .cloudAPIKey) ?? ""
        cloudModel = try c.decodeIfPresent(String.self, forKey: .cloudModel) ?? "glm-4v-flash"
        localEngine = try c.decodeIfPresent(LocalEngineKind.self, forKey: .localEngine) ?? .auto
        selectedModelId = try c.decodeIfPresent(String.self, forKey: .selectedModelId)
    }
}

// MARK: - 外观主题
enum AppTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case system = "跟随系统"
    case light = "浅色"
    case dark = "深色"

    var id: String { rawValue }
}

// MARK: - 通知设置
struct NotificationSettings: Codable, Sendable {
    /// 预算超支时本地通知预警
    var budgetAlertsEnabled: Bool = false
    /// 每日记账提醒
    var dailyReminderEnabled: Bool = false
    /// 每日提醒时间（小时，0-23）
    var dailyReminderHour: Int = 21
    var dailyReminderMinute: Int = 0
}

struct AppSettings: Codable, Sendable {
    var ai: AISettings = AISettings()
    /// 当前选中的账本 id
    var currentBookId: String = "book_daily"
    var hapticsEnabled: Bool = true
    /// 外观主题
    var theme: AppTheme = .system
    /// 通知设置
    var notifications: NotificationSettings = NotificationSettings()
    /// 记账时自动读取手机定位作为「记录地点」（需用户开启并授权定位）
    var locationEnabled: Bool = false
    /// 自动记账时仅使用用户明确配置的默认值；未配置时由历史偏好回填或进入核对。
    var defaultAccountId: String? = nil
    var defaultExpenseCategoryId: String? = nil
    var defaultIncomeCategoryId: String? = nil
    var defaultTransferCategoryId: String? = nil
    var defaultFromAccountId: String? = nil
    var defaultToAccountId: String? = nil

    init() {}

    enum CodingKeys: String, CodingKey {
        case ai, currentBookId, hapticsEnabled, theme, notifications, locationEnabled
        case defaultAccountId, defaultExpenseCategoryId, defaultIncomeCategoryId
        case defaultTransferCategoryId, defaultFromAccountId, defaultToAccountId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ai = try container.decodeIfPresent(AISettings.self, forKey: .ai) ?? AISettings()
        currentBookId = try container.decodeIfPresent(String.self, forKey: .currentBookId) ?? "book_daily"
        hapticsEnabled = try container.decodeIfPresent(Bool.self, forKey: .hapticsEnabled) ?? true
        theme = try container.decodeIfPresent(AppTheme.self, forKey: .theme) ?? .system
        notifications = try container.decodeIfPresent(NotificationSettings.self, forKey: .notifications) ?? NotificationSettings()
        locationEnabled = try container.decodeIfPresent(Bool.self, forKey: .locationEnabled) ?? false
        defaultAccountId = try container.decodeIfPresent(String.self, forKey: .defaultAccountId)
        defaultExpenseCategoryId = try container.decodeIfPresent(String.self, forKey: .defaultExpenseCategoryId)
        defaultIncomeCategoryId = try container.decodeIfPresent(String.self, forKey: .defaultIncomeCategoryId)
        defaultTransferCategoryId = try container.decodeIfPresent(String.self, forKey: .defaultTransferCategoryId)
        defaultFromAccountId = try container.decodeIfPresent(String.self, forKey: .defaultFromAccountId)
        defaultToAccountId = try container.decodeIfPresent(String.self, forKey: .defaultToAccountId)
    }
}
