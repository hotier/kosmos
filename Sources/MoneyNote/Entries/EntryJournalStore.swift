import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

enum EntryJournalRecordStatus: String, Codable, Sendable {
    case pending
    case committed
    case failed
    case undoing
    case undone
}

struct EntryJournalRecord: Codable, Equatable, Sendable {
    var commitID: String
    var transactionId: String
    var idempotencyKey: String
    var contentFingerprint: String
    var sourceFingerprint: String?
    var origin: EntryCommitOrigin
    var entry: PreparedEntry
    var receiptUri: String?
    var createdAt: Date
    var expectedRevision: Int?
    var status: EntryJournalRecordStatus
    var updatedAt: Date
    var committedAt: Date?
    var revisionAfterCommit: Int?
    var failureMessage: String?
    var undoneAt: Date?

    enum CodingKeys: String, CodingKey {
        case commitID
        case transactionId
        case idempotencyKey
        case contentFingerprint
        case sourceFingerprint
        case origin
        case entry
        case receiptUri
        case createdAt
        case expectedRevision
        case status
        case updatedAt
        case committedAt
        case revisionAfterCommit
        case failureMessage
        case undoneAt
    }

    init(
        commitID: String,
        transactionId: String,
        idempotencyKey: String,
        contentFingerprint: String,
        sourceFingerprint: String?,
        origin: EntryCommitOrigin,
        entry: PreparedEntry,
        receiptUri: String?,
        createdAt: Date,
        expectedRevision: Int?,
        status: EntryJournalRecordStatus,
        updatedAt: Date,
        committedAt: Date? = nil,
        revisionAfterCommit: Int? = nil,
        failureMessage: String? = nil,
        undoneAt: Date? = nil
    ) {
        self.commitID = commitID
        self.transactionId = transactionId
        self.idempotencyKey = idempotencyKey
        self.contentFingerprint = contentFingerprint
        self.sourceFingerprint = sourceFingerprint
        self.origin = origin
        self.entry = entry
        self.receiptUri = receiptUri
        self.createdAt = createdAt
        self.expectedRevision = expectedRevision
        self.status = status
        self.updatedAt = updatedAt
        self.committedAt = committedAt
        self.revisionAfterCommit = revisionAfterCommit
        self.failureMessage = failureMessage
        self.undoneAt = undoneAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let commitID = try container.decode(String.self, forKey: .commitID)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let transactionId = try container.decode(String.self, forKey: .transactionId)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let idempotencyKey = try container.decode(String.self, forKey: .idempotencyKey)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !commitID.isEmpty, !transactionId.isEmpty, !idempotencyKey.isEmpty else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Journal record identifiers must not be empty."
            ))
        }

        let entry = try container.decode(PreparedEntry.self, forKey: .entry)
        let origin: EntryCommitOrigin
        if container.contains(.origin) {
            origin = try container.decode(EntryCommitOrigin.self, forKey: .origin)
        } else {
            origin = .manual
        }
        let sourceFingerprint = EntryCommitRequest.normalizedSourceFingerprint(
            try container.decodeIfPresent(String.self, forKey: .sourceFingerprint)
        )
        let receiptUri = try container.decodeIfPresent(String.self, forKey: .receiptUri)
        let createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
            ?? Date(timeIntervalSince1970: 0)
        let committedAt = try container.decodeIfPresent(Date.self, forKey: .committedAt)
        let undoneAt = try container.decodeIfPresent(Date.self, forKey: .undoneAt)

        let status: EntryJournalRecordStatus
        if container.contains(.status) {
            status = try container.decode(EntryJournalRecordStatus.self, forKey: .status)
        } else if undoneAt != nil {
            status = .undone
        } else if committedAt != nil {
            status = .committed
        } else {
            status = .pending
        }

        let decodedFingerprint = try container.decodeIfPresent(String.self, forKey: .contentFingerprint)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let contentFingerprint: String
        if let decodedFingerprint, !decodedFingerprint.isEmpty {
            contentFingerprint = decodedFingerprint
        } else {
            contentFingerprint = EntryContentFingerprint.digest(
                entry: entry,
                origin: origin,
                sourceFingerprint: sourceFingerprint,
                receiptUri: receiptUri
            )
        }

        let decodedUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
        self.commitID = commitID
        self.transactionId = transactionId
        self.idempotencyKey = idempotencyKey
        self.contentFingerprint = contentFingerprint
        self.sourceFingerprint = sourceFingerprint
        self.origin = origin
        self.entry = entry
        self.receiptUri = receiptUri
        self.createdAt = createdAt
        self.expectedRevision = try container.decodeIfPresent(Int.self, forKey: .expectedRevision)
        self.status = status
        self.updatedAt = decodedUpdatedAt ?? committedAt ?? undoneAt ?? createdAt
        self.committedAt = committedAt
            ?? ((status == .committed || status == .undoing || status == .undone)
                ? self.updatedAt : nil)
        self.revisionAfterCommit = try container.decodeIfPresent(Int.self, forKey: .revisionAfterCommit)
        self.failureMessage = try container.decodeIfPresent(String.self, forKey: .failureMessage)
        self.undoneAt = undoneAt ?? (status == .undone ? self.updatedAt : nil)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(commitID, forKey: .commitID)
        try container.encode(transactionId, forKey: .transactionId)
        try container.encode(idempotencyKey, forKey: .idempotencyKey)
        try container.encode(contentFingerprint, forKey: .contentFingerprint)
        try container.encodeIfPresent(sourceFingerprint, forKey: .sourceFingerprint)
        try container.encode(origin, forKey: .origin)
        try container.encode(entry, forKey: .entry)
        try container.encodeIfPresent(receiptUri, forKey: .receiptUri)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(expectedRevision, forKey: .expectedRevision)
        try container.encode(status, forKey: .status)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encodeIfPresent(committedAt, forKey: .committedAt)
        try container.encodeIfPresent(revisionAfterCommit, forKey: .revisionAfterCommit)
        try container.encodeIfPresent(failureMessage, forKey: .failureMessage)
        try container.encodeIfPresent(undoneAt, forKey: .undoneAt)
    }

    var isValid: Bool {
        !commitID.isEmpty
            && !transactionId.isEmpty
            && !idempotencyKey.isEmpty
            && !contentFingerprint.isEmpty
            && entry.amountCents > 0
            && entry.date.value.timeIntervalSinceReferenceDate.isFinite
            && (entry.extractionConfidence?.isFinite ?? true)
            && createdAt.timeIntervalSince1970.isFinite
            && updatedAt.timeIntervalSince1970.isFinite
            && (committedAt?.timeIntervalSince1970.isFinite ?? true)
            && (undoneAt?.timeIntervalSince1970.isFinite ?? true)
    }

    var expectedTransaction: Transaction {
        var transaction = entry.makeTransaction(createdAt: createdAt, receiptUri: receiptUri)
        transaction.id = transactionId
        return transaction
    }
}

