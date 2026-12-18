import Foundation

struct DiagnosticReportSnapshot: Sendable {
    var generatedAt: Date = Date()
    var appVersion: String = "?"
    var appBuild: String = "?"
    var operatingSystem: String = "?"
    var deviceType: String = "未知设备"
    var ai: DiagnosticAISnapshot = DiagnosticAISnapshot()
    var models: [DiagnosticModelSnapshot] = []
    var ledger: DiagnosticLedgerSnapshot = DiagnosticLedgerSnapshot()
    var journal: DiagnosticJournalSnapshot = DiagnosticJournalSnapshot()
    var logEntries: [DiagnosticLogEntrySnapshot] = []
    var sensitiveValues: [String] = []
}

struct DiagnosticAISnapshot: Sendable {
    var mode: String = "未配置"
    var localEngine: String = "未配置"
    var selectedModelID: String?
    var modelCapability: String?
    var thinkingSummary: String?
    var samplingSummary: String?
    var contextSummary: String?
    var cloudModelID: String?
    var cloudKeyConfigured: Bool = false
    var cloudEndpointConfigured: Bool = false
    var cloudSamplingSummary: String?
}

struct DiagnosticModelFileSnapshot: Sendable {
    var name: String
    var isPresent: Bool
    var actualBytes: Int64
    var expectedBytes: Int64
}

struct DiagnosticModelSnapshot: Sendable {
    var id: String
    var displayName: String
    var capability: String
    var thinkingSummary: String
    var samplingSummary: String
    var isReady: Bool
    var diskBytes: Int64
    var expectedBytes: Int64
    var files: [DiagnosticModelFileSnapshot]
}

struct DiagnosticLedgerSnapshot: Sendable {
    var transactionCount: Int = 0
    var categoryCount: Int = 0
    var accountCount: Int = 0
    var bookCount: Int = 0
    var budgetCount: Int = 0
    var recurringRuleCount: Int = 0
    var savingsGoalCount: Int = 0
    var memoryRevision: Int?
    var hasUnsavedChanges: Bool = false
    var diskState: String = "未读取"
    var diskGeneration: Int?
    var diskRevision: Int?
    var persistenceIssue: String?
}

struct DiagnosticJournalFailureSnapshot: Sendable {
    var occurredAt: Date?
    var summary: String
}

struct DiagnosticJournalSnapshot: Sendable {
    var activeCount: Int?
    var archiveCount: Int?
    var statusCounts: [String: Int] = [:]
    var recentFailures: [DiagnosticJournalFailureSnapshot] = []
    var state: String = "未读取"
}

struct DiagnosticLogEntrySnapshot: Sendable {
    var time: Date
    var level: String
    var category: String
    var tag: String
    var message: String
}

struct DiagnosticReportLimits: Sendable {
    var maximumReportCharacters: Int = 65_536
    var maximumLogEntries: Int = 240
    var maximumLogCharacters: Int = 42_000
    var maximumLogLineCharacters: Int = 800
    var maximumFailureEntries: Int = 5
    var maximumFailureCharacters: Int = 260
}

enum DiagnosticReportBuilder {
    static func build(
        _ snapshot: DiagnosticReportSnapshot,
        limits: DiagnosticReportLimits = DiagnosticReportLimits()
    ) -> String {
        let redactor = DiagnosticRedactor(sensitiveValues: snapshot.sensitiveValues)
        let prefix = buildPrefix(snapshot, limits: limits, redactor: redactor)
        let maximumReportCharacters = max(limits.maximumReportCharacters, 1)
        let minimumLogNotice = "\n[截断说明] 报告长度达到上限，日志尾部已截断。"
        let logReserve = min(
            maximumLogCharactersLimit(limits),
            max(0, maximumReportCharacters - prefix.count - minimumLogNotice.count)
        )
        let logSection = buildLogSection(
            snapshot.logEntries,
            limits: limits,
            redactor: redactor,
            characterBudget: logReserve
        )
        let separator = prefix.isEmpty ? "" : "\n\n"
        var report = prefix + separator + logSection
        if report.count > maximumReportCharacters {
            report = clipReport(
                report,
                maximumCharacters: maximumReportCharacters,
                notice: minimumLogNotice
            )
        }
        return report
    }

