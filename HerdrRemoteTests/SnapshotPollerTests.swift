import XCTest
@testable import HerdrRemote

@MainActor
final class SnapshotPollerTests: XCTestCase {
    private func fixture() throws -> Data {
        let bundle = Bundle(for: SnapshotPollerTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "snapshot", withExtension: "json"))
        return try Data(contentsOf: url)
    }

    func testRefreshOncePublishesGroups() async throws {
        let poller = SnapshotPoller(runner: FakeCommandRunner(response: try fixture()))
        XCTAssertTrue(poller.groups.isEmpty)
        await poller.refreshOnce()
        XCTAssertFalse(poller.groups.isEmpty)
        XCTAssertNil(poller.lastError)
    }

    func testRefreshUsesSnapshotCommand() async throws {
        let runner = FakeCommandRunner(response: try fixture())
        await SnapshotPoller(runner: runner).refreshOnce()
        XCTAssertEqual(runner.invocations, [RemoteCommand.snapshot()])
    }

    /// brief Step 1 原本另外給了一個 `testMalformedResponseSetsErrorAndKeepsPreviousGroups`，
    /// 但它比較的是兩個「獨立」的 SnapshotPoller 實例（一個從頭到尾都成功、
    /// 一個從頭到尾都失敗），從未在**同一個** poller 身上先成功、再失敗、再
    /// 檢查 groups 是否被清空——實測過（負向驗證 D1）：故意把 `refreshOnce()`
    /// 的 catch 改成也清空 `groups`，那個測試依然是綠的，完全抓不到這個迴歸，
    /// 留著只會讓後人誤以為它提供了回歸保護，所以直接刪掉、換成下面這個會
    /// 真的踩到同一個實例「先成功、再失敗」路徑的版本，用一個回應可以中途切換的假
    /// runner。
    func testFailureOnSamePollerAfterSuccessDoesNotClearGroups() async throws {
        let runner = SwitchableFakeRunner(initialResponse: try fixture())
        let poller = SnapshotPoller(runner: runner)

        await poller.refreshOnce()
        let good = poller.groups
        XCTAssertFalse(good.isEmpty)
        XCTAssertNil(poller.lastError)

        runner.setResponse(Data("not json".utf8))
        await poller.refreshOnce()

        XCTAssertNotNil(poller.lastError, "格式錯誤的回應應該設置 lastError")
        XCTAssertEqual(poller.groups, good, "同一個 poller 單次失敗不該清空既有的 groups")
    }

    /// F2 的前置條件：`SnapshotPoller.blockedPaneIDs` 要正確反映「目前」的
    /// blocked pane 集合（不是歷史累積）。fixture snapshot.json 裡沒有 blocked
    /// 的 agent，這裡手刻一份最小 envelope 涵蓋 blocked／非 blocked 各一個。
    func testBlockedPaneIDsReflectsCurrentBlockedAgents() async throws {
        let json = """
        {"id":"x","result":{"snapshot":{
            "agents":[
                {"pane_id":"w1:p1","workspace_id":"w1","agent":"claude","agent_status":"blocked","terminal_title_stripped":"a"},
                {"pane_id":"w1:p2","workspace_id":"w1","agent":"codex","agent_status":"idle","terminal_title_stripped":"b"}
            ],
            "panes":[],
            "workspaces":[{"workspace_id":"w1","label":"test"}],
            "layouts":[]
        }}}
        """
        let poller = SnapshotPoller(runner: FakeCommandRunner(response: Data(json.utf8)))
        XCTAssertTrue(poller.blockedPaneIDs.isEmpty, "尚未 refresh 過，不應該有任何 blocked pane")

        await poller.refreshOnce()
        XCTAssertEqual(poller.blockedPaneIDs, ["w1:p1"])
    }

    // MARK: - start()/stop() 生命週期（controller 追加要求 D3、E2、E3）

    /// D3：先弄壞 stop()（讓它什麼都不做）就必須靠這個測試變紅，才證明測試
    /// 真的抓得到「進背景後還繼續打網路」這種迴歸。
    func testStopPreventsFurtherPolls() async throws {
        let runner = FakeCommandRunner(response: try fixture())
        let poller = SnapshotPoller(runner: runner, interval: .milliseconds(20))

        poller.start()
        try await Task.sleep(for: .milliseconds(60)) // 讓至少一次 poll 跑完
        poller.stop()

        // **先讓「已經在飛行中」的那一次落地，再取基準。**
        //
        // 這條測試原本在 stop() 之後立刻讀 count 當基準，長期間歇性失敗
        // （在 MacBook Air 上單獨跑 5 次全過、整套跑就紅）。根因不是 stop()
        // 壞了，是測試自己踩到一個時序邊界：
        //
        // - sleep(60ms) 剛好是 interval(20ms) 的**整數倍**，第 4 次 tick 正好
        //   落在觀測點上
        // - `FakeCommandRunner.run` 是 nonisolated async，從 MainActor 呼叫它
        //   會**跳離 MainActor**，於是「迴圈已經通過 isCancelled 檢查、正要
        //   記錄這一次呼叫」與「測試讀取 count」之間打開了一個窗口
        //
        // 產品契約是「stop() 之後不再**排**新的 poll」，不是「已在飛行中的
        // 呼叫會被瞬間抹掉」——`SnapshotPoller.stop()` 的註解本來就寫明了
        // 取消不保證立刻中斷。所以正確的斷言是「基準之後不再增加」。
        //
        // 不要改成把 60ms 調成 50ms：那只是把邊界推遠，race 還在。
        try await Task.sleep(for: .milliseconds(20))
        let baseline = runner.invocations.count
        XCTAssertGreaterThan(baseline, 0, "停止前應該至少 poll 過一次")

        try await Task.sleep(for: .milliseconds(150)) // 若 stop() 沒生效，這段時間會再多出好幾次呼叫
        XCTAssertEqual(
            runner.invocations.count, baseline,
            "stop() 之後不應該再有新的 poll 被送出"
        )
    }

    /// E2：`SessionListView.task` 與（未來）`scenePhase` 都可能各自呼叫一次
    /// `start()`。這裡證明第二次呼叫是 no-op，不會另外跑出第二個併發輪詢迴圈。
    func testStartCalledTwiceDoesNotCreateSecondLoop() async throws {
        let runner = FakeCommandRunner(response: try fixture())
        // interval 刻意設得很長：測試窗口內只有「迴圈啟動當下」那一次 refreshOnce()
        // 會執行，若 start() 沒有防重入，兩次呼叫會各自立刻打一次、變成 2 次。
        let poller = SnapshotPoller(runner: runner, interval: .seconds(10))

        poller.start()
        poller.start()
        try await Task.sleep(for: .milliseconds(100))
        poller.stop()

        XCTAssertEqual(
            runner.invocations.count, 1,
            "呼叫 start() 兩次不應該產生兩個併發的輪詢迴圈"
        )
    }

    // MARK: - E1：run() 耗時超過 interval 時，會不會疊出多個同時進行的請求？

    /// 用一個會實際 sleep 的假 runner（比 poll interval 還慢），證明目前
    /// 「await 完 refreshOnce() 才排下一次 sleep」的迴圈結構天生不會併發。
    func testSlowRunDoesNotOverlapWithNextPoll() async throws {
        let runner = SlowFakeRunner(response: try fixture(), delay: .milliseconds(120))
        let poller = SnapshotPoller(runner: runner, interval: .milliseconds(30))

        poller.start()
        try await Task.sleep(for: .milliseconds(400)) // 遠超過一個 run() 的耗時，讓迴圈有機會疊加
        poller.stop()

        XCTAssertLessThanOrEqual(
            runner.maxConcurrentCalls, 1,
            "run() 較慢時，迴圈結構不應該疊出兩個同時進行中的請求"
        )
    }

    // MARK: - Task 9 控制器要求 D：退回列表時重新 start() 是否真的等一輪 interval？

    /// D：`SessionListView` 導覽進終端畫面時 `.onDisappear` 會 `stop()`；退回
    /// 列表時 `.task` 重新觸發 `start()`。審查者擔心這代表「要再等一輪完整
    /// interval（3 秒）才看到最新狀態」。這裡直接驗證：`start()` 的迴圈是
    /// 「先 `await refreshOnce()`、才 `sleep(interval)`」，所以 stop() 後
    /// 再 start()，下一次 poll 幾乎立刻發生（遠早於一個 interval），
    /// 不是等滿一輪 interval 才更新。interval 刻意設得比較長（1 秒），讓
    /// 「立刻 refresh」與「等滿一輪」在時間上有明顯區隔可以斷言。
    func testRestartAfterStopRefreshesImmediately() async throws {
        let runner = FakeCommandRunner(response: try fixture())
        let poller = SnapshotPoller(runner: runner, interval: .seconds(1))

        poller.start()
        try await Task.sleep(for: .milliseconds(30)) // 讓第一次 refreshOnce() 跑完
        poller.stop()
        let countBeforeRestart = runner.invocations.count
        XCTAssertGreaterThan(countBeforeRestart, 0)

        poller.start()
        // 只等一小段（遠小於 1 秒的 interval），若沒有立刻 refresh，
        // 這時 invocations 應該還停在 countBeforeRestart。
        try await Task.sleep(for: .milliseconds(50))
        poller.stop()

        XCTAssertGreaterThan(
            runner.invocations.count, countBeforeRestart,
            "重新 start() 應該立刻（在遠小於一個 interval 的時間內）再 refresh 一次，" +
            "而不是要等滿一輪 3 秒／1 秒的 interval 才看到最新狀態"
        )
    }

    // MARK: - E3：進背景 stop() 時，正在進行中的 run() 有沒有真的被中止？

    /// 用會被 Task 取消打斷的假 runner（`Task.sleep` 本身是 cancellation-aware），
    /// 驗證 `stop()` 造成的取消不會被 `refreshOnce()` 誤判成「錯誤」顯示給使用者
    /// —— 這是進背景時常見的體驗地雷：畫面短暫閃過一個「CancellationError」。
    func testStopDuringInFlightRunDoesNotSurfaceCancellationAsError() async throws {
        let runner = SlowFakeRunner(response: try fixture(), delay: .milliseconds(300))
        let poller = SnapshotPoller(runner: runner, interval: .seconds(5))

        poller.start()
        try await Task.sleep(for: .milliseconds(50)) // 確保已經進入 run() 的等待中
        poller.stop()
        try await Task.sleep(for: .milliseconds(400)) // 等被取消的呼叫真的落地

        XCTAssertNil(poller.lastError, "stop() 造成的取消不應該被當成錯誤顯示給使用者")
    }

    // MARK: - Task 13：settleScrollDebts（追蹤清單第 3 項／R29）

    private func snapshotJSON(paneID: String, offsetFromBottom: Int) -> Data {
        Data("""
        {"id":"x","result":{"snapshot":{
            "agents":[
                {"pane_id":"\(paneID)","workspace_id":"w1","agent":"claude","agent_status":"idle","terminal_title_stripped":"a"}
            ],
            "panes":[
                {"pane_id":"\(paneID)","scroll":{"offset_from_bottom":\(offsetFromBottom),"max_offset_from_bottom":500,"viewport_rows":24}}
            ],
            "workspaces":[{"workspace_id":"w1","label":"test"}],
            "layouts":[{"panes":[{"pane_id":"\(paneID)","rect":{"width":80,"height":24}}]}]
        }}}
        """.utf8)
    }

    private func debtStore(_ name: String) -> ScrollDebtStore {
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return ScrollDebtStore(defaults: defaults)
    }

    /// 已經在底部（offset == 0）的 pane：不需要開任何 channel 就直接銷帳。
    func testSettleScrollDebtsClearsPaneAlreadyAtBottomWithoutOpening() async throws {
        let store = debtStore("SettleScrollDebtsTests.atBottom")
        store.record(paneID: "w1:p1")
        let poller = SnapshotPoller(runner: FakeCommandRunner(response: snapshotJSON(paneID: "w1:p1", offsetFromBottom: 0)))
        await poller.refreshOnce()

        var openCalls = 0
        await poller.settleScrollDebts(using: { _, _, _ in openCalls += 1; return true }, debts: store)

        XCTAssertEqual(openCalls, 0, "已經在底部不需要開 channel")
        XCTAssertTrue(store.debts.isEmpty)
    }

    /// 還沒到底：開一條 channel 補救；驗證傳給 `open` 的參數是這次 snapshot
    /// 量到的真實 geometry／offset。
    ///
    /// P2（Task 14 審查追加）：`open()` 回傳成功**不**代表已經驗證到底
    /// ——agent 持續輸出時，從「讀到 offset」到「送出 scroll down」之間
    /// 畫面還會再漂，成功即銷帳會讓「少捲了卻照樣銷帳」的殘留再也不會被
    /// 重試。所以這裡改成斷言 `open()` 成功後 debt **仍然存在**，真正的
    /// 銷帳條件收斂成下一輪新 snapshot 驗證 offset == 0（見
    /// `testSettleScrollDebtsClearsOnlyAfterFreshSnapshotConfirmsOffsetZero`）。
    func testSettleScrollDebtsOpensChannelWithLiveGeometryButDoesNotClearOnOpenAlone() async throws {
        let store = debtStore("SettleScrollDebtsTests.success")
        store.record(paneID: "w1:p1")
        let poller = SnapshotPoller(runner: FakeCommandRunner(response: snapshotJSON(paneID: "w1:p1", offsetFromBottom: 12)))
        await poller.refreshOnce()

        var seen: (String, PaneGeometry, Int)?
        await poller.settleScrollDebts(using: { paneID, geometry, offset in
            seen = (paneID, geometry, offset)
            return true
        }, debts: store)

        let (paneID, geometry, offset) = try XCTUnwrap(seen)
        XCTAssertEqual(paneID, "w1:p1")
        XCTAssertEqual(geometry, PaneGeometry(cols: 80, rows: 24), "應該用這次 snapshot 量到的真實 rect，不是猜測值")
        XCTAssertEqual(offset, 12)
        XCTAssertEqual(
            store.debts, ["w1:p1"],
            "open() 成功只代表補救指令送出，還沒被下一輪新 snapshot 驗證到底前不能銷帳"
        )
    }

    /// P2（Task 14 審查追加）：debt 只有在下一輪 poll 用**新的** snapshot
    /// 驗證 offset 真的是 0 之後才銷帳——不是「補救指令送出成功」就銷帳。
    /// 模擬：第一次 settle（offset=12，open 成功）debt 應該還在；換一份
    /// offset=0 的新回應、跑下一輪 `refreshOnce()` 之後再 settle 一次，
    /// 這次不需要開 channel 就直接銷帳。
    func testSettleScrollDebtsClearsOnlyAfterFreshSnapshotConfirmsOffsetZero() async throws {
        let store = debtStore("SettleScrollDebtsTests.confirmedZero")
        store.record(paneID: "w1:p1")
        let runner = SwitchableFakeRunner(initialResponse: snapshotJSON(paneID: "w1:p1", offsetFromBottom: 12))
        let poller = SnapshotPoller(runner: runner)
        await poller.refreshOnce()

        await poller.settleScrollDebts(using: { _, _, _ in true }, debts: store)
        XCTAssertEqual(store.debts, ["w1:p1"], "open() 成功不代表已經驗證到底，還不能銷帳")

        // 下一輪 poll：新 snapshot 顯示已經真的捲到底了。
        runner.setResponse(snapshotJSON(paneID: "w1:p1", offsetFromBottom: 0))
        await poller.refreshOnce()

        var openCalls = 0
        await poller.settleScrollDebts(using: { _, _, _ in openCalls += 1; return true }, debts: store)
        XCTAssertEqual(openCalls, 0, "offset 已經是 0，不需要再開 channel")
        XCTAssertTrue(store.debts.isEmpty, "新 snapshot 驗證 offset==0 後才銷帳")
    }

    /// `open` 失敗（例如另一台裝置正佔用同一個 pane）：debt 應該留著，
    /// 等下一輪 poll 再試，不能被誤清掉。
    func testSettleScrollDebtsKeepsDebtWhenOpenFails() async throws {
        let store = debtStore("SettleScrollDebtsTests.failure")
        store.record(paneID: "w1:p1")
        let poller = SnapshotPoller(runner: FakeCommandRunner(response: snapshotJSON(paneID: "w1:p1", offsetFromBottom: 12)))
        await poller.refreshOnce()

        await poller.settleScrollDebts(using: { _, _, _ in false }, debts: store)

        XCTAssertEqual(store.debts, ["w1:p1"], "open 失敗不該清除 debt")
    }

    /// pane 已經不存在於目前的 snapshot（例如整個關掉了）：債務直接失效清除，
    /// 不嘗試開 channel。
    func testSettleScrollDebtsClearsDebtForPaneNoLongerPresent() async throws {
        let store = debtStore("SettleScrollDebtsTests.gone")
        store.record(paneID: "w1:pGone")
        let poller = SnapshotPoller(runner: FakeCommandRunner(response: snapshotJSON(paneID: "w1:p1", offsetFromBottom: 12)))
        await poller.refreshOnce()

        var openCalls = 0
        await poller.settleScrollDebts(using: { _, _, _ in openCalls += 1; return true }, debts: store)

        XCTAssertEqual(openCalls, 0)
        XCTAssertTrue(store.debts.isEmpty)
    }
}

