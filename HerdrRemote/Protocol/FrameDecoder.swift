import Foundation

enum ControlMessage: Equatable, Sendable {
    case frame(seq: Int, isFull: Bool, cols: Int, rows: Int, bytes: [UInt8])
    case closed(reason: String)
}

enum FrameDecoderError: Error, Equatable {
    /// seq 不連續代表中間有幀遺失。協定沒有 refresh 指令，唯一補救是重連取得新的 full 幀。
    case sequenceGap(expected: Int, got: Int)

    /// 單行位元組數超過上限：代表遠端送來不含換行符的垃圾，或串流已經壞掉。
    /// 不擋住的話 buffer 會無限累積，最後被 iOS 判定記憶體超用而殺掉 app。
    case lineTooLarge(limit: Int)

    /// 串流結束（呼叫端呼叫 finish()）時 buffer 裡還有沒吃到換行符的殘料，
    /// 代表資料在一行傳到一半時被截斷，不是「還在等後續」。
    case truncatedStream(residualBytes: Int)

    /// type 是已知的（terminal.frame / terminal.closed），但欄位缺漏或型別跟預期不符。
    /// 刻意跟「未知 type」分開處理：未知 type 靜默忽略是為了向前相容，
    /// 但已知 type 的欄位如果也靜默忽略，一旦協定改了欄位名稱或型別，
    /// 每一則 frame 都會被丟棄、lastSeq 永遠是 nil、缺幀偵測永遠不會觸發，
    /// 畫面會凍住卻沒有任何錯誤浮現。
    case malformedKnownType(type: String, field: String)
}

struct FrameDecoder {
    private var buffer = Data()
    private var lastSeq: Int?

    /// 單行位元組上限。實測錄製的首幀（full frame, 149x46 終端）base64 前
    /// 約 186KB，4 MB 留了約 20 倍餘裕，同時足以擋住不含換行符的垃圾／
    /// 壞掉串流無限累積 buffer。
    private static let maxLineLength = 4 * 1024 * 1024

    /// 第一階段只探測 type，讓「未知 type」與「已知 type 但欄位壞掉」可以分流處理。
    private struct TypeProbe: Decodable {
        let type: String
        enum CodingKeys: String, CodingKey { case type }
    }

    /// terminal.frame 的必要欄位全部設為非 Optional：任何一個缺漏或型別錯，
    /// JSONDecoder 都會 throw，不會被靜默吞掉。
    private struct FrameFields: Decodable {
        let seq: Int
        let full: Bool
        let width: Int
        let height: Int
        let bytes: String

        enum CodingKeys: String, CodingKey {
            case seq
            case full
            case width
            case height
            case bytes
        }
    }

    /// 欄位驗證的原則區分：
    /// - 「承載性」欄位（會影響能不能渲染、能不能維持狀態機正確，例如
    ///   terminal.frame 的 seq / bytes / width / height）缺席就 throw ——
    ///   讓失敗可見，總比畫面靜默凍住好，這是 J3 要解決的問題。
    /// - 「純診斷」欄位（只是給人看，缺席不影響正確處置，例如
    ///   terminal.closed 的 reason）缺席時用預設值，不 throw ——
    ///   terminal.closed 是正常的結束路徑，讓它因為少一個診斷字串就變成
    ///   錯誤，代價比失去那個字串大得多（使用者會看到「連線錯誤」而不是
    ///   「連線正常結束」；Task 9 也靠 reason 判斷是不是 attach 衝突，
    ///   reason 缺席時應該當成「不是衝突」照常處理，而不是丟一個未預期
    ///   的錯誤）。
    /// reason 若「存在但型別錯」（例如是數字不是字串）仍然代表 schema
    /// 真的變了，維持 throw；只有「完全缺席」才用預設空字串。
    /// 不要為了跟 FrameFields 保持表面一致又把這個改回非 Optional。
    private struct ClosedFields: Decodable {
        let reason: String?
        enum CodingKeys: String, CodingKey { case reason }
    }

