import SwiftUI
import XCTest
@testable import HerdrRemote

/// 環境限制與 KeychainStoreTests 相同（見該檔案開頭註解）：`save()` 成功路徑
/// 會真的寫 Keychain，若建置未簽章（`CODE_SIGNING_ALLOWED=NO`）會拿到
/// `errSecMissingEntitlement`，這裡用同樣的 `XCTSkip` 策略如實回報，而不是
/// 讓整個 test target 變紅。驗證/狀態層的測試完全不碰 Keychain，不受這個
/// 限制影響。
@MainActor
final class KeyImportModelTests: XCTestCase {
    /// Q8（審查回合）：跟 `KeychainStoreTests` 同樣的理由——這裡也有一個測試
    /// （`testSaveSucceedsAndClearsPastedForValidKey`）真的呼叫
    /// `KeyImportModel.save()` 寫進 Keychain，setUp/tearDown 也會刪除。絕對
    /// 不能沿用 production 的 `KeychainStore.defaultService`，否則真機上跑
    /// 這個測試會覆寫、刪除使用者已經匯入的私鑰。
    private let testService = "HerdrRemoteTests.keychain"

    override func setUp() {
        super.setUp()
        try? KeychainStore.deletePrivateKey(service: testService)
    }

    override func tearDown() {
        try? KeychainStore.deletePrivateKey(service: testService)
        super.tearDown()
    }

    private func validKeyText(seed: UInt8 = 0x42) -> String {
        OpenSSHKeyFixture.unencryptedEd25519(
            seed: Data(repeating: seed, count: 32), comment: "import-test@herdr"
        )
    }

    // MARK: - 基本狀態轉換

    func testEmptyInputIsEmpty() {
        let model = KeyImportModel()
        model.pasted = ""
        model.validate()
        XCTAssertEqual(model.status, .empty)
        XCTAssertFalse(model.canSave)
    }

    func testWhitespaceOnlyInputIsEmpty() {
        let model = KeyImportModel()
        model.pasted = "\n  \t\n"
        model.validate()
        XCTAssertEqual(model.status, .empty)
    }

    func testValidUnencryptedKeyIsValid() {
        let model = KeyImportModel()
        model.pasted = validKeyText()
        model.validate()
        XCTAssertEqual(model.status, .valid(comment: nil))
        XCTAssertTrue(model.canSave)
    }

    func testEncryptedKeyIsInvalidWithDisposableCopyGuidance() throws {
        let model = KeyImportModel()
        model.pasted = OpenSSHKeyFixture.encryptedEd25519()
        model.validate()
        guard case .invalid(let message) = model.status else {
            return XCTFail("加密金鑰應該是 .invalid，實際為 \(model.status)")
        }
        XCTAssertTrue(message.contains("複本"), "應引導使用者對複本操作，而不是原始金鑰")
        XCTAssertFalse(model.canSave)
    }

    func testUnsupportedAlgorithmIsInvalidAndExplainsEd25519Only() throws {
        let model = KeyImportModel()
        model.pasted = OpenSSHKeyFixture.unsupportedAlgorithm(name: "ssh-rsa")
        model.validate()
        guard case .invalid(let message) = model.status else {
            return XCTFail("不支援的演算法應該是 .invalid，實際為 \(model.status)")
        }
        XCTAssertTrue(message.contains("ed25519"))
        XCTAssertFalse(model.canSave)
    }

    func testTruncatedGarbageIsInvalid() throws {
        let model = KeyImportModel()
        model.pasted = "-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----"
        model.validate()
        guard case .invalid = model.status else {
            return XCTFail("截斷/亂碼應該是 .invalid，實際為 \(model.status)")
        }
    }

    // MARK: - E.3：貼公鑰（.pub）是很容易犯的錯，訊息要能明確指出

