import XCTest
import SwiftUI
@testable import HerdrRemote

/// Q1（審查回合，Critical）：`RootView.swift:30-43` 原本在背景超過 5 分鐘後
/// 直接呼叫 `transport.disconnect()`，但沒有任何地方會重新 `connect()`——
/// `SSHTransport` 是 `RootView` 的 `let` 常數，`disconnect()` 之後這個 actor
/// 的 `EventLoopGroup` 已經 shutdown（見 R27），回前景後 `SnapshotPoller` 會
/// 永遠撞 `TransportError.notConnected`，使用者只能強制關閉 app。
///
/// 修法：`RootView` 不再自己呼叫 `disconnect()`，改成呼叫注入的
/// `onReconnect` 閉包，把「怎麼重新連線」整件事委派給
/// `HerdrRemoteApp`（它才知道怎麼建立新的 `SSHTransport`）。
///
/// 跟 `SessionListViewScenePhaseTests`／`TerminalScreenConnectionLifecycleHostingTests`
/// 同樣的理由：不引入 ViewInspector／snapshot testing，改用真的
/// `UIHostingController` 掛進真的 `UIWindow`，讓 SwiftUI 真的處理
/// `.environment(\.scenePhase, ...)` 的變化並觸發 `onChange`，才抓得到「有沒有
/// 接對」這種佈線層級的迴歸。`backgroundGrace` 用建構子注入一個極短的值，
/// 不需要真的等 5 分鐘。
@MainActor
final class RootViewBackgroundReconnectTests: XCTestCase {
    /// 建一個從不真的連線出去的 `SSHTransport`——這個測試只在乎
    /// `RootView` 的佈線（有沒有呼叫 `onReconnect`），不需要、
    /// 也不應該打真的網路。
    private func makeTransport() -> SSHTransport {
        let seed = Data(repeating: 0x77, count: 32)
        let key = OpenSSHKeyFixture.unencryptedEd25519(seed: seed, comment: "root-view-test@herdr")
        return SSHTransport(
            credentials: .init(host: "127.0.0.1", port: 1, username: "nobody", privateKeyOpenSSH: key),
            validateHostKey: { _ in true }
        )
    }

    private func host(_ transport: SSHTransport, grace: TimeInterval, phase: ScenePhase, onTimeout: @escaping () async -> Void) -> UIHostingController<AnyView> {
        let view = AnyView(
            RootView(transport: transport, backgroundGrace: grace, onReconnect: onTimeout)
                .environment(\.scenePhase, phase)
        )
        return UIHostingController(rootView: view)
    }

    /// 背景超過寬限時間後回前景，`RootView` 必須呼叫 `onReconnect`
    /// ——不能只是原地呼叫 `transport.disconnect()` 卻沒有任何地方重新
    /// `connect()`。負向驗證：把 `body` 裡 `Task { await onReconnect() }`
    /// 改回 `Task { await transport.disconnect() }`（R27 之前的行為），這個
    /// 測試必須變紅。
    func testForegroundAfterBackgroundGraceCallsReconnectClosure() async throws {
        let transport = makeTransport()
        var reconnectCalled = false
        let grace: TimeInterval = 0.02

        let hosting = host(transport, grace: grace, phase: .active) { reconnectCalled = true }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        window.rootViewController = hosting
        window.makeKeyAndVisible()
        hosting.view.setNeedsLayout()
        hosting.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(50))

        // 進背景。
        hosting.rootView = AnyView(
            RootView(transport: transport, backgroundGrace: grace, onReconnect: { reconnectCalled = true })
                .environment(\.scenePhase, ScenePhase.background)
        )
        hosting.view.layoutIfNeeded()

        // 等超過寬限時間，再回前景。
        try await Task.sleep(for: .milliseconds(80))
        hosting.rootView = AnyView(
            RootView(transport: transport, backgroundGrace: grace, onReconnect: { reconnectCalled = true })
                .environment(\.scenePhase, ScenePhase.active)
        )
        hosting.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(
            reconnectCalled,
            "背景超過寬限時間後回前景，RootView 應該呼叫 onReconnect 重建連線，"
            + "而不是原地 disconnect() 卻沒有任何地方重新 connect()"
        )

        window.isHidden = true
        window.rootViewController = nil
        await transport.disconnect()
    }

    /// 背景時間**沒有**超過寬限時間就回前景：不該觸發重連。
    func testForegroundBeforeBackgroundGraceDoesNotCallReconnectClosure() async throws {
        let transport = makeTransport()
        var reconnectCalled = false
        let grace: TimeInterval = 5.0

        let hosting = host(transport, grace: grace, phase: .active) { reconnectCalled = true }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        window.rootViewController = hosting
        window.makeKeyAndVisible()
        hosting.view.setNeedsLayout()
        hosting.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(50))

        hosting.rootView = AnyView(
            RootView(transport: transport, backgroundGrace: grace, onReconnect: { reconnectCalled = true })
                .environment(\.scenePhase, ScenePhase.background)
        )
        hosting.view.layoutIfNeeded()

        try await Task.sleep(for: .milliseconds(50)) // 遠低於 5 秒的寬限時間
        hosting.rootView = AnyView(
            RootView(transport: transport, backgroundGrace: grace, onReconnect: { reconnectCalled = true })
                .environment(\.scenePhase, ScenePhase.active)
        )
        hosting.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertFalse(reconnectCalled, "背景時間沒有超過寬限時間，不該觸發重連")

        window.isHidden = true
        window.rootViewController = nil
        await transport.disconnect()
    }
}
