import XCTest
import SwiftUI
@testable import HerdrRemote

/// L3（審查回合）：`PromptField.swift` 上有一段註解斷言「`axis: .vertical`
/// 的 `TextField` 按 Return 不會觸發 `onSubmit`，只會插入換行」，這是
/// `PromptField` 刻意不掛 `.submitLabel(.send)` 的理由——這裡把那個實測
/// 鎖成一個永久的回歸測試，而不只是註解裡的一次性觀察。理由：這是平台
/// （SwiftUI/UIKit）本身的行為，不是我們寫的邏輯，沒有回歸測試保護的話，
/// 未來 iOS SDK 更新一旦改變這個行為，`PromptField.swift` 的註解跟實際
/// UI 設計（送出完全依賴按鈕、鍵盤不顯示「傳送」）就會悄悄過期而沒人發現。
///
/// 手法跟 `SessionListViewScenePhaseTests` 一致：不用 XCUITest，改用
/// `UIHostingController` 掛進真的 `UIWindow`（這個 test bundle 本身 hosted
/// 在 `HerdrRemote.app` 裡執行，背後有真的在跑的 `UIApplication`），直接
/// 從真正渲染出來的 view 樹裡撈出底層的 `UITextView`，呼叫它的 delegate
/// `textView(_:shouldChangeTextIn:replacementText:)` 並傳入 `"\n"`——這正是
/// UIKit 在使用者按下 Return 時，實際呼叫該 delegate 方法的方式，不是用
/// 私有 API 或猜測的替代品。
@MainActor
final class PromptFieldReturnKeyBehaviorTests: XCTestCase {
    private final class SubmitBox {
        var submitted = false
    }

    private struct Probe: View {
        @State var text = ""
        let box: SubmitBox
        var body: some View {
            TextField("test", text: $text, axis: .vertical)
                .lineLimit(1...4)
                .submitLabel(.send)
                .onSubmit { box.submitted = true }
        }
    }

    private func findTextView(_ view: UIView) -> UITextView? {
        if let tv = view as? UITextView { return tv }
        for sub in view.subviews {
            if let found = findTextView(sub) { return found }
        }
        return nil
    }

    func testReturnKeyInsertsNewlineInsteadOfTriggeringOnSubmit() throws {
        let box = SubmitBox()
        let controller = UIHostingController(rootView: Probe(box: box))
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()

        let textView = try XCTUnwrap(findTextView(controller.view),
                                     "應該能在 view 樹裡找到 axis: .vertical TextField 底層的 UITextView")
        textView.becomeFirstResponder()

        let range = NSRange(location: (textView.text as NSString).length, length: 0)
        let shouldInsertNewline = textView.delegate?.textView?(
            textView, shouldChangeTextIn: range, replacementText: "\n"
        ) ?? true

        XCTAssertTrue(shouldInsertNewline,
                      "axis: .vertical 的 TextField 應該讓 Return 正常插入換行，不攔截它")
        XCTAssertFalse(box.submitted,
                       "submitLabel(.send) 不應該讓 Return 觸發 onSubmit——這正是 PromptField 刻意不掛" +
                       "submitLabel、改用明確按鈕送出的理由")

        window.isHidden = true
        window.rootViewController = nil
    }
}
