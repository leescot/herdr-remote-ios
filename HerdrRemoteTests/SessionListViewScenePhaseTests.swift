import XCTest
import SwiftUI
@testable import HerdrRemote

/// F1（spec §5.1 的規格落差補丁）：`.task`/`.onDisappear` 只對應 view 進出
/// 導覽階層，不會在 app 進背景時觸發；`SessionListView` 額外綁了
/// `.onChange(of: scenePhase)` 讓 poll 真的「僅在前景執行」。
///
/// 這裡不引入 ViewInspector/snapshot testing 之類的相依，改用系統框架本身的
/// `UIHostingController` + 真的把它掛進一個 `UIWindow`——`HerdrRemoteTests`
/// 這個 test bundle 是 hosted 在 `HerdrRemote.app` 裡執行的（project.yml 有
/// `TEST_HOST`），所以背後有一個真的在跑的 `UIApplication`／run loop，讓
/// SwiftUI 的 view diffing 真的會處理 `.environment(\.scenePhase, ...)` 的
/// 變化並觸發 `onChange`——不是只測「換手抽出來的純函式」，而是真的驅動
/// `SessionListView.body` 裡那一行 `.onChange(of: scenePhase)` 本身，
/// 才抓得到「有沒有接對」這種佈線層級的迴歸。
@MainActor
final class SessionListViewScenePhaseTests: XCTestCase {
    private func fixture() throws -> Data {
        let bundle = Bundle(for: SessionListViewScenePhaseTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "snapshot", withExtension: "json"))
        return try Data(contentsOf: url)
    }

    private func host(_ poller: SnapshotPoller, phase: ScenePhase) -> UIHostingController<AnyView> {
        let view = AnyView(
            SessionListView(poller: poller, onSelect: { _ in })
                .environment(\.scenePhase, phase)
        )
        return UIHostingController(rootView: view)
    }

    func testBackgroundingScenePhaseStopsPolling() async throws {
        let runner = FakeCommandRunner(response: try fixture())
        let poller = SnapshotPoller(runner: runner, interval: .milliseconds(20))

        let controller = host(poller, phase: .active)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()

        // 讓 .task { poller.start() } 有機會跑、也讓迴圈至少 poll 過一次。
        try await Task.sleep(for: .milliseconds(80))
        let countWhileForeground = runner.invocations.count
        XCTAssertGreaterThan(countWhileForeground, 0, "前景時應該已經 poll 過至少一次")

        // 模擬進背景：真的把 scenePhase 換成 .background 重新掛上去，
        // 讓 SwiftUI 對這個 view 樹跑一次 diff，觸發 body 裡的 onChange。
        controller.rootView = AnyView(
            SessionListView(poller: poller, onSelect: { _ in })
                .environment(\.scenePhase, ScenePhase.background)
        )
        controller.view.layoutIfNeeded()

        let countRightAfterBackground = runner.invocations.count
        try await Task.sleep(for: .milliseconds(150)) // 若沒真的 stop，這段時間會再冒出好幾次 poll

        XCTAssertEqual(
            runner.invocations.count, countRightAfterBackground,
            "scenePhase 進背景後不應該再有新的 poll 被送出"
        )

        window.isHidden = true
        window.rootViewController = nil
    }
}