enum EntryJournalStoreError: Error, LocalizedError {
    case invalidRecord
    case journalUnreadable(path: String, detail: String)
    case quarantineFailed(path: String, detail: String)
    case archiveUnreadable(path: String, detail: String)
    case archiveCorrupt(path: String, detail: String)
    case archiveMigrationFailed(path: String, detail: String)
    case archiveRecordConflict(commitID: String)

    var errorDescription: String? {
        switch self {
        case .invalidRecord:
            return "提交日志记录不完整或已损坏。"
        case .journalUnreadable(let path, let detail):
            return "无法读取提交日志 \(path)：\(detail)"
        case .quarantineFailed(let path, let detail):
            return "损坏的提交日志 \(path) 隔离失败：\(detail)"
        case .archiveUnreadable(let path, let detail):
            return "无法读取提交归档 \(path)：\(detail)"
        case .archiveCorrupt(let path, let detail):
            return "提交归档 \(path) 已损坏：\(detail)"
        case .archiveMigrationFailed(let path, let detail):
            return "提交归档 \(path) 迁移失败：\(detail)"
        case .archiveRecordConflict(let commitID):
            return "提交归档中已存在标识冲突的记录：\(commitID)。"
        }
    }
}

final class EntryJournalStore: @unchecked Sendable {
    private let fileURL: URL
    private let fileLock: CrossProcessFileLock
    private let archiveStore: EntryJournalArchiveStore
    private let lock = NSLock()
    private var records: [EntryJournalRecord]

