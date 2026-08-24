import XCTest
import SwiftUI
@testable import HerdrRemote

/// F：`SessionListView` 是 SwiftUI View，難以直接單元測試。這裡把「狀態 →
/// 顏色」這個純對應關係抽到 `AgentStatus.indicatorColor`（見
/// AgentStatusPresentation.swift），讓它可以脫離 View 生命週期單獨驗證。
/// 「blocked 排最前」的邏輯已經在 Task 3 的 `SnapshotParserTests`
/// （`sortRank`／`SnapshotParser.sorted`）覆蓋，這裡不重複寫。
final class AgentStatusPresentationTests: XCTestCase {
    func testIndicatorColorMapping() {
        XCTAssertEqual(AgentStatus.blocked.indicatorColor, .red)
        XCTAssertEqual(AgentStatus.working.indicatorColor, .yellow)
        XCTAssertEqual(AgentStatus.done.indicatorColor, .blue)
        XCTAssertEqual(AgentStatus.idle.indicatorColor, .green)
        XCTAssertEqual(AgentStatus.unknown.indicatorColor, .gray)
    }

    /// 防止未來改動不小心讓兩種狀態撞色，使用者才能一眼從指示點分辨狀態。
    func testEveryStatusHasADistinctColor() {
        let colors = [AgentStatus.blocked, .working, .done, .idle, .unknown].map(\.indicatorColor)
        XCTAssertEqual(Set(colors).count, colors.count, "每種狀態應該有不同的指示色，避免使用者混淆")
    }
}