    func testPastingPublicKeyIsRejectedWithSpecificGuidance() throws {
        let model = KeyImportModel()
        model.pasted = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBogusBogusBogus user@mac"
        model.validate()
        guard case .invalid(let message) = model.status else {
            return XCTFail("貼公鑰應該是 .invalid，實際為 \(model.status)")
        }
        XCTAssertTrue(message.contains("公鑰"), "訊息應該明確指出這是公鑰內容")
    }

    // MARK: - E.2：超長貼上內容需要上限

    func testOverlongPastedContentIsRejected() throws {
        let model = KeyImportModel()
        model.pasted = String(repeating: "A", count: KeyImportModel.maxPastedLength + 1)
        model.validate()
        guard case .invalid(let message) = model.status else {
            return XCTFail("超長內容應該是 .invalid，實際為 \(model.status)")
        }
        XCTAssertFalse(message.isEmpty)
    }

    // MARK: - 安全要求 A：status 絕不能包含貼上的內容片段

    func testInvalidStatusNeverContainsPastedContent() {
        let canary = "CANARY-\(UUID().uuidString)"
        let samples: [String] = [
            "\(canary) 不是金鑰",
            "-----BEGIN OPENSSH PRIVATE KEY-----\n\(canary)\n-----END OPENSSH PRIVATE KEY-----",
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI\(canary) comment",
            String(repeating: "A", count: KeyImportModel.maxPastedLength + 1) + canary,
        ]
        let model = KeyImportModel()
        for sample in samples {
            model.pasted = sample
            model.validate()
            guard case .invalid(let message) = model.status else { continue }
            XCTAssertFalse(
                message.contains(canary),
                "status 訊息不可包含任何貼上內容的片段，實際訊息: \(message)"
            )
        }
    }

    // MARK: - 存入成功後清空 pasted（控制器補充要求 A）

    func testSaveSucceedsAndClearsPastedForValidKey() throws {
        let model = KeyImportModel(keychainService: testService)
        model.pasted = validKeyText()
        model.validate()
        XCTAssertTrue(model.canSave)

        do {
            try model.save()
        } catch KeychainError.status(let status) where status == errSecMissingEntitlement {
            throw XCTSkip(
                "這個建置未簽章（CODE_SIGNING_ALLOWED=NO），沒有 keychain entitlement，"
                + "拿掉它、用預設簽章執行這個測試檔可以驗證真正的存入行為。"
            )
        }

        XCTAssertEqual(model.pasted, "", "存入成功後 pasted 必須被清空，不讓私鑰留在 view state 裡")
        XCTAssertEqual(model.status, .empty)
    }

    // MARK: - 負向驗證 1：save() 的守衛拿掉後這個測試必須變紅

    func testSaveRequiresValidatedStatus() {
        let model = KeyImportModel()
        model.pasted = "不是有效的金鑰內容"
        model.validate()
        XCTAssertFalse(model.canSave)
        XCTAssertThrowsError(try model.save()) { error in
            XCTAssertEqual(error as? ImportError, .notValidated)
        }
    }

    // MARK: - P1（Task 14 審查追加）：進背景時是否遮蔽貼上的私鑰內容

    /// `.active` 是唯一不遮蔽的狀態——使用者正在畫面前面看得到、打得到字。
    func testPrivacyMaskHidesNothingWhileActive() {
        XCTAssertFalse(KeyImportPrivacyMask.shouldMask(for: .active))
    }

    /// `.inactive` 是 app 即將進背景、系統準備對畫面拍多工切換器快照的
    /// 中介狀態——這裡沒遮到，快照上就會是私鑰明文，等到 `.background`
    /// 才反應已經太晚。
    func testPrivacyMaskHidesContentWhenInactive() {
        XCTAssertTrue(KeyImportPrivacyMask.shouldMask(for: .inactive))
    }

    func testPrivacyMaskHidesContentWhenBackground() {
        XCTAssertTrue(KeyImportPrivacyMask.shouldMask(for: .background))
    }
}
