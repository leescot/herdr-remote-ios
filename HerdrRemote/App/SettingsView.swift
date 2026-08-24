import SwiftUI

/// 設定頁。範圍刻意很小：**看目前連的是哪一台、換金鑰、忘掉 host key、
/// 以及這個 repo 的資訊。**
///
/// 不做多主機清單，也不讓 host / username / herdr 路徑變成可編輯 ——
/// 那三個是建置期由 `Config/Local.xcconfig` 決定的（見 `AppConfiguration`），
/// 做成可編輯只會讓人以為改了就生效，實際上寫不回 xcconfig。
struct SettingsView: View {
    /// 換 SSH 金鑰。**呼叫端必須先放掉目前的 transport**，否則畫面切不過去
    /// （見 `RootScreen` 的說明）。
    let onChangeKey: () -> Void
    @Environment(\.dismiss) private var dismiss

    private let hostKeyStore = HostKeyStore()
    @State private var pinnedFingerprint: String?
    @State private var confirmingForget = false

    /// 這個 repo 的位置。
    ///
    /// 寫成 Swift 常數而不是放進 xcconfig：xcconfig 把 `//` 當成註解起頭，
    /// `https://` 會被截掉。而且它不是每個人不同的祕密，fork 的人改這一行就好。
    private static let repositoryURL = URL(string: "https://github.com/leescot/herdr-remote-ios")!

    var body: some View {
        NavigationStack {
            Form {
                connectionSection
                keySection
                aboutSection
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task { pinnedFingerprint = hostKeyStore.fingerprint(for: AppConfiguration.host) }
        }
    }

    // MARK: - 連線

    /// 唯讀。用途是除錯「我現在到底連到哪一台、用哪個帳號」—— 有多個 build
    /// 的時候特別有用。
    ///
    /// 這三個值不是機密（它們本來就在裝置的 Info.plist 裡），但**截圖會洩漏
    /// 你 tailnet 上的哪一台機器**，拿去開 issue 前記得遮掉。
    private var connectionSection: some View {
        Section("連線") {
            LabeledContent("主機", value: AppConfiguration.host)
            LabeledContent("使用者", value: AppConfiguration.username)
            LabeledContent("herdr 路徑", value: AppConfiguration.herdrBinaryPath)
        }
        .textSelection(.enabled)
    }

    // MARK: - 金鑰與 host key

    private var keySection: some View {
        Section {
            Button("更換 SSH 金鑰") {
                dismiss()
                onChangeKey()
            }

            if let pinnedFingerprint {
                LabeledContent("已釘選的 host key", value: Self.abbreviated(pinnedFingerprint))
                    .font(.footnote)
                Button("忘掉這台主機的 host key", role: .destructive) {
                    confirmingForget = true
                }
            } else {
                Text("尚未釘選 host key（還沒成功連線過）")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("安全性")
        } footer: {
            Text("更換金鑰會先中斷目前的連線。舊金鑰只有在新的存檔成功之後才會被取代。")
        }
        .confirmationDialog(
            "忘掉這台主機的 host key？",
            isPresented: $confirmingForget,
            titleVisibility: .visible
        ) {
            Button("忘掉", role: .destructive) {
                hostKeyStore.clear(host: AppConfiguration.host)
                pinnedFingerprint = nil
            }
            Button("取消", role: .cancel) {}
        } message: {
            // 對話框要講的是**後果**，不是「確定嗎」。使用者按下去之前應該知道
            // 自己放棄了什麼。
            Text("""
                下次連線時，app 會無條件信任當時回應的那台主機並重新記住它的 \
                host key。如果那個當下有人在中間，等於你主動接受了他。

                只有在你確定那台 Mac 真的重灌過、或 sshd 換過金鑰時才這麼做。

                這不會刪掉你的 SSH 私鑰。
                """)
        }
    }

    /// 指紋只顯示頭尾，夠使用者辨認、又不會在截圖裡佔一整行。
    private static func abbreviated(_ fingerprint: String) -> String {
        guard fingerprint.count > 20 else { return fingerprint }
        return fingerprint.prefix(12) + "…" + fingerprint.suffix(6)
    }

    // MARK: - 關於

    private var aboutSection: some View {
        Section("關於") {
            LabeledContent("版本", value: Self.versionString)
            LabeledContent("需要 herdr", value: "0.8 以上（protocol 19）")
            Link("原始碼（GitHub）", destination: Self.repositoryURL)
            LabeledContent("授權", value: "MIT")
            Text("個人實驗性質的 MVP，未經安全稽核。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// 從 `Bundle` 讀，不要寫死 —— 寫死的版本號一定會跟 Info.plist 脫節。
    private static var versionString: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        switch (short, build) {
        case let (version?, build?): return "\(version) (\(build))"
        case let (version?, nil): return version
        default: return "未知"
        }
    }
}
