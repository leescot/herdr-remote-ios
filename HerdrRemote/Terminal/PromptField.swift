import SwiftUI

/// 文字輸入刻意用原生 TextField，而不是讓終端接鍵盤 ——
/// 這是繞開 SwiftTerm 中文輸入法缺陷的關鍵（issue #170 半形裁切、#561 IME
/// overlay），注音輸入在這裡行為完全正常。這不是錦上添花的便利功能，是
/// spec §7 明訂「這個 app 能不能用」的前提：使用者每天要用注音打中文
/// prompt 給 agent。
///
/// 控制器補充要求 F2（送出後的鍵盤狀態）：送出後主動收起鍵盤
/// （`focused = false`）。使用者的情境是「回一句話給 agent，然後看它的
/// 反應」——鍵盤佔掉螢幕下半部會直接擋住終端輸出，收起來才看得到 agent
/// 剛剛的回應。如果使用者接著要再打字，點一下輸入框叫回鍵盤的成本很低；
/// 反過來若鍵盤留著擋住畫面，使用者每次都得手動收起，長期使用體驗更差。
/// R46：草稿與 focus 都**由 `TerminalScreen` 持有**，不是這支自己的 `@State`。
/// 兩者上提的理由不同但都必要：
/// - `text` 上提，右膠囊的片語 Menu 才寫得進這個輸入框（片語只填草稿、不送 PTY）
/// - `focused` 上提，工具列右下角那顆 `⌨` 才收得起鍵盤
struct PromptField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let onSubmit: (String) -> Void

    var body: some View {
        HStack(spacing: 8) {
            TextField("輸入 prompt…", text: $text, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.plain)
                .focused(focused)
                // L3（審查回合）：刻意不設 `.submitLabel(.send)`。已經用
                // UIHostingController 掛進真的 UIWindow 直接測過底層行為
                // （`SessionListViewScenePhaseTests` 同一套手法）：對這顆
                // `axis: .vertical` 的 TextField 模擬按下 Return（呼叫底層
                // `UITextView` 的 `shouldChangeTextIn:replacementText:"\n"`），
                // 結果是 `shouldInsert == true`、`onSubmit` 沒有被呼叫、
                // 文字真的多了一個換行——也就是說軟體鍵盤右下角就算顯示
                // 「傳送」，按下去也只會插入換行，不會送出。掛
                // `.submitLabel(.send)` 卻不接對應行為，比不掛還糟（一個
                // 標著「傳送」卻不送出的鍵）。所以讓鍵盤顯示一般的 Return——
                // 插入換行才是這顆鍵真正會做的事，誠實反映行為；送出完全
                // 交給右邊那顆箭頭按鈕。
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))

            Button {
                send()
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title2)
            }
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func send() {
        onSubmit(text)
        text = ""
        // F2：見上方型別註解——送出後主動收起鍵盤，讓終端輸出重新露出來。
        focused.wrappedValue = false
    }
}
