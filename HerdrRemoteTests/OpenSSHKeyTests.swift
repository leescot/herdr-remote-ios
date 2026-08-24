import XCTest
import Crypto
@testable import HerdrRemote

final class OpenSSHKeyTests: XCTestCase {
    /// 由已知 32-byte seed 產生的未加密 ed25519 OpenSSH 私鑰。
    /// 產生方式見 `OpenSSHKeyFixture`（測試 target 內程式化組出，不依賴外部檔案）。
    private let seed = Data(repeating: 0x42, count: 32)

    private func makeKeyText() -> String {
        OpenSSHKeyFixture.unencryptedEd25519(seed: seed, comment: "test@herdr")
    }

    func testParsesUnencryptedEd25519() throws {
        let key = try OpenSSHKey.parseEd25519(makeKeyText())
        XCTAssertEqual(key.rawRepresentation, seed)
    }

    func testToleratesSurroundingWhitespaceAndCRLF() throws {
        let text = "\n  " + makeKeyText().replacingOccurrences(of: "\n", with: "\r\n") + "  \n"
        XCTAssertEqual(try OpenSSHKey.parseEd25519(text).rawRepresentation, seed)
    }

    func testRejectsNonOpenSSHFormat() {
        XCTAssertThrowsError(try OpenSSHKey.parseEd25519("-----BEGIN RSA PRIVATE KEY-----\nAAAA\n-----END RSA PRIVATE KEY-----")) {
            XCTAssertEqual($0 as? OpenSSHKeyError, .notOpenSSHFormat)
        }
    }

    func testRejectsEncryptedKeyWithActionableError() {
        let text = OpenSSHKeyFixture.encryptedEd25519()
        XCTAssertThrowsError(try OpenSSHKey.parseEd25519(text)) {
            XCTAssertEqual($0 as? OpenSSHKeyError, .encrypted)
        }
    }

    func testRejectsUnsupportedAlgorithm() {
        let text = OpenSSHKeyFixture.unsupportedAlgorithm(name: "ssh-rsa")
        XCTAssertThrowsError(try OpenSSHKey.parseEd25519(text)) {
            XCTAssertEqual($0 as? OpenSSHKeyError, .unsupportedAlgorithm("ssh-rsa"))
        }
    }

    func testRejectsTruncatedPayload() {
        var text = makeKeyText()
        // 砍掉 base64 主體的後半，模擬截斷
        let lines = text.split(separator: "\n").map(String.init)
        let body = lines[1..<(lines.count - 1)].joined()
        let truncated = String(body.prefix(body.count / 2))
        text = "-----BEGIN OPENSSH PRIVATE KEY-----\n\(truncated)\n-----END OPENSSH PRIVATE KEY-----"
        XCTAssertThrowsError(try OpenSSHKey.parseEd25519(text)) {
            guard case .malformed = ($0 as? OpenSSHKeyError) else {
                return XCTFail("截斷的金鑰應回報 malformed，實際為 \($0)")
            }
        }
    }

    func testRejectsMismatchedCheckInts() {
        let text = OpenSSHKeyFixture.mismatchedCheckInts(seed: seed)
        XCTAssertThrowsError(try OpenSSHKey.parseEd25519(text)) {
            guard case .malformed = ($0 as? OpenSSHKeyError) else {
                return XCTFail("checkint 不符應回報 malformed，實際為 \($0)")
            }
        }
    }

    // MARK: - 鎖定個別判斷式的隔離測試
    //
    // 負向驗證發現：`guard cipherName == "none", kdfName == "none" else { throw .encrypted }`
    // 這種寫法下，`testRejectsEncryptedKeyWithActionableError` 用的 fixture 兩個欄位
    // 同時是加密狀態，所以單獨刪掉任一個子判斷式都不會讓那個測試變紅
    // （另一個子判斷式會頂上）。這兩個測試各自只讓一個欄位帶有加密訊號，
    // 用來確保兩個子判斷式都真的各自被測到、不是被彼此遮住。

    func testRejectsWhenOnlyCipherNameIndicatesEncryption() {
        let text = OpenSSHKeyFixture.cipherNameAloneIndicatesEncryption()
        XCTAssertThrowsError(try OpenSSHKey.parseEd25519(text)) {
            XCTAssertEqual($0 as? OpenSSHKeyError, .encrypted)
        }
    }