    private static let activeRecordLimit = 1_000

    init(fileURL: URL) {
        self.fileURL = fileURL
        self.fileLock = CrossProcessFileLock(protectedFileURL: fileURL)
        let archiveURL = fileURL
            .deletingPathExtension()
            .appendingPathExtension("archive")
            .appendingPathExtension("json")
        self.archiveStore = EntryJournalArchiveStore(legacyArchiveURL: archiveURL)
        self.records = []
        do {
            self.records = try fileLock.withLock {
                try Self.loadActiveJournal(from: fileURL)
            }
        } catch {
            diagLog(
                "EntryJournal",
                "初始化时读取提交日志失败：\(error.localizedDescription)",
                category: .error,
                level: .error
            )
        }
    }

    func snapshot() -> [EntryJournalRecord] {
        do {
            return try loadSnapshot()
        } catch {
            return records
        }
    }

    func loadSnapshot() throws -> [EntryJournalRecord] {
        lock.lock()
        defer { lock.unlock() }
        return try fileLock.withLock {
            let loaded = try Self.loadActiveJournal(from: fileURL)
            records = loaded
            return loaded
        }
    }

    func records(
        matchingKey key: String,
        sourceFingerprint: String?
    ) throws -> [EntryJournalRecord] {
        lock.lock()
        defer { lock.unlock() }
        return try fileLock.withLock {
            let active = try Self.loadActiveJournal(from: fileURL)
            records = active
            let matchingActive = active.filter { record in
                record.idempotencyKey == key
                    || (sourceFingerprint != nil
                        && record.sourceFingerprint == sourceFingerprint)
            }
            let archived = try archiveStore.records(
                matchingKey: key,
                sourceFingerprint: sourceFingerprint
            )
            return Self.merge(active: matchingActive, archived: archived)
        }
    }

    func recordsForCommitLookup(
        key: String,
        sourceFingerprint: String?
    ) throws -> [EntryJournalRecord] {
        lock.lock()
        defer { lock.unlock() }
        return try fileLock.withLock {
            let active = try Self.loadActiveJournal(from: fileURL)
            records = active
            let archived = try archiveStore.records(
                matchingKey: key,
                sourceFingerprint: sourceFingerprint
            )
            return Self.merge(active: active, archived: archived)
        }
    }

    func records(
        matchingSourceFingerprint sourceFingerprint: String
    ) throws -> [EntryJournalRecord] {
        lock.lock()
        defer { lock.unlock() }
        return try fileLock.withLock {
            let active = try Self.loadActiveJournal(from: fileURL)
            records = active
            let matchingActive = active.filter {
                $0.sourceFingerprint == sourceFingerprint
            }
            let archived = try archiveStore.records(
                matchingSourceFingerprint: sourceFingerprint
            )
            return Self.merge(active: matchingActive, archived: archived)
        }
    }

    func record(forCommitID commitID: String) throws -> EntryJournalRecord? {
        lock.lock()
        defer { lock.unlock() }
        return try fileLock.withLock {
            let active = try Self.loadActiveJournal(from: fileURL)
            records = active
            if let existing = active.first(where: { $0.commitID == commitID }) {
                return existing
            }
            return try archiveStore.record(forCommitID: commitID)
        }
    }

    @discardableResult
    func update(
        _ transform: (inout [EntryJournalRecord]) -> Void
    ) throws -> [EntryJournalRecord] {
        lock.lock()
        defer { lock.unlock() }

        return try fileLock.withLock {
            var next = try Self.loadActiveJournal(from: fileURL)
            transform(&next)
            guard Self.validate(records: next) else {
                throw EntryJournalStoreError.invalidRecord
            }

            let archived = try Self.archiveOldTerminalRecords(
                from: &next,
                archiveStore: archiveStore
            )
            try Self.writeActive(records: next, to: fileURL)
            records = next
            if archived > 0 {
                diagLog(
                    "EntryJournal",
                    "归档 \(archived) 条已结束记录，活动日志保留 \(next.count) 条",
                    category: .data
                )
            }
            return next
        }
    }

