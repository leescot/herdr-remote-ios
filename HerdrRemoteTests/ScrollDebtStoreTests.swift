import XCTest
@testable import HerdrRemote

final class ScrollDebtStoreTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "ScrollDebtStoreTests")!
        defaults.removePersistentDomain(forName: "ScrollDebtStoreTests")
    }

    func testRecordThenReadBack() {
        let store = ScrollDebtStore(defaults: defaults)
        XCTAssertTrue(store.debts.isEmpty)
        store.record(paneID: "w1:p4")
        XCTAssertEqual(store.debts, ["w1:p4"])
    }

    func testRecordIsIdempotent() {
        let store = ScrollDebtStore(defaults: defaults)
        store.record(paneID: "w1:p4")
        store.record(paneID: "w1:p4")
        XCTAssertEqual(store.debts, ["w1:p4"])
    }

    func testClearRemovesOnlyThatPane() {
        let store = ScrollDebtStore(defaults: defaults)
        store.record(paneID: "w1:p4")
        store.record(paneID: "w2:p1")
        store.clear(paneID: "w1:p4")
        XCTAssertEqual(store.debts, ["w2:p1"])
    }

    /// 債務必須跨 app 重啟存活 —— 斷線後 app 可能直接被殺掉。
    func testDebtSurvivesNewStoreInstance() {
        ScrollDebtStore(defaults: defaults).record(paneID: "w1:p4")
        XCTAssertEqual(ScrollDebtStore(defaults: defaults).debts, ["w1:p4"])
    }

    func testClearOnEmptyStoreIsHarmless() {
        let store = ScrollDebtStore(defaults: defaults)
        store.clear(paneID: "w1:p4")
        XCTAssertTrue(store.debts.isEmpty)
    }
}
