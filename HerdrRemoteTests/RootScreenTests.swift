import XCTest
@testable import HerdrRemote

/// R66：根層級「顯示哪一頁」的優先順序。
///
/// 這組測試的存在理由是一個具體的陷阱：`transport` 壓過 `needsKeyImport`。
/// 換金鑰的流程若只設 `needsKeyImport = true` 而沒有先把 `transport` 放掉，
/// **畫面根本不會切到匯入頁**，使用者會覺得設定頁那顆按鈕壞了 ——
/// 而且不會有任何編譯錯誤或執行期錯誤。
final class RootScreenTests: XCTestCase {

    /// **這是整組裡最重要的一條。**
    ///
    /// 它把「換金鑰必須先放掉 transport」這個前提寫成可執行的事實。
    /// 負向驗證：若有人把 `RootScreen.decide` 的前兩個分支對調（讓
    /// `needsKeyImport` 壓過 `transport`），這裡會紅 —— 那個改動看起來無害，
    /// 實際上會讓「連線正常時 needsKeyImport 意外為 true」直接把使用者踢出
    /// 工作階段。
    func testKeyImportIsHiddenWhileTransportExists() {
        XCTAssertEqual(
            RootScreen.decide(hasTransport: true, needsKeyImport: true, setupError: nil),
            .session,
            "有連線時列表優先 —— 所以換金鑰的流程必須先把 transport 放掉"
        )
    }

    func testKeyImportShowsOnceTransportIsGone() {
        XCTAssertEqual(
            RootScreen.decide(hasTransport: false, needsKeyImport: true, setupError: nil),
            .keyImport
        )
    }

    /// 連線正常時，殘留的 `setupError` 不該把使用者從列表拉走。
    func testSessionWinsOverStaleError() {
        XCTAssertEqual(
            RootScreen.decide(hasTransport: true, needsKeyImport: false, setupError: "舊的錯誤"),
            .session
        )
    }

    /// 首次啟動：沒有金鑰時要去匯入頁，不是錯誤頁。
    /// （`connect()` 的 `catch KeychainError.notFound` 會設定這個狀態。）
    func testKeyImportWinsOverError() {
        XCTAssertEqual(
            RootScreen.decide(hasTransport: false, needsKeyImport: true, setupError: "連線失敗"),
            .keyImport,
            "要求匯入金鑰時不該顯示錯誤頁 —— 那會讓使用者以為要先修好連線才能換鑰"
        )
    }

    func testErrorShowsWhenThereIsNothingElse() {
        XCTAssertEqual(
            RootScreen.decide(hasTransport: false, needsKeyImport: false, setupError: "逾時"),
            .setupError("逾時")
        )
    }

    /// 什麼都沒有 = 還在連線中，不是錯誤。
    func testConnectingIsTheDefault() {
        XCTAssertEqual(
            RootScreen.decide(hasTransport: false, needsKeyImport: false, setupError: nil),
            .connecting
        )
    }

    /// 把八種狀態組合一次列完。
    ///
    /// 上面那幾條各自鎖一個「會出事的具體情境」並帶著解釋；這條補的是覆蓋率 ——
    /// 三個布林值有八種組合，逐條寫會讓真正重要的那幾條淹沒在樣板裡。
    func testEveryStateCombination() {
        let cases: [(hasTransport: Bool, needsKeyImport: Bool, error: String?, expected: RootScreen)] = [
            (true,  true,  "e",  .session),
            (true,  true,  nil,  .session),
            (true,  false, "e",  .session),
            (true,  false, nil,  .session),
            (false, true,  "e",  .keyImport),
            (false, true,  nil,  .keyImport),
            (false, false, "e",  .setupError("e")),
            (false, false, nil,  .connecting),
        ]
        for c in cases {
            XCTAssertEqual(
                RootScreen.decide(hasTransport: c.hasTransport,
                                  needsKeyImport: c.needsKeyImport,
                                  setupError: c.error),
                c.expected,
                "hasTransport=\(c.hasTransport) needsKeyImport=\(c.needsKeyImport) error=\(c.error ?? "nil")"
            )
        }
    }
}
