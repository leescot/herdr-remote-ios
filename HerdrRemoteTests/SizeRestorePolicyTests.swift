import XCTest
@testable import HerdrRemote

final class SizeRestorePolicyTests: XCTestCase {
    private let original = PaneGeometry(cols: 149, rows: 46)
    private let mobile = PaneGeometry(cols: 60, rows: 24)

    private func types(_ messages: [Data]) throws -> [String] {
        try messages.map { data in
            let object = try JSONSerialization.jsonObject(with: data.dropLast()) as? [String: Any]
            return (object?["type"] as? String) ?? "?"
        }
    }

    private func payloads(_ messages: [Data]) throws -> [[String: Any]] {
        try messages.map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: $0.dropLast()) as? [String: Any])
        }
    }

    func testAttachUsesOriginalGeometrySoMacIsUntouchedAtConnectTime() {
        let policy = SizeRestorePolicy(original: original)
        XCTAssertEqual(policy.attachGeometry, original)
    }

    func testAttachThenResizesToMobile() throws {
        let policy = SizeRestorePolicy(original: original)
        let messages = policy.onAttach(mobile: mobile)
        XCTAssertEqual(try types(messages), ["terminal.resize"])
        let payload = try payloads(messages)[0]
        XCTAssertEqual(payload["cols"] as? Int, 60)
        XCTAssertEqual(payload["rows"] as? Int, 24)
    }

    func testAttachSkipsResizeWhenMobileMatchesOriginal() throws {
        let policy = SizeRestorePolicy(original: original)
        XCTAssertTrue(policy.onAttach(mobile: original).isEmpty,
                      "尺寸相同就不該送多餘的 resize")
    }

    func testDetachScrollsBackToBottomThenRestoresThenReleases() throws {
        let policy = SizeRestorePolicy(original: original)
        let messages = policy.onDetach(scrollOffset: 15)
        XCTAssertEqual(try types(messages),
                       ["terminal.scroll", "terminal.resize", "terminal.release"])
        let payloads = try payloads(messages)
        XCTAssertEqual(payloads[0]["direction"] as? String, "down")
        XCTAssertEqual(payloads[0]["lines"] as? Int, 15)
        XCTAssertEqual(payloads[1]["cols"] as? Int, 149)
        XCTAssertEqual(payloads[1]["rows"] as? Int, 46)
    }

    func testDetachSkipsScrollWhenAlreadyAtBottom() throws {
        let policy = SizeRestorePolicy(original: original)
        XCTAssertEqual(try types(policy.onDetach(scrollOffset: 0)),
                       ["terminal.resize", "terminal.release"])
    }

    func testResizeEmitsTargetGeometry() throws {
        let policy = SizeRestorePolicy(original: original)
        XCTAssertEqual(try payloads(policy.onResize(to: original))[0]["cols"] as? Int, 149)
        XCTAssertEqual(try payloads(policy.onResize(to: mobile))[0]["rows"] as? Int, 24)
    }

    // MARK: - 額外邊界情境
    //
    // 這三個測試涵蓋 brief 沒有明列、但實作時值得先想清楚的情境。理由見
    // task-6-report.md「額外要你想的事」一節。

    /// scrollOffset 理論上不該是負數（它代表「離底部幾行」），但如果上游算錯了，
    /// `onDetach` 不該把負數當成「要往下捲」送出去 —— `scrollOffset > 0` 這個守衛
    /// 本身已經同時擋掉 0 與負數，這裡明確釘住這個行為，避免日後有人把守衛改成
    /// `scrollOffset != 0` 而在負數時誤送 scroll 訊息。
    func testDetachSkipsScrollWhenOffsetIsNegative() throws {
        let policy = SizeRestorePolicy(original: original)
        XCTAssertEqual(try types(policy.onDetach(scrollOffset: -3)),
                       ["terminal.resize", "terminal.release"],
                       "負的 scrollOffset 不該被當成正常捲動量送出")
    }

    /// `onResize(to:)` 收到 cols/rows 為 0 或負數時該怎麼辦？PaneGeometry 本身
    /// 沒有正整數的型別不變量，理論上呼叫端可以塞任何 Int 進來。這裡刻意驗證
    /// SizeRestorePolicy **不**做夾限（clamp）或丟棄，而是原封不動轉交給
    /// InputEncoder —— 因為「量到的手機尺寸無效」這個防線已經在 Task 9（Ruling
    /// R4：`cols <= 0 || rows <= 0` 時回退為 60x24）擋在更上游、更早的時間點，
    /// 也就是 TerminalView layout 完成、量出 PaneGeometry 的那一刻。SizeRestorePolicy
    /// 是純狀態機，只負責「給定合法的 PaneGeometry，決定送哪些訊息、依什麼順序」；
    /// 在這裡重複做防呆等於把驗證邏輯分散到兩個地方，且會讓這個型別不再是單純的
    /// 訊息排序器。如果 Task 9 的防線漏接，這裡送出 cols=0/rows=0 的 resize，
    /// Herdr server 端會如何反應未知（未實測），但這已超出本 task 的責任範圍。
    func testResizeForwardsZeroOrNegativeGeometryWithoutClampingBecauseTask9GuardsUpstream() throws {
        let policy = SizeRestorePolicy(original: original)
        let zero = PaneGeometry(cols: 0, rows: 0)
        let negative = PaneGeometry(cols: -5, rows: -10)

        let zeroPayload = try payloads(policy.onResize(to: zero))[0]
        XCTAssertEqual(zeroPayload["cols"] as? Int, 0)
        XCTAssertEqual(zeroPayload["rows"] as? Int, 0)

        let negativePayload = try payloads(policy.onResize(to: negative))[0]
        XCTAssertEqual(negativePayload["cols"] as? Int, -5)
        XCTAssertEqual(negativePayload["rows"] as? Int, -10)
    }

    /// 當手機尺寸剛好等於 original（例如平板橫向剛好對到 Mac 視窗比例），`onAttach`
    /// 會因為最佳化而完全不送 resize。但這不代表整個流程會「退化成只剩 release」——
    /// `onDetach` 的 resize 是無條件送出的，不看 attach 當初有沒有真的改過尺寸。
    /// 這是刻意的不對稱：attach 端省一次不必要的 resize 只是效能最佳化，detach 端
    /// 多送一次「反正尺寸本來就對」的 resize 幾乎零成本，卻能防住「attach 之後其間
    /// 曾經 onResize 過、但呼叫端忘記重新比對」之類的隱性狀態分歧。所以完整流程
    /// 最少仍是兩則訊息（resize + release），不會只剩 release。
    func testFullFlowWhenMobileMatchesOriginalDoesNotDegenerateToReleaseOnly() throws {
        let policy = SizeRestorePolicy(original: original)
        XCTAssertTrue(policy.onAttach(mobile: original).isEmpty)

        let detachMessages = policy.onDetach(scrollOffset: 0)
        XCTAssertEqual(try types(detachMessages), ["terminal.resize", "terminal.release"],
                        "即使 attach 沒有改過尺寸，detach 仍應無條件送 resize 兜底")
    }
}
