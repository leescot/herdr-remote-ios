import Foundation

enum AppConfiguration {
    /// 連線設定來自 `Config/Base.xcconfig`（它再 `#include?` 你自己的
    /// `Config/Local.xcconfig`），由建置時注入 `Info.plist`，在這裡讀出來。
    ///
    /// 這樣安排的理由：**這三個值每個人都不一樣**（主機名稱、帳號、herdr 的
    /// 安裝路徑），寫死在原始碼裡等於每個使用者都得改 code，而且改完就會出現
    /// 在 `git status` 裡，很容易不小心 commit 進去。放 xcconfig 之後
    /// 設定與程式碼分離，`Local.xcconfig` 又被 `.gitignore` 擋掉。
    ///
    /// **`fatalError` 只在「Info.plist 根本沒有這個鍵」時發生** —— 那代表
    /// 建置設定壞掉了（例如有人把 `INFOPLIST_FILE` 拿掉），不是使用者沒設定。
    ///
    /// 剛 clone、還沒建立 `Config/Local.xcconfig` 的人**不會**撞到這裡：
    /// `Config/Base.xcconfig` 給了 `herdr-host.example.ts.net` 這種假值，
    /// 所以編得起來、測試跑得動，只是連線會逾時。這是刻意的 ——
    /// 讓「只想跑測試」的人不必先去申請 SSH 帳號。
    private static func requiredSetting(_ key: String) -> String {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.trimmingCharacters(in: .whitespaces).isEmpty else {
            fatalError("""
                Info.plist 少了 \(key)。

                請確認你已經建立 Config/Local.xcconfig 並填入自己的設定：
                    cp Config/Local.example.xcconfig Config/Local.xcconfig
                改完之後重新產生專案：
                    xcodegen generate
                """)
        }
        return value
    }

    /// 跑著 herdr 的那台 Mac。用 Tailscale 的話建議填 MagicDNS 名稱而不是
    /// 固定 IP：節點重新加入 tailnet 導致 IP 變動時，名稱不受影響。
    static let host = requiredSetting("HerdrHost")
    static let port = Int(requiredSetting("HerdrPort")) ?? 22
    static let username = requiredSetting("HerdrUsername")

    /// herdr 執行檔在遠端那台 Mac 上的絕對路徑。見 `RemoteCommand` 的說明。
    static let herdrBinaryPath = requiredSetting("HerdrBinaryPath")

    private static let hostKeyStore = HostKeyStore()

    /// Q4（審查回合，Important）：`credentials()` 是唯一觸發 Face ID 的入口，
    /// 而它同時被兩條路徑各自呼叫：`HerdrRemoteApp`（app 啟動／背景逾時後
    /// 自動重連，見該檔案 Q1 的說明）與 `TerminalScreenLoader.reconnectChannel`
    /// （單一 pane 的 channel 斷線重連，Task 13 讓每次重連都建全新
    /// `SSHTransport`）。ReconnectPolicy 的重試節奏是 1/2/4 秒——網路抖一下，
    /// 使用者會在幾秒內連續撞見這個函式最多 3 次，若每次都重新觸發 Face ID，
    /// 就是使用者實際回報的「重連連彈三次 Face ID」。快取集中放在這裡（唯一
    /// 的呼叫入口），兩條呼叫路徑不需要各自複製一份快取邏輯，也不會漏接任何
    /// 一邊。
    private static let credentialsCache = CredentialsCache()

    /// 先過 Face ID（或裝置密碼備援），再從 Keychain 取私鑰——除非快取還在
    /// 有效期內，那就直接沿用，不重新觸發 Face ID（見 `credentialsCache` 的
    /// 說明與 `CredentialsCache` 的取捨討論）。
    ///
    /// 這裡才是「私鑰真的接上 Keychain」的地方（Task 8 佔位的空字串已經拿掉）：
    /// 若 Keychain 裡沒有任何項目（`KeychainStore.loadPrivateKey()` 丟出
    /// `.notFound`），這個函式會直接把那個錯誤往外丟——目前沒有任何匯入金鑰的
    /// UI，見 task-12-report.md「G. 首次啟動流程」一節，這是刻意留下來如實
    /// 回報的落差，不是這個 task 要補的功能。
    static func credentials() async throws -> SSHCredentials {
        if let cached = await credentialsCache.cached() {
            return cached
        }
        try await BiometricGate.authenticate()
        let fresh = SSHCredentials(
            host: host, port: port, username: username,
            privateKeyOpenSSH: try KeychainStore.loadPrivateKey()
        )
        await credentialsCache.store(fresh)
        return fresh
    }