    @discardableResult
    func upsert(_ record: EntryJournalRecord) throws -> [EntryJournalRecord] {
        guard record.isValid else {
            throw EntryJournalStoreError.invalidRecord
        }
        lock.lock()
        defer { lock.unlock() }

        return try fileLock.withLock {
            var next = try Self.loadActiveJournal(from: fileURL)
            if let index = next.firstIndex(where: { $0.commitID == record.commitID }) {
                next[index] = record
                let archived = try Self.archiveOldTerminalRecords(
                    from: &next,
                    archiveStore: archiveStore
                )
                try Self.writeActive(records: next, to: fileURL)
                records = next
                Self.logArchived(archived, remaining: next.count)
                return next
            }

            if Self.isTerminal(record.status),
               try archiveStore.record(forCommitID: record.commitID) != nil {
                try archiveStore.upsert(record, allowOverwrite: true)
                records = next
                return next
            }

            next.append(record)
            let archived = try Self.archiveOldTerminalRecords(
                from: &next,
                archiveStore: archiveStore
            )
            try Self.writeActive(records: next, to: fileURL)
            records = next
            Self.logArchived(archived, remaining: next.count)
            return next
        }
    }

    private static func loadActiveJournal(from fileURL: URL) throws -> [EntryJournalRecord] {
        guard let data = try readData(
            at: fileURL,
            isArchive: false
        ) else {
            return []
        }
        do {
            return try decodeJournalData(data)
        } catch {
            let detail = readableDescription(of: error)
            try quarantineCorruptFile(at: fileURL, cause: detail)
            return []
        }
    }

    private static func quarantineCorruptFile(
        at fileURL: URL,
        cause: String
    ) throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let fileManager = FileManager.default
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let suffix = formatter.string(from: Date())
        let directory = fileURL.deletingLastPathComponent()
        let baseName = fileURL.deletingPathExtension().lastPathComponent
        let fileExtension = fileURL.pathExtension