    func testRejectsWhenOnlyKdfNameIndicatesEncryption() {
        let text = OpenSSHKeyFixture.kdfNameAloneIndicatesEncryption()
        XCTAssertThrowsError(try OpenSSHKey.parseEd25519(text)) {
            XCTAssertEqual($0 as? OpenSSHKeyError, .encrypted)
        }
    }

    // MARK: - S1：public key 與 private key 交叉檢查

    /// 金鑰檔被竄改成「private section 的 pub 是 A 的公鑰、priv 是 B 的 seed」時，
    /// 必須被拒絕——否則會載入 B 卻對主機出示 A 的身分。
    func testRejectsMismatchedPublicKey() {
        let actualSeed = Data(repeating: 0x11, count: 32)
        let declaredSeedForPub = Data(repeating: 0x77, count: 32)
        let text = OpenSSHKeyFixture.mismatchedPublicKey(actualSeed: actualSeed, declaredSeedForPub: declaredSeedForPub)
        XCTAssertThrowsError(try OpenSSHKey.parseEd25519(text)) {
            guard case .malformed = ($0 as? OpenSSHKeyError) else {
                return XCTFail("公私鑰不符應回報 malformed，實際為 \($0)")
            }
        }
    }

    // MARK: - S2：kdf=none 時 kdfoptions 必須為空

    func testRejectsNonEmptyKdfOptionsWhenUnencrypted() {
        let text = OpenSSHKeyFixture.nonEmptyKdfOptionsWithUnencryptedKdf(seed: seed)
        XCTAssertThrowsError(try OpenSSHKey.parseEd25519(text)) {
            guard case .malformed = ($0 as? OpenSSHKeyError) else {
                return XCTFail("kdf=none 但 kdfoptions 非空應回報 malformed，實際為 \($0)")
            }
        }
    }

    // MARK: - S3：errorDescription 可操作、不洩漏內容

    func testErrorDescriptionsAreNonEmpty() {
        let errors: [OpenSSHKeyError] = [
            .notOpenSSHFormat,
            .encrypted,
            .unsupportedAlgorithm("ssh-rsa"),
            .malformed("內部診斷用字串，不應出現在 errorDescription"),
        ]
        for error in errors {
            let description = error.errorDescription
            XCTAssertNotNil(description, "\(error) 應提供 errorDescription")
            XCTAssertFalse(description?.isEmpty ?? true, "\(error) 的 errorDescription 不應為空字串")
        }
    }

    /// 措辭要小心：只能建議對「複本」操作，不能鼓勵使用者永久拿掉原始金鑰的 passphrase。
    func testEncryptedErrorDescriptionGuidesToDisposableCopyNotOriginalKey() throws {
        let description = try XCTUnwrap(OpenSSHKeyError.encrypted.errorDescription)
        XCTAssertTrue(description.contains("複本"), "應引導使用者對複本操作，而不是原始金鑰")
        XCTAssertTrue(description.contains("ssh-keygen"))
        XCTAssertTrue(description.contains("刪除"), "應提醒操作完後把複本刪除")
    }

    func testUnsupportedAlgorithmErrorDescriptionNamesAlgorithmAndFix() throws {
        let description = try XCTUnwrap(OpenSSHKeyError.unsupportedAlgorithm("ssh-rsa").errorDescription)
        XCTAssertTrue(description.contains("ssh-rsa"), "應告知使用者目前這把金鑰的演算法")
        XCTAssertTrue(description.contains("ed25519"), "應告知使用者本 app 支援的演算法")
    }

    /// `.malformed` 的內部原因字串（可能包含欄位標籤等實作細節）絕不能原樣出現在
    /// 對外的 errorDescription——即使那個內部字串本身刻意塞進看起來像敏感內容的文字。
    func testMalformedErrorDescriptionNeverLeaksInternalReason() throws {
        let sensitiveLookingReason = "checkint=0x11112222 offset=48 seed-prefix=42424242"
        let description = try XCTUnwrap(OpenSSHKeyError.malformed(sensitiveLookingReason).errorDescription)
        XCTAssertFalse(description.contains(sensitiveLookingReason))
        XCTAssertFalse(description.contains("0x11112222"))
        XCTAssertFalse(description.contains("42424242"))
    }

