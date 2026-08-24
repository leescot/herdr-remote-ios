import Foundation
import Crypto

enum OpenSSHKeyError: Error, Equatable {
    case notOpenSSHFormat
    /// 金鑰有 passphrase 保護。本 app 不解密，請改用未加密的金鑰。
    case encrypted
    case unsupportedAlgorithm(String)
    case malformed(String)
}

extension OpenSSHKeyError: LocalizedError {
    /// 給使用者看的說明。原則：可操作（照著做就能解決），但絕不包含任何
    /// 金鑰內容、seed、或其他解析中間值——即使是 `.malformed` 的內部原因
    /// 字串也不外顯，只給一句通用說明。
    var errorDescription: String? {
        switch self {
        case .notOpenSSHFormat:
            return "這不是 OpenSSH 格式的私鑰檔案，需要以「-----BEGIN OPENSSH PRIVATE KEY-----」開頭。"
        case .encrypted:
            return "這把金鑰有 passphrase 保護，本 app 不支援解密匯入。"
                + "請另外用「ssh-keygen -p -N \"\" -f <複本路徑>」對一份複本移除 passphrase，"
                + "匯入該複本後把複本檔案刪除——不要對你原本的金鑰動手。"
        case .unsupportedAlgorithm(let name):
            return "本 app 目前只支援 ed25519 金鑰，這把金鑰的演算法是「\(name)」。"
                + "可以用「ssh-keygen -t ed25519」另外產生一把 ed25519 金鑰後再匯入。"
        case .malformed:
            return "金鑰檔案格式不正確，可能已損毀或不是完整的 OpenSSH 私鑰檔案。"
        }
    }
}

/// 解析 OpenSSH 格式的未加密 ed25519 私鑰。
///
/// swift-nio-ssh 只收 Curve25519.Signing.PrivateKey，不提供任何 OpenSSH 容器的解析，
/// 所以這一層必須自己做。
///
/// 這段程式碼處理使用者的 SSH 私鑰內容，任何錯誤訊息只描述「哪個欄位有問題」，
/// 絕不包含欄位本身的值。
enum OpenSSHKey {
    private static let magic = Array("openssh-key-v1\0".utf8)
    private static let begin = "-----BEGIN OPENSSH PRIVATE KEY-----"
    private static let end = "-----END OPENSSH PRIVATE KEY-----"

    static func parseEd25519(_ text: String) throws -> Curve25519.Signing.PrivateKey {
        let body = try base64Body(of: text)
        guard let blob = Data(base64Encoded: body) else {
            throw OpenSSHKeyError.malformed("base64 解碼失敗")
        }
        var reader = Reader(blob)

        guard reader.take(magic.count) == Data(magic) else {
            throw OpenSSHKeyError.malformed("缺少 openssh-key-v1 魔術字串")
        }

        let cipherName = try reader.string("ciphername")
        let kdfName = try reader.string("kdfname")
        // kdfoptions 是二進位內容（例如 bcrypt 的 salt），不是文字，不能用
        // string(_:) 解——那會對隨機位元組做 UTF-8 驗證，幾乎必然失敗。
        let kdfOptions = try reader.bytes("kdfoptions")
        guard cipherName == "none", kdfName == "none" else {
            throw OpenSSHKeyError.encrypted
        }
        // 規格上 kdf="none" 時 kdfoptions 必須是空字串；非空代表檔案內部不一致。
        guard kdfOptions.isEmpty else {
            throw OpenSSHKeyError.malformed("kdfoptions 應為空")
        }

        guard let keyCount = reader.uint32(), keyCount == 1 else {
            throw OpenSSHKeyError.malformed("只支援單一金鑰")
        }
        // publickey blob 本身是 "string keytype + string pub" 這種二進位結構，
        // 不是文字；這裡只需要跳過，不需要解析內容（演算法名稱從私有區塊的
        // keytype 欄位取得即可），所以用 bytes(_:) 而非 string(_:)。
        //
        // 這個外層 blob 是否要拿來和 private section 的 pub 交叉比對：判斷是
        // 不需要。我們建構出的身分完全來自 private section 解出的 seed，
        // 外層這個 blob 從頭到尾沒有被用來建構任何東西，純粹是給
        // ssh-agent 等工具在不解密的情況下辨識金鑰用的中繼資料。就算外層
        // blob 被竄改成任意值，也不會改變我們最終出示給主機的身分——真正
        // 能造成「以非預期身分登入」的路徑只有 private section 內部
        // pub/priv 不一致，那個已經在下面用交叉比對擋掉。
        _ = try reader.bytes("publickey")

        let privateSection = try reader.bytes("private section")
        var priv = Reader(privateSection)

        guard let check1 = priv.uint32(), let check2 = priv.uint32(), check1 == check2 else {
            throw OpenSSHKeyError.malformed("checkint 不符，金鑰可能已損毀或仍被加密")
        }

        let keyType = try priv.string("keytype")
        guard keyType == "ssh-ed25519" else {
            throw OpenSSHKeyError.unsupportedAlgorithm(keyType)
        }

        let declaredPub = try priv.bytes("public key")
        let secret = try priv.bytes("private key")
        // ed25519 的私鑰欄位是 64 bytes：前 32 是 seed，後 32 重複 public key。
        guard secret.count == 64 else {
            throw OpenSSHKeyError.malformed("ed25519 私鑰長度應為 64，實際 \(secret.count)")
        }
        let privateKey = try Curve25519.Signing.PrivateKey(rawRepresentation: secret.prefix(32))

        // 交叉檢查：private section 宣告的 pub 欄位必須與從 seed 推導出的
        // public key 相符。沒有這個檢查的話，只要金鑰檔被竄改成「pub 是 A
        // 的公鑰、priv 是 B 的 seed」，我們會載入 B 卻對主機出示 A 的身分，
        // 若對方 authorized_keys 剛好收了 B，就會用非預期的身分登入。
        // OpenSSH 自己與 Python cryptography 的 OpenSSH 解析器都做這個比對。
        // 錯誤訊息只說「不符」，不能包含任何一方的實際位元組。
        guard privateKey.publicKey.rawRepresentation == declaredPub else {
            throw OpenSSHKeyError.malformed("公鑰與私鑰不符")
        }

        return privateKey
    }