        for _ in 0..<8 {
            let uniqueSuffix = UUID().uuidString.prefix(8).lowercased()
            let backupName = fileExtension.isEmpty
                ? "\(baseName).corrupt-\(suffix)-\(uniqueSuffix)"
                : "\(baseName).corrupt-\(suffix)-\(uniqueSuffix).\(fileExtension)"
            let backupURL = directory.appendingPathComponent(backupName)
            guard !fileManager.fileExists(atPath: backupURL.path) else {
                continue
            }
            do {
                try fileManager.moveItem(at: fileURL, to: backupURL)
                diagLog(
                    "EntryJournal",
                    "检测到损坏日志（\(cause)），已隔离至 \(backupURL.lastPathComponent)",
                    category: .error,
                    level: .error
                )
                return
            } catch {
                if isFileNotFound(error) {
                    return
                }
                if isFileExists(error) {
                    continue
                }
                let detail = "\(cause)；\(readableDescription(of: error))"
                diagLog(
                    "EntryJournal",
                    "损坏日志隔离失败：\(detail)",
                    category: .error,
                    level: .error
                )
                throw EntryJournalStoreError.quarantineFailed(
                    path: fileURL.path,
                    detail: detail
                )
            }
        }
        let detail = "\(cause)；无法生成唯一备份文件名。"
        throw EntryJournalStoreError.quarantineFailed(
            path: fileURL.path,
            detail: detail
        )
    }

    private static func archiveOldTerminalRecords(
        from records: inout [EntryJournalRecord],
        archiveStore: EntryJournalArchiveStore
    ) throws -> Int {
        let overflow = records.count - activeRecordLimit
        guard overflow > 0 else { return 0 }

        let candidates = records
            .filter { $0.status != .pending && $0.status != .undoing }
            .sorted { $0.updatedAt < $1.updatedAt }
        guard !candidates.isEmpty else { return 0 }

        let toArchive = Array(candidates.prefix(overflow))
        try archiveStore.upsert(records: toArchive)
        let archivedIDs = Set(toArchive.map(\.commitID))
        records.removeAll { archivedIDs.contains($0.commitID) }
        return toArchive.count
    }

    private static func writeActive(
        records: [EntryJournalRecord],
        to fileURL: URL
    ) throws {
        let data = try encode(EntryJournalDocument(records: records))
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: .atomic)
    }

    private static func merge(
        active: [EntryJournalRecord],
        archived: [EntryJournalRecord]
    ) -> [EntryJournalRecord] {
        var seen = Set(active.map(\.commitID))
        var merged = active
        for record in archived where seen.insert(record.commitID).inserted {
            merged.append(record)
        }
        return merged
    }

    private static func validate(records: [EntryJournalRecord]) -> Bool {
        guard records.allSatisfy(\.isValid) else { return false }
        return Set(records.map(\.commitID)).count == records.count
    }

    private static func isTerminal(_ status: EntryJournalRecordStatus) -> Bool {
        status == .committed || status == .failed || status == .undone
    }

    private static func logArchived(_ archived: Int, remaining: Int) {
        guard archived > 0 else { return }
        diagLog(
            "EntryJournal",
            "归档 \(archived) 条已结束记录，活动日志保留 \(remaining) 条",
            category: .data
        )
    }

    fileprivate static func decodeArchiveDocument(
        _ data: Data
    ) throws -> [EntryJournalRecord] {
        let decoder = JSONDecoder()
        let document = try decoder.decode(EntryJournalDocument.self, from: data)
        guard validate(records: document.records) else {
            throw EntryJournalCorruptDataError("归档包含无效或重复记录。")
        }
        return document.records
    }

    fileprivate static func encode(_ document: EntryJournalDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(document)
    }

    fileprivate static func encode(_ record: EntryJournalRecord) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(record)
    }

    fileprivate static func readData(
        at fileURL: URL,
        isArchive: Bool
    ) throws -> Data? {
        do {
            return try Data(contentsOf: fileURL)
        } catch {
            if isFileNotFound(error) {
                return nil
            }
            let detail = readableDescription(of: error)
            if isArchive {
                throw EntryJournalStoreError.archiveUnreadable(
                    path: fileURL.path,
                    detail: detail
                )
            }
            throw EntryJournalStoreError.journalUnreadable(
                path: fileURL.path,
                detail: detail
            )
        }
    }

    fileprivate static func decodeArchiveRecord(
        _ data: Data,
        from fileURL: URL
    ) throws -> EntryJournalRecord {
        guard !data.isEmpty else {
            throw EntryJournalStoreError.archiveCorrupt(
                path: fileURL.path,
                detail: "归档记录文件为空。"
            )
        }
        do {
            let record = try JSONDecoder().decode(EntryJournalRecord.self, from: data)
            guard record.isValid else {
                throw EntryJournalStoreError.archiveCorrupt(
                    path: fileURL.path,
                    detail: "归档记录不完整。"
                )
            }
            return record
        } catch let error as EntryJournalStoreError {
            throw error
        } catch {
            throw EntryJournalStoreError.archiveCorrupt(
                path: fileURL.path,
                detail: readableDescription(of: error)
            )
        }
    }

    fileprivate static func readableDescription(of error: Error) -> String {
        let description = error.localizedDescription
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return description.isEmpty ? "未知错误" : description
    }

    private static func decodeJournalData(
        _ data: Data
    ) throws -> [EntryJournalRecord] {
        guard !data.isEmpty else {
            throw EntryJournalCorruptDataError("日志文件为空。")
        }

        let decoder = JSONDecoder()
        do {
            let document = try decoder.decode(
                EntryJournalDocument.self,
                from: data
            )
            guard validate(records: document.records) else {
                throw EntryJournalCorruptDataError("日志包含无效或重复记录。")
            }
            return document.records
        } catch let error as EntryJournalCorruptDataError {
            throw error
        } catch {
            return try decodeLegacyOrCorruptJournalData(
                data,
                documentError: error
            )
        }
    }

    private static func decodeLegacyOrCorruptJournalData(
        _ data: Data,
        documentError: Error
    ) throws -> [EntryJournalRecord] {
        let rawObject: Any
        do {
            rawObject = try JSONSerialization.jsonObject(
                with: data,
                options: [.fragmentsAllowed]
            )
        } catch {
            throw EntryJournalCorruptDataError(
                "JSON 解析失败：\(readableDescription(of: error))"
            )
        }

        let decoder = JSONDecoder()
        let decoded: [EntryJournalRecord]
        if rawObject is [Any] {
            do {
                decoded = try decoder.decode([EntryJournalRecord].self, from: data)
            } catch {
                throw EntryJournalCorruptDataError(
                    "旧版数组日志解码失败：\(readableDescription(of: error))"
                )
            }
        } else if let object = rawObject as? [String: Any] {
            if object["records"] != nil || object["entries"] != nil {
                throw EntryJournalCorruptDataError(
                    "日志解码失败：\(readableDescription(of: documentError))"
                )
            } else {
                guard !object.isEmpty else {
                    throw EntryJournalCorruptDataError("日志 JSON 对象为空。")
                }
                do {
                    decoded = Array(
                        try decoder.decode(
                            [String: EntryJournalRecord].self,
                            from: data
                        ).values
                    )
                } catch {
                    throw EntryJournalCorruptDataError(
                        "旧版映射日志解码失败：\(readableDescription(of: error))"
                    )
                }
            }
        } else {
            throw EntryJournalCorruptDataError("日志 JSON 根节点格式不受支持。")
        }

        guard validate(records: decoded) else {
            throw EntryJournalCorruptDataError("日志包含无效或重复记录。")
        }
        return decoded
    }

    private static func isFileNotFound(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            return nsError.code == NSFileReadNoSuchFileError
        }
        if nsError.domain == NSPOSIXErrorDomain {
            return nsError.code == Int(ENOENT)
        }
        return false
    }

    private static func isFileExists(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            return nsError.code == NSFileWriteFileExistsError
        }
        if nsError.domain == NSPOSIXErrorDomain {
            return nsError.code == Int(EEXIST)
        }
        return false
    }
}

