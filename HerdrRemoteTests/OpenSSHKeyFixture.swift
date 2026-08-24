import Foundation
import Crypto

/// 測試用的 OpenSSH 私鑰產生器。所有金鑰內容都在**測試 target 內**用下面的二進位
/// 格式程式化組出來，不依賴、也不寫入任何外部檔案，避免任何真實或看似真實的金鑰
/// 內容留在 repo 裡。
///
/// 格式（"string" 一律是 uint32 big-endian 長度 + 內容）：
/// ```
/// "openssh-key-v1\0"
/// string  ciphername
/// string  kdfname
/// string  kdfoptions
/// uint32  number of keys
/// string  publickey blob
/// string  encrypted section
///   uint32 checkint1
///   uint32 checkint2
///   string keytype
///   string pub
///   string priv            64 bytes：前 32 是 seed，後 32 是 public
///   string comment
///   padding 1,2,3,...
/// ```
enum OpenSSHKeyFixture {
    private static let magic = Data("openssh-key-v1\0".utf8)

    /// 未加密的 ed25519 金鑰，public key 由 seed 算出。
    static func unencryptedEd25519(seed: Data, comment: String) -> String {
        let publicKey = try! Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation
        let blob = buildBlob(
            cipherName: "none",
            kdfName: "none",
            kdfOptions: Data(),
            keyType: "ssh-ed25519",
            publicKeyBytes: publicKey,
            privateKeyBytes: seed + publicKey,
            comment: comment,
            checkInt1: 0x2A2A_2A2A,
            checkInt2: 0x2A2A_2A2A
        )
        return wrap(blob)
    }

    /// 有 passphrase 保護的金鑰（cipher/kdf 不是 "none"）。
    /// parser 應在讀完 ciphername/kdfname 就丟出 .encrypted，不需要再解出正確的
    /// bcrypt 參數或密文，所以這裡的私有區塊內容只是佔位、格式正確即可。
    static func encryptedEd25519() -> String {
        let seed = Data(repeating: 0x24, count: 32)
        let publicKey = try! Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation
        var kdfOptions = Data()
        kdfOptions.append(stringField(Data(repeating: 0x99, count: 16))) // salt（佔位）
        kdfOptions.append(uint32Field(16)) // rounds（佔位）
        let blob = buildBlob(
            cipherName: "aes256-ctr",
            kdfName: "bcrypt",
            kdfOptions: kdfOptions,
            keyType: "ssh-ed25519",
            publicKeyBytes: publicKey,
            privateKeyBytes: seed + publicKey,
            comment: "encrypted@herdr",
            checkInt1: 0x1111_1111,
            checkInt2: 0x1111_1111
        )
        return wrap(blob)
    }

    /// keytype 不是 "ssh-ed25519"（例如 "ssh-rsa"）。
    static func unsupportedAlgorithm(name: String) -> String {
        let fakePublic = Data(repeating: 0x55, count: 32)
        let fakePrivate = Data(repeating: 0x66, count: 64)
        let blob = buildBlob(
            cipherName: "none",
            kdfName: "none",
            kdfOptions: Data(),
            keyType: name,
            publicKeyBytes: fakePublic,
            privateKeyBytes: fakePrivate,
            comment: "unsupported@herdr",
            checkInt1: 0x3333_3333,
            checkInt2: 0x3333_3333
        )
        return wrap(blob)
    }

    /// checkint1 != checkint2 —— 模擬損毀或仍被加密的金鑰。
    static func mismatchedCheckInts(seed: Data) -> String {
        let publicKey = try! Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation
        let blob = buildBlob(
            cipherName: "none",
            kdfName: "none",
            kdfOptions: Data(),
            keyType: "ssh-ed25519",
            publicKeyBytes: publicKey,
            privateKeyBytes: seed + publicKey,
            comment: "mismatch@herdr",
            checkInt1: 0x4444_4444,
            checkInt2: 0x5555_5555
        )
        return wrap(blob)
    }