    private static func base64Body(of text: String) throws -> String {
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = lines.firstIndex(of: begin),
              let last = lines.lastIndex(of: end),
              first < last
        else { throw OpenSSHKeyError.notOpenSSHFormat }
        return lines[(first + 1)..<last].joined()
    }

    /// OpenSSH 容器的欄位一律是「uint32 big-endian 長度 + 內容」。
    ///
    /// 安全註記：`bytes(_:)` 一律先用 `take(_:)` 做邊界檢查，只有在宣告的長度
    /// 不超過剩餘資料時才回傳切片；不會依宣告長度預先配置記憶體，所以即使
    /// 長度欄位宣告成 4GB 這種不可能的值，也只會落入「資料不足」而丟出
    /// `.malformed`，不會有記憶體爆炸或 crash 的風險。`UInt32` 轉 `Int` 在
    /// 64-bit 平台（iOS 18 只支援 64-bit）恆安全，不會溢位。
    private struct Reader {
        private let data: Data
        private var offset: Int

        init(_ data: Data) {
            self.data = data
            // 不能簡化成 `self.offset = 0`：`data` 常常是上一次 `bytes(_:)`
            // 回傳的切片（例如解 private section 時，外層先 `bytes("private
            // section")` 切出一段 `Data`，再用它建一個新的 `Reader` 往下解），
            // 而 `Data` 的 slice 保留原始的絕對索引，不會從 0 重新編號——
            // `data.startIndex` 在那種情況下是非零值。這裡忠實沿用
            // `data.startIndex` 而不是寫死 0，是唯一能同時支援「從頭一個
            // 完整 Data 建 Reader」與「從某個切片再建一個 Reader」兩種呼叫
            // 情境的寫法。
            self.offset = data.startIndex
        }

        mutating func take(_ count: Int) -> Data? {
            // 不能簡化成 `count <= data.count`：`data.count` 是切片的長度，
            // 但 `offset`／`data.endIndex` 都是切片在原始（可能非零起點的）
            // buffer 裡的絕對索引，兩者不是同一個座標系。用 `data.count`
            // 比較會在 `data.startIndex != 0` 時算錯剩餘可讀取的位元組數。
            guard count >= 0, offset + count <= data.endIndex else { return nil }
            defer { offset += count }
            return data[offset..<(offset + count)]
        }

        mutating func uint32() -> UInt32? {
            guard let raw = take(4) else { return nil }
            return raw.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }

        mutating func bytes(_ label: String) throws -> Data {
            guard let length = uint32() else {
                throw OpenSSHKeyError.malformed("讀取 \(label) 的長度時資料已耗盡")
            }
            guard let value = take(Int(length)) else {
                throw OpenSSHKeyError.malformed("\(label) 宣告的長度超過剩餘資料")
            }
            return value
        }

        mutating func string(_ label: String) throws -> String {
            let raw = try bytes(label)
            guard let value = String(data: raw, encoding: .utf8) else {
                throw OpenSSHKeyError.malformed("\(label) 不是有效的 UTF-8")
            }
            return value
        }
    }
}
