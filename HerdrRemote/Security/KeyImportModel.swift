import Foundation

/// 金鑰匯入畫面的驗證/儲存狀態。
///
/// 控制器補充要求 A：任何一個 case 都不能包含使用者貼上的金鑰內容片段——
/// 只描述問題的種類（空、公鑰、加密、不支援的演算法、格式錯誤…），
/// 這樣即使這個狀態被畫面顯示、或未來意外被記到 crash log，都不會外洩私鑰。
enum ImportStatus: Equatable {
    case empty
    case invalid(String)
    case valid(comment: String?)
}

enum ImportError: Error, Equatable {
    /// `save()` 在 `status` 還不是 `.valid` 時被呼叫——防止把未驗證、甚至
    /// 格式錯誤的內容直接寫進 Keychain。
    case notValidated
}

/// 金鑰匯入畫面的純邏輯層，完全不碰 SwiftUI，方便完整測試覆蓋。
///
/// 使用情境：使用者在 Mac 上把 `~/.ssh/<金鑰檔案>` 的內容複製起來，貼進
/// 手機上的多行輸入框。這裡只做「貼上 → 驗證 → 存入 Keychain」，不做檔案
/// 選取器（沙盒與檔案協調的成本遠高於單純貼上）。
@MainActor
final class KeyImportModel: ObservableObject {
    @Published var pasted: String = ""
    @Published private(set) var status: ImportStatus = .empty

    /// 貼上內容的長度上限——純粹是效能與 UI 反應考量（例如使用者誤貼整個
    /// `~/.ssh` 目錄的內容），不是安全防線。真正的安全邊界在
    /// `OpenSSHKey.Reader`：所有欄位長度都先做邊界檢查才讀取，即使宣告
    /// 長度是 4GB 等級的不可能值也不會預先配置記憶體（Task 7 已驗證）。
    /// ed25519 私鑰本身只有幾百 bytes，64 KB 已遠超正常情境。
    static let maxPastedLength = 64 * 1024

    /// 常見的公鑰格式開頭。使用者誤貼 `.pub` 檔案內容是很容易犯的錯，值得
    /// 比通用的「不是 OpenSSH 格式」訊息更明確地指出來。
    private static let publicKeyPrefixes = [
        "ssh-ed25519 ", "ssh-rsa ", "ssh-dss ", "ecdsa-sha2-",
    ]

    /// Q8：預設沿用 production 的 Keychain service，行為不變。測試
    /// （`KeyImportModelTests.testSaveSucceedsAndClearsPastedForValidKey`，
    /// 唯一真的呼叫 `save()` 寫入 Keychain 的測試）改注入獨立的 service，
    /// 避免在真機上覆寫使用者已經匯入的私鑰——見 `KeychainStore.deletePrivateKey(service:)`
    /// 的註解。
    private let keychainService: String

    init(keychainService: String = KeychainStore.defaultService) {
        self.keychainService = keychainService
    }

    var canSave: Bool {
        if case .valid = status { return true }
        return false
    }

    /// 重新計算 `status`。呼叫端（`KeyImportView`）在 `pasted` 每次變動時
    /// 呼叫一次；測試也直接呼叫這個方法，不依賴任何自動觸發機制。
    func validate() {
        let trimmed = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            status = .empty
            return
        }
        guard pasted.utf8.count <= Self.maxPastedLength else {
            status = .invalid(
                "貼上的內容過長，請確認只貼上單一把私鑰的內容（不是整個 ~/.ssh 目錄）。"
            )
            return
        }
        if Self.publicKeyPrefixes.contains(where: trimmed.hasPrefix) {
            status = .invalid(
                "這看起來是公鑰（.pub 檔）的內容，不是私鑰。"
                    + "請改貼私鑰檔案的內容——通常檔名不含 .pub，"
                    + "且以「-----BEGIN OPENSSH PRIVATE KEY-----」開頭。"
            )
            return
        }
        do {
            // OpenSSHKey.parseEd25519 已容忍前後空白與 CRLF（Task 7
            // testToleratesSurroundingWhitespaceAndCRLF），這裡不重複處理。
            _ = try OpenSSHKey.parseEd25519(pasted)
            // parseEd25519 只回傳 Curve25519.Signing.PrivateKey，OpenSSH
            // 私有區塊裡的 comment 欄位目前沒有被解析出來（見
            // task-14-report.md），所以這裡固定給 nil，而不是自行重新
            // parse 一次二進位內容——重複實作會繞開 Task 7 已審查過的
            // 單一解析路徑，增加出錯面。
            status = .valid(comment: nil)
        } catch let error as OpenSSHKeyError {
            status = .invalid(error.errorDescription ?? "金鑰格式不正確。")
        } catch {
            status = .invalid("金鑰格式不正確。")
        }
    }

    /// 控制器補充要求 A：只有 `status == .valid` 才允許存入——防止把還沒
    /// 驗證過、甚至格式錯誤的內容寫進 Keychain。存入成功後立刻清空
    /// `pasted` 並把 `status` 收回 `.empty`，不讓私鑰內容繼續留在這個
    /// view model 裡。
    func save() throws {
        guard case .valid = status else {
            throw ImportError.notValidated
        }
        try KeychainStore.savePrivateKey(pasted, service: keychainService)
        pasted = ""
        status = .empty
    }
}
