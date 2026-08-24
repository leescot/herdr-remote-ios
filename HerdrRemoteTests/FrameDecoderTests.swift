import XCTest
@testable import HerdrRemote

final class FrameDecoderTests: XCTestCase {
    private func fixtureData() throws -> Data {
        let bundle = Bundle(for: FrameDecoderTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "frames", withExtension: "ndjson"))
        return try Data(contentsOf: url)
    }

    /// 在 `haystack` 中尋找子序列 `needle` 是否存在（非空 needle）。
    private func contains(_ haystack: [UInt8], subsequence needle: [UInt8]) -> Bool {
        guard !needle.isEmpty, haystack.count >= needle.count else { return false }
        let last = haystack.count - needle.count
        for start in 0...last {
            if Array(haystack[start..<(start + needle.count)]) == needle {
                return true
            }
        }
        return false
    }

    func testDecodesRecordedSessionInOneChunk() throws {
        var decoder = FrameDecoder()
        let messages = try decoder.feed(fixtureData())

        guard case .frame(let seq, let isFull, let cols, let rows, let bytes) = messages.first else {
            return XCTFail("第一則訊息應該是 frame")
        }
        XCTAssertEqual(seq, 1)
        XCTAssertTrue(isFull, "首幀必須是 full")
        XCTAssertGreaterThan(cols, 0)
        XCTAssertGreaterThan(rows, 0)
        // full 幀內容中應該出現清屏序列 ESC [ 2 J（不一定在開頭 —— 實際錄製中
        // 開頭是 ESC[?2026h synchronized-output，ESC[2J 在稍後）。
        XCTAssertTrue(
            contains(bytes, subsequence: [0x1b, 0x5b, 0x32, 0x4a]),
            "首幀應包含 ESC[2J 清屏序列"
        )
        XCTAssertEqual(messages.last, .closed(reason: "detached"))
    }

    func testHandlesLineSplitAcrossChunks() throws {
        let whole = try fixtureData()
        var decoder = FrameDecoder()
        var messages: [ControlMessage] = []
        // 每次只餵 97 bytes，保證切在行中間。
        var index = whole.startIndex
        while index < whole.endIndex {
            let end = whole.index(index, offsetBy: 97, limitedBy: whole.endIndex) ?? whole.endIndex
            messages += try decoder.feed(whole[index..<end])
            index = end
        }

        var reference = FrameDecoder()
        XCTAssertEqual(messages, try reference.feed(whole))
    }

    func testDetectsSequenceGap() throws {
        var decoder = FrameDecoder()
        let line1 = #"{"type":"terminal.frame","seq":1,"full":true,"width":80,"height":24,"bytes":"QQ=="}"#
        let line3 = #"{"type":"terminal.frame","seq":3,"full":false,"width":80,"height":24,"bytes":"Qg=="}"#
        _ = try decoder.feed(Data((line1 + "\n").utf8))
        XCTAssertThrowsError(try decoder.feed(Data((line3 + "\n").utf8))) { error in
            XCTAssertEqual(error as? FrameDecoderError, .sequenceGap(expected: 2, got: 3))
        }
    }

    func testIgnoresBlankAndUnknownLines() throws {
        var decoder = FrameDecoder()
        let input = """

        {"type":"terminal.something-new","foo":1}
        {"type":"terminal.closed","reason":"detached"}

        """
        XCTAssertEqual(try decoder.feed(Data(input.utf8)), [.closed(reason: "detached")])
    }

    func testDecodesBase64Payload() throws {
        var decoder = FrameDecoder()
        // "hi" 的 base64 是 aGk=
        let line = #"{"type":"terminal.frame","seq":1,"full":true,"width":10,"height":2,"bytes":"aGk="}"#
        let messages = try decoder.feed(Data((line + "\n").utf8))
        XCTAssertEqual(messages, [.frame(seq: 1, isFull: true, cols: 10, rows: 2, bytes: [0x68, 0x69])])
    }

    // MARK: - J1: buffer 無上限

    func testThrowsWhenSingleLineExceedsSizeLimit() throws {
        var decoder = FrameDecoder()
        // 不含換行符的垃圾，超過 4 MB 上限（實測首幀 186KB 的 ~20 倍）。
        let limit = 4 * 1024 * 1024
        let garbage = Data(repeating: 0x41, count: limit + 1)
        XCTAssertThrowsError(try decoder.feed(garbage)) { error in
            XCTAssertEqual(error as? FrameDecoderError, .lineTooLarge(limit: limit))
        }
    }

    func testDoesNotThrowForLineJustUnderSizeLimit() throws {
        var decoder = FrameDecoder()
        let limit = 4 * 1024 * 1024
        // 剛好卡在上限之內、還沒吃到換行符：不該 throw。
        let garbage = Data(repeating: 0x41, count: limit)
        XCTAssertNoThrow(try decoder.feed(garbage))
    }

    // MARK: - J2: 一行中間斷線後，殘料無人知曉

    func testFinishThrowsOnTruncatedTrailingData() throws {
        var decoder = FrameDecoder()
        let partial = #"{"type":"terminal.frame","seq":1,"full":true"#
        // 故意不加結尾也不加換行符，模擬串流在一行傳到一半時斷線。
        _ = try decoder.feed(Data(partial.utf8))
        XCTAssertThrowsError(try decoder.finish()) { error in
            XCTAssertEqual(
                error as? FrameDecoderError,
                .truncatedStream(residualBytes: partial.utf8.count)
            )
        }
    }

    func testFinishSucceedsWhenStreamEndsCleanly() throws {
        var decoder = FrameDecoder()
        let line = #"{"type":"terminal.closed","reason":"detached"}"#
        _ = try decoder.feed(Data((line + "\n").utf8))
        XCTAssertNoThrow(try decoder.finish())
    }

    // MARK: - J3: 已知 type 但欄位損壞必須 throw，不能靜默丟棄

    func testThrowsOnKnownTypeWithWrongFieldType() throws {
        var decoder = FrameDecoder()
        // seq 型別錯（字串而非數字）；JSON 語法本身合法，type 也是已知的 terminal.frame。
        let line = #"{"type":"terminal.frame","seq":"1","full":true,"width":80,"height":24,"bytes":"QQ=="}"#
        XCTAssertThrowsError(try decoder.feed(Data((line + "\n").utf8))) { error in
            XCTAssertEqual(
                error as? FrameDecoderError,
                .malformedKnownType(type: "terminal.frame", field: "seq")
            )
        }
    }

    func testThrowsOnKnownTypeWithMissingField() throws {
        var decoder = FrameDecoder()
        // 缺 height 欄位，模擬協定改欄位名稱／拿掉欄位的情境。
        let line = #"{"type":"terminal.frame","seq":1,"full":true,"width":80,"bytes":"QQ=="}"#
        XCTAssertThrowsError(try decoder.feed(Data((line + "\n").utf8))) { error in
            XCTAssertEqual(
                error as? FrameDecoderError,
                .malformedKnownType(type: "terminal.frame", field: "height")
            )
        }
    }

    func testUnknownTypeStillIgnoredSilentlyNotThrown() throws {
        // 對照組：未知 type 必須維持靜默忽略（不能因為 J3 的修正被誤傷）。
        var decoder = FrameDecoder()
        let line = #"{"type":"terminal.something-new","foo":"whatever-shape"}"#
        XCTAssertEqual(try decoder.feed(Data((line + "\n").utf8)), [])
    }

    func testClosedWithoutReasonDefaultsToEmptyString() throws {
        // reason 是「純診斷」欄位：terminal.closed 是正常的結束路徑，
        // 缺 reason 不該讓正常結束變成錯誤，應該預設空字串而不是 throw。
        var decoder = FrameDecoder()
        let line = #"{"type":"terminal.closed"}"#
        let messages = try decoder.feed(Data((line + "\n").utf8))
        XCTAssertEqual(messages, [.closed(reason: "")])
    }

    func testClosedWithWrongReasonTypeStillThrows() throws {
        // reason 存在但型別錯（數字而不是字串）代表 schema 真的變了，
        // 跟「完全缺席」不同，這裡仍然要 throw。
        var decoder = FrameDecoder()
        let line = #"{"type":"terminal.closed","reason":123}"#
        XCTAssertThrowsError(try decoder.feed(Data((line + "\n").utf8))) { error in
            XCTAssertEqual(
                error as? FrameDecoderError,
                .malformedKnownType(type: "terminal.closed", field: "reason")
            )
        }
    }

    // MARK: - J4: gap 拋出時，同一次 feed 內已解出的訊息整批遺失（記錄行為，不重新設計）

    func testSequenceGapDropsEarlierMessagesDecodedInSameFeedCall() throws {
        var decoder = FrameDecoder()
        let line1 = #"{"type":"terminal.frame","seq":1,"full":true,"width":80,"height":24,"bytes":"QQ=="}"#
        let line2 = #"{"type":"terminal.frame","seq":2,"full":false,"width":80,"height":24,"bytes":"Qg=="}"#
        // seq=3 遺失，直接跳到 4。
        let line4 = #"{"type":"terminal.frame","seq":4,"full":false,"width":80,"height":24,"bytes":"Qw=="}"#

        let chunk = Data((line1 + "\n" + line2 + "\n" + line4 + "\n").utf8)

        // 三行一次餵進去：seq=1、seq=2 合法解出，接著 seq=4 觸發 gap，
        // 整個 feed() 呼叫用 throw 收場 —— seq=1、seq=2 的訊息不會透過
        // 回傳值交給呼叫端。這是介面形狀（throws -> [ControlMessage]）造成
        // 的既有取捨，不是額外的 bug：缺幀後的處置本來就是重連拿新的
        // full 幀，seq=1/2 反正會被蓋掉。
        XCTAssertThrowsError(try decoder.feed(chunk)) { error in
            XCTAssertEqual(error as? FrameDecoderError, .sequenceGap(expected: 3, got: 4))
        }

        // 用下一個合法幀證明 lastSeq 確實已經前進到 2（不是 nil、也不是 0），
        // 順便釘住「buffer 也已經前進、不會重複解出 seq=1/2」這件事。
        let line3 = #"{"type":"terminal.frame","seq":3,"full":false,"width":80,"height":24,"bytes":"RA=="}"#
        let messages = try decoder.feed(Data((line3 + "\n").utf8))
        XCTAssertEqual(messages, [.frame(seq: 3, isFull: false, cols: 80, rows: 24, bytes: [0x44])])
    }

    // MARK: - 真實情境補測

    func testCorruptedBase64SelfHealsViaSequenceGap() throws {
        var decoder = FrameDecoder()
        let line1 = #"{"type":"terminal.frame","seq":1,"full":true,"width":80,"height":24,"bytes":"QQ=="}"#
        // bytes 不是合法 base64（"!" 不在 base64 字母表內），但 JSON 結構與型別都對。
        let line2 = #"{"type":"terminal.frame","seq":2,"full":false,"width":80,"height":24,"bytes":"!!!!"}"#
        let line3 = #"{"type":"terminal.frame","seq":3,"full":false,"width":80,"height":24,"bytes":"Qg=="}"#

        let messages1 = try decoder.feed(Data((line1 + "\n").utf8))
        XCTAssertEqual(messages1, [.frame(seq: 1, isFull: true, cols: 80, rows: 24, bytes: [0x41])])

        // seq=2 的 bytes 損壞：靜默丟棄，不 throw，lastSeq 不更新。
        let messages2 = try decoder.feed(Data((line2 + "\n").utf8))
        XCTAssertEqual(messages2, [])

        // lastSeq 還停在 1，所以 seq=3 被判定成 gap(expected: 2, got: 3)——
        // 這是設計好的自我修復路徑：呼叫端收到 gap 後會重連拿新的 full 幀。
        XCTAssertThrowsError(try decoder.feed(Data((line3 + "\n").utf8))) { error in
            XCTAssertEqual(error as? FrameDecoderError, .sequenceGap(expected: 2, got: 3))
        }
    }

    func testFirstFrameSeqNotOneIsAcceptedSilently() throws {
        // lastSeq 為 nil 時不做缺幀檢查，所以任何起始 seq 都會被接受。
        // 這是既有行為，這裡把它顯式釘住，避免日後改動時沒注意到。
        var decoder = FrameDecoder()
        let line = #"{"type":"terminal.frame","seq":5,"full":true,"width":80,"height":24,"bytes":"QQ=="}"#
        let messages = try decoder.feed(Data((line + "\n").utf8))
        XCTAssertEqual(messages, [.frame(seq: 5, isFull: true, cols: 80, rows: 24, bytes: [0x41])])
    }

    func testSingleFeedReturnsMultipleMessagesAndKeepsPartialLineBuffered() throws {
        var decoder = FrameDecoder()
        let line1 = #"{"type":"terminal.frame","seq":1,"full":true,"width":80,"height":24,"bytes":"QQ=="}"#
        let line2 = #"{"type":"terminal.frame","seq":2,"full":false,"width":80,"height":24,"bytes":"Qg=="}"#
        // 第三則故意只送一半，且不加換行符。
        let line3Prefix = #"{"type":"terminal.frame","seq":3,"full":false,"width":80,"heig"#
        let line3Suffix = #"ht":24,"bytes":"Qw=="}"#

        let firstChunk = Data((line1 + "\n" + line2 + "\n" + line3Prefix).utf8)
        let messages = try decoder.feed(firstChunk)

        // 一次 feed 混合兩則完整訊息 + 第三則的半行：只回傳兩則完整的，
        // 半行留在 buffer 裡，不會被誤判成任何訊息、也不會拋錯。
        XCTAssertEqual(messages, [
            .frame(seq: 1, isFull: true, cols: 80, rows: 24, bytes: [0x41]),
            .frame(seq: 2, isFull: false, cols: 80, rows: 24, bytes: [0x42])
        ])

        // 餵完剩下半行 + 換行符，第三則訊息才會補完解出，證明半行確實留在 buffer 裡。
        let secondChunk = Data((line3Suffix + "\n").utf8)
        let restMessages = try decoder.feed(secondChunk)
        XCTAssertEqual(restMessages, [.frame(seq: 3, isFull: false, cols: 80, rows: 24, bytes: [0x43])])
    }
}
