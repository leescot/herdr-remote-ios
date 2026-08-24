import XCTest
import SwiftUI
@testable import HerdrRemote

/// Task 13：`TerminalScreen` 兩條「回列表」的佈線——`.onChange(of:
/// session.connectionState)` 的 `.givenUp` 分支（追蹤清單第 4／5 項的下游）跟
/// `.onChange(of: scenePhase)` 的 `.background` 分支（追蹤清單第 2 項／K3）。
///
/// 跟 `SessionListViewScenePhaseTests` 同樣的理由：不引入
/// ViewInspector／snapshot testing，改用真的 `UIHostingController` 掛進真的
/// `UIWindow`，讓 SwiftUI 真的處理狀態變化並觸發 `onChange`，才抓得到「有沒有
/// 接對」這種佈線層級的迴歸，而不只是測換手抽出來的純函式。
@MainActor
final class TerminalScreenConnectionLifecycleHostingTests: XCTestCase {
    private func makeSession(reconnectPolicy: ReconnectPolicy = ReconnectPolicy()) -> (TerminalSession, FakeChannel) {
        let channel = FakeChannel()
        let agent = AgentEntry(
            paneID: "w1:p4", workspaceID: "w1", kind: "claude", title: "t", status: .idle,
            scroll: ScrollInfo(offsetFromBottom: 0, maxOffsetFromBottom: 500, viewportRows: 24),
            geometry: PaneGeometry(cols: 80, rows: 24)
        )
        let session = TerminalSession(
            agent: agent, geometry: PaneGeometry(cols: 80, rows: 24), channel: channel,
            reconnectPolicy: reconnectPolicy
        )
        return (session, channel)
    }

    /// 重試次數用盡（`.givenUp`）：畫面應該呼叫 `session.detach()` 並執行
    /// `onBack()`，不需要停留在終端畫面顯示任何東西。用一個「零次重試」的
    /// `ReconnectPolicy`（`delays: []`）讓 channel 一出錯就立刻用盡次數，
    /// 走的是真正的 `beginReconnect` 狀態機，不是另外開的測試後門。
    func testGivenUpConnectionStateDetachesAndCallsOnBack() async throws {
        let (session, channel) = makeSession(reconnectPolicy: ReconnectPolicy(delays: []))
        var backCalled = false

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        let hosting = UIHostingController(rootView: TerminalScreen(session: session, onBack: { _ in backCalled = true }))
        window.rootViewController = hosting
        window.makeKeyAndVisible()
        hosting.view.setNeedsLayout()
        hosting.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100)) // 讓 .task { attach() } 真的跑過

        channel.fail(TransportError.notConnected)
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertTrue(backCalled, "givenUp 應該呼叫 onBack() 退回列表")
        XCTAssertTrue(channel.isClosed, "givenUp 應該先 detach()，channel 應該被關閉")

        window.isHidden = true
        window.rootViewController = nil
    }

    /// Q7（審查回合，Minor／順手）：`.givenUp` 觸發的 `onBack` 必須帶上真正的
    /// 斷線原因，讓 `RootView` 能顯示給使用者看——先前的註解宣稱「由列表顯示
    /// 提示」,但 `reason` 從未真的被傳出去,使用者體感是畫面自己跳回列表、
    /// 沒有任何說明。
    func testGivenUpConnectionStatePassesReasonToOnBack() async throws {
        let (session, channel) = makeSession(reconnectPolicy: ReconnectPolicy(delays: []))
        var receivedReason: String? = "unset-sentinel"

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        let hosting = UIHostingController(
            rootView: TerminalScreen(session: session, onBack: { receivedReason = $0 })
        )
        window.rootViewController = hosting
        window.makeKeyAndVisible()
        hosting.view.setNeedsLayout()
        hosting.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))

        channel.fail(TransportError.notConnected)
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertNotNil(receivedReason, "onBack 應該收到非 nil 的斷線原因")
        XCTAssertNotEqual(receivedReason, "unset-sentinel", "onBack 應該真的被呼叫過並帶上原因")

        window.isHidden = true
        window.rootViewController = nil
    }

    /// 進背景：應該立即 `detach()`（還原尺寸／捲動、release）並退回列表，
    /// 不需要等使用者手動按返回或整個行程被殺掉（K3）。
    func testBackgroundingScenePhaseDetachesAndCallsOnBack() async throws {
        let (session, channel) = makeSession()
        var backCalled = false

        let view = AnyView(
            TerminalScreen(session: session, onBack: { _ in backCalled = true })
                .environment(\.scenePhase, ScenePhase.active)
        )
        let hosting = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        window.rootViewController = hosting
        window.makeKeyAndVisible()
        hosting.view.setNeedsLayout()
        hosting.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))

        hosting.rootView = AnyView(
            TerminalScreen(session: session, onBack: { _ in backCalled = true })
                .environment(\.scenePhase, ScenePhase.background)
        )
        hosting.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertTrue(backCalled, "進背景應該呼叫 onBack() 退回列表")
        XCTAssertTrue(channel.isClosed, "進背景應該 detach()，channel 應該被關閉")

        window.isHidden = true
        window.rootViewController = nil
    }
}
