import Foundation

/// app 根層級「現在該顯示哪一頁」的判斷。
///
/// 抽成純函式而不是留在 `HerdrRemoteApp` 的 `if / else if` 鏈裡，是因為那條鏈
/// 的**優先順序本身是個容易踩到的陷阱**：`transport` 排在 `needsKeyImport`
/// 前面，所以在連線正常的狀態下把 `needsKeyImport` 設成 `true`，畫面**不會**
/// 切到匯入頁。換金鑰的流程因此必須先把 `transport` 放掉。
///
/// 這件事光看程式碼很難注意到，改壞了也不會有任何編譯錯誤 —— 所以把它變成
/// 一個測得到的函式（見 `RootScreenTests`）。
enum RootScreen: Equatable {
    /// 正常的 agent 列表。
    case session
    /// 貼上 SSH 私鑰的畫面。
    case keyImport
    /// 連線失敗，帶錯誤訊息與兩條復原路徑。
    case setupError(String)
    /// 過渡狀態（正在過 Face ID、正在連線）。
    case connecting

    /// - Parameters:
    ///   - hasTransport: 目前有沒有一條**已連上**的 SSH 連線。
    ///   - needsKeyImport: 是否要求使用者貼上金鑰（首次啟動，或使用者主動換鑰）。
    ///   - setupError: 連線失敗的訊息。
    static func decide(hasTransport: Bool,
                       needsKeyImport: Bool,
                       setupError: String?) -> RootScreen {
        // 順序即優先權，改動前先讀上面的型別註解。
        if hasTransport { return .session }
        if needsKeyImport { return .keyImport }
        if let setupError { return .setupError(setupError) }
        return .connecting
    }
}