private struct EntryJournalCorruptDataError: Error, LocalizedError {
    let detail: String

    init(_ detail: String) {
        self.detail = detail
    }

    var errorDescription: String? { detail }
}

fileprivate struct EntryJournalDocument: Codable {
    var schemaVersion: Int
    var records: [EntryJournalRecord]

    init(records: [EntryJournalRecord]) {
        self.schemaVersion = 1
        self.records = records
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case version
        case records
        case entries
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion)
            ?? container.decodeIfPresent(Int.self, forKey: .version)
            ?? 0
        if container.contains(.records) {
            self.records = try container.decode([EntryJournalRecord].self, forKey: .records)
        } else if container.contains(.entries) {
            self.records = try container.decode([EntryJournalRecord].self, forKey: .entries)
        } else {
            throw DecodingError.keyNotFound(
                CodingKeys.records,
                .init(
                    codingPath: decoder.codingPath,
                    debugDescription: "Journal file has no records."
                )
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(records, forKey: .records)
    }
}

private struct EntryJournalArchiveBucket: Codable {
    var schemaVersion: Int
    var commitIDs: [String]

    init(commitIDs: [String]) {
        self.schemaVersion = 1
        self.commitIDs = commitIDs
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case commitIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        let decodedIDs = try container.decode([String].self, forKey: .commitIDs)
        guard self.schemaVersion == 1,
              decodedIDs.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              Set(decodedIDs).count == decodedIDs.count else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Archive bucket version or identifiers are invalid."
            ))
        }
        self.commitIDs = decodedIDs
    }
}

private struct EntryJournalArchiveStore {
    let legacyArchiveURL: URL
    let directoryURL: URL

    private static let bucketSchemaVersion = 1

    init(legacyArchiveURL: URL) {
        self.legacyArchiveURL = legacyArchiveURL
        self.directoryURL = legacyArchiveURL
            .deletingPathExtension()
            .appendingPathExtension("store")
    }