    /// 只有 cipherName 顯示已加密，kdfName 仍是 "none"。
    ///
    /// 真實的 OpenSSH 檔案裡 cipher 和 kdf 永遠成對出現（"none"/"none" 或
    /// 兩者皆非 "none"），所以這個組合並不對應任何真實金鑰。存在的唯一目的
    /// 是 mutation testing：單獨鎖定 `cipherName == "none"` 這個判斷式，
    /// 不讓 `kdfName == "none"` 的判斷式掩蓋掉它（兩者同時檢查時，任一個被
    /// 誤刪都不會被目前的 `encryptedEd25519()` fixture 抓到）。
    static func cipherNameAloneIndicatesEncryption() -> String {
        encryptedVariant(cipherName: "aes256-ctr", kdfName: "none")
    }

    /// 只有 kdfName 顯示已加密，cipherName 仍是 "none"。與上面同理，純粹是
    /// mutation testing 用的不真實組合。
    static func kdfNameAloneIndicatesEncryption() -> String {
        encryptedVariant(cipherName: "none", kdfName: "bcrypt")
    }

    private static func encryptedVariant(cipherName: String, kdfName: String) -> String {
        let seed = Data(repeating: 0x24, count: 32)
        let publicKey = try! Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation
        let blob = buildBlob(
            cipherName: cipherName,
            kdfName: kdfName,
            kdfOptions: Data(),
            keyType: "ssh-ed25519",
            publicKeyBytes: publicKey,
            privateKeyBytes: seed + publicKey,
            comment: "encrypted@herdr",
            checkInt1: 0x1111_1111,
            checkInt2: 0x1111_1111
        )
        return wrap(blob)
    }

    /// private section 裡宣告的 `pub` 欄位，與從 `actualSeed` 推導出的 public key
    /// **不一致**（改用 `declaredSeedForPub` 推導出的另一把公鑰）。
    ///
    /// 模擬金鑰檔被竄改成「pub 是 A 的公鑰、priv 是 B 的 seed」——用來驗證 S1
    /// 的交叉檢查真的有比對 private section 內部的 pub/priv 是否一致。
    static func mismatchedPublicKey(actualSeed: Data, declaredSeedForPub: Data) -> String {
        let declaredPub = try! Curve25519.Signing.PrivateKey(rawRepresentation: declaredSeedForPub).publicKey.rawRepresentation
        let blob = buildBlob(
            cipherName: "none",
            kdfName: "none",
            kdfOptions: Data(),
            keyType: "ssh-ed25519",
            publicKeyBytes: declaredPub,
            privateKeyBytes: actualSeed + declaredPub,
            comment: "mismatch-pub@herdr",
            checkInt1: 0x6666_6666,
            checkInt2: 0x6666_6666
        )
        return wrap(blob)
    }

    /// `kdfname == "none"` 但 `kdfoptions` 非空——規格上應該是空字串，非空代表
    /// 檔案內部不一致。
    static func nonEmptyKdfOptionsWithUnencryptedKdf(seed: Data) -> String {
        let publicKey = try! Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation
        let blob = buildBlob(
            cipherName: "none",
            kdfName: "none",
            kdfOptions: Data([0x01, 0x02, 0x03]),
            keyType: "ssh-ed25519",
            publicKeyBytes: publicKey,
            privateKeyBytes: seed + publicKey,
            comment: "kdfoptions-nonempty@herdr",
            checkInt1: 0x7777_7777,
            checkInt2: 0x7777_7777
        )
        return wrap(blob)
    }

    // MARK: - 惡意/損毀輸入的防護測試用 fixture

    /// `publickey` 欄位宣告的長度是 4GB 等級的不可能值，但後面完全沒有對應的
    /// 資料——用來驗證 Reader 不會依宣告長度預先配置記憶體，而是先做邊界檢查。
    static func hugeDeclaredPublicKeyLength() -> String {
        var out = Data()
        out.append(magic)
        out.append(stringField(Data("none".utf8)))
        out.append(stringField(Data("none".utf8)))
        out.append(stringField(Data()))
        out.append(uint32Field(1)) // number of keys
        out.append(uint32Field(0xFFFF_FFFF)) // publickey 宣告長度，但沒有後續資料
        return wrap(out)
    }

