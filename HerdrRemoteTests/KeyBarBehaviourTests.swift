import XCTest
@testable import HerdrRemote

@MainActor
final class KeyBarBehaviourTests: XCTestCase {
    private func makeSession(_ channel: FakeChannel) -> TerminalSession {
        let agent = AgentEntry(
            paneID: "w1:p4", workspaceID: "w1", kind: "codex", title: "t", status: .idle,
            scroll: ScrollInfo(offsetFromBottom: 0, maxOffsetFromBottom: 0, viewportRows: 24),
            geometry: PaneGeometry(cols: 80, rows: 24)
        )
        return TerminalSession(agent: agent,
                               geometry: PaneGeometry(cols: 80, rows: 24),
                               channel: channel)
    }

    private func texts(_ channel: FakeChannel) -> [String] {
        channel.sentMessages.compactMap { data in
            let object = (try? JSONSerialization.jsonObject(with: data.dropLast())) as? [String: Any]
            return object?["text"] as? String
        }
    }

    func testPressSendsCSIArrowInNormalMode() async {
        let channel = FakeChannel()
        let session = makeSession(channel)
        await session.press(.up)
        XCTAssertEqual(texts(channel), ["\u{1b}[A"])
    }

    /// R58：文字與 Enter 必須是**兩則獨立訊息**，不是串在一起的一則。
    ///
    /// 串成一則的話 agent TUI 會把整塊當成貼上內容，尾端的 CR 變成插入換行
    /// 而不是送出 —— 使用者實測到的症狀就是「文字進去了，游標跳到下一行，
    /// 還要再按一次 Enter」。
    ///
    /// 負向驗證：把 `submit()` 改回 `text(normalized + "\r")` 一則送完，
    /// 這裡會紅。
    func testSubmitSendsTextAndEnterAsTwoSeparateMessages() async {
        let channel = FakeChannel()
        let session = makeSession(channel)
        await session.submit("幫我改成 async/await")
        XCTAssertEqual(texts(channel), ["幫我改成 async/await", "\r"],
                       "文字與 Enter 必須分兩則送，中間有延遲")
    }

    func testSubmitIgnoresEmptyInput() async {
        let channel = FakeChannel()
        let session = makeSession(channel)
        await session.submit("   ")
        XCTAssertTrue(channel.sentMessages.isEmpty)
    }

    // MARK: - 自行補充：F 附加要求「press() 的 mode: 不可寫死 .normal」

    /// 控制器補充要求 C：方向鍵必須用 `session.cursorKeyMode` 決定送 CSI 還是
    /// SS3，不能寫死 `.normal`——agent TUI 進入 application cursor key mode
    /// （DECCKM，`ESC[?1h`）時，若還是送 CSI（`ESC[A`），方向鍵在該 TUI 裡
    /// 會完全沒有反應。這裡先餵一個 DECCKM set 的 frame 讓
    /// `session.cursorKeyMode` 翻成 `.application`（機制已由 Task 9 的
    /// `testCursorKeyModeTracksDECCKMSetAndReset` 驗證），再驗證 `press(.up)`
    /// 送出的是 SS3（`ESC O A`）而不是 CSI。
    func testPressSendsSS3ArrowInApplicationMode() async throws {
        let channel = FakeChannel()
        let session = makeSession(channel)
        await session.attach()

        let setApplicationMode = Array("\u{1b}[?1h".utf8)
        channel.emit(.frame(seq: 1, isFull: false,
                            cols: session.terminal.cols, rows: session.terminal.rows,
                            bytes: setApplicationMode))
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(session.cursorKeyMode, .application, "測試前提：DECCKM 已切到 application")

        await session.press(.up)

        XCTAssertEqual(texts(channel).last, "\u{1b}OA",
                       "application cursor key mode 下方向鍵應該送 SS3（ESC O A），不是寫死的 CSI")
    }

    // MARK: - 自行補充：控制器補充要求 D「press()/submit() 的 detached 守衛」

    /// D：`press()` 在 `detached == true` 之後應該直接 return，不再送任何
    /// 訊息——跟 Task 9 `attach()`/`scroll()`/`toggleSize()` 的守衛一致，
    /// 避免畫面已經離開卻還在往已關閉的通道送訊息。
    func testPressIsNoOpAfterDetach() async throws {
        let channel = FakeChannel()
        let session = makeSession(channel)
        await session.attach()
        await session.detach()
        let countAfterDetach = channel.sentMessages.count

        await session.press(.up)

        XCTAssertEqual(channel.sentMessages.count, countAfterDetach,
                       "detach() 之後 press() 不應該再送出任何訊息")
    }

    /// R58 帶進來的新守衛：`submit()` 現在中間有一段 `await`（等延遲），
    /// 使用者可能在那段期間就返回列表。**睡醒之後必須重新檢查 `detached`**，
    /// 否則會對已經 release 的 pane 補送一個 Enter —— 那顆 Enter 會落到
    /// 下一個接手的人身上，或在 agent 那邊變成一次莫名其妙的空送出。
    ///
    /// 這是 async 邊界之後要重驗守衛的標準情況，跟 `attach()` 裡那幾處同理。
    ///
    /// 計時說明：`submitEnterDelay` 是 80ms，這裡在 10ms 就 detach，
    /// 有 8 倍餘裕。若日後把延遲調小，這條要跟著調 —— 但不要調到餘裕小於
    /// 三倍，這個 repo 已經有一條因為 sleep 剛好落在邊界而 flaky 的測試。
    func testSubmitDoesNotSendEnterIfDetachedDuringTheDelay() async throws {
        let channel = FakeChannel()
        let session = makeSession(channel)
        await session.attach()

        let submitting = Task { await session.submit("這句話送出到一半就返回列表") }
        try await Task.sleep(for: .milliseconds(10))
        await session.detach()
        await submitting.value

        XCTAssertTrue(texts(channel).contains("這句話送出到一半就返回列表"),
                      "文字本身應該已經送出去了（detach 發生在延遲期間）")
        XCTAssertFalse(texts(channel).contains("\r"),
                       "detach 之後不該再補送 Enter —— 那顆 Enter 會落到已經 release 的 pane 上")
    }