    private static func buildPrefix(
        _ snapshot: DiagnosticReportSnapshot,
        limits: DiagnosticReportLimits,
        redactor: DiagnosticRedactor
    ) -> String {
        var sections: [String] = []

        sections.append([
            "MoneyNote 脱敏诊断报告",
            "生成时间: \(formatDate(snapshot.generatedAt))",
            "隐私提示: 本报告已脱敏但仍请检查后再分享。",
        ].joined(separator: "\n"))

        sections.append([
            "[应用与设备]",
            "应用版本: \(redactor.clean(snapshot.appVersion, limit: 80))",
            "Build: \(redactor.clean(snapshot.appBuild, limit: 80))",
            "系统: \(redactor.clean(snapshot.operatingSystem, limit: 180))",
            "设备类型: \(redactor.clean(snapshot.deviceType, limit: 80))",
        ].joined(separator: "\n"))

        let ai = snapshot.ai
        let selectedModel = redactor.clean(
            ai.selectedModelID ?? "未选择",
            limit: 160
        )
        let modelCapability = redactor.clean(
            ai.modelCapability ?? "未配置",
            limit: 160
        )
        let thinking = redactor.clean(
            ai.thinkingSummary ?? "未配置",
            limit: 180
        )
        let sampling = redactor.clean(
            ai.samplingSummary ?? "未配置",
            limit: 320
        )
        let context = redactor.clean(
            ai.contextSummary ?? "未配置",
            limit: 260
        )
        let cloudModel = redactor.clean(
            ai.cloudModelID ?? "未配置",
            limit: 160
        )
        let cloudSampling = redactor.clean(
            ai.cloudSamplingSummary ?? "未配置",
            limit: 240
        )
        sections.append([
            "[AI 配置]",
            "AI 模式: \(redactor.clean(ai.mode, limit: 80))",
            "本地引擎: \(redactor.clean(ai.localEngine, limit: 100))",
            "本地模型 ID: \(selectedModel)",
            "模型能力: \(modelCapability)",
            "Thinking: \(thinking)",
            "采样摘要: \(sampling)",
            "上下文摘要: \(context)",
            "云端模型 ID: \(cloudModel)",
            "云端 API Key: \(ai.cloudKeyConfigured ? "已配置（值已隐藏）" : "未配置")",
            "云端 Endpoint: \(ai.cloudEndpointConfigured ? "已配置（URL 已隐藏）" : "未配置")",
            "云端采样摘要: \(cloudSampling)",
        ].joined(separator: "\n"))

        sections.append(buildModelsSection(
            snapshot.models,
            redactor: redactor
        ))
        sections.append(buildLedgerSection(
            snapshot.ledger,
            redactor: redactor
        ))
        sections.append(buildJournalSection(
            snapshot.journal,
            limits: limits,
            redactor: redactor
        ))
        return sections.joined(separator: "\n\n")
    }

    private static func buildModelsSection(
        _ models: [DiagnosticModelSnapshot],
        redactor: DiagnosticRedactor
    ) -> String {
        var lines = ["[模型文件]"]
        guard !models.isEmpty else {
            lines.append("未配置模型。")
            return lines.joined(separator: "\n")
        }

        var totalDiskBytes: Int64 = 0
        var totalExpectedBytes: Int64 = 0
        for model in models {
            totalDiskBytes = totalDiskBytes &+ max(model.diskBytes, 0)
            totalExpectedBytes = totalExpectedBytes &+ max(model.expectedBytes, 0)
            let presentFiles = model.files.filter(\.isPresent).count
            lines.append(
                "- \(redactor.clean(model.id, limit: 120))"
                    + " (\(redactor.clean(model.displayName, limit: 120)))"
                    + " | 能力=\(redactor.clean(model.capability, limit: 120))"
                    + " | 就绪=\(model.isReady ? "是" : "否")"
                    + " | 文件=\(presentFiles)/\(model.files.count)"
                    + " | 大小=\(bytesText(model.diskBytes))/\(bytesText(model.expectedBytes))"
            )
            lines.append(
                "  thinking=\(redactor.clean(model.thinkingSummary, limit: 180))"
                    + " | sampling=\(redactor.clean(model.samplingSummary, limit: 300))"
            )
            for file in model.files {
                lines.append(
                    "  · \(redactor.clean(file.name, limit: 160))"
                        + " | \(file.isPresent ? "就绪" : "缺失")"
                        + " | \(bytesText(file.actualBytes))/\(bytesText(file.expectedBytes))"
                )
            }
        }
        lines.append(
            "模型占用合计: \(bytesText(totalDiskBytes))/\(bytesText(totalExpectedBytes))"
        )
        return lines.joined(separator: "\n")
    }