    func records(
        matchingKey key: String,
        sourceFingerprint: String?
    ) throws -> [EntryJournalRecord] {
        try migrateLegacyArchiveIfNeeded()
        var result = try records(forKey: key)
        if let sourceFingerprint {
            result.append(contentsOf: try records(matchingSourceFingerprint: sourceFingerprint))
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0.commitID).inserted }
    }

    func records(
        matchingSourceFingerprint sourceFingerprint: String
    ) throws -> [EntryJournalRecord] {
        try migrateLegacyArchiveIfNeeded()
        let ids = try readBucket(
            scope: "sources",
            lookupValue: sourceFingerprint
        )
        return try readRecords(for: ids).filter {
            $0.sourceFingerprint == sourceFingerprint
        }
    }

    func record(forCommitID commitID: String) throws -> EntryJournalRecord? {
        try migrateLegacyArchiveIfNeeded()
        let fileURL = recordURL(forCommitID: commitID)
        guard let data = try EntryJournalStore.readData(
            at: fileURL,
            isArchive: true
        ) else {
            return nil
        }
        let record = try EntryJournalStore.decodeArchiveRecord(data, from: fileURL)
        guard record.commitID == commitID else {
            throw EntryJournalStoreError.archiveCorrupt(
                path: fileURL.path,
                detail: "归档记录标识与索引不一致。"
            )
        }
        return record
    }

    func upsert(
        records: [EntryJournalRecord]
    ) throws {
        try migrateLegacyArchiveIfNeeded()
        for record in records {
            guard record.isValid, isTerminal(record.status) else {
                throw EntryJournalStoreError.invalidRecord
            }
        }
        for record in records {
            try writeRecordUpsert(record, allowOverwrite: true)
        }
    }

    func upsert(
        _ record: EntryJournalRecord,
        allowOverwrite: Bool
    ) throws {
        try migrateLegacyArchiveIfNeeded()
        try writeRecordUpsert(record, allowOverwrite: allowOverwrite)
    }

    private func writeRecordUpsert(
        _ record: EntryJournalRecord,
        allowOverwrite: Bool
    ) throws {
        guard record.isValid else {
            throw EntryJournalStoreError.invalidRecord
        }

        let recordFileURL = recordURL(forCommitID: record.commitID)
        let existingRecord = try readValidatedRecord(at: recordFileURL)
        if let existingRecord, existingRecord.commitID != record.commitID {
            throw EntryJournalStoreError.archiveRecordConflict(
                commitID: record.commitID
            )
        }
        if let existingRecord, !allowOverwrite, existingRecord != record {
            throw EntryJournalStoreError.archiveRecordConflict(
                commitID: record.commitID
            )
        }

        var keyBucket = try readBucket(
            scope: "keys",
            lookupValue: record.idempotencyKey
        )
        var sourceBucket: [String]?
        if let sourceFingerprint = record.sourceFingerprint {
            sourceBucket = try readBucket(
                scope: "sources",
                lookupValue: sourceFingerprint
            )
        }

        let recordData = try EntryJournalStore.encode(record)
        try writeAtomically(recordData, to: recordFileURL)

        if !keyBucket.contains(record.commitID) {
            keyBucket.append(record.commitID)
            try writeBucket(
                commitIDs: keyBucket,
                scope: "keys",
                lookupValue: record.idempotencyKey
            )
        }
        if let sourceFingerprint = record.sourceFingerprint,
           var sourceBucket,
           !sourceBucket.contains(record.commitID) {
            sourceBucket.append(record.commitID)
            try writeBucket(
                commitIDs: sourceBucket,
                scope: "sources",
                lookupValue: sourceFingerprint
            )
        }
    }

    private func records(forKey key: String) throws -> [EntryJournalRecord] {
        let ids = try readBucket(scope: "keys", lookupValue: key)
        return try readRecords(for: ids).filter {
            $0.idempotencyKey == key
        }
    }

    private func readRecords(for commitIDs: [String]) throws -> [EntryJournalRecord] {
        var result: [EntryJournalRecord] = []
        result.reserveCapacity(commitIDs.count)
        for commitID in commitIDs {
            guard let record = try record(forCommitID: commitID) else {
                throw EntryJournalStoreError.archiveCorrupt(
                    path: recordURL(forCommitID: commitID).path,
                    detail: "归档索引引用的记录不存在。"
                )
            }
            result.append(record)
        }
        return result
    }

    private func migrateLegacyArchiveIfNeeded() throws {
        guard let legacyData = try EntryJournalStore.readData(
            at: legacyArchiveURL,
            isArchive: true
        ) else {
            return
        }
        let legacyRecords: [EntryJournalRecord]
        do {
            legacyRecords = try EntryJournalStore.decodeArchiveDocument(legacyData)
        } catch let error as EntryJournalStoreError {
            throw error
        } catch {
            throw EntryJournalStoreError.archiveCorrupt(
                path: legacyArchiveURL.path,
                detail: EntryJournalStore.readableDescription(of: error)
            )
        }

        for record in legacyRecords {
            try writeRecordUpsert(record, allowOverwrite: false)
        }
        let migratedURL = try makeLegacyArchiveBackupURL(for: legacyData)
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true
            )
            try fileManager.moveItem(at: legacyArchiveURL, to: migratedURL)
        } catch {
            throw EntryJournalStoreError.archiveMigrationFailed(
                path: legacyArchiveURL.path,
                detail: "迁移旧版归档失败：\(EntryJournalStore.readableDescription(of: error))"
            )
        }
    }

    private func makeLegacyArchiveBackupURL(for data: Data) throws -> URL {
        let hash = Self.shardHash(data)
        let baseURL = directoryURL.appendingPathComponent(
            "legacy-source-\(hash).json"
        )
        if !FileManager.default.fileExists(atPath: baseURL.path) {
            return baseURL
        }
        for _ in 0..<8 {
            let uniqueURL = directoryURL.appendingPathComponent(
                "legacy-source-\(hash)-\(UUID().uuidString.prefix(8).lowercased()).json"
            )
            if !FileManager.default.fileExists(atPath: uniqueURL.path) {
                return uniqueURL
            }
        }
        throw EntryJournalStoreError.archiveCorrupt(
            path: legacyArchiveURL.path,
            detail: "无法生成旧版归档备份文件名。"
        )
    }

    private func readValidatedRecord(at fileURL: URL) throws -> EntryJournalRecord? {
        guard let data = try EntryJournalStore.readData(
            at: fileURL,
            isArchive: true
        ) else {
            return nil
        }
        return try EntryJournalStore.decodeArchiveRecord(data, from: fileURL)
    }

    private func readBucket(
        scope: String,
        lookupValue: String
    ) throws -> [String] {
        let fileURL = bucketURL(for: lookupValue, scope: scope)
        guard let data = try EntryJournalStore.readData(
            at: fileURL,
            isArchive: true
        ) else {
            return []
        }
        guard !data.isEmpty else {
            throw EntryJournalStoreError.archiveCorrupt(
                path: fileURL.path,
                detail: "归档索引文件为空。"
            )
        }
        do {
            let bucket = try JSONDecoder().decode(
                EntryJournalArchiveBucket.self,
                from: data
            )
            guard bucket.schemaVersion == Self.bucketSchemaVersion else {
                throw EntryJournalStoreError.archiveCorrupt(
                    path: fileURL.path,
                    detail: "归档索引版本不受支持。"
                )
            }
            return bucket.commitIDs
        } catch let error as EntryJournalStoreError {
            throw error
        } catch {
            throw EntryJournalStoreError.archiveCorrupt(
                path: fileURL.path,
                detail: EntryJournalStore.readableDescription(of: error)
            )
        }
    }

    private func writeBucket(
        commitIDs: [String],
        scope: String,
        lookupValue: String
    ) throws {
        let data = try JSONEncoder().encode(
            EntryJournalArchiveBucket(commitIDs: commitIDs)
        )
        try writeAtomically(
            data,
            to: bucketURL(for: lookupValue, scope: scope)
        )
    }

    private func writeAtomically(_ data: Data, to fileURL: URL) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: .atomic)
    }

    private func recordURL(forCommitID commitID: String) -> URL {
        objectURL(for: commitID, scope: "commits")
    }

    private func bucketURL(for lookupValue: String, scope: String) -> URL {
        objectURL(for: lookupValue, scope: scope)
    }

    private func objectURL(for value: String, scope: String) -> URL {
        let hash = Self.shardHash(Data(value.utf8))
        let prefix = String(hash.prefix(2))
        return directoryURL
            .appendingPathComponent(scope, isDirectory: true)
            .appendingPathComponent(prefix, isDirectory: true)
            .appendingPathComponent("\(hash).json")
    }

    private static func shardHash(_ data: Data) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in data {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        let raw = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - raw.count) + raw
    }

    private func isTerminal(_ status: EntryJournalRecordStatus) -> Bool {
        status == .committed || status == .failed || status == .undone
    }
}
