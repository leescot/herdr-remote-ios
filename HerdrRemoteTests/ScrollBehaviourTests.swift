import XCTest
import CoreGraphics
@testable import HerdrRemote

@MainActor
final class ScrollBehaviourTests: XCTestCase {
    private func session(maxScrollback: Int, channel: FakeChannel) -> TerminalSession {
        let agent = AgentEntry(
            paneID: "w1:p4", workspaceID: "w1", kind: "claude", title: "t", status: .idle,
            scroll: ScrollInfo(offsetFromBottom: 0, maxOffsetFromBottom: maxScrollback, viewportRows: 24),
            geometry: PaneGeometry(cols: 80, rows: 24)
        )
        return TerminalSession(agent: agent,
                               geometry: PaneGeometry(cols: 80, rows: 24),
                               channel: channel)
    }

    // MARK: - TerminalSession.scroll() / canScroll

    func testScrollUpSendsScrollAndTracksOffset() async {
        let channel = FakeChannel()
        let s = session(maxScrollback: 500, channel: channel)
        await s.scroll(.up, lines: 15)
        XCTAssertEqual(channel.sentTypes, ["terminal.scroll"])
        XCTAssertEqual(s.scrollOffset, 15)
    }

    func testScrollIsClampedToMaximum() async {
        let channel = FakeChannel()
        let s = session(maxScrollback: 10, channel: channel)
        await s.scroll(.up, lines: 999)
        XCTAssertEqual(s.scrollOffset, 10)
        await s.scroll(.up, lines: 5)
        XCTAssertEqual(s.scrollOffset, 10, "已在最頂端就不該再送訊息")
        XCTAssertEqual(channel.sentTypes.count, 1)
    }

    func testScrollDownIsClampedToZero() async {
        let channel = FakeChannel()
        let s = session(maxScrollback: 100, channel: channel)
        await s.scroll(.up, lines: 20)
        await s.scroll(.down, lines: 999)
        XCTAssertEqual(s.scrollOffset, 0)
    }

    func testPaneWithoutScrollbackCannotScroll() async {
        let channel = FakeChannel()
        let s = session(maxScrollback: 0, channel: channel)
        XCTAssertFalse(s.canScroll, "grok 這類 alternate screen pane 不該顯示捲軸")
        await s.scroll(.up, lines: 10)
        XCTAssertTrue(channel.sentMessages.isEmpty)
    }

    // MARK: - ScrollGesture.step（控制器補充要求 E：方向語意；G：可測性）
    //
    // F2 負向驗證：把 `ScrollGesture.step` 裡 `delta > 0 ? .up : .down` 反過來
    // 寫成 `delta > 0 ? .down : .up`，這兩個測試必須變紅。

    func testDragDownRevealsOlderContentDirectionUp() {
        // 手指往下拖（正位移）＝內容跟著往下移，露出原本在上方、更早的內容，
        // 對應 herdr 協定的 direction: up。
        let step = ScrollGesture.step(delta: 40)
        XCTAssertEqual(step?.direction, .up)
        XCTAssertEqual(step?.lines, 2, "40pt / 18pt = 2.22 → 無條件捨去成 2")
    }

    func testDragUpRevealsNewerContentDirectionDown() {
        // 手指往上拖（負位移）＝內容跟著往上移，露出原本在下方、更新的內容，
        // 對應 herdr 協定的 direction: down。
        let step = ScrollGesture.step(delta: -40)
        XCTAssertEqual(step?.direction, .down)
        XCTAssertEqual(step?.lines, 2)
    }

    func testDragBelowOneLineHeightProducesNoStep() {
        XCTAssertNil(ScrollGesture.step(delta: 10), "位移還不到一行（18pt）時不該有任何動作")
        XCTAssertNil(ScrollGesture.step(delta: -10))
        XCTAssertNil(ScrollGesture.step(delta: 0))
    }

    func testExactMultipleOfLineHeightConvertsCleanly() {
        let step = ScrollGesture.step(delta: 54) // 3 * 18
        XCTAssertEqual(step?.direction, .up)
        XCTAssertEqual(step?.lines, 3)
    }

