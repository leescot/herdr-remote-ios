import SwiftUI

/// 「這個當下，貼上的私鑰內容是否該被遮蔽」——純函式，跟 SwiftUI 生命週期
/// 脫鉤方便測試。
///
/// Task 14 審查追加（P1，安全）：使用者貼上私鑰後、還沒按存入就切到別的
/// app 或按 Home，iOS 會在 app 進背景那一刻對畫面拍一張快照放進多工
/// 切換器——那張快照存在磁碟上。`.inactive` 是 app 即將進背景、系統準備
/// 拍那張快照的中介狀態（`.active` → `.inactive` → `.background`），沒有
/// 在 `.inactive` 就把內容蓋住，等到 `.background` 才反應就已經太晚。
///
/// 選「遮蔽」不選「清空」：清空對使用者不友善（貼到一半切出去查通關密語
/// 或金鑰檔案路徑，回來就要重貼一次）；遮蔽只在畫面上蓋一層看不到內容的
/// 遮罩，`model.pasted` 本身完全不動，回到前景遮罩立刻收起，貼上的內容
/// 還在。
enum KeyImportPrivacyMask {
    static func shouldMask(for phase: ScenePhase) -> Bool {
        phase != .active
    }
}

/// 金鑰匯入畫面。
///
/// 控制器補充要求 C：這個畫面同時是「首次啟動」與「連線失敗後重新匯入」
/// 兩種情境的共用入口，所以文案刻意保持中性——不用「錯誤」「失敗」這類
/// 字眼。首次啟動時它是正常流程的一部分；重新匯入時的脈絡（host key 變更、
/// 金鑰被撤銷…）由呼叫端在進入這個畫面之前的畫面上說明，不在這裡重複。
struct KeyImportView: View {
    @StateObject private var model = KeyImportModel()
    @State private var saveErrorMessage: String?
    @Environment(\.scenePhase) private var scenePhase

    /// 存入 Keychain 成功後呼叫，讓呼叫端（`HerdrRemoteApp`）直接重新嘗試
    /// 連線，不要求使用者手動重啟 app。
    let onImported: () -> Void

    /// 取消並回到原本的地方。**`nil` 代表不顯示取消按鈕。**
    ///
    /// 兩種情境共用這個 view，差別只在「有沒有合法的下一頁」：
    /// - **首次啟動**：`nil` —— 還沒有任何可用連線，取消了要去哪裡？
    /// - **設定頁進來換鑰**：非 `nil` —— 取消要回到列表並重新連線
    ///
    /// 取消**絕不刪掉 Keychain 裡的舊金鑰**，也不清憑證快取。只有「儲存」
    /// 成功才會動它們。反悔的人應該原封不動回到原狀。
    var onCancel: (() -> Void)?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // P3（Task 14 審查追加）：具體到「打哪一行指令」，不要只說
                    // 「把私鑰內容複製起來」——使用者第一次用會卡在不知道怎麼
                    // 把 Mac 上的檔案內容弄到手機剪貼簿。
                    VStack(alignment: .leading, spacing: 6) {
                        Text("在 Mac 上執行「pbcopy < ~/.ssh/herdr_ios」"
                            + "把私鑰內容複製到剪貼簿。若有開啟「接續互通」"
                            + "（Handoff），iPhone 上直接長按下方欄位貼上即可。"
                            + "貼上後會自動檢查格式，不需要另外按確認鍵。")
                        Text("不要貼副檔名是 .pub 的檔案——那是公鑰。")
                            .foregroundStyle(.orange)
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
                Section("私鑰內容") {
                    // 私鑰是 base64 內容，任何自動修正都可能把它改成無效
                    // 金鑰而且很難察覺——三個修飾詞都要關。
                    ZStack {
                        TextEditor(text: $model.pasted)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .keyboardType(.asciiCapable)
                            .font(.system(.footnote, design: .monospaced))
                            .onChange(of: model.pasted) { _, _ in
                                model.validate()
                            }
                            // 語意標記：即使系統之後在更多情境（例如敏感內容
                            // 偵測、狀態還原快照）支援讀取這個標記，這裡也已
                            // 經標好——不是唯一防線，下面的 `.inactive` 遮罩
                            // 才是實際擋掉多工切換器快照的機制。
                            .privacySensitive()

                        // P1（Task 14 審查追加）：進背景瞬間（`.inactive`）
                        // 蓋一層遮罩，讓系統對畫面拍快照時看到的是遮罩，不是
                        // 私鑰明文。`model.pasted` 完全不動，回到前景遮罩就
                        // 收起，不影響使用者體驗。
                        if KeyImportPrivacyMask.shouldMask(for: scenePhase) {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(.regularMaterial)
                                .overlay {
                                    Label("內容已隱藏", systemImage: "eye.slash")
                                        .foregroundStyle(.secondary)
                                }
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(minHeight: 220)
                }
                Section {
                    statusView
                }
            }
            .navigationTitle("設定 SSH 金鑰")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存", action: save)
                        .disabled(!model.canSave)
                }
                // 取消放左側（iOS 慣例）。`onCancel == nil`（首次啟動）時
                // 整個 ToolbarItem 不存在 —— 那時沒有合法的下一頁可以回去。
                if let onCancel {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消", role: .cancel) { onCancel() }
                    }
                }
            }
            .alert("無法儲存", isPresented: Binding(
                get: { saveErrorMessage != nil },
                set: { if !$0 { saveErrorMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(saveErrorMessage ?? "")
            }
        }
    }

    @ViewBuilder
    private var statusView: some View {
        switch model.status {
        case .empty:
            Text("貼上金鑰內容後會自動檢查格式。")
                .foregroundStyle(.secondary)
        case .invalid(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        case .valid:
            Label("格式正確，可以儲存。", systemImage: "checkmark.circle")
                .foregroundStyle(.green)
        }
    }

    private func save() {
        do {
            try model.save()
            onImported()
        } catch {
            // 這裡只會在 Keychain 寫入本身失敗時（例如裝置儲存問題）才會
            // 走到——格式驗證失敗已經由 model.canSave 擋在按鈕層級，使用者
            // 按不到這個按鈕。私鑰內容已經在 model.save() 內部處理完，
            // error 本身（KeychainError）不含金鑰內容，可以直接顯示。
            saveErrorMessage = String(describing: error)
        }
    }
}
