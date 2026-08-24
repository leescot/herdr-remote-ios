import XCTest
@testable import HerdrRemote

@MainActor
final class TerminalSessionTests: XCTestCase {
    private func makeAgent(cols: Int = 149, rows: Int = 46) -> AgentEntry {
        AgentEntry(
            paneID: "w1:p4", workspaceID: "w1", kind: "codex", title: "t",
            status: .idle,
            scroll: ScrollInfo(offsetFromBottom: 0, maxOffsetFromBottom: 500, viewportRows: rows),
            geometry: PaneGeometry(cols: cols, rows: rows)
        )
    }

    func testAttachResizesToMobile() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel)
        await session.attach()
        XCTAssertEqual(channel.sentTypes, ["terminal.resize"])
        XCTAssertTrue(session.isMobileSize)
    }

    func testDetachRestoresOriginalAndReleases() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel)
        await session.attach()
        await session.detach()
        XCTAssertEqual(channel.sentTypes,
                       ["terminal.resize", "terminal.resize", "terminal.release"])
        XCTAssertTrue(channel.isClosed)
    }

    func testFramesAreFedToTerminalAndUpdateGrid() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel)
        await session.attach()
        // "A" 寫進終端第一格
        channel.emit(.frame(seq: 1, isFull: true, cols: 60, rows: 24, bytes: [0x41]))
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(session.terminal.getCharData(col: 0, row: 0)?.getCharacter(), "A")
    }

    func testClosedMessageSurfacesReason() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel)
        await session.attach()
        channel.emit(.closed(reason: "detached"))
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(session.closedReason, "detached")
    }

    func testMaxScrollbackComesFromAgentScrollInfo() {
        let session = TerminalSession(agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: FakeChannel())
        XCTAssertEqual(session.maxScrollback, 500)
    }

    /// 負向驗證 E2：brief 給的 `testDetachRestoresOriginalAndReleases` 全程
    /// `scrollOffset` 都是 0，`SizeRestorePolicy.onDetach` 不會產生 scroll
    /// 訊息，因此那個測試量不到「先 scroll 再 resize」這個順序（見
    /// `SizeRestorePolicy.swift` 的註解：捲動不會自動還原、必須趁連線還活著先
    /// 送，尺寸則有 server 端的兜底，順序反過來會還原不了正確的捲動位置）。
    /// 這裡先 `scroll(.up)` 讓 `scrollOffset > 0`，再 `detach()`，讓
    /// `onDetach` 真的要送出 scroll 訊息，才能量到順序。
    func testDetachSendsScrollBeforeResizeWhenScrolled() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel)
        await session.attach()
        await session.scroll(.up, lines: 10)
        await session.detach()

        // 最後三則訊息是 detach() 觸發的：scroll → resize → release。
        let tail = Array(channel.sentTypes.suffix(3))
        XCTAssertEqual(tail, ["terminal.scroll", "terminal.resize", "terminal.release"])
    }

    /// 控制器補充要求 B ＋ 負向驗證 E3：`SizeRestorePolicy.onResize` 刻意不對
    /// cols/rows 做 clamp，前提是 `cols <= 0 || rows <= 0` 的回退發生在呼叫
    /// policy 之前。`TerminalSession.mobileGeometry(measuredCols:measuredRows:)`
    /// 是 `attach()` 用來做這個回退判斷的純函式，抽出來單獨測——
    /// 拿掉 `attach()` 裡呼叫這個函式的那一行（或拿掉函式內的 guard），
    /// 這裡就必須變紅。
    ///
    /// 之所以不透過真的 `TerminalView` 去逼出這條分支：實測（見
    /// task-9-report.md F3）發現即使完全不把 `TerminalView` 加入任何 window，
    /// `layoutIfNeeded()` 用 `TerminalSession.init` 給的固定 390×500 frame
    /// 也能穩定量出合理格數（53×33），連 `.zero` frame 都不會量出 `cols<=0`，
    /// 而是維持 SwiftTerm 內建的 80×25 預設值——透過真的 view 沒辦法可靠地
    /// 讓這條分支被走到。
    func testMobileGeometryFallsBackWhenColsOrRowsNonPositive() {
        XCTAssertEqual(
            TerminalSession.mobileGeometry(measuredCols: 0, measuredRows: 24),
            PaneGeometry(cols: 60, rows: 24)
        )
        XCTAssertEqual(
            TerminalSession.mobileGeometry(measuredCols: 53, measuredRows: 0),
            PaneGeometry(cols: 60, rows: 24)
        )
        XCTAssertEqual(
            TerminalSession.mobileGeometry(measuredCols: -1, measuredRows: -1),
            PaneGeometry(cols: 60, rows: 24)
        )
    }

    func testMobileGeometryPassesThroughValidMeasurement() {
        XCTAssertEqual(
            TerminalSession.mobileGeometry(measuredCols: 53, measuredRows: 33),
            PaneGeometry(cols: 53, rows: 33)
        )
    }

    /// F3 的實測記錄（見 task-9-report.md）：真的 `TerminalView`（未加入任何
    /// window / view controller）用 `attach()` 內建的固定 390×500 frame 呼叫
    /// `layoutIfNeeded()` 後，量出的格數穩定落在合理範圍（實測 53×33），不是
    /// 0，因此 `attach()` 送出的 resize 訊息與 `isMobileSize` 判斷都應該是
    /// 正常路徑（不是回退值 60×24）。這條測試记錄「真的 view 在沒有 window
    /// 時的實際行為」，跟上面兩條測純函式分支的測試互補。
    func testAttachMeasuresSaneGridWithoutBeingInWindow() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel)
        await session.attach()
        XCTAssertEqual(channel.sentTypes, ["terminal.resize"])
        let sent = try XCTUnwrap(channel.sentMessages.first)
        let object = try XCTUnwrap(
            (try? JSONSerialization.jsonObject(with: sent.dropLast())) as? [String: Any]
        )
        let cols = try XCTUnwrap(object["cols"] as? Int)
        let rows = try XCTUnwrap(object["rows"] as? Int)
        XCTAssertGreaterThan(cols, 0)
        XCTAssertGreaterThan(rows, 0)
        XCTAssertTrue(session.isMobileSize)
    }

    // MARK: - 審查回合追加：G1 尺寸協調（terminalDelegate）

    /// G1：`attach()` 用固定 390×500 的 placeholder frame 量到的格數只是暫時
    /// 猜測。這裡模擬「`TerminalView` 之後真正被排進 `TerminalScreen` 的
    /// VStack（扣掉 header），觸發跟 attach() 當下不同的真實佈局」——直接改
    /// `terminalView.frame` 並強制走一次真正的 `layoutSubviews()`，驗證
    /// `TerminalSession.sizeChanged(source:newCols:newRows:)`（`TerminalViewDelegate`
    /// conformance）會送出一次修正的 resize，讓遠端跟本地真正可繪的格數收斂，
    /// 而不是停留在 attach() 當下的錯誤猜測上。
    func testLocalLayoutChangeAfterAttachSendsCorrectiveResize() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel)
        await session.attach()
        let initial = try lastResizeTarget(channel)
        let sentCountAfterAttach = channel.sentMessages.count

        // 換一個跟 attach() 當時的 390×500 placeholder 差很多的真實尺寸，
        // 模擬「真正排進 VStack、扣掉 header」之後的佈局。
        session.terminalView.frame = CGRect(x: 0, y: 0, width: 800, height: 1200)
        session.terminalView.setNeedsLayout()
        session.terminalView.layoutIfNeeded()

        // sizeChanged 透過 `Task { @MainActor in }` 跳轉，讓出一個 run loop tick。
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertGreaterThan(channel.sentMessages.count, sentCountAfterAttach,
                             "真實佈局跟 attach() 的猜測不同時，應該多送一次修正的 resize")
        let corrected = try lastResizeTarget(channel)
        XCTAssertNotEqual(corrected, initial, "修正後的 resize 目標應該跟 attach() 當時的猜測不同")
        XCTAssertEqual(
            PaneGeometry(cols: session.terminal.cols, rows: session.terminal.rows), corrected,
            "修正後送給遠端的尺寸應該跟本地真正量到的一致"
        )
    }

    /// G1 收斂性補充：若真實佈局跟 attach() 當時猜測的格數**剛好相同**，
    /// `sizeChanged` 不應該再多送一次沒有意義的 resize（`guard corrected != current`）。
    func testLocalLayoutChangeMatchingAttachGuessDoesNotSendExtraResize() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel)
        await session.attach()
        let sentCountAfterAttach = channel.sentMessages.count

        // 用跟 attach() 建立時完全一樣的 frame 再走一次佈局：算出來的格數應該
        // 不變，不需要再送修正。
        session.terminalView.frame = CGRect(x: 0, y: 0, width: 390, height: 500)
        session.terminalView.setNeedsLayout()
        session.terminalView.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(channel.sentMessages.count, sentCountAfterAttach,
                       "格數沒有真的改變時不應該多送一次 resize")
    }

    // MARK: - 審查回合追加：G2 detach() 冪等

    /// G2：返回按鈕會顯式呼叫 `detach()`，`onBack()` 讓畫面 pop 又觸發
    /// `TerminalScreen.onDisappear` 再呼叫一次。這裡直接連續呼叫兩次
    /// `detach()`，驗證第二次是 no-op——不會重複送出 resize/release。
    func testDetachIsIdempotent() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel)
        await session.attach()
        await session.detach()
        let countAfterFirstDetach = channel.sentMessages.count

        await session.detach()

        XCTAssertEqual(channel.sentMessages.count, countAfterFirstDetach,
                       "detach() 呼叫第二次不應該再送出任何訊息")
        XCTAssertEqual(channel.sentTypes.filter { $0 == "terminal.release" }.count, 1,
                       "不應該送出兩次 terminal.release")
    }

    // MARK: - 審查回合追加：G3 toggleSize()

    /// G3：`toggleSize()` 是 brief 明文要求的產出介面，也是 header 上使用者
    /// 每天會點的按鈕，但先前完全沒有測試覆蓋。驗證切到 Mac 尺寸送出正確的
    /// target、再切回手機尺寸、`isMobileSize` 正確翻轉。
    func testToggleSizeSwitchesBetweenMobileAndOriginalGeometry() async throws {
        let channel = FakeChannel()
        let originalGeometry = PaneGeometry(cols: 149, rows: 46)
        let session = TerminalSession(agent: makeAgent(), geometry: originalGeometry, channel: channel)
        await session.attach()
        XCTAssertTrue(session.isMobileSize)
        let mobileGeometry = PaneGeometry(cols: session.terminal.cols, rows: session.terminal.rows)
        XCTAssertNotEqual(mobileGeometry, originalGeometry,
                          "測試前提：手機量到的格數要跟 Mac 原始尺寸不同才測得出切換")

        await session.toggleSize()
        XCTAssertFalse(session.isMobileSize, "切一次應該變成 Mac 尺寸")
        XCTAssertEqual(try lastResizeTarget(channel), originalGeometry)

        await session.toggleSize()
        XCTAssertTrue(session.isMobileSize, "再切一次應該切回手機尺寸")
        XCTAssertEqual(try lastResizeTarget(channel), mobileGeometry)
    }

    // MARK: - 審查回合追加：G4 cursorKeyMode（DECCKM）

    /// G4：`cursorKeyMode` 直接餵給 Task 10 的方向鍵編碼決定送 CSI 還是
    /// SS3（spec §7 明訂要用真實 agent TUI 驗證），先前只有 F2 的原始碼推理，
    /// 沒有任何回歸測試。這裡餵入 DECCKM 的 set/reset 序列，驗證
    /// `cursorKeyMode` 正確跟著切換。
    func testCursorKeyModeTracksDECCKMSetAndReset() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel)
        await session.attach()
        XCTAssertEqual(session.cursorKeyMode, .normal)

        let setApplicationMode = Array("\u{1b}[?1h".utf8)
        channel.emit(.frame(seq: 1, isFull: false,
                            cols: session.terminal.cols, rows: session.terminal.rows,
                            bytes: setApplicationMode))
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(session.cursorKeyMode, .application, "DECCKM set（ESC[?1h）之後應該切到 application")

        let resetNormalMode = Array("\u{1b}[?1l".utf8)
        channel.emit(.frame(seq: 2, isFull: false,
                            cols: session.terminal.cols, rows: session.terminal.rows,
                            bytes: resetNormalMode))
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(session.cursorKeyMode, .normal, "DECCKM reset（ESC[?1l）之後應該切回 normal")
    }

    // MARK: - 審查回合追加：K1 detach() 的捲回加 margin 吸收漂移

    /// K1：`scrollOffset` 是本地累加出來的估計值，不是 snapshot 的即時真實
    /// offset——使用者停在歷史位置時，agent 每輸出一行真實 offset 就 +1，本地
    /// 估計值追不上這個漂移，單送 `scrollOffset` 常常「少捲」。`detach()`
    /// 現在會多送一個「手機當下 viewport 的 rows」大小的 margin 墊底（見
    /// `SizeRestorePolicy.onDetach` 的參數註解），這裡驗證送出的下捲行數確實是
    /// `scrollOffset + mobileRows`，而不是精確的 `scrollOffset`。
    func testDetachAddsMarginToScrollAccountingForOffsetDrift() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel)
        await session.attach()
        let mobileRows = session.terminal.rows
        await session.scroll(.up, lines: 10)
        await session.detach()

        let downScrollLineCounts = try channel.sentMessages.compactMap { data -> Int? in
            let object = try XCTUnwrap((try? JSONSerialization.jsonObject(with: data.dropLast())) as? [String: Any])
            guard object["type"] as? String == "terminal.scroll", object["direction"] as? String == "down" else {
                return nil
            }
            return object["lines"] as? Int
        }
        let detachScrollLines = try XCTUnwrap(downScrollLineCounts.last,
                                              "detach() 應該送出一則往下捲的 terminal.scroll")
        XCTAssertEqual(
            detachScrollLines, 10 + mobileRows,
            "detach 送出的下捲行數應該是 scrollOffset(10) + 手機 viewport 的 margin(\(mobileRows))，" +
            "用來吸收本地估計值跟真實 offset 之間的漂移，而不是精確送 10"
        )
    }

    // MARK: - 審查回合追加：K2 detached 之後所有操作都是 no-op

    /// K2：快速返回時，pop 動畫觸發的佈局變化可能在 `detach()` 已經送出
    /// orig resize/release **之後**才觸發 `sizeChanged`。這裡驗證 detach()
    /// 之後即使本地佈局又真的改變了，也不該再送出任何修正的 resize——
    /// 這是 G1 收斂機制补上 `detached` 守衛之後的行為。
    func testSizeChangedAfterDetachSendsNothing() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel)
        await session.attach()
        await session.detach()
        let countAfterDetach = channel.sentMessages.count

        session.terminalView.frame = CGRect(x: 0, y: 0, width: 800, height: 1200)
        session.terminalView.setNeedsLayout()
        session.terminalView.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(channel.sentMessages.count, countAfterDetach,
                       "detach() 之後即使本地佈局又變了，也不該再送任何訊息")
    }

    /// K2 補充：`attach()`／`scroll()`／`toggleSize()` 在 `detached == true`
    /// 之後也都應該是 no-op，不會再送出任何訊息。
    func testAttachScrollToggleSizeAreNoOpsAfterDetach() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel)
        await session.attach()
        await session.detach()
        let countAfterDetach = channel.sentMessages.count

        await session.attach()
        await session.scroll(.up, lines: 5)
        await session.toggleSize()

        XCTAssertEqual(channel.sentMessages.count, countAfterDetach,
                       "detach() 之後呼叫 attach()/scroll()/toggleSize() 都不該再送出任何訊息")
    }

    // MARK: - Task 13：connectionState／有限重試

    /// 沒有注入 `reconnect` 閉包時（例如尚未接上 `TerminalScreenLoader` 的
    /// 情境），channel 錯誤只會停在狀態轉換，不會真的嘗試重連。
    func testChannelFailureWithoutReconnectClosureStaysReconnecting() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(
            agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel,
            reconnectPolicy: ReconnectPolicy(delays: [.milliseconds(10)])
        )
        await session.attach()
        channel.fail(TransportError.notConnected)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(session.connectionState, .reconnecting(attempt: 1))
    }

    /// 注入的 `reconnect` 閉包成功時，`connectionState` 應該回到 `.live`，
    /// 且後續操作改用新 channel（用 `press` 送一個鍵，驗證是新 channel 收到）。
    func testChannelFailureReconnectsSuccessfullyGoesLive() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(
            agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel,
            reconnectPolicy: ReconnectPolicy(delays: [.milliseconds(10), .milliseconds(10), .milliseconds(10)])
        )
        await session.attach()
        let newChannel = FakeChannel()
        session.reconnect = { (newChannel, newChannel) }

        channel.fail(TransportError.notConnected)
        try await Task.sleep(for: .milliseconds(80))

        XCTAssertEqual(session.connectionState, .live)
        await session.press(.escape)
        XCTAssertEqual(newChannel.sentTypes.last, "terminal.input", "重連成功後應該改用新 channel")
    }

    /// 審查回合 N1（Critical）：重連成功時，新 channel 是用
    /// `TerminalScreenLoader.reconnectChannel` 傳的**原始（Mac）geometry**
    /// 開起來的（比照 `attach()` 的 `attachGeometry`／spec §6.1，連線那一刻
    /// 不動 Mac 上的畫面）。因此重連成功後必須比照 `attach()` 再送一次
    /// `policy.onAttach(mobile:)`，把遠端 pane 縮回手機尺寸——沒有這一步，
    /// Mac 端停在原始尺寸，手機端則被 `handle(_:)` 收到的 `.frame` 撐成
    /// Mac 的欄數。這裡直接斷言新 channel 收到的第一則訊息就是
    /// `terminal.resize`，且 cols/rows 等於 `attach()` 當下量到的手機尺寸。
    func testChannelFailureReconnectResendsMobileResizeOnNewChannel() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(
            agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel,
            reconnectPolicy: ReconnectPolicy(delays: [.milliseconds(10)])
        )
        await session.attach()
        let mobileGeometry = PaneGeometry(cols: session.terminal.cols, rows: session.terminal.rows)
        let newChannel = FakeChannel()
        session.reconnect = { (newChannel, newChannel) }

        channel.fail(TransportError.notConnected)
        try await Task.sleep(for: .milliseconds(60))

        XCTAssertEqual(session.connectionState, .live)
        XCTAssertEqual(newChannel.sentTypes, ["terminal.resize"],
                       "重連成功後應該比照 attach() 重送一次手機尺寸的 resize")
        XCTAssertEqual(try lastResizeTarget(newChannel), mobileGeometry,
                       "重送的 resize 目標應該是 attach() 當下量到的手機尺寸")
    }

    /// 每次重連都必須呼叫一次注入的閉包（R27：每次都要是全新的
    /// SSHTransport）——這裡讓閉包一路失敗，驗證 `connectionState` 最終落在
    /// `.givenUp`，且呼叫次數等於 `maxAttempts`。
    func testChannelFailureExhaustsRetriesAndGivesUp() async throws {
        let channel = FakeChannel()
        let policy = ReconnectPolicy(delays: [.milliseconds(5), .milliseconds(5)])
        let session = TerminalSession(
            agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel,
            reconnectPolicy: policy
        )
        await session.attach()

        let attemptCount = Counter()
        session.reconnect = {
            await attemptCount.increment()
            throw TransportError.notConnected
        }

        channel.fail(TransportError.notConnected)
        try await Task.sleep(for: .milliseconds(150))

        guard case .givenUp = session.connectionState else {
            return XCTFail("預期試完 \(policy.maxAttempts) 次後 givenUp，實際是 \(session.connectionState)")
        }
        let calls = await attemptCount.value
        XCTAssertEqual(calls, policy.maxAttempts, "重連閉包應該恰好被呼叫 maxAttempts 次")
    }

    /// Q2（審查回合，Critical）：`for try await message in self.channel.messages`
    /// 在串流**正常結束**（`continuation.finish()` 不帶 error）時，迴圈只會
    /// 跑完、`catch` 不會執行。這正是 `ExecChannel` 在乾淨的 TCP FIN／無錯誤
    /// 的遠端 EOF（`channelInactive` 或 `inputClosed` → `finish(error: nil)`）
    /// 時的路徑——對應 Mac 端 `herdr terminal session control` 行程正常結束
    /// （herdr server 重啟、pane 被關、被第三方 takeover）。用 `FakeChannel`
    /// 的 `finish()`（不是 `fail(_:)`！）模擬這個乾淨結束，驗證
    /// `connectionState` 真的會走進 `beginReconnect`，而不是停在 `.live`
    /// 讓畫面凍結在最後一幀、按鍵被 `send()` 的 `try?` 靜默吞掉。
    ///
    /// 先前**所有**重連測試都用 `channel.fail(...)`，`FakeChannel.finish()`
    /// 從未被任何測試使用過——這正是 Q2 這個 bug 沒被抓到的原因。
    func testChannelCleanFinishTriggersReconnectState() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(
            agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel,
            reconnectPolicy: ReconnectPolicy(delays: [.milliseconds(10)])
        )
        await session.attach()
        channel.finish()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(
            session.connectionState, .reconnecting(attempt: 1),
            "channel 乾淨結束（finish()，不是 fail()）也必須觸發跟傳輸錯誤一樣的重連狀態機，"
            + "不能讓 connectionState 停在 .live"
        )
    }

    /// `.closed` 訊息（server 主動關閉，例如被其他 client takeover）跟
    /// channel 拋錯共用同一條 `beginReconnect` 狀態機——先前 `closedReason`
    /// 完全沒有 UI 反應的落差就是靠這個補上。
    func testClosedMessageAlsoTriggersReconnectState() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel)
        await session.attach()
        channel.emit(.closed(reason: "kicked"))
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(session.connectionState, .reconnecting(attempt: 1))
    }

    // MARK: - Task 13：ScrollDebtStore 記帳／銷帳

    /// 往上捲離開底部要記債；再捲回底部要銷帳——這是 `scroll()` 唯一會主動
    /// 銷帳的路徑（使用者自己捲回去）。
    func testScrollUpRecordsDebtAndScrollingBackToBottomClearsIt() async throws {
        let defaults = UserDefaults(suiteName: "TerminalSessionDebtTests.upDown")!
        defaults.removePersistentDomain(forName: "TerminalSessionDebtTests.upDown")
        let store = ScrollDebtStore(defaults: defaults)
        let channel = FakeChannel()
        let session = TerminalSession(
            agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel, debts: store
        )
        await session.attach()

        await session.scroll(.up, lines: 10)
        XCTAssertEqual(store.debts, ["w1:p4"])

        await session.scroll(.down, lines: 10)
        XCTAssertTrue(store.debts.isEmpty)
    }

    /// R29：`detach()` 不清 debt——`scrollOffset` 只是本地估計值，可能少捲，
    /// 真正的銷帳權威是列表 poller 用 snapshot 的真實 offset 結算
    /// （`SnapshotPoller.settleScrollDebts`）。
    func testDetachDoesNotClearScrollDebt() async throws {
        let defaults = UserDefaults(suiteName: "TerminalSessionDebtTests.detach")!
        defaults.removePersistentDomain(forName: "TerminalSessionDebtTests.detach")
        let store = ScrollDebtStore(defaults: defaults)
        let channel = FakeChannel()
        let session = TerminalSession(
            agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel, debts: store
        )
        await session.attach()
        await session.scroll(.up, lines: 10)
        await session.detach()

        XCTAssertEqual(store.debts, ["w1:p4"], "detach() 不該清除 debt")
    }

    // MARK: - Task 13：追蹤清單 A1，maxScrollback 不再永久凍結

    func testRefreshMaxScrollbackUpdatesFromLiveSnapshot() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel)
        XCTAssertEqual(session.maxScrollback, 500)

        session.refreshMaxScrollback(from: ScrollInfo(offsetFromBottom: 0, maxOffsetFromBottom: 900, viewportRows: 46))
        XCTAssertEqual(session.maxScrollback, 900, "應該跟著即時 snapshot 的 max_offset_from_bottom 更新")
    }

    /// Q6（審查回合，Important）：`refreshMaxScrollback(from:)` 每 5 秒都會
    /// 拿到這次 snapshot 的**權威真值** `scroll.offsetFromBottom`，但先前只
    /// 拿去更新 `maxScrollback`，白白丟掉了真正的 offset——`scrollOffset`
    /// 繼續停在本地估計值，使用者停留在吵的 pane 越久，兩者差距越大（實測
    /// 2.5 秒可漂 216 行）。修法：同時用這次 snapshot 的真值校正
    /// `scrollOffset`。
    func testRefreshMaxScrollbackSyncsScrollOffsetFromAuthoritativeSnapshot() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel)
        await session.attach()
        await session.scroll(.up, lines: 10)
        XCTAssertEqual(session.scrollOffset, 10, "測試前提：本地估計值先停在 10")

        // 使用者持續停留在吵的 pane，真實 offset 已經漂移到遠大於本地估計值。
        session.refreshMaxScrollback(from: ScrollInfo(offsetFromBottom: 2400, maxOffsetFromBottom: 3000, viewportRows: 46))

        XCTAssertEqual(
            session.scrollOffset, 2400,
            "應該用這次 snapshot 的真實 offset_from_bottom（權威真值）校正本地估計值，"
            + "不能繼續停在漂移掉的舊估計值"
        )
    }

    func testRefreshMaxScrollbackIsNoOpAfterDetach() async throws {
        let channel = FakeChannel()
        let session = TerminalSession(agent: makeAgent(), geometry: PaneGeometry(cols: 149, rows: 46), channel: channel)
        await session.attach()
        await session.detach()

        session.refreshMaxScrollback(from: ScrollInfo(offsetFromBottom: 0, maxOffsetFromBottom: 900, viewportRows: 46))
        XCTAssertEqual(session.maxScrollback, 500, "detach() 之後不該再更新任何狀態")
    }

    // MARK: - 測試輔助

    /// `session.reconnect` 閉包用來驗證「呼叫次數」，在 actor-free 的
    /// `@MainActor` 測試情境下用一個簡單的 actor 計數即可，不需要額外鎖。
    private actor Counter {
        private(set) var value = 0
        func increment() { value += 1 }
    }

    private func lastResizeTarget(_ channel: FakeChannel) throws -> PaneGeometry {
        let sent = try XCTUnwrap(channel.sentMessages.last)
        let object = try XCTUnwrap(
            (try? JSONSerialization.jsonObject(with: sent.dropLast())) as? [String: Any]
        )
        let cols = try XCTUnwrap(object["cols"] as? Int)
        let rows = try XCTUnwrap(object["rows"] as? Int)
        return PaneGeometry(cols: cols, rows: rows)
    }
}