    // MARK: - ScrollOverlayVisibility（控制器補充要求 C：漂移；F1：負向驗證）
    //
    // F1 負向驗證：把 `ScrollOverlayVisibility.isVisible` 改成永遠回傳 `true`
    // （或拿掉 `canScroll` 那個條件），這個測試必須變紅。

    func testOverlayNeverVisibleWithoutScrollback() {
        XCTAssertFalse(ScrollOverlayVisibility.isVisible(canScroll: false, isDragging: true),
                        "沒有 scrollback 的 pane，就算（理論上）isDragging 是 true 也不該顯示捲軸")
        XCTAssertFalse(ScrollOverlayVisibility.isVisible(canScroll: false, isDragging: false))
    }

    func testOverlayOnlyVisibleWhileActivelyDragging() {
        XCTAssertFalse(ScrollOverlayVisibility.isVisible(canScroll: true, isDragging: false),
                        "有 scrollback 但沒在拖曳時不顯示——scrollOffset/maxScrollback 會漂移，" +
                        "恆常顯示只會越來越不準（見 task-11-report.md C）")
        XCTAssertTrue(ScrollOverlayVisibility.isVisible(canScroll: true, isDragging: true))
    }

    // MARK: - ScrollGesture.isVerticallyDominant（順手修的 Minor）

    func testVerticalDragIsAccepted() {
        XCTAssertTrue(ScrollGesture.isVerticallyDominant(translation: CGSize(width: 2, height: 20)))
    }

    func testHorizontalDragIsRejectedEvenWhenVerticalDeltaAloneWouldTriggerAStep() {
        // height(20) 本身已經超過一行（18pt），但 width(40) 更大——這種拖曳
        // 主要是橫向的，不該被當成捲動接受，否則使用者想左右滑會被誤觸捲動。
        XCTAssertFalse(ScrollGesture.isVerticallyDominant(translation: CGSize(width: 40, height: 20)))
    }

    func testDiagonalEqualDeltaIsRejected() {
        // 嚴格大於：45 度角這種模稜兩可的情況，寧可當作「還沒決定」。
        XCTAssertFalse(ScrollGesture.isVerticallyDominant(translation: CGSize(width: 20, height: 20)))
    }

    // MARK: - ScrollGesture.lineHeight（審查回合 M4：動態行高，取代寫死的 18pt）

    func testLineHeightComputesFromRealViewportMeasurement() {
        // 實測值見 task-9-report.md：393×761.6666666666666pt、rows == 50。
        let height = ScrollGesture.lineHeight(viewportHeight: 761.6666666666666, rows: 50)
        XCTAssertEqual(height, 15.233333333333333, accuracy: 0.0001,
                        "761.67 / 50 ≈ 15.23pt，比寫死的 18pt 少了快 18%")
    }

    func testLineHeightFallsBackWhenRowsIsNotPositive() {
        XCTAssertEqual(ScrollGesture.lineHeight(viewportHeight: 761.67, rows: 0), ScrollGesture.fallbackLineHeight)
        XCTAssertEqual(ScrollGesture.lineHeight(viewportHeight: 761.67, rows: -1), ScrollGesture.fallbackLineHeight)
    }

    // MARK: - ScrollDragState（審查回合 M1：累加狀態機抽出來獨立測試）
    //
    // 負向驗證：把 `ScrollDragState.onChanged` 裡的正負號寫錯（兩個方向都
    // `+= consumed`／`+= step.lines`），下面驗證「反向拖曳讓 pendingNetLines
    // 變號」的測試必須變紅。

    func testDragStateAccumulatesMultipleStepsBeforeFlush() {
        // 連續三次同方向（往下拖）的 onChanged，中間都還沒 flush。
        var state = ScrollDragState() // 預設 lineHeight = 18
        state.onChanged(translationHeight: 20) // delta 20 → 1 行 up，accumulator 18
        state.onChanged(translationHeight: 40) // delta 22 → 1 行 up，accumulator 36
        state.onChanged(translationHeight: 60) // delta 24 → 1 行 up，accumulator 54
        XCTAssertEqual(state.pendingNetLines, 3, "三次各跨過一行、方向相同，應該淨累積 3 行 up")
        XCTAssertEqual(state.accumulator, 54)
    }