    /// `number of keys` 宣告成任意非 1 的值（含 0 與極大值）。
    static func keyCount(_ value: UInt32) -> String {
        var out = Data()
        out.append(magic)
        out.append(stringField(Data("none".utf8)))
        out.append(stringField(Data("none".utf8)))
        out.append(stringField(Data()))
        out.append(uint32Field(value))
        return wrap(out)
    }

    /// `private section` 宣告的長度遠超過實際剩餘資料（模擬巢狀長度與外層不一致）。
    static func privateSectionLengthExceedsData(seed: Data) -> String {
        let publicKey = try! Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation
        var out = Data()
        out.append(magic)
        out.append(stringField(Data("none".utf8)))
        out.append(stringField(Data("none".utf8)))
        out.append(stringField(Data()))
        out.append(uint32Field(1))
        let publicKeyBlob = stringField(Data("ssh-ed25519".utf8)) + stringField(publicKey)
        out.append(stringField(publicKeyBlob))
        // 宣告 private section 有 1000 bytes，但後面完全沒有資料。
        out.append(uint32Field(1000))
        return wrap(out)
    }

    /// 把任意（可能是純隨機、結構完全不合法的）位元組包成合法的 base64 容器，
    /// 專門用來做「base64 合法但內容是垃圾」的模糊測試。不驗證、不假設任何結構。
    static func wrapRawBase64(_ bytes: Data) -> String {
        wrap(bytes)
    }

    // MARK: - 二進位組裝

    private static func buildBlob(
        cipherName: String,
        kdfName: String,
        kdfOptions: Data,
        keyType: String,
        publicKeyBytes: Data,
        privateKeyBytes: Data,
        comment: String,
        checkInt1: UInt32,
        checkInt2: UInt32
    ) -> Data {
        var out = Data()
        out.append(magic)
        out.append(stringField(Data(cipherName.utf8)))
        out.append(stringField(Data(kdfName.utf8)))
        out.append(stringField(kdfOptions))
        out.append(uint32Field(1)) // number of keys

        let publicKeyBlob = stringField(Data(keyType.utf8)) + stringField(publicKeyBytes)
        out.append(stringField(publicKeyBlob))

        var privateSection = Data()
        privateSection.append(uint32Field(checkInt1))
        privateSection.append(uint32Field(checkInt2))
        privateSection.append(stringField(Data(keyType.utf8)))
        privateSection.append(stringField(publicKeyBytes))
        privateSection.append(stringField(privateKeyBytes))
        privateSection.append(stringField(Data(comment.utf8)))

        // padding 1,2,3,... 補到 block size（"none" cipher 為 8）的倍數。
        let blockSize = 8
        let padLength = (blockSize - (privateSection.count % blockSize)) % blockSize
        if padLength > 0 {
            for i in 1...padLength {
                privateSection.append(UInt8(i))
            }
        }

        out.append(stringField(privateSection))
        return out
    }

    private static func wrap(_ blob: Data) -> String {
        let base64 = blob.base64EncodedString()
        var lines: [String] = []
        var index = base64.startIndex
        while index < base64.endIndex {
            let end = base64.index(index, offsetBy: 70, limitedBy: base64.endIndex) ?? base64.endIndex
            lines.append(String(base64[index..<end]))
            index = end
        }
        let body = lines.joined(separator: "\n")
        return "-----BEGIN OPENSSH PRIVATE KEY-----\n\(body)\n-----END OPENSSH PRIVATE KEY-----\n"
    }

    private static func uint32Field(_ value: UInt32) -> Data {
        Data([
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ])
    }

    private static func stringField(_ content: Data) -> Data {
        var out = uint32Field(UInt32(content.count))
        out.append(content)
        return out
    }
}
