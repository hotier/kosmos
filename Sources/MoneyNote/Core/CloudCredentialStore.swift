import Foundation
#if canImport(Security)
import Security
#endif

/// 云端 API Key 的独立安全存储。
///
/// 主账本快照 `moneynote.json` 永远不写入 API Key：快照会参与跨进程同步、
/// 备份与诊断读取，明文落盘会把凭据暴露到账本文件里。Key 单独存 Keychain
/// （仅本机、首次解锁后可访问，不随 iCloud 同步）。
/// 旧版本存档里仍带明文 Key 时，读取后会迁移进 Keychain，并在下一次保存时从快照中移除。
enum CloudCredentialStore {
    private static let service = "com.moros.kosmos.ai"
    private static let account = "cloudAPIKey"

    #if canImport(Security)
    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func loadAPIKey() -> String {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return ""
        }
        return value
    }

    static func saveAPIKey(_ rawValue: String) {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty {
            if SecItemCopyMatching(baseQuery as CFDictionary, nil) == errSecSuccess {
                SecItemDelete(baseQuery as CFDictionary)
            }
            return
        }
        let data = Data(value.utf8)
        let updateAttributes: [String: Any] = [
            kSecValueData as String: data,
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }
    #else
    // 非 Apple 平台（Linux 回归 harness 等）只保存在进程内存。
    private static var memoryValue = ""

    static func loadAPIKey() -> String { memoryValue }

    static func saveAPIKey(_ rawValue: String) {
        memoryValue = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    #endif
}