    func testFlushMergesPendingIntoOneStepAndDoesNotDoubleSend() {
        // M3 的核心主張：合併期間累積的多筆位移，flush() 一次只送出**一則**。
        var state = ScrollDragState()
        state.onChanged(translationHeight: 20)
        state.onChanged(translationHeight: 40)
        state.onChanged(translationHeight: 60)

        let merged = state.flush()
        XCTAssertEqual(merged?.direction, .up)
        XCTAssertEqual(merged?.lines, 3, "三行分開跨過，合併後應該是一次 3 行，不是三次各 1 行")

        // 緊接著再 flush 一次：不該重複送出剛剛已經兌現過的行數。
        XCTAssertNil(state.flush(), "flush() 之後 pendingNetLines 該清空，第二次 flush 不該再送")
    }

    func testDragContinuesAfterFlushWithoutLosingAccumulatorBaseline() {
        // flush() 只清 pendingNetLines，不動 accumulator——手勢還沒結束，
        // 位移基準不能歸零，否則下一次 onChanged 會把已經兌現過的位移重算一次
        // （多送）。
        var state = ScrollDragState()
        state.onChanged(translationHeight: 20)
        state.onChanged(translationHeight: 40)
        _ = state.flush()
        XCTAssertEqual(state.accumulator, 36, "flush() 不該動到 accumulator")

        state.onChanged(translationHeight: 58) // delta = 58-36 = 22 → 再 1 行 up
        XCTAssertEqual(state.pendingNetLines, 1, "flush() 之後才發生的新位移該從 0 重新累積，不是接著舊的")
    }

    func testMidGestureReversalFlipsNetDirectionWithoutLosingOrDuplicatingLines() {
        // 審查者要求覆蓋的序列：連續往下拖 → 中途反向拖回 → 放開。
        var state = ScrollDragState()

        // 往下拖三次，各跨過一行：淨 3 行 up。
        state.onChanged(translationHeight: 20)
        state.onChanged(translationHeight: 40)
        state.onChanged(translationHeight: 60)
        XCTAssertEqual(state.pendingNetLines, 3)

        // 再往下拖一次，累積到 4 行 up，然後開始反向。
        state.onChanged(translationHeight: 80) // delta 80-54=26 → +1 行 up；accumulator=72
        XCTAssertEqual(state.pendingNetLines, 4)

        // 大幅反向拖回（手指往上滑回接近起點）：delta = 20-72 = -52 → 2 行 down。
        state.onChanged(translationHeight: 20)
        XCTAssertEqual(state.pendingNetLines, 2, "反向 2 行該直接跟既有的 4 行 up 抵銷，變成淨 2 行 up")

        // 繼續反向、超過起點：delta = -40-36 = -76 → 4 行 down，足以把淨方向翻過去。
        state.onChanged(translationHeight: -40)
        XCTAssertEqual(state.pendingNetLines, -2, "反向的行數超過原本累積的 up，淨方向該翻成 down")

        // 放開手指：flush 兌現最後的淨位移，一次、方向正確，不重複也不遺漏。
        let released = state.flush()
        XCTAssertEqual(released?.direction, .down)
        XCTAssertEqual(released?.lines, 2)

        state.reset()
        XCTAssertEqual(state.accumulator, 0)
        XCTAssertEqual(state.pendingNetLines, 0)
        XCTAssertNil(state.flush(), "reset() 之後不該還有殘餘可以送")
    }

    func testFlushReturnsNilWhenNetMovementCancelsOutExactly() {
        var state = ScrollDragState()
        state.onChanged(translationHeight: 40) // delta 40 → 2 行 up
        XCTAssertEqual(state.pendingNetLines, 2)
        state.onChanged(translationHeight: 4) // delta 4-36=-32 → 1 行 down；accumulator=36-18=18
        // 這裡淨還是 1（2-1），繼續反向讓它精確抵銷成 0。
        state.onChanged(translationHeight: -14) // delta -14-18=-32 → 1 行 down
        XCTAssertEqual(state.pendingNetLines, 0, "往下 2 行、往上 2 行，淨位移該精確抵銷成 0")
        XCTAssertNil(state.flush(), "淨位移為 0 不用送出任何訊息")
    }
}
