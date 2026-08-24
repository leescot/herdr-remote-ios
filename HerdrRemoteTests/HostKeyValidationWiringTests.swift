import XCTest
@testable import HerdrRemote

/// 負向驗證 F.3：涵蓋「host key 不符時連線被拒」這條路徑——不對真實主機連線
/// （用隔離的 `UserDefaults` suite 當 fake store），直接測試
/// `AppConfiguration.makeValidateHostKey(store:host:)` 產出的閉包，這正是
/// `SSHTransport` 的 `HostKeyDelegate.validateHostKey(hostKey:validationCompletePromise:)`
/// 唯一會呼叫的那個函式：回傳 `false` 時 `validationCompletePromise` 會被
/// `fail(TransportError.hostKeyRejected(presented:))`，連線因此被拒。
///
/// 如果有人把 `AppConfiguration.makeValidateHostKey` 改成「永遠回傳 true」，
/// `testMismatchIsRejected` 必須變紅——這是這個檔案存在的唯一理由。
final class HostKeyValidationWiringTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "HostKeyValidationWiringTests")!
        defaults.removePersistentDomain(forName: "HostKeyValidationWiringTests")
    }

    func testFirstSightAndSubsequentMatchAreAccepted() {
        let store = HostKeyStore(defaults: defaults)
        let validate = AppConfiguration.makeValidateHostKey(store: store, host: "h")

        XCTAssertTrue(validate("AAA"), "第一次看到的 host key 必須放行（TOFU）")
        XCTAssertTrue(validate("AAA"), "跟已釘選的指紋相符必須放行")
    }

    func testMismatchIsRejected() {
        let store = HostKeyStore(defaults: defaults)
        let validate = AppConfiguration.makeValidateHostKey(store: store, host: "h")

        _ = validate("AAA")
        XCTAssertFalse(
            validate("BBB"),
            "host key 從 AAA 變成 BBB 必須被拒絕，不能自動放行——這是 SSHTransport 拒絕連線的唯一依據"
        )
    }
}