    private static func buildLedgerSection(
        _ ledger: DiagnosticLedgerSnapshot,
        redactor: DiagnosticRedactor
    ) -> String {
        let persistenceIssue = ledger.persistenceIssue.map {
            redactor.cleanUserFreeText($0, limit: 320)
        } ?? "无"
        return [
            "[账本与持久化]",
            "记录计数: 交易=\(ledger.transactionCount)"
                + " 分类=\(ledger.categoryCount)"
                + " 账户=\(ledger.accountCount)"
                + " 账本=\(ledger.bookCount)"
                + " 预算=\(ledger.budgetCount)"
                + " 周期规则=\(ledger.recurringRuleCount)"
                + " 储蓄目标=\(ledger.savingsGoalCount)",
            "内存 revision: \(optionalInt(ledger.memoryRevision))",
            "未保存修改: \(ledger.hasUnsavedChanges ? "是" : "否")",
            "磁盘存档状态: \(redactor.clean(ledger.diskState, limit: 220))",
            "磁盘 generation: \(optionalInt(ledger.diskGeneration))",
            "磁盘 revision: \(optionalInt(ledger.diskRevision))",
            "持久化问题: \(persistenceIssue)",
        ].joined(separator: "\n")
    }

    private static func buildJournalSection(
        _ journal: DiagnosticJournalSnapshot,
        limits: DiagnosticReportLimits,
        redactor: DiagnosticRedactor
    ) -> String {
        var lines = [
            "[提交日志]",
            "活动记录: \(optionalInt(journal.activeCount))",
            "归档记录: \(optionalInt(journal.archiveCount))",
        ]

        let knownStatuses = ["pending", "committed", "failed", "undoing", "undone"]
        var statusParts: [String] = []
        for status in knownStatuses {
            statusParts.append("\(status)=\(journal.statusCounts[status, default: 0])")
        }
        let extraStatuses = journal.statusCounts.keys
            .filter { !knownStatuses.contains($0) }
            .sorted()
        for status in extraStatuses {
            statusParts.append(
                "\(redactor.clean(status, limit: 60))=\(journal.statusCounts[status, default: 0])"
            )
        }
        lines.append("活动状态分布: \(statusParts.joined(separator: ", "))")
        lines.append("日志状态: \(redactor.clean(journal.state, limit: 360))")

        let maximumFailures = max(limits.maximumFailureEntries, 0)
        let orderedFailures = journal.recentFailures.sorted { lhs, rhs in
            switch (lhs.occurredAt, rhs.occurredAt) {
            case (.some(let left), .some(let right)):
                return left > right
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                return false
            }
        }
        let shownFailures = Array(orderedFailures.prefix(maximumFailures))
        if orderedFailures.isEmpty {
            lines.append("最近失败摘要: 无")
        } else if shownFailures.isEmpty {
            lines.append("最近失败摘要（另有 \(orderedFailures.count) 条失败未展开）:")
        } else {
            let omitted = max(0, orderedFailures.count - shownFailures.count)
            let suffix = omitted > 0 ? "（另有 \(omitted) 条较旧失败未展开）" : ""
            lines.append("最近失败摘要\(suffix):")
            for failure in shownFailures {
                let time = failure.occurredAt.map(formatDate) ?? "时间未知"
                let summary = redactor.cleanUserFreeText(
                    failure.summary,
                    limit: max(limits.maximumFailureCharacters, 1)
                )
                lines.append("- failed | \(time) | \(summary)")
            }
        }
        lines.append("隐私说明: 失败摘要仅含状态与脱敏说明，不包含商户、金额、备注或交易原文。")
        return lines.joined(separator: "\n")
    }

