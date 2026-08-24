import XCTest
@testable import HerdrRemote

final class HostKeyStoreTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "HostKeyStoreTests")!
        defaults.removePersistentDomain(forName: "HostKeyStoreTests")
    }

    // 控制器補充要求 B：host 用 Tailscale MagicDNS 名稱，不是固定 IP
    // 只是任意一個 host 字串，內容不影響測試邏輯。
    private static let host = "herdr-host.example.ts.net"

    func testFirstSightIsTrustedAndRemembered() {
        let store = HostKeyStore(defaults: defaults)
        XCTAssertEqual(store.decide(host: Self.host, fingerprint: "AAA"), .trustedFirstUse)
        XCTAssertEqual(store.decide(host: Self.host, fingerprint: "AAA"), .matches)
    }

    func testChangedFingerprintIsReportedAsMismatch() {
        let store = HostKeyStore(defaults: defaults)
        _ = store.decide(host: Self.host, fingerprint: "AAA")
        XCTAssertEqual(store.decide(host: Self.host, fingerprint: "BBB"),
                       .mismatch(stored: "AAA"))
    }

    func testMismatchDoesNotOverwriteStoredFingerprint() {
        let store = HostKeyStore(defaults: defaults)
        _ = store.decide(host: "h", fingerprint: "AAA")
        _ = store.decide(host: "h", fingerprint: "BBB")
        XCTAssertEqual(store.decide(host: "h", fingerprint: "AAA"), .matches,
                       "被拒絕的指紋不可覆寫已信任的指紋")
    }

    func testDifferentHostsAreIndependent() {
        let store = HostKeyStore(defaults: defaults)
        _ = store.decide(host: "a", fingerprint: "AAA")
        XCTAssertEqual(store.decide(host: "b", fingerprint: "BBB"), .trustedFirstUse)
    }

    // MARK: - R66：忘掉 host key

    /// `clear` 是**唯一**能讓 TOFU 重來的入口。
    ///
    /// 這條測試同時鎖住兩件事：清完之後下一次 `decide` 必須是
    /// `.trustedFirstUse`（否則設定頁那顆按鈕等於沒作用），以及它只影響
    /// 指定的那台主機。
    func testClearMakesTheNextConnectionTrustOnFirstUseAgain() {
        let store = HostKeyStore(defaults: defaults)
        XCTAssertEqual(store.decide(host: Self.host, fingerprint: "AAA"), .trustedFirstUse)
        XCTAssertEqual(store.decide(host: Self.host, fingerprint: "AAA"), .matches)

        store.clear(host: Self.host)

        XCTAssertEqual(store.decide(host: Self.host, fingerprint: "完全不同的指紋"),
                       .trustedFirstUse,
                       "忘掉之後，下一次連線會無條件信任當時回應的主機 —— "
                       + "這正是設定頁那個對話框要警告使用者的後果")
    }

    func testClearOnlyAffectsTheGivenHost() {
        let store = HostKeyStore(defaults: defaults)
        _ = store.decide(host: Self.host, fingerprint: "AAA")
        _ = store.decide(host: "another.example.ts.net", fingerprint: "BBB")

        store.clear(host: Self.host)

        XCTAssertEqual(store.decide(host: "another.example.ts.net", fingerprint: "BBB"), .matches,
                       "清一台不該把別台的指紋一起丟掉")
    }

    /// **mismatch 仍然絕不覆寫。**
    ///
    /// 加了 `clear` 之後這條更重要：唯一能讓 TOFU 重來的路必須是那顆
    /// 使用者明確按下的按鈕，不能是「連線時遇到不符就順手更新」。
    /// 負向驗證：若有人為了「方便」讓 `decide` 在 mismatch 時覆寫，這裡會紅。
    func testMismatchStillNeverOverwritesEvenAfterClearExists() {
        let store = HostKeyStore(defaults: defaults)
        _ = store.decide(host: Self.host, fingerprint: "原本的")

        XCTAssertEqual(store.decide(host: Self.host, fingerprint: "冒充的"),
                       .mismatch(stored: "原本的"))
        XCTAssertEqual(store.fingerprint(for: Self.host), "原本的",
                       "遇到不符之後，記住的仍然必須是原本那個")
    }

    /// 沒釘選過的主機讀不到指紋 —— 設定頁靠這個顯示「尚未釘選」。
    func testFingerprintIsNilBeforeFirstConnection() {
        let store = HostKeyStore(defaults: defaults)
        XCTAssertNil(store.fingerprint(for: Self.host))
        _ = store.decide(host: Self.host, fingerprint: "AAA")
        XCTAssertEqual(store.fingerprint(for: Self.host), "AAA")
    }
}