    /// Q4：金鑰匯入成功後（`KeyImportView.onImported`）必須呼叫這個——快取
    /// 裡若還留著舊金鑰的憑證，下一次 `credentials()` 會沿用舊金鑰，而不是
    /// 剛存進 Keychain 的新內容。
    static func invalidateCredentialsCache() async {
        await credentialsCache.clear()
    }

    /// host key 驗證（TOFU 釘選）：接上真正的 `HostKeyStore`。
    /// `.trustedFirstUse` 與 `.matches` 放行；`.mismatch` 一律擋下——不管是
    /// 使用者手滑還是真的中間人攻擊，這個函式本身沒有能力分辨，所以唯一安全
    /// 的動作是拒絕連線。
    ///
    /// **連線當下刻意不問使用者要不要接受新指紋**：那個時機點他也沒有判斷
    /// 依據，跳出來問只會訓練他按「接受」。要重新信任必須是一個**離開連線
    /// 流程之後、明確的動作** —— 設定頁的「忘掉這台主機的 host key」
    /// （`HostKeyStore.clear`，R66），那裡有講明後果的確認對話框。
    static let validateHostKey: @Sendable (String) -> Bool = makeValidateHostKey(store: hostKeyStore, host: host)

    /// 拆成獨立、可注入 `HostKeyStore`／host 的工廠函式，讓測試能在不共用
    /// `.standard`（會污染真實裝置狀態）的情況下，用隔離的 `UserDefaults`
    /// suite 驗證「mismatch 一定回傳 false」這條路徑——這正是 `SSHTransport`
    /// 的 `HostKeyDelegate` 用來決定要不要 `fail(TransportError.hostKeyRejected)`
    /// 的同一段邏輯（見負向驗證 F.3、`HostKeyValidationWiringTests`）。
    static func makeValidateHostKey(store: HostKeyStore, host: String) -> @Sendable (String) -> Bool {
        { presented in
            switch store.decide(host: host, fingerprint: presented) {
            case .trustedFirstUse, .matches:
                return true
            case .mismatch:
                return false
            }
        }
    }
}

/// Q4（審查回合，Important）：`AppConfiguration.credentials()` 的憑證快取，
/// 讓 5 分鐘內的多次重連沿用同一份已經過 Face ID 解鎖的憑證。
///
/// 實作成 `actor` 而不是普通的可變狀態，是因為呼叫端本身就有兩條互相不知道
/// 對方存在的併發路徑（`HerdrRemoteApp` 的背景逾時自動重連、
/// `TerminalScreenLoader` 的單一 pane 重連），沒有理由假設它們不會在同一個
/// 時間窗內都呼叫到 `credentials()`——用 actor 讓「讀取、必要時觸發 Face ID
/// 再寫入」這整段對每個呼叫者而言都是原子的，不需要額外自己上鎖。
///
/// **記憶體風險的取捨**（Q4 要求明講）：`SSHCredentials` 內含明文 PEM 私鑰
/// 字串，這裡讓它在記憶體多活最多 `grace`（5 分鐘）。這不是引入新的風險
/// 類別——`SSHTransport` 整個連線存活期間本來就持有一份同樣明文的
/// `credentials`（見該檔案 `private let credentials`，交付清單「已知項」#11
/// 已經接受這個既有取捨），這裡只是把同一等級的曝險窗口從「連線存活期間」
/// 延伸到「連線存活期間 + 至多 5 分鐘」。快取只存在進程記憶體，從不落地寫入
/// 磁碟／UserDefaults／Keychain，app 行程結束就跟著消失，不會延續到下一次
/// 啟動；`clear()`（透過 `invalidateCredentialsCache()`）在金鑰重新匯入時
/// 會主動清掉，不會讓舊金鑰的快取憑證比它在 Keychain 裡的存在時間活得更久。
private actor CredentialsCache {
    private var value: SSHCredentials?
    private var cachedAt: Date?

    /// 5 分鐘：刻意跟 `RootView.backgroundGrace` 用同一個數字——使用者背景
    /// 超過 5 分鐘才會觸發 `HerdrRemoteApp` 的自動重連，這正是快取「還算數」
    /// 最後可能被用到的時間點，讓「背景多久之內回來不用重刷臉」這件事對
    /// 使用者跟程式碼是同一個數字。
    private static let grace: TimeInterval = 300

    func cached() -> SSHCredentials? {
        guard let value, let cachedAt, Date().timeIntervalSince(cachedAt) < Self.grace else {
            return nil
        }
        return value
    }

    func store(_ credentials: SSHCredentials) {
        value = credentials
        cachedAt = Date()
    }

    func clear() {
        value = nil
        cachedAt = nil
    }
}