    private static func buildLogSection(
        _ allEntries: [DiagnosticLogEntrySnapshot],
        limits: DiagnosticReportLimits,
        redactor: DiagnosticRedactor,
        characterBudget: Int
    ) -> String {
        let maximumEntries = max(limits.maximumLogEntries, 0)
        let maximumLineCharacters = max(limits.maximumLogLineCharacters, 1)
        let totalCount = allEntries.count
        let candidates = Array(allEntries.prefix(maximumEntries))
        var retained: [(text: String, wasClipped: Bool)] = candidates.reversed().map { entry in
            let category = redactor.clean(entry.category, limit: 40)
            let level = redactor.clean(entry.level, limit: 40)
            let tag = redactor.clean(entry.tag, limit: 80)
            let rawMessage = redactor.sanitizeLogMessage(entry.message)
            let prefix = "[\(formatDate(entry.time))][\(level)][\(category)] \(tag): "
            let rawLine = prefix + rawMessage
            let text = redactor.clip(rawLine, limit: maximumLineCharacters)
            let wasClipped = text != rawLine
            return (text, wasClipped)
        }

        if characterBudget <= 0 {
            return "[日志尾部]\n[截断说明] 原日志 \(totalCount) 条；报告长度上限不足以显示日志。"
        }

        var omittedByBudget = 0
        var rendered = renderLogSection(
            totalCount: totalCount,
            maximumEntries: maximumEntries,
            maximumLineCharacters: maximumLineCharacters,
            retained: retained,
            omittedByBudget: omittedByBudget
        )
        while rendered.count > characterBudget, !retained.isEmpty {
            retained.removeFirst()
            omittedByBudget += 1
            rendered = renderLogSection(
                totalCount: totalCount,
                maximumEntries: maximumEntries,
                maximumLineCharacters: maximumLineCharacters,
                retained: retained,
                omittedByBudget: omittedByBudget
            )
        }

        if rendered.count > characterBudget {
            rendered = clipReport(
                rendered,
                maximumCharacters: characterBudget,
                notice: "\n[日志尾部已按长度上限截断]"
            )
        }
        return rendered
    }

    private static func renderLogSection(
        totalCount: Int,
        maximumEntries: Int,
        maximumLineCharacters: Int,
        retained: [(text: String, wasClipped: Bool)],
        omittedByBudget: Int
    ) -> String {
        var lines = [
            "[日志尾部]",
            "日志总数: \(totalCount) 条；本条最多保留最近 \(maximumEntries) 条，每行最多 \(maximumLineCharacters) 字符。",
        ]
        lines.append(contentsOf: retained.map(\.text))
        let droppedByCount = max(0, totalCount - min(totalCount, maximumEntries))
        let anyLineClipped = retained.contains(where: \.wasClipped)
        if droppedByCount > 0 || omittedByBudget > 0 || anyLineClipped {
            let lineNote = anyLineClipped ? "；部分超长单行已截断" : ""
            lines.append(
                "[截断说明] 原日志 \(totalCount) 条，因条数或报告长度限制省略 \(droppedByCount + omittedByBudget) 条，实际保留 \(retained.count) 条\(lineNote)。"
            )
        } else {
            lines.append(
                "[日志范围] 完整保留当前 \(retained.count) 条日志（均受单行长度上限约束）。"
            )
        }
        return lines.joined(separator: "\n")
    }

    private static func maximumLogCharactersLimit(
        _ limits: DiagnosticReportLimits
    ) -> Int {
        max(limits.maximumLogCharacters, 0)
    }

    private static func optionalInt(_ value: Int?) -> String {
        value.map(String.init) ?? "未知"
    }

    private static func formatDate(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func bytesText(_ bytes: Int64) -> String {
        let value = max(bytes, 0)
        let exact = "\(value) B"
        if value >= 1_000_000_000 {
            return String(format: "%.2f GB (%@)", Double(value) / 1_000_000_000, exact)
        }
        if value >= 1_000_000 {
            return String(format: "%.1f MB (%@)", Double(value) / 1_000_000, exact)
        }
        if value >= 1_000 {
            return String(format: "%.1f KB (%@)", Double(value) / 1_000, exact)
        }
        return exact
    }

    private static func clipReport(
        _ report: String,
        maximumCharacters: Int,
        notice: String
    ) -> String {
        let limit = max(maximumCharacters, 1)
        guard report.count > limit else { return report }
        if limit <= notice.count {
            return String(report.prefix(limit))
        }
        let prefixLength = limit - notice.count
        return String(report.prefix(prefixLength)) + notice
    }
}

struct DiagnosticRedactor: Sendable {
    private let sensitiveValues: [String]

    init(sensitiveValues: [String] = []) {
        self.sensitiveValues = sensitiveValues
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 3 }
            .sorted { $0.count > $1.count }
    }

    func clean(_ value: String, limit: Int) -> String {
        clip(redact(value), limit: limit)
    }

    func cleanUserFreeText(_ value: String, limit: Int) -> String {
        let body = containsUserContent(value)
            ? "[用户交易或原文内容已省略]"
            : redact(value)
        return clip(body, limit: limit)
    }

