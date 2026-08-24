import XCTest
@testable import HerdrRemote

/// F2：haptic 本身無法單元測試（需要真實裝置），但「哪些 pane 是新出現的
/// blocked」是純邏輯（`BlockedTransition.newlyBlocked`），這裡直接驗證它，
/// 並用 `HapticSimulator` 重播一串 poll 觀察到的 `blockedPaneIDs` 序列，
/// 模擬 `SessionListView.onChange(of: poller.blockedPaneIDs)` 實際會怎麼被
/// 驅動——覆蓋 controller 要求的四種情境。
final class BlockedTransitionTests: XCTestCase {
    func testNewlyBlockedIsCurrentMinusPrevious() {
        XCTAssertEqual(
            BlockedTransition.newlyBlocked(previous: [], current: ["p1"]),
            ["p1"]
        )
        XCTAssertEqual(
            BlockedTransition.newlyBlocked(previous: ["p1"], current: ["p1"]),
            []
        )
        XCTAssertEqual(
            BlockedTransition.newlyBlocked(previous: ["p1"], current: ["p1", "p2"]),
            ["p2"]
        )
    }

    // MARK: - 情境 1：從無到有出現一個 blocked → 應觸發

    func testFromEmptyToOneBlockedTriggers() {
        var sim = HapticSimulator()
        sim.observe([])
        sim.observe(["p1"])
        XCTAssertEqual(sim.triggerCount, 1)
    }

    // MARK: - 情境 2：同一個 blocked 持續存在（連續多次 poll）→ 不應重複觸發

    func testPersistingBlockedDoesNotRetrigger() {
        var sim = HapticSimulator()
        sim.observe(["p1"])
        sim.observe(["p1"])
        sim.observe(["p1"])
        sim.observe(["p1"])
        XCTAssertEqual(sim.triggerCount, 1, "同一個 blocked 持續存在不該重複觸發")
    }

    // MARK: - 情境 3：blocked 消失後又出現 → 應再次觸發

    func testBlockedReappearingAfterDisappearingTriggersAgain() {
        var sim = HapticSimulator()
        sim.observe(["p1"]) // 出現，第 1 次
        sim.observe([])     // 消失
        sim.observe(["p1"]) // 再次出現，第 2 次
        XCTAssertEqual(sim.triggerCount, 2)
    }

    // MARK: - 情境 4：多個 blocked 同時出現 → 只觸發一次

    func testMultipleSimultaneousBlockedTriggersOnce() {
        var sim = HapticSimulator()
        sim.observe(["p1", "p2", "p3"])
        XCTAssertEqual(sim.triggerCount, 1, "同時出現多個 blocked 只應觸發一次，不是每個 pane 各觸發一次")
    }
}

/// 只給這個測試檔用：把 `SessionListView.onChange(of: poller.blockedPaneIDs)`
/// 裡「用上一次的值跟這一次比較、有新出現的才算一次觸發」的邏輯，用一個小型
/// reducer 重現，讓測試可以像真的 poll 一樣依序餵一串快照。
private struct HapticSimulator {
    private var previous: Set<String> = []
    private(set) var triggerCount = 0

    mutating func observe(_ current: Set<String>) {
        if !BlockedTransition.newlyBlocked(previous: previous, current: current).isEmpty {
            triggerCount += 1
        }
        previous = current
    }
}