    // MARK: - 惡意/損毀輸入的額外防護測試
    //
    // brief 只涵蓋了正常解析、空白容忍、非 OpenSSH 格式、加密金鑰、不支援演算法、
    // 截斷、checkint 不符。以下補測我方自己判斷需要額外防護的四種輸入：
    // 宣告長度超大、number of keys 異常、巢狀長度與外層不一致、合法 base64 但
    // 內容是隨機位元組。全部應在極短時間內丟出 OpenSSHKeyError，絕不可 crash
    // 或吃光記憶體。

    /// 宣告的長度欄位超大（4GB 等級）時，Reader 必須先做邊界檢查、不能依宣告
    /// 長度預先配置記憶體，否則要嘛 crash 要嘛吃光記憶體讓 app 開不起來。
    func testRejectsHugeDeclaredLengthWithoutAllocating() {
        let text = OpenSSHKeyFixture.hugeDeclaredPublicKeyLength()
        XCTAssertThrowsError(try OpenSSHKey.parseEd25519(text)) {
            guard case .malformed = ($0 as? OpenSSHKeyError) else {
                return XCTFail("超大宣告長度應回報 malformed，實際為 \($0)")
            }
        }
    }

    /// number of keys 宣告為 0。
    func testRejectsZeroKeyCount() {
        let text = OpenSSHKeyFixture.keyCount(0)
        XCTAssertThrowsError(try OpenSSHKey.parseEd25519(text)) {
            guard case .malformed = ($0 as? OpenSSHKeyError) else {
                return XCTFail("keyCount=0 應回報 malformed，實際為 \($0)")
            }
        }
    }

    /// number of keys 宣告為極大值（0xFFFFFFFF）。
    func testRejectsHugeKeyCount() {
        let text = OpenSSHKeyFixture.keyCount(0xFFFF_FFFF)
        XCTAssertThrowsError(try OpenSSHKey.parseEd25519(text)) {
            guard case .malformed = ($0 as? OpenSSHKeyError) else {
                return XCTFail("keyCount 極大值應回報 malformed，實際為 \($0)")
            }
        }
    }

    /// private section 宣告的長度遠超過實際剩餘資料（巢狀長度與外層不一致）。
    func testRejectsPrivateSectionLengthExceedingRemainingData() {
        let text = OpenSSHKeyFixture.privateSectionLengthExceedsData(seed: seed)
        XCTAssertThrowsError(try OpenSSHKey.parseEd25519(text)) {
            guard case .malformed = ($0 as? OpenSSHKeyError) else {
                return XCTFail("private section 長度超過剩餘資料應回報 malformed，實際為 \($0)")
            }
        }
    }

    /// base64 內容合法但解出來是隨機位元組——模糊測試，涵蓋多種長度。
    /// 目標只有一個：絕不 crash、絕不吃到非 OpenSSHKeyError 的例外型別。
    /// 若極端罕見地「解析成功」，回傳的必須仍是型別正確的 32-byte 金鑰
    /// （不會是半解析出的垃圾值）。
    func testRandomGarbageNeverCrashesOrReturnsMalformedKey() {
        var rng = SeededGenerator(seed: 0xC0FF_EE42)
        for length in stride(from: 0, through: 512, by: 23) {
            let bytes = (0..<length).map { _ in UInt8.random(in: 0...255, using: &rng) }
            let text = OpenSSHKeyFixture.wrapRawBase64(Data(bytes))
            do {
                let key = try OpenSSHKey.parseEd25519(text)
                XCTAssertEqual(key.rawRepresentation.count, 32, "隨機輸入若意外「解析成功」，仍必須是型別正確的 32-byte 金鑰")
            } catch is OpenSSHKeyError {
                // 預期路徑：任意垃圾輸入都應被明確拒絕。
            } catch {
                XCTFail("隨機輸入丟出非預期的例外型別: \(error)")
            }
        }
    }
}

/// 簡單、確定性的 PRNG，只用來讓模糊測試可重現（每次跑出同一組「隨機」輸入）。
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
        // xorshift64*
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        return state &* 0x2545_F491_4F6C_DD1D
    }
}
