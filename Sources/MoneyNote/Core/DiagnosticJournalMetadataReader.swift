import Foundation

enum DiagnosticJournalMetadataReader {
    static func read(
        activeJournalURL: URL,
        legacyArchiveURL: URL,
        archiveStoreURL: URL,
        maximumFailures: Int = 5
    ) -> DiagnosticJournalSnapshot {
        let active = readActive(activeJournalURL, maximumFailures: maximumFailures)
        let archive = readArchive(
            legacyArchiveURL: legacyArchiveURL,
            archiveStoreURL: archiveStoreURL
        )
        return DiagnosticJournalSnapshot(
            activeCount: active.count,
            archiveCount: archive.count,
            statusCounts: active.statusCounts,
            recentFailures: active.failures,
            state: "\(active.state)；\(archive.state)"
        )
    }

    private struct ActiveResult {
        var count: Int?
        var statusCounts: [String: Int]
        var failures: [DiagnosticJournalFailureSnapshot]
        var state: String
    }

    private struct ArchiveResult {
        var count: Int?
        var state: String
    }

    private static func readActive(
        _ fileURL: URL,
        maximumFailures: Int
    ) -> ActiveResult {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return ActiveResult(
                count: 0,
                statusCounts: [:],
                failures: [],
                state: "活动日志未创建"
            )
        }

        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            return ActiveResult(
                count: nil,
                statusCounts: [:],
                failures: [],
                state: "活动日志不可读取（\(readable(error))）"
            )
        }

        guard let records = decodeRecords(data, allowLegacyMap: true) else {
            return ActiveResult(
                count: nil,
                statusCounts: [:],
                failures: [],
                state: "活动日志格式异常"
            )
        }

        var statusCounts: [String: Int] = [:]
        var failures: [DiagnosticJournalFailureSnapshot] = []
        for record in records {
            let status = decodedStatus(record)
            statusCounts[status, default: 0] += 1
            guard status == "failed" else { continue }
            let message = (record["failureMessage"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            failures.append(DiagnosticJournalFailureSnapshot(
                occurredAt: decodeDate(record["updatedAt"]),
                summary: (message?.isEmpty == false)
                    ? (message ?? "")
                    : "提交状态为 failed（无附加说明）"
            ))
        }

        failures.sort { lhs, rhs in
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
        return ActiveResult(
            count: records.count,
            statusCounts: statusCounts,
            failures: Array(failures.prefix(max(maximumFailures, 0))),
            state: "活动日志可读"
        )
    }

    private static func readArchive(
        legacyArchiveURL: URL,
        archiveStoreURL: URL
    ) -> ArchiveResult {
        var stateParts: [String] = []
        var legacyCount = 0

        if FileManager.default.fileExists(atPath: legacyArchiveURL.path) {
            do {
                let data = try Data(contentsOf: legacyArchiveURL)
                guard let records = decodeRecords(data, allowLegacyMap: false) else {
                    stateParts.append("旧版聚合归档格式异常")
                    return ArchiveResult(
                        count: nil,
                        state: stateParts.joined(separator: "；")
                    )
                }
                legacyCount = records.count
                stateParts.append("旧版聚合归档 \(legacyCount) 条")
            } catch {
                stateParts.append("旧版聚合归档不可读取（\(readable(error))）")
                return ArchiveResult(
                    count: nil,
                    state: stateParts.joined(separator: "；")
                )
            }
        }

        let commitsURL = archiveStoreURL.appendingPathComponent(
            "commits",
            isDirectory: true
        )
        var shardCount = 0
        if FileManager.default.fileExists(atPath: archiveStoreURL.path) {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(
                atPath: commitsURL.path,
                isDirectory: &isDirectory
            ) {
                guard isDirectory.boolValue,
                      let enumerator = FileManager.default.enumerator(
                          at: commitsURL,
                          includingPropertiesForKeys: [.isRegularFileKey]
                      ) else {
                    stateParts.append("归档分片目录不可读取")
                    return ArchiveResult(
                        count: nil,
                        state: stateParts.joined(separator: "；")
                    )
                }
                for case let url as URL in enumerator
                    where url.pathExtension.lowercased() == "json"
                        && !url.lastPathComponent.hasPrefix("legacy-source-") {
                    if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                        shardCount += 1
                    }
                }
            }
            stateParts.append("分片归档 \(shardCount) 条")
        }

        if stateParts.isEmpty {
            stateParts.append("提交归档未创建")
        }
        return ArchiveResult(
            count: legacyCount + shardCount,
            state: stateParts.joined(separator: "；")
        )
    }

    private static func decodeRecords(
        _ data: Data,
        allowLegacyMap: Bool
    ) -> [[String: Any]]? {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(
                with: data,
                options: [.fragmentsAllowed]
              ) else {
            return nil
        }
        if let array = root as? [Any] {
            return dictionaryRecords(array)
        }
        guard let object = root as? [String: Any] else {
            return nil
        }
        if let records = object["records"] {
            guard let array = records as? [Any] else { return nil }
            return dictionaryRecords(array)
        }
        if let entries = object["entries"] {
            guard let array = entries as? [Any] else { return nil }
            return dictionaryRecords(array)
        }
        guard allowLegacyMap, !object.isEmpty else {
            return nil
        }
        return dictionaryRecords(Array(object.values))
    }

    private static func dictionaryRecords(_ values: [Any]) -> [[String: Any]]? {
        var records: [[String: Any]] = []
        records.reserveCapacity(values.count)
        for value in values {
            guard let record = value as? [String: Any] else {
                return nil
            }
            records.append(record)
        }
        return records
    }

    private static func decodedStatus(_ record: [String: Any]) -> String {
        if let status = record["status"] as? String, !status.isEmpty {
            return status
        }
        if record["undoneAt"] != nil, !(record["undoneAt"] is NSNull) {
            return "undone"
        }
        if record["committedAt"] != nil, !(record["committedAt"] is NSNull) {
            return "committed"
        }
        return "pending"
    }

    private static func decodeDate(_ rawValue: Any?) -> Date? {
        guard let number = rawValue as? NSNumber else { return nil }
        let value = number.doubleValue
        guard value.isFinite else { return nil }
        return Date(timeIntervalSinceReferenceDate: value)
    }

    private static func readable(_ error: Error) -> String {
        let description = error.localizedDescription
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return description.isEmpty ? "未知文件错误" : description
    }
}
