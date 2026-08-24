import Foundation
import Security
import LocalAuthentication

enum KeychainError: Error {
    case status(OSStatus)
    case notFound
    case malformed
}

/// SSH 私鑰的 Keychain 保管。
///
/// 控制器補充要求 C：`kSecAttrAccessibleWhenUnlockedThisDeviceOnly` ——
/// 僅本機、僅解鎖時可讀，不進 iCloud 鑰匙圈同步、不進裝置備份。私鑰內容本身
/// 絕不能經過任何 log/print——這個檔案完全不記錄 `pem` 參數的值。
enum KeychainStore {
    /// Q8（審查回合）：`service` 從寫死的常數改成每個函式都可注入、預設仍是
    /// 這個正式值——production 呼叫端（`AppConfiguration`／`KeyImportModel`）
    /// 全部沿用預設值，行為不變。測試（`KeychainStoreTests`／
    /// `KeyImportModelTests`）必須改傳一個獨立的 service 字串，理由見
    /// `deletePrivateKey(service:)` 的註解。
    /// Keychain 項目的 service 名稱。用 bundle identifier 而不是寫死字串 ——
    /// bundle id 本來就因人而異（見 `Config/Base.xcconfig` 的 `BUNDLE_ID_PREFIX`），
    /// 寫死會讓不同人的建置互相看不到對方的項目，也讓這個字串變成又一個
    /// 「要記得改」的地方。
    static let defaultService = Bundle.main.bundleIdentifier ?? "HerdrRemote"
    private static let account = "ssh-private-key"

    static func savePrivateKey(_ pem: String, service: String = defaultService) throws {
        try? deletePrivateKey(service: service)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(pem.utf8),
            // 僅本機、僅解鎖時可讀，不進 iCloud、不進備份。
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.status(status) }
    }

    static func loadPrivateKey(service: String = defaultService) throws -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status != errSecItemNotFound else { throw KeychainError.notFound }
        guard status == errSecSuccess else { throw KeychainError.status(status) }
        guard let data = item as? Data, let pem = String(data: data, encoding: .utf8) else {
            throw KeychainError.malformed
        }
        return pem
    }

    /// Q8：真機上實測會踩到的洞——測試如果沿用預設的正式 `service`，
    /// `setUp()`/`tearDown()` 呼叫這個函式就會刪掉使用者已經匯入、正在使用
    /// 的私鑰。模擬器每次都是乾淨環境不會發生；真機上裝過一次、匯入過金鑰、
    /// 用了一週之後，某天跑一次測試套件就會清空。所有測試呼叫端都必須明確
    /// 傳入一個獨立的 `service`（例如 `"HerdrRemoteTests.keychain"`），
    /// 不能沿用這個預設值。
    static func deletePrivateKey(service: String = defaultService) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.status(status)
        }
    }

    /// 測試專用：讀出目前存放這個項目的 `kSecAttrAccessible` 屬性，用來驗證
    /// 「不進 iCloud、不進備份」這個安全屬性真的有生效（見負向驗證 F.2）。
    /// 不回傳、也不記錄私鑰內容本身。
    static func currentAccessibility(service: String = defaultService) throws -> CFString {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status != errSecItemNotFound else { throw KeychainError.notFound }
        guard status == errSecSuccess else { throw KeychainError.status(status) }
        guard let attributes = item as? [String: Any],
              let accessible = attributes[kSecAttrAccessible as String] as? String
        else {
            throw KeychainError.malformed
        }
        return accessible as CFString
    }
}

/// Face ID（或裝置密碼，作為 Face ID 不可用時的系統標準備援）閘門。
///
/// 控制器補充要求 D：模擬器上 `LAContext.evaluatePolicy` 需要在
/// Features > Face ID > Enrolled/Matching Face 手動模擬，不在這裡繞過。
enum BiometricGate {
    static func authenticate(reason: String = "解鎖 Herdr 的 SSH 金鑰") async throws {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            throw error ?? KeychainError.notFound
        }
        try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
    }
}
