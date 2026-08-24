import XCTest
import SwiftUI
@testable import HerdrRemote

/// R46 把 `PromptField` 的 **草稿與 focus 都上提**到 `TerminalScreen`，
/// 這兩件事各自撐起工具列上的一顆鍵：
/// - `focused` 上提 → 右下角的 `⌨` 才收得起鍵盤
/// - `text` 上提 → 片語 Menu 才寫得進輸入框
///
/// 這兩條都是**佈線**，光看程式碼很容易以為「傳個 binding 進去就好」，
/// 實際上只要有人把 `@Binding var text` 改回 `@State private var text`、
/// 或把 `.focused(focused)` 改回內部的 `@FocusState`，編譯**照樣會過**，
/// 只是外面再也控制不動 —— 收鍵盤鍵變成沒反應、片語填不進去。
/// 一般 XCTest 看不到這種迴歸，所以這裡沿用 `SessionListViewScenePhaseTests`
/// 與 `PromptFieldReturnKeyBehaviorTests` 同一套手法：`UIHostingController`
/// 掛進真的 `UIWindow`，從渲染出來的 view 樹裡撈底層的 `UITextView`，
/// 直接問 UIKit「它現在是不是 first responder」。
@MainActor
final class PromptFieldFocusHostingTests: XCTestCase {
    private final class Model: ObservableObject {
        @Published var text = ""
        @Published var wantFocus = false
        var submitted: [String] = []
    }

    /// 模擬 `TerminalScreen`：草稿與 focus 都由父層持有，`PromptField` 只是
    /// 拿 binding。`wantFocus` 這條額外的轉接是必要的 —— `@FocusState` 沒辦法
    /// 從測試直接寫入，只能透過父層 view 的 `onChange` 推進去。
    private struct Host: View {
        @ObservedObject var model: Model
        @FocusState private var focused: Bool

        var body: some View {
            PromptField(text: $model.text, focused: $focused) { text in
                model.submitted.append(text)
            }
            .onChange(of: model.wantFocus) { _, want in focused = want }
        }
    }

    private func findTextView(_ view: UIView) -> UITextView? {
        if let tv = view as? UITextView { return tv }
        for sub in view.subviews {
            if let found = findTextView(sub) { return found }
        }
        return nil
    }

    /// 讓 SwiftUI 把 `@Published` 的變更推到 UIKit 上（first responder 的變化
    /// 是非同步的）。沿用 `SessionListViewScenePhaseTests` 的做法用 sleep，
    /// 不用 `RunLoop.run` —— 後者在 async context 裡不可用。
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(120))
    }

    private func makeHost(_ model: Model) -> (UIWindow, UITextView) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        let hosting = UIHostingController(rootView: Host(model: model))
        window.rootViewController = hosting
        window.makeKeyAndVisible()
        hosting.view.layoutIfNeeded()
        let textView = findTextView(hosting.view)
        return (window, textView!)
    }

    /// **收鍵盤鍵的核心契約**：父層把 focus 設成 `false`，輸入框真的要放掉
    /// first responder，而且**不能**因此送出草稿。
    ///
    /// 負向驗證：把 `PromptField` 的 `focused` 改回內部 `@FocusState`
    /// （`@FocusState private var focused: Bool` + `.focused($focused)`），
    /// 這個測試的第二段會紅 —— 外面設 `false` 對它不再有任何作用。
    func testExternalFocusBindingDrivesAndReleasesFirstResponder() async throws {
        let model = Model()
        let (window, textView) = makeHost(model)
        defer { window.isHidden = true }

        model.wantFocus = true
        try await settle()
        XCTAssertTrue(textView.isFirstResponder,
                      "父層把 focus 設成 true，輸入框應該成為 first responder（鍵盤叫出來）")

        // 這正是工具列右下角 `⌨` 做的事：onDismissKeyboard { promptFocused = false }
        model.wantFocus = false
        try await settle()
        XCTAssertFalse(textView.isFirstResponder,
                       "收鍵盤鍵把 focus 設成 false 之後，輸入框必須放掉 first responder")
        XCTAssertTrue(model.submitted.isEmpty,
                      "收鍵盤只是收鍵盤，不該順手把草稿送出去")
    }

    /// **片語填草稿的核心契約**：父層改 `text`，輸入框要顯示新內容，
    /// 而且**不送出**（送出只能由使用者按 ▶ 觸發，R45／R53）。
    ///
    /// 負向驗證：把 `text` 改回 `@State private var text = ""`，第一個斷言會紅。
    func testExternalTextBindingFillsTheFieldWithoutSubmitting() async throws {
        let model = Model()
        let (window, textView) = makeHost(model)
        defer { window.isHidden = true }

        // 這正是片語 Menu 做的事：draft = Phrases.apply(item, replacing: draft)
        let phrase = try XCTUnwrap(Phrases.items.first { $0.payload == "/model" })
        model.text = Phrases.apply(phrase, replacing: model.text)
        try await settle()

        XCTAssertEqual(textView.text, "/model",
                       "片語應該填進輸入框裡，讓使用者看得到")
        XCTAssertTrue(model.submitted.isEmpty,
                      "片語只填草稿，絕對不能自己送出 —— 這一族的語意就是「先看一眼再按 ▶」")
        XCTAssertFalse(textView.isFirstResponder,
                       "填片語不該把鍵盤叫出來擋住終端（R45）")
    }

    /// 非空草稿被整行取代，而不是附加。
    func testPhraseReplacesExistingDraftInTheRealField() async throws {
        let model = Model()
        let (window, textView) = makeHost(model)
        defer { window.isHidden = true }

        model.text = "打到一半的中文"
        try await settle()
        XCTAssertEqual(textView.text, "打到一半的中文")

        let phrase = try XCTUnwrap(Phrases.items.first { $0.payload == "/usage" })
        model.text = Phrases.apply(phrase, replacing: model.text)
        try await settle()

        XCTAssertEqual(textView.text, "/usage",
                       "斜線指令必須是整行 —— 附加會產生無效的指令行")
        XCTAssertTrue(model.submitted.isEmpty)
    }
}