/// 只給這個測試檔用：模擬「網路比較慢」的 CommandRunner，可設定延遲，
/// 並記錄目前／歷史最高同時執行數，用來驗證 E1（不重疊）與 E3（取消是否真的生效）。
private final class SlowFakeRunner: CommandRunner, @unchecked Sendable {
    private let response: Data
    private let delay: Duration
    private let lock = NSLock()
    private var recorded: [[String]] = []
    private var concurrent = 0
    private var maxConcurrent = 0

    init(response: Data, delay: Duration) {
        self.response = response
        self.delay = delay
    }

    func run(_ argv: [String]) async throws -> Data {
        lock.withLock {
            recorded.append(argv)
            concurrent += 1
            maxConcurrent = max(maxConcurrent, concurrent)
        }
        defer { lock.withLock { concurrent -= 1 } }
        try await Task.sleep(for: delay) // cancellation-aware：Task 被取消時會拋 CancellationError
        return response
    }

    var invocations: [[String]] { lock.withLock { recorded } }
    var maxConcurrentCalls: Int { lock.withLock { maxConcurrent } }
}

/// 只給這個測試檔用：跟 `FakeCommandRunner` 一樣一次性回應，但回應內容可以
/// 在測試中途切換——用來驗證「同一個 poller 先成功、再失敗」這個
/// `FakeCommandRunner`（固定回應）表達不出來的場景（見
/// testFailureOnSamePollerAfterSuccessDoesNotClearGroups）。
private final class SwitchableFakeRunner: CommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var response: Data

    init(initialResponse: Data) { self.response = initialResponse }

    func setResponse(_ data: Data) { lock.withLock { response = data } }

    func run(_ argv: [String]) async throws -> Data {
        lock.withLock { response }
    }
}
