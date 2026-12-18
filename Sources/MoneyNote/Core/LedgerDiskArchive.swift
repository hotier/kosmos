import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

enum LedgerDiskReadResult {
    case missing
    case loaded(snapshot: LedgerSnapshot, fingerprint: UInt64)
    case corrupt(detail: String)
    case unreadable(detail: String)
}

enum LedgerDiskArchiveError: Error, LocalizedError {
    case emptyArchive
    case unableToCreateUniqueBackup

    var errorDescription: String? {
        switch self {
        case .emptyArchive:
            return "账本存档为空文件。"
        case .unableToCreateUniqueBackup:
            return "无法为损坏存档创建唯一的备份文件。"
        }
    }
}

/// 主账本文件的纯 Foundation 读写层，便于隔离验证损坏、缺失和并发版本判断。
struct LedgerDiskArchive {
    let fileURL: URL

    func read() -> LedgerDiskReadResult {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            if Self.isFileNotFound(error) {
                return .missing
            }
            return .unreadable(detail: Self.readableDescription(of: error))
        }

        guard !data.isEmpty else {
            return .corrupt(detail: LedgerDiskArchiveError.emptyArchive.localizedDescription)
        }
        do {
            let snapshot = try JSONDecoder().decode(LedgerSnapshot.self, from: data)
            return .loaded(snapshot: snapshot, fingerprint: Self.fingerprint(data))
        } catch {
            return .corrupt(detail: "存档解码失败：\(Self.readableDescription(of: error))")
        }
    }

    func encode(_ snapshot: LedgerSnapshot) throws -> (data: Data, fingerprint: UInt64) {
        let data = try JSONEncoder().encode(snapshot)
        return (data, Self.fingerprint(data))
    }

    func write(_ data: Data) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: .atomic)
    }

    /// 隔离当前文件而不删除或覆盖任何既有备份。
    func quarantineInvalidArchive() throws -> URL? {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: fileURL.path) else { return nil }

        let directory = fileURL.deletingLastPathComponent()
        let baseName = fileURL.deletingPathExtension().lastPathComponent
        let fileExtension = fileURL.pathExtension
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let timestamp = formatter.string(from: Date())

        for _ in 0..<8 {
            let suffix = UUID().uuidString.prefix(8).lowercased()
            let name = fileExtension.isEmpty
                ? "\(baseName).corrupt-\(timestamp)-\(suffix)"
                : "\(baseName).corrupt-\(timestamp)-\(suffix).\(fileExtension)"
            let backupURL = directory.appendingPathComponent(name)
            guard !fileManager.fileExists(atPath: backupURL.path) else { continue }
            try fileManager.moveItem(at: fileURL, to: backupURL)
            return backupURL
        }
        throw LedgerDiskArchiveError.unableToCreateUniqueBackup
    }

    static func fingerprint(_ data: Data) -> UInt64 {
        // FNV-1a：仅用于识别同一进程基准之后的字节变化，不承担密码学校验职责。
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in data {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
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

    private static func readableDescription(of error: Error) -> String {
        let description = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return description.isEmpty ? "未知文件错误" : description
    }
}
