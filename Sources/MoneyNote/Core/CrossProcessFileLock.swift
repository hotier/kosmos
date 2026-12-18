import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

enum CrossProcessFileLockError: Error, LocalizedError {
    case openFailed(path: String, code: Int32)
    case lockFailed(path: String, code: Int32)

    var errorDescription: String? {
        switch self {
        case .openFailed(let path, let code):
            return "无法打开文件锁 \(path)（errno \(code)）。"
        case .lockFailed(let path, let code):
            return "无法获取文件锁 \(path)（errno \(code)）。"
        }
    }
}

/// 基于 `flock` 的跨进程互斥锁；进程退出时由内核自动释放，不会遗留死锁。
final class CrossProcessFileLock: @unchecked Sendable {
    private let lockURL: URL

    init(lockURL: URL) {
        self.lockURL = lockURL
    }

    convenience init(protectedFileURL: URL) {
        self.init(lockURL: protectedFileURL.appendingPathExtension("lock"))
    }

    func withLock<T>(_ operation: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(
            at: lockURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(0o600))
        guard descriptor >= 0 else {
            throw CrossProcessFileLockError.openFailed(
                path: lockURL.path,
                code: errno
            )
        }
        defer { close(descriptor) }

        while true {
            if flock(descriptor, LOCK_EX) == 0 {
                break
            }
            if errno == EINTR {
                continue
            }
            throw CrossProcessFileLockError.lockFailed(
                path: lockURL.path,
                code: errno
            )
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try operation()
    }
}
