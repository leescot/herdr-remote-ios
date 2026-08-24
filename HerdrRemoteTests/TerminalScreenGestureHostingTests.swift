import XCTest
import SwiftUI
@testable import HerdrRemote

/// 控制器補充要求 D 的實測：`TerminalHost` 底下的 `TerminalView` 為了唯讀
/// 畫布把 `isUserInteractionEnabled` 設成 `false`；`TerminalScreen` 在它上面
/// 疊了 SwiftUI 的 `.gesture(scrollGesture)`。這裡用真的 `UIHostingController`
/// 放進真的 `UIWindow`、跑一次 layout，對著 `terminalView` 所在的畫面座標做
/// `hitTest`。
///
/// **審查回合 M2 的修正記錄**：原本這裡還有第二個斷言，走「命中的 view 一路
/// 往上的祖先鏈，找到任何一個 `gestureRecognizers` 非空的 view 就算過」。
/// 審查者指出：`UIWindow`／`_UIHostingView` 本來就常駐掛著跟 `.gesture()`
/// 無關的系統 recognizer，那個斷言可能是假綠燈。負向驗證證實了這一點——
/// 把 `TerminalScreen.swift` 的 `.gesture(scrollGesture)` 整行拿掉重跑，
/// 那個斷言**照樣通過**：印出實際祖先鏈（`_UIGraphicsView` →
/// `_UIHostingView<TerminalScreen>` → `UIDropShadowView` → `UITransitionView`
/// → `UIWindow`）發現 `_UIHostingView` 上掛的是 `UIKitHoverGestureRecognizer`
/// （SwiftUI hosting view 本身固有、跟指標／trackpad hover 有關，不管有沒有
/// 加 `.gesture()` 都在），`UIWindow` 上掛的是系統手勢閘門，兩者都跟
/// `scrollGesture` 無關。
///
/// 進一步實測（把 `terminalView.isUserInteractionEnabled` 暫時改回 `true`
/// 重跑）發現：就算 hit-test 換成真的落在 `TerminalView`（帶著 SwiftTerm 自己
/// 一大串 `UIScrollViewPanGestureRecognizer` 等 recognizer）身上，往上一路到
/// `PlatformViewHost<PlatformViewRepresentableAdaptor<TerminalHost>>`
/// （`TerminalHost` 這個 `UIViewRepresentable` 實際掛載的那一層）
/// `gestureRecognizers` 仍然是空的——**整條祖先鏈上找不到任何一個可以歸因於
/// `.gesture(scrollGesture)` 的 `UIGestureRecognizer`**。合理推測是現代
/// SwiftUI 的 `.gesture()` 不透過經典的、常駐掛在某個 view 上的
/// `UIGestureRecognizer` 物件實作（可能是 layout 當下還沒有 touch 序列在
/// 進行、recognizer 是觸控開始時才動態掛上；也可能整個 `.gesture()` 是走
/// SwiftUI 自己的 hit-testing/attribute graph，根本不會反映在
/// `UIView.gestureRecognizers` 這個公開 API 上）。這已經超出這個測試能用
/// public API 觀測到的範圍，continuing to assert on it would just be
/// re-introducing the same false-green problem with extra steps.
///
/// 因此收窄成只保留**真正有鑑別力、而且已經反向驗證過**的那個斷言：
/// `isUserInteractionEnabled = false` 讓 hit-test 跳過 `terminalView`
/// 本身（把上面那行暫時改回 `true` 重跑，這個斷言確實會變紅，見
/// task-11-report.md 的 M2 節）。這證明的是「觸控不會被 `terminalView` 自己
/// 吃掉」——結合 UIKit 的既定行為（沒被吃掉的觸控會落到祖先，`.gesture()`
/// 掛在祖先鏈上，不管實作機制是不是經典 `UIGestureRecognizer`，都收得到），
/// 是這個測試在 public API 範圍內能給出的最紮實結論；再往下要證明
/// `.gesture()` 本身真的觸發，需要真的模擬觸控序列（`XCUITest`）或深入私有
/// API，兩者都超出這個 unit test target 的範圍，記在 task-11-report.md 的
/// 疑慮清單。
@MainActor
final class TerminalScreenGestureHostingTests: XCTestCase {
    func testReadOnlyTerminalViewDoesNotSwallowTouchesMeantForAncestorGesture() async throws {
        let channel = FakeChannel()
        let agent = AgentEntry(
            paneID: "w1:p4", workspaceID: "w1", kind: "claude", title: "t", status: .idle,
            scroll: ScrollInfo(offsetFromBottom: 0, maxOffsetFromBottom: 500, viewportRows: 24),
            geometry: PaneGeometry(cols: 80, rows: 24)
        )
        let session = TerminalSession(agent: agent, geometry: PaneGeometry(cols: 80, rows: 24), channel: channel)

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        let hosting = UIHostingController(rootView: TerminalScreen(session: session, onBack: { _ in }))
        hosting.view.frame = window.bounds
        window.rootViewController = hosting
        window.makeKeyAndVisible()
        hosting.view.setNeedsLayout()
        hosting.view.layoutIfNeeded()
        // SwiftUI 的 UIViewRepresentable 真正建出底層 UIKit view，需要至少跑
        // 過一輪 RunLoop——光呼叫 layoutIfNeeded() 不保證足夠，這裡明確等一小
        // 段時間再重新 layout 一次。
        try await Task.sleep(for: .milliseconds(100))
        hosting.view.layoutIfNeeded()

        XCTAssertFalse(session.terminalView.isUserInteractionEnabled,
                        "唯讀終端本來就該關互動——這是前提，不是這個測試要驗證的東西")
        XCTAssertNotNil(session.terminalView.window,
                         "terminalView 必須真的在畫面上，這個測試才有意義")

        let pointInTerminalView = CGPoint(x: session.terminalView.bounds.midX, y: session.terminalView.bounds.midY)
        let pointInWindow = session.terminalView.convert(pointInTerminalView, to: window)

        let hitView = window.hitTest(pointInWindow, with: nil)
        let hit = try XCTUnwrap(hitView, "這個點應該要命中某個 view —— 不會整個 hit-test 落空")

        XCTAssertFalse(hit === session.terminalView,
                        "isUserInteractionEnabled = false 應該讓 hit-test 跳過 terminalView 本身，" +
                        "觸控才有機會落到祖先鏈上掛 .gesture() 的那一層——已用負向驗證確認：把這行的" +
                        "前提改回 isUserInteractionEnabled = true，這個斷言真的會變紅（見 task-11-report.md M2 節）")
    }
}
