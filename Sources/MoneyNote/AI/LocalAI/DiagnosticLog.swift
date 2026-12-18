import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 全局诊断日志（真机可在 设置→关于→诊断日志 查看）
//
// 覆盖整个 App 的运行诊断（不只 AI）：启动、数据读写、设置变更、AI 识别、模型下载、导入导出等。
// 环形缓冲，线程安全；同时输出到 NSLog，便于接 Mac 时用 Console 看。

/// 诊断日志分类（用于筛选）
enum DiagCategory: String, CaseIterable, Identifiable, Sendable, Codable {
    case app = "启动"           // 启动 / 生命周期
    case data = "数据"           // 交易/账本/分类/预算等读写
    case settings = "设置"
    case ai = "AI 识别"
    case model = "模型下载"
    case io = "导入导出"
    case error = "错误"
    var id: String { rawValue }
}

/// 日志级别
enum DiagLevel: String, Sendable, Comparable, Codable {
    case debug = "调试"    // 细
    case info = "信息"
    case warn = "警告"
    case error = "错误"
    private var rank: Int {
        switch self { case .debug: return 0; case .info: return 1; case .warn: return 2; case .error: return 3 }
    }
    static func < (a: DiagLevel, b: DiagLevel) -> Bool { a.rank < b.rank }
}

@Observable
final class DiagnosticLog: @unchecked Sendable {
    static let shared = DiagnosticLog()

    struct Entry: Identifiable, Codable {
        let id: UUID
        let time: Date
        let category: DiagCategory
        let level: DiagLevel
        let tag: String
        let message: String

        init(id: UUID = UUID(), time: Date, category: DiagCategory, level: DiagLevel, tag: String, message: String) {
            self.id = id; self.time = time; self.category = category
            self.level = level; self.tag = tag; self.message = message
        }
    }

    /// 最近日志（新→旧，最多保留 maxCount 条）
    private(set) var entries: [Entry] = []
    private let maxCount = 800
    private let lock = NSLock()

    /// 持久化文件
    private var fileURL: URL? {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        guard let dir else { return nil }
        let d = dir.appendingPathComponent("MoneyNote", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("diaglog.json")
    }
    private var saveTask: Task<Void, Never>?
    private var saveScheduled = false

    private init() { loadFromDisk() }

    /// 记录一条
    func log(_ tag: String, _ message: String,
             category: DiagCategory = .app, level: DiagLevel = .info) {
        let entry = Entry(time: Date(), category: category, level: level, tag: tag, message: message)
        lock.lock()
        entries.insert(entry, at: 0)
        if entries.count > maxCount { entries.removeLast(entries.count - maxCount) }
        lock.unlock()
        NSLog("[\(level.rawValue)][\(category.rawValue)] \(tag): \(message)")
        scheduleSave()
    }

    func clear() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
        scheduleSave()
    }

    // MARK: - 持久化（节流写盘；App 重启后可回看上次日志）