    mutating func feed(_ data: Data) throws -> [ControlMessage] {
        buffer.append(contentsOf: data)
        var messages: [ControlMessage] = []

        while let newline = buffer.firstIndex(of: 0x0a) {
            let lineData = buffer[buffer.startIndex..<newline]
            buffer = buffer[buffer.index(after: newline)...]
            if let message = try decode(lineData) {
                messages.append(message)
            }
            // 注意（給 Task 7 的呼叫端看）：上面這行 try 若拋出
            // sequenceGap 或 malformedKnownType，本次 feed() 呼叫中
            // 「在出錯行之前」已經解出、放進 messages 的訊息，會隨著
            // throw 一起遺失（buffer 跟 lastSeq 已經前進，但整個回傳值
            // 都丟掉了）。這是 `feed(_:) throws -> [ControlMessage]`
            // 這個介面形狀本身造成的取捨，不是額外的 bug：這兩種錯誤的
            // 處置本來就是重連拿新的 full 幀，中間那幾幀反正會被蓋掉。
            // 不要誤判成「gap/malformed 之外還額外遺失了訊息」而想去補救。
        }

        if buffer.count > Self.maxLineLength {
            throw FrameDecoderError.lineTooLarge(limit: Self.maxLineLength)
        }

        return messages
    }

    /// 串流結束時呼叫（Task 7 會在 channel 結束時呼叫）。
    /// 若 buffer 還有沒吃到換行符的殘料，代表資料在一行傳到一半時被截斷，
    /// 丟出 truncatedStream；buffer 是空的則代表乾淨結束。
    mutating func finish() throws {
        guard buffer.isEmpty else {
            throw FrameDecoderError.truncatedStream(residualBytes: buffer.count)
        }
    }

    private mutating func decode(_ lineData: Data) throws -> ControlMessage? {
        guard !lineData.isEmpty,
              let probe = try? JSONDecoder().decode(TypeProbe.self, from: Data(lineData))
        else { return nil }

        switch probe.type {
        case "terminal.frame":
            let fields: FrameFields
            do {
                fields = try JSONDecoder().decode(FrameFields.self, from: Data(lineData))
            } catch {
                throw FrameDecoderError.malformedKnownType(type: probe.type, field: Self.fieldName(from: error))
            }

            guard let payload = Data(base64Encoded: fields.bytes) else {
                // bytes 內容不是合法 base64，但 JSON 結構本身沒問題（型別都對）。
                // 刻意靜默丟棄、不 throw：lastSeq 不會前進，下一個合法幀的 seq
                // 會被判定成 gap，透過既有的缺幀偵測自我修復（呼叫端重連拿新的
                // full 幀）。見 testCorruptedBase64SelfHealsViaSequenceGap。
                return nil
            }

            if let last = lastSeq, fields.seq != last + 1 {
                throw FrameDecoderError.sequenceGap(expected: last + 1, got: fields.seq)
            }
            lastSeq = fields.seq
            return .frame(seq: fields.seq, isFull: fields.full, cols: fields.width, rows: fields.height, bytes: [UInt8](payload))

        case "terminal.closed":
            let fields: ClosedFields
            do {
                fields = try JSONDecoder().decode(ClosedFields.self, from: Data(lineData))
            } catch {
                throw FrameDecoderError.malformedKnownType(type: probe.type, field: Self.fieldName(from: error))
            }
            return .closed(reason: fields.reason ?? "")

        default:
            // 未知 type 一律忽略，讓 Herdr 之後新增訊息不會讓 app 壞掉。
            return nil
        }
    }

    /// 從 DecodingError 盡量抽出是哪個欄位造成的，方便除錯／記錄。
    private static func fieldName(from error: Error) -> String {
        guard let decodingError = error as? DecodingError else { return "unknown" }
        switch decodingError {
        case .keyNotFound(let key, _):
            return key.stringValue
        case .typeMismatch(_, let context),
             .valueNotFound(_, let context),
             .dataCorrupted(let context):
            return context.codingPath.last?.stringValue ?? "unknown"
        @unknown default:
            return "unknown"
        }
    }
}