    /// D：`submit()` 在 `detached == true` 之後應該直接 return，不再送任何
    /// 訊息。
    func testSubmitIsNoOpAfterDetach() async throws {
        let channel = FakeChannel()
        let session = makeSession(channel)
        await session.attach()
        await session.detach()
        let countAfterDetach = channel.sentMessages.count

        await session.submit("hello")

        XCTAssertEqual(channel.sentMessages.count, countAfterDetach,
                       "detach() 之後 submit() 不應該再送出任何訊息")
    }

    // MARK: - 協調者裁決：submit() 把內嵌換行轉成空格

    /// 已實測 agent pane（`w1:p8`）：一則 `terminal.input` 內含 `\n` 等同
    /// 送出多次 Enter，兩行被當成兩個獨立指令各自執行，不是一則多行訊息。
    /// 三行文字送出後應該收斂成一行、以單一空格連接，結尾仍有 `\r`。
    func testSubmitCollapsesMultipleLinesIntoSingleSpaceSeparatedLine() async {
        let channel = FakeChannel()
        let session = makeSession(channel)
        await session.submit("第一行\n第二行\n第三行")
        XCTAssertEqual(texts(channel), ["第一行 第二行 第三行", "\r"])
    }

    /// `\r\n`（CRLF）跟單獨的 `\r` 都要視同換行，一起轉成空格——不能只處理
    /// `\n`，否則來自貼上內容或不同來源的換行符會漏網。
    func testSubmitNormalizesCRLFAndLoneCR() async {
        let channel = FakeChannel()
        let session = makeSession(channel)
        await session.submit("a\r\nb\rc")
        XCTAssertEqual(texts(channel), ["a b c", "\r"])
    }

    /// 連續多個換行（使用者打完一行按了兩次 Enter 留空行）應該收斂成單一
    /// 空格，不能逐一換行都各自變成一個空格、產生一長串空白。
    func testSubmitCollapsesConsecutiveNewlinesIntoOneSpace() async {
        let channel = FakeChannel()
        let session = makeSession(channel)
        await session.submit("第一行\n\n\n第二行")
        XCTAssertEqual(texts(channel), ["第一行 第二行", "\r"])
    }

    /// U+2028（LINE SEPARATOR）、U+2029（PARAGRAPH SEPARATOR）—— Task 5
    /// `InputEncoderTests` 已驗過這兩個字元在 NDJSON 分幀上是安全的，但
    /// 分幀安全不代表送到 agent 端語意正確；這裡跟 `\n`/`\r` 一樣視同換行、
    /// 一起轉成空格。
    func testSubmitNormalizesUnicodeLineAndParagraphSeparators() async {
        let channel = FakeChannel()
        let session = makeSession(channel)
        await session.submit("第一段\u{2028}第二段\u{2029}第三段")
        XCTAssertEqual(texts(channel), ["第一段 第二段 第三段", "\r"])
    }

    /// 純空白加換行的輸入（例如只按了幾次 Enter）在 trim 之後就是空字串，
    /// 仍然要被既有的空字串守衛擋掉——不該因為新增了換行轉空格的邏輯，
    /// 就意外把「只有換行」的輸入變成送出一個空格。
    func testSubmitStillIgnoresWhitespaceOnlyInputWithNewlines() async {
        let channel = FakeChannel()
        let session = makeSession(channel)
        await session.submit("   \n\n  \r\n  ")
        XCTAssertTrue(channel.sentMessages.isEmpty)
    }

    /// Minor（審查回合）：程式碼註解聲稱 `Character.isNewline` 涵蓋
    /// VT（U+000B）、FF（U+000C）、NEL（U+0085），但先前沒有測試直接斷言
    /// 這三個字元——`\n`/`\r`/U+2028/U+2029 都有各自的測試，這三個沒有。
    /// 補上，確保這句註解本身也有回歸保護。
    func testSubmitNormalizesVerticalTabFormFeedAndNextLine() async {
        let channel = FakeChannel()
        let session = makeSession(channel)
        await session.submit("第一段\u{000B}第二段\u{000C}第三段\u{0085}第四段")
        XCTAssertEqual(texts(channel), ["第一段 第二段 第三段 第四段", "\r"])
    }

    // 註：原本這裡有 `testOnlyCtrlDRequiresLongPressConfirmation`，鎖的是
    // `KeyBar.requiresConfirmation` + `DangerousKeyButton` 的長按保護。
    // R42 之後 `^D` 改成只能從「更多」選單進入、選了再跳確認對話框，長按方案
    // 整套退場，那條測試也跟著移到 `KeyBarCatalogTests.testOnlyEOFNeedsConfirmation`
    // （鎖 `MoreKeys.needsConfirmation`）。保護的事實沒變，只是手段換了 ——
    // 兩邊都留會變成兩套真相。
}