    func sanitizeLogMessage(_ value: String) -> String {
        if containsUserContent(value) {
            return "[用户交易或原文内容已省略]"
        }
        return redact(value)
    }

    func redact(_ value: String) -> String {
        var result = value
        result = Self.replace(
            result,
            pattern: #"(?i)(?<![A-Za-z0-9_])(authorization)(?![A-Za-z0-9_])(\s*[:=]\s*)(?:"[^"\r\n]*"|'[^'\r\n]*'|(?:bearer|basic)\s+[A-Za-z0-9._~+/=-]+|[^\s,;&}\]\r\n]+)"#,
            template: "$1$2$3[已脱敏]"
        )
        result = Self.replace(
            result,
            pattern: #"(?i)(^|[^A-Za-z0-9_-])(["']?)(x[-_]?api[-_]?key|cloud[-_]?api[-_]?key|api[-_]?key|apikey|access[-_]?key|secret[-_]?key|access[-_]?token|refresh[-_]?token|auth[-_]?token|id[-_]?token|cloud[-_]?token|client[-_]?token|client[-_]?secret|bearer[-_]?token|user[-_]?message|user[-_]?input|user[-_]?text|chat[-_]?message|raw[-_]?output|raw[-_]?response|model[-_]?output|failure[-_]?message|prompt|query|memo|remark|answer|response|token|secret|password|passwd|pwd|authorization|key)(["']?)(\s*[:=]\s*)(?:"[^"\r\n]*"|'[^'\r\n]*'|[^\s,;&}\]\r\n]+)"#,
            template: "$1$2$3$4$5[已脱敏]"
        )
        result = Self.replace(
            result,
            pattern: #"(?i)(?<![A-Za-z0-9_])(?:bearer|basic)\s+[A-Za-z0-9._~+/=-]+(?![A-Za-z0-9._~+/=-])"#,
            template: "[已脱敏]"
        )
        result = Self.replace(
            result,
            pattern: #"(?i)(?<![A-Za-z0-9_-])sk-[a-z0-9_-]{6,}(?![A-Za-z0-9_-])"#,
            template: "[已脱敏]"
        )
        result = Self.replace(
            result,
            pattern: #"(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}(?![A-Za-z0-9_-])"#,
            template: "[已脱敏]"
        )
        result = Self.replace(
            result,
            pattern: #"(?i)(?<![A-Z0-9._%+-])[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}(?![A-Z0-9.-])"#,
            template: "[邮箱已脱敏]"
        )
        result = Self.replace(
            result,
            pattern: #"(?<!\d)(?:\+?86[-\s]?)?1[3-9]\d[-\s]?\d{4}[-\s]?\d{4}(?!\d)"#,
            template: "[手机号已脱敏]"
        )
        result = Self.replace(
            result,
            pattern: #"(?i)data:image/[a-z0-9.+-]+;base64,[a-z0-9+/=_-]+"#,
            template: "[图片数据已脱敏]"
        )
        result = Self.replace(
            result,
            pattern: #"(?i)file://[^\s"'<>，。；：、）\]}]+"#,
            template: "[本地文件URL已脱敏]"
        )
        result = Self.replace(
            result,
            pattern: #"(?i)(?<![A-Za-z0-9_])https?://[^\s<>"']+"#,
            template: "[URL已脱敏]"
        )
        result = Self.replace(
            result,
            pattern: #"(?<![A-Za-z0-9+/_-])[A-Za-z0-9+/_-]{128,}={0,2}(?![A-Za-z0-9+/_=-])"#,
            template: "[长编码已脱敏]"
        )
        result = Self.replace(
            result,
            pattern: #"(?i)(?<![A-Za-z0-9_])["'](?:[A-Z]:\\[^"'<>，。；：、）\]}\r\n]+|[~]?/(?:[^"'<>，。；：、）\]}\r\n/]+/)+[^"'<>，。；：、）\]}\r\n]+)["']"#,
            template: "[本地路径已脱敏]"
        )
        result = Self.replace(
            result,
            pattern: #"(?i)(?<![A-Za-z0-9_])/(?:Users|home|private/(?:var|tmp)|var/mobile|var|tmp|Volumes|Applications|Library|System|opt|root|mnt|usr|etc)/(?:(?!\s+[A-Za-z_][A-Za-z0-9_.-]*=)[^\r\n"'<>，。；：、）)\]}|])+"#,
            template: "[本地路径已脱敏]"
        )
        result = Self.replace(
            result,
            pattern: #"(?i)(?<![A-Za-z0-9_])[A-Z]:\\(?:(?!\s+[A-Za-z_][A-Za-z0-9_.-]*=)[^\r\n"'<>，。；：、）)\]}|])+"#,
            template: "[本地路径已脱敏]"
        )
        result = Self.replace(
            result,
            pattern: #"(?i)\\\\(?:(?!\s+[A-Za-z_][A-Za-z0-9_.-]*=)[^\r\n"'<>，。；：、）)\]}|])+"#,
            template: "[本地路径已脱敏]"
        )
        result = Self.replace(
            result,
            pattern: #"(?<![A-Za-z0-9_])~[/\\](?:(?!\s+[A-Za-z_][A-Za-z0-9_.-]*=)[^\r\n"'<>，。；：、）)\]}|])+"#,
            template: "[本地路径已脱敏]"
        )
        result = Self.replace(
            result,
            pattern: #"(?<![A-Za-z0-9_])/(?:[A-Za-z0-9._~@%+-]+/)+[A-Za-z0-9._~@%+-]+"#,
            template: "[本地路径已脱敏]"
        )
        result = Self.replace(
            result,
            pattern: #"(?i)(?<![A-Za-z0-9_])(?:Application Support|Library|Documents|Downloads|Desktop|Caches|Containers|Models)/(?:(?!\s+[A-Za-z_][A-Za-z0-9_.-]*=)[^\r\n"'<>，。；：、）)\]}|])+"#,
            template: "[本地路径已脱敏]"
        )
        for sensitive in sensitiveValues {
            result = Self.replace(
                result,
                pattern: "(?i)(?<![A-Za-z0-9_])"
                    + NSRegularExpression.escapedPattern(for: sensitive)
                    + "(?![A-Za-z0-9_])",
                template: "[已脱敏]"
            )
        }
        result = result
            .replacingOccurrences(of: "\r\n", with: " ⏎ ")
            .replacingOccurrences(of: "\n", with: " ⏎ ")
            .replacingOccurrences(of: "\r", with: " ⏎ ")
        return result
    }

