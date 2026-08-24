import XCTest
import Security
@testable import HerdrRemote

/// 負向驗證 F.2：涵蓋 Keychain 項目的 `kSecAttrAccessible` 屬性——brief 沒有這個
/// 測試，controller 補充要求 C 特別點名要自己補。如果有人把
/// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` 改成
/// `kSecAttrAccessibleAlways`（或任何會讓私鑰進 iCloud 鑰匙圈同步／裝置備份的
/// 屬性），`testSavedKeyIsRestrictedToUnlockedThisDeviceOnly` 必須變紅。
///
/// 測試金鑰完全用 `OpenSSHKeyFixture`（Task 7）程式化產生，不使用、也不讀取
/// 任何真實金鑰檔案。斷言訊息與失敗輸出都只描述屬性是否相符，不印出金鑰內容本身。
///
/// 環境限制（實測發現，記錄在 task-12-report.md）：controller 要求的完整測試指令
/// 帶 `CODE_SIGNING_ALLOWED=NO`，這會讓整個 test host app 完全不簽章，沒有任何
/// entitlement（包含 keychain-access-groups），Keychain API 一律回
/// `errSecMissingEntitlement` (-34018)——這與這裡的程式邏輯正確與否無關，純粹是
/// 建置設定造成的環境限制（拿掉 `CODE_SIGNING_ALLOWED=NO`、用預設的
/// "Sign to Run Locally" 簽章即可正常執行，已實測驗證過）。所以這裡遇到這個
/// 特定錯誤碼就 `XCTSkip`，跟現有 `SSHTransportIntegrationTests` 在環境不齊備時
/// 主動跳過的原則一致，而不是讓整個 test target 在 CI 標準指令下變紅。
final class KeychainStoreTests: XCTestCase {
    /// Q8（審查回合）：絕對不能沿用 `KeychainStore.defaultService`——那是
    /// production 真正使用的 service，在模擬器上跑沒事，但在真機上裝過、
    /// 匯入過金鑰的裝置上跑一次測試就會刪掉使用者正在用的私鑰（setUp/
    /// tearDown 都會呼叫 `deletePrivateKey()`）。這裡改用這個 target 自己
    /// 獨立的 service，保證測試永遠不會碰到那個真正的 Keychain 項目。
    private let testService = "HerdrRemoteTests.keychain"

    override func setUp() {
        super.setUp()
        try? KeychainStore.deletePrivateKey(service: testService)
    }

    override func tearDown() {
        try? KeychainStore.deletePrivateKey(service: testService)
        super.tearDown()
    }

    /// 存 Keychain；若因為建置未簽章而拿到 `errSecMissingEntitlement`，
    /// 就用 `XCTSkip` 如實回報環境限制，而不是讓測試失敗或悄悄跳過斷言。
    private func saveOrSkipIfUnsigned(_ pem: String) throws {
        do {
            try KeychainStore.savePrivateKey(pem, service: testService)
        } catch KeychainError.status(let status) where status == errSecMissingEntitlement {
            throw XCTSkip(
                "這個建置未簽章（CODE_SIGNING_ALLOWED=NO），沒有 keychain-access-groups"
                + " entitlement，Keychain API 一律回 errSecMissingEntitlement——這是建置設定"
                + "造成的環境限制，不是程式邏輯的問題。拿掉 CODE_SIGNING_ALLOWED=NO、用預設簽章"
                + "執行這個測試檔可以驗證真正的 Keychain 存取與 accessibility 屬性。"
            )
        }
    }

    func testSavedKeyIsRestrictedToUnlockedThisDeviceOnly() throws {
        let fixtureKey = OpenSSHKeyFixture.unencryptedEd25519(
            seed: Data(repeating: 0x11, count: 32),
            comment: "keychain-store-test@herdr"
        )
        try saveOrSkipIfUnsigned(fixtureKey)

        let accessibility = try KeychainStore.currentAccessibility(service: testService)
        XCTAssertEqual(
            accessibility as String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
            "私鑰必須只在裝置解鎖時、且只在這台裝置上可讀——不能進 iCloud 鑰匙圈同步，也不能進裝置備份"
        )
    }

    func testSaveLoadDeleteRoundTrip() throws {
        let fixtureKey = OpenSSHKeyFixture.unencryptedEd25519(
            seed: Data(repeating: 0x22, count: 32),
            comment: "roundtrip-test@herdr"
        )
        try saveOrSkipIfUnsigned(fixtureKey)
        XCTAssertEqual(try KeychainStore.loadPrivateKey(service: testService), fixtureKey)

        try KeychainStore.deletePrivateKey(service: testService)
        XCTAssertThrowsError(try KeychainStore.loadPrivateKey(service: testService)) { error in
            XCTAssertEqual(error as? KeychainError, .notFound)
        }
    }
}

extension KeychainError: Equatable {
    public static func == (lhs: KeychainError, rhs: KeychainError) -> Bool {
        switch (lhs, rhs) {
        case (.notFound, .notFound), (.malformed, .malformed):
            return true
        case let (.status(a), .status(b)):
            return a == b
        default:
            return false
        }
    }
}
