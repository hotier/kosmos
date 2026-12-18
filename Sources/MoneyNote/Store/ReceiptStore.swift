import UIKit
import CryptoKit

struct ReceiptAttachment: Equatable, Sendable {
    let uri: String?
    let fingerprint: String
}

/// 票据图片本地存储：保存到 ApplicationSupport/Receipts，返回相对文件名。
enum ReceiptStore {
    static func save(_ image: UIImage) -> String? {
        saveWithFingerprint(image)?.uri
    }

    static func saveWithFingerprint(_ image: UIImage) -> ReceiptAttachment? {
        guard let data = image.jpegData(compressionQuality: 0.7) else { return nil }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Receipts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "\(digest).jpg"
        let url = dir.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: url.path) {
            return ReceiptAttachment(uri: name, fingerprint: digest)
        }
        do {
            try data.write(to: url, options: .atomic)
            return ReceiptAttachment(uri: name, fingerprint: digest)
        } catch {
            return nil
        }
    }

    static func fingerprint(_ image: UIImage) -> String? {
        guard let data = image.jpegData(compressionQuality: 0.7) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 根据相对文件名加载图片。
    static func load(_ name: String) -> UIImage? {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Receipts", isDirectory: true)
        return UIImage(contentsOfFile: dir.appendingPathComponent(name).path)
    }
}