    func containsUserContent(_ value: String) -> Bool {
        let lower = value.lowercased()
        let chineseMarkers = [
            "ocr 全文",
            "ocr全文",
            "ocr 文本",
            "ocr文本",
            "原始输出",
            "模型输出",
            "模型原文",
            "识别原文",
            "识别全文",
            "截图提取结果",
            "用户：",
            "用户:",
            "用户输入",
            "用户提问",
            "用户问题",
            "商户",
            "金额",
            "备注",
            "商品",
            "交易原文",
            "交易详情",
            "新增交易",
            "更新交易",
            "切换账本",
            "新增分类",
            "新增账户",
            "分类名称",
            "账户名称",
            "账本名称",
            "预算名称",
            "目标名称",
            "读档成功：交易",
        ]
        if chineseMarkers.contains(where: { lower.contains($0) }) {
            return true
        }
        return Self.matches(
            value,
            pattern: #"(?i)(?:^|[^A-Za-z0-9_])(?:amount(?:[-_]?cents)?|merchant(?:[-_]?name)?|product(?:[-_]?name)?|note|memo|remark|question|query|prompt|user[-_]?(?:input|text|message)|chat[-_]?message|input|text|category(?:[-_]?name)?|cat|account[-_]?name|book[-_]?name|raw(?:[-_]?(?:output|response))?|model[-_]?output|ocr(?:[-_]?text)?|answer|response|transcript|output|message|failure[-_]?message)(?:\\["']|["'])?\s*[:=：]"#
        )
    }

    func clip(_ value: String, limit: Int) -> String {
        let maximum = max(limit, 1)
        guard value.count > maximum else { return value }
        let suffix = "…[已截断]"
        if maximum <= suffix.count {
            return String(value.prefix(maximum))
        }
        return String(value.prefix(maximum - suffix.count)) + suffix
    }

    private static func replace(
        _ value: String,
        pattern: String,
        template: String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return value
        }
        let range = NSRange(value.startIndex..., in: value)
        return regex.stringByReplacingMatches(
            in: value,
            range: range,
            withTemplate: template
        )
    }

    private static func matches(_ value: String, pattern: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return false
        }
        let range = NSRange(value.startIndex..., in: value)
        return regex.firstMatch(in: value, range: range) != nil
    }
}
