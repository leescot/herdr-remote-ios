import XCTest
@testable import HerdrRemote

final class WorkspaceCollapseStoreTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "WorkspaceCollapseStoreTests")!
        defaults.removePersistentDomain(forName: "WorkspaceCollapseStoreTests")
    }

    /// **預設展開。** 這條看起來理所當然，但它鎖的是「只存被摺疊的那些」這個
    /// 設計方向：空集合就是全部展開，不需要任何初始化資料。
    ///
    /// 負向驗證：若有人把語意反過來改成「存展開的那些」，這裡會紅 ——
    /// 那個方向會讓每個新 workspace 都得先寫一筆，漏寫就變成摺疊，
    /// 是個安靜的錯誤。
    func testWorkspacesAreExpandedByDefault() {
        let store = WorkspaceCollapseStore(defaults: defaults)
        XCTAssertTrue(store.collapsed.isEmpty)
        XCTAssertFalse(store.isCollapsed("w1"), "沒有任何記錄時必須是展開的")
        XCTAssertFalse(store.isCollapsed("從來沒見過的 workspace"),
                       "沒見過的 workspace 也必須是展開的")
    }

    func testCollapseThenReadBack() {
        let store = WorkspaceCollapseStore(defaults: defaults)
        store.setCollapsed(true, for: "w1")
        XCTAssertTrue(store.isCollapsed("w1"))
        XCTAssertFalse(store.isCollapsed("w2"), "摺疊一個不該影響別的")
    }

    func testExpandingRemovesTheRecord() {
        let store = WorkspaceCollapseStore(defaults: defaults)
        store.setCollapsed(true, for: "w1")
        store.setCollapsed(false, for: "w1")
        XCTAssertFalse(store.isCollapsed("w1"))
        XCTAssertTrue(store.collapsed.isEmpty,
                      "展開之後應該把記錄刪掉，而不是留一筆 false —— 那會累積")
    }

    func testCollapseIsIdempotent() {
        let store = WorkspaceCollapseStore(defaults: defaults)
        store.setCollapsed(true, for: "w1")
        store.setCollapsed(true, for: "w1")
        XCTAssertEqual(store.collapsed, ["w1"])
    }

    /// 狀態必須跨 app 重啟活著 —— 使用者摺疊起來就是不想再看到它。
    /// 這裡用「同一份 UserDefaults 建第二個 store」模擬重啟。
    func testStateSurvivesANewStoreInstance() {
        WorkspaceCollapseStore(defaults: defaults).setCollapsed(true, for: "w1")
        XCTAssertTrue(WorkspaceCollapseStore(defaults: defaults).isCollapsed("w1"))
    }

    /// 已經被刪掉的 workspace 要從記錄裡銷帳，否則 id 會永遠累積在
    /// `UserDefaults` 裡。跟 `ScrollDebtStore` 對消失的 pane 銷帳同一招。
    func testPruneDropsWorkspacesThatNoLongerExist() {
        let store = WorkspaceCollapseStore(defaults: defaults)
        store.setCollapsed(true, for: "w1")
        store.setCollapsed(true, for: "已經被刪掉的")

        store.prune(existing: ["w1", "w2"])

        XCTAssertEqual(store.collapsed, ["w1"],
                       "snapshot 裡不存在的 workspace 應該被清掉")
    }

    /// prune 不能誤傷還在的 workspace —— 這條分開寫，因為它跟上面那條會因為
    /// 不同的錯誤而紅：上面是「沒清乾淨」，這裡是「清過頭」。
    func testPruneKeepsWorkspacesThatStillExist() {
        let store = WorkspaceCollapseStore(defaults: defaults)
        store.setCollapsed(true, for: "w1")
        store.prune(existing: ["w1", "w2", "w3"])
        XCTAssertTrue(store.isCollapsed("w1"))
    }

    /// snapshot 暫時空了（例如剛連上還沒收到資料）不該把所有摺疊狀態清光。
    ///
    /// 這是真實會發生的情況，而且後果是使用者摺好的一整份設定無聲消失。
    /// 呼叫端有責任不要在空 snapshot 上呼叫 prune —— 這條測試把那個責任
    /// 寫下來，順便記錄「若日後改成自動 prune，必須先擋掉空集合」。
    func testPruneWithEmptySetWipesEverything() {
        let store = WorkspaceCollapseStore(defaults: defaults)
        store.setCollapsed(true, for: "w1")
        store.prune(existing: [])
        XCTAssertTrue(store.collapsed.isEmpty,
                      "prune 對空集合就是全清 —— 所以呼叫端不可以在 snapshot 為空時呼叫它")
    }
}