    /// 节流：1.5s 内多次日志只落盘一次
    private func scheduleSave() {
        lock.lock()
        if saveScheduled { lock.unlock(); return }
        saveScheduled = true
        lock.unlock()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self else { return }
            self.saveNow()
        }
    }

    private func saveNow() {
        guard let url = fileURL else { return }
        lock.lock()
        let snapshot = entries
        lock.unlock()
        // 只存最近 maxCount 条（已保证）；按时间正序存方便读
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
        lock.lock(); saveScheduled = false; lock.unlock()
    }

    private func loadFromDisk() {
        guard let url = fileURL, let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([Entry].self, from: data) else { return }
        lock.lock()
        entries = Array(saved.prefix(maxCount))
        lock.unlock()
    }

    /// 立即落盘（App 进后台时调用）
    func flushNow() { saveNow() }

    func entrySnapshot() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    /// 脱敏纯文本报告（无上下文时的兼容入口）
    func exportText() -> String {
        DiagnosticReportBuilder.build(DiagnosticReportSnapshot(
            appVersion: DiagnosticReportPlatform.appVersion,
            appBuild: DiagnosticReportPlatform.appBuild,
            operatingSystem: DiagnosticReportPlatform.operatingSystem,
            deviceType: DiagnosticReportPlatform.genericDeviceType,
            journal: DiagnosticJournalSnapshot(
                activeCount: nil,
                archiveCount: nil,
                state: "当前入口未采集运行上下文"
            ),
            logEntries: reportLogEntries(),
            sensitiveValues: DiagnosticReportPlatform.runtimeSensitiveValues()
        ))
    }

    @MainActor
    func exportReport(
        store: Store?,
        modelManager: ModelDownloadManager?,
        limits: DiagnosticReportLimits = DiagnosticReportLimits()
    ) -> String {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        let journalURL = appSupport.appendingPathComponent("entry-journal.json")
        let legacyArchiveURL = journalURL
            .deletingPathExtension()
            .appendingPathExtension("archive")
            .appendingPathExtension("json")
        let archiveStoreURL = legacyArchiveURL
            .deletingPathExtension()
            .appendingPathExtension("store")
        let journal = DiagnosticJournalMetadataReader.read(
            activeJournalURL: journalURL,
            legacyArchiveURL: legacyArchiveURL,
            archiveStoreURL: archiveStoreURL,
            maximumFailures: limits.maximumFailureEntries
        )
        let disk = DiagnosticReportPlatform.ledgerDiskMetadata(in: appSupport)
        let aiSettings = store?.settings.ai ?? AISettings()
        let ledger = DiagnosticLedgerSnapshot(
            transactionCount: store?.transactions.count ?? 0,
            categoryCount: store?.categories.count ?? 0,
            accountCount: store?.accounts.count ?? 0,
            bookCount: store?.books.count ?? 0,
            budgetCount: store?.budgets.count ?? 0,
            recurringRuleCount: store?.recurringRules.count ?? 0,
            savingsGoalCount: store?.savingsGoals.count ?? 0,
            memoryRevision: store?.revision,
            hasUnsavedChanges: store?.hasUnsavedChanges ?? false,
            diskState: disk.state,
            diskGeneration: disk.generation,
            diskRevision: disk.revision,
            persistenceIssue: store?.persistenceIssue?.message
        )
        var sensitiveValues = DiagnosticReportPlatform.runtimeSensitiveValues()
        sensitiveValues.append(contentsOf: [
            aiSettings.cloudAPIKey,
            aiSettings.cloudBaseURL,
        ])
        let snapshot = DiagnosticReportSnapshot(
            generatedAt: Date(),
            appVersion: DiagnosticReportPlatform.appVersion,
            appBuild: DiagnosticReportPlatform.appBuild,
            operatingSystem: DiagnosticReportPlatform.operatingSystem,
            deviceType: DiagnosticReportPlatform.deviceType,
            ai: DiagnosticReportPlatform.aiSnapshot(settings: aiSettings),
            models: DiagnosticReportPlatform.modelSnapshots(
                manager: modelManager ?? ModelDownloadManager.shared
            ),
            ledger: ledger,
            journal: journal,
            logEntries: reportLogEntries(),
            sensitiveValues: sensitiveValues
        )
        return DiagnosticReportBuilder.build(snapshot, limits: limits)
    }

    private func reportLogEntries() -> [DiagnosticLogEntrySnapshot] {
        entrySnapshot().map { entry in
            DiagnosticLogEntrySnapshot(
                time: entry.time,
                level: entry.level.rawValue,
                category: entry.category.rawValue,
                tag: entry.tag,
                message: entry.message
            )
        }
    }

    /// 某分类的条数（筛选页用）
    func count(in category: DiagCategory?) -> Int {
        let snapshot = entrySnapshot()
        guard let category else { return snapshot.count }
        return snapshot.filter { $0.category == category }.count
    }
}

/// 便捷全局函数（默认 .app 分类）
func diagLog(_ tag: String, _ message: String,
             category: DiagCategory = .app, level: DiagLevel = .info) {
    DiagnosticLog.shared.log(tag, message, category: category, level: level)
}

