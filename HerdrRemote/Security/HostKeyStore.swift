import Foundation

enum HostKeyDecision: Equatable {
    case trustedFirstUse
    case matches
    case mismatch(stored: String)
}

/// Trust On First Use：第一次看到的 host key 記下來，之後變更一律擋下並警告。
///
/// 安全要求（控制器補充要求 C）：不符時絕不覆寫已存的指紋——覆寫等於自動接受
/// 中間人攻擊者換上的新 host key。`decide(host:fingerprint:)` 對 `.mismatch`
/// 分支完全不寫入 `defaults`，只有 `.trustedFirstUse`（第一次看到）才會寫入。
// `UserDefaults` 沒有在目前這個 SDK 版本被標記 `Sendable`，但 Apple 文件明講它
// 是執行緒安全的（內部自行同步），所以用 `@unchecked Sendable` 如實反映這件事，
// 而不是繞開檢查——`AppConfiguration.validateHostKey` 需要把一個 `HostKeyStore`
// 存進 `static let` 讓 `@Sendable` closure 捕捉，沒有這個標記就無法通過 Swift 6
// 嚴格併發檢查。
struct HostKeyStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private static let prefix = "hostkey."

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// 目前記住的指紋（沒有就是 `nil`）。設定頁用它顯示「你現在釘的是哪一把」。
    func fingerprint(for host: String) -> String? {
        defaults.string(forKey: Self.prefix + host)
    }

    /// 忘掉某台主機的指紋，讓下次連線重新走一次 TOFU。
    ///
    /// **這是唯一能讓 TOFU 重來的入口，而且刻意做成顯式 API。**
    /// `decide()` 在 mismatch 時絕不覆寫（那會等於自動接受中間人），所以主機
    /// 真的重灌過、sshd 換了金鑰的時候，使用者需要一條路把舊指紋丟掉 ——
    /// 在這之前那條路是「刪掉整個 app 重裝」，那更粗暴，還會連 Keychain 裡的
    /// 私鑰一起弄丟。
    ///
    /// 呼叫端有責任讓使用者知道後果：**下次連線會無條件信任當時回應的那台主機**。
    func clear(host: String) {
        defaults.removeObject(forKey: Self.prefix + host)
    }

    func decide(host: String, fingerprint: String) -> HostKeyDecision {
        let key = Self.prefix + host
        guard let stored = defaults.string(forKey: key) else {
            defaults.set(fingerprint, forKey: key)
            return .trustedFirstUse
        }
        // 不相符時絕不覆寫 —— 覆寫等於自動接受中間人。
        return stored == fingerprint ? .matches : .mismatch(stored: stored)
    }
}