private enum DiagnosticReportPlatform {
    static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    static var appBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    }

    static var operatingSystem: String {
        ProcessInfo.processInfo.operatingSystemVersionString
    }

    static var genericDeviceType: String {
        #if os(iOS)
        return "iOS 设备"
        #elseif os(macOS)
        return "Mac"
        #else
        return "未知设备"
        #endif
    }

    @MainActor
    static var deviceType: String {
        #if os(iOS)
        switch UIDevice.current.userInterfaceIdiom {
        case .phone: return "iPhone"
        case .pad: return "iPad"
        case .mac: return "Mac"
        case .tv: return "Apple TV"
        case .vision: return "Apple Vision"
        default: return "iOS 设备"
        }
        #elseif os(macOS)
        return "Mac"
        #else
        return "未知设备"
        #endif
    }

    static func runtimeSensitiveValues() -> [String] {
        var values = [
            ProcessInfo.processInfo.hostName,
            NSUserName(),
            NSHomeDirectory(),
        ]
        for key in ["USER", "LOGNAME", "USERNAME", "HOME", "USERPROFILE"] {
            if let value = ProcessInfo.processInfo.environment[key], !value.isEmpty {
                values.append(value)
            }
        }
        let genericDeviceNames: Set<String> = ["iphone", "ipad", "ipod", "mac", "localhost"]
        return values.filter { !genericDeviceNames.contains($0.lowercased()) }
    }

    static func aiSnapshot(settings: AISettings) -> DiagnosticAISnapshot {
        let model = ModelCatalog.model(settings.selectedModelId)
        let cloudModel = settings.cloudModel
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return DiagnosticAISnapshot(
            mode: settings.mode.rawValue,
            localEngine: settings.localEngine.rawValue,
            selectedModelID: settings.selectedModelId,
            modelCapability: model.map {
                "\($0.capability.rawValue)（\($0.capability.label)）"
            },
            thinkingSummary: model.map { thinkingSummary($0.thinking) },
            samplingSummary: model.map { samplingSummary($0.sampling) },
            contextSummary: model.map {
                "contextLength=\($0.context.contextLength)"
                    + ", batchSize=\($0.context.batchSize)"
                    + ", microBatchSize=\($0.context.microBatchSize)"
                    + ", defaultMaxOutputTokens=\($0.context.defaultMaxOutputTokens)"
            },
            cloudModelID: cloudModel.isEmpty ? nil : cloudModel,
            cloudKeyConfigured: !settings.cloudAPIKey
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            cloudEndpointConfigured: !settings.cloudBaseURL
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            cloudSamplingSummary: "temperature=0.1（固定）"
        )
    }

    @MainActor
    static func modelSnapshots(
        manager: ModelDownloadManager
    ) -> [DiagnosticModelSnapshot] {
        ModelCatalog.builtin.map { model in
            let files = model.files.map { file in
                let fileURL = manager.localPath(model, file: file)
                let attributes = try? FileManager.default.attributesOfItem(
                    atPath: fileURL.path
                )
                let actualBytes = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
                return DiagnosticModelFileSnapshot(
                    name: file.name,
                    isPresent: FileManager.default.fileExists(atPath: fileURL.path),
                    actualBytes: actualBytes,
                    expectedBytes: file.bytes
                )
            }
            return DiagnosticModelSnapshot(
                id: model.id,
                displayName: model.displayName,
                capability: "\(model.capability.rawValue)（\(model.capability.label)）",
                thinkingSummary: thinkingSummary(model.thinking),
                samplingSummary: samplingSummary(model.sampling),
                isReady: manager.isReady(model),
                diskBytes: files.reduce(0) { $0 + $1.actualBytes },
                expectedBytes: model.totalBytes,
                files: files
            )
        }
    }

    private static func thinkingSummary(
        _ thinking: ModelThinkingConfiguration
    ) -> String {
        switch thinking.mode {
        case .unavailable:
            return "unavailable（模板不支持）"
        case .forcedOff:
            return "forcedOff（模板强制关闭）"
        case .toggleable:
            return "toggleable（默认\(thinking.defaultEnabled ? "开启" : "关闭")）"
        }
    }

    private static func samplingSummary(
        _ sampling: ModelSamplingConfiguration
    ) -> String {
        "temperature=\(floatText(sampling.temperature))"
            + ", topK=\(sampling.topK)"
            + ", topP=\(floatText(sampling.topP))"
            + ", minP=\(floatText(sampling.minP))"
            + ", repeatPenalty=\(floatText(sampling.repeatPenalty))"
            + ", repeatLastN=\(sampling.repeatLastN)"
    }

    private static func floatText(_ value: Float) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(format: "%.2f", Double(value))
    }

    static func ledgerDiskMetadata(
        in appSupport: URL
    ) -> (state: String, generation: Int?, revision: Int?) {
        let archive = LedgerDiskArchive(
            fileURL: appSupport.appendingPathComponent("moneynote.json")
        )
        switch archive.read() {
        case .missing:
            return ("未创建", nil, nil)
        case .loaded(let snapshot, _):
            return ("可读", snapshot.generation, snapshot.revision)
        case .corrupt:
            return ("损坏（已停止写入）", nil, nil)
        case .unreadable:
            return ("不可读取", nil, nil)
        }
    }
}

/// 设备/版本信息，启动日志使用；不包含主机名或系统用户名。
let DIAG_APP_INFO: String = {
    "v\(DiagnosticReportPlatform.appVersion)(\(DiagnosticReportPlatform.appBuild))"
        + " · \(DiagnosticReportPlatform.genericDeviceType)"
        + " · \(DiagnosticReportPlatform.operatingSystem)"
}()
