import XCTest
@testable import HerdrRemote

final class InputEncoderTests: XCTestCase {
    private func object(_ data: Data) throws -> [String: Any] {
        XCTAssertEqual(data.last, 0x0a, "每則訊息必須以換行結尾")
        let json = try JSONSerialization.jsonObject(with: data.dropLast())
        return try XCTUnwrap(json as? [String: Any])
    }

    func testTextMessageCarriesChineseUnchanged() throws {
        let o = try object(InputEncoder.text("幫我改成 async/await\r"))
        XCTAssertEqual(o["type"] as? String, "terminal.input")
        XCTAssertEqual(o["text"] as? String, "幫我改成 async/await\r")
        XCTAssertNil(o["bytes"], "text 與 bytes 不可同時提供")
    }

    func testTextMessageEscapesQuotesAndBackslashes() throws {
        let raw = #"say "hi" \ now"#
        XCTAssertEqual(try object(InputEncoder.text(raw))["text"] as? String, raw)
    }

    func testArrowKeysUseCSIInNormalMode() throws {
        let pairs: [(TerminalKey, String)] = [
            (.up, "\u{1b}[A"), (.down, "\u{1b}[B"),
            (.right, "\u{1b}[C"), (.left, "\u{1b}[D"),
        ]
        for (key, expected) in pairs {
            XCTAssertEqual(try object(InputEncoder.key(key, mode: .normal))["text"] as? String, expected)
        }
    }

    func testArrowKeysUseSS3InApplicationMode() throws {
        let pairs: [(TerminalKey, String)] = [
            (.up, "\u{1b}OA"), (.down, "\u{1b}OB"),
            (.right, "\u{1b}OC"), (.left, "\u{1b}OD"),
        ]
        for (key, expected) in pairs {
            XCTAssertEqual(try object(InputEncoder.key(key, mode: .application))["text"] as? String, expected)
        }
    }

    func testNonArrowKeysIgnoreCursorMode() throws {
        for mode in [CursorKeyMode.normal, .application] {
            XCTAssertEqual(try object(InputEncoder.key(.escape, mode: mode))["text"] as? String, "\u{1b}")
            XCTAssertEqual(try object(InputEncoder.key(.enter, mode: mode))["text"] as? String, "\r")
            XCTAssertEqual(try object(InputEncoder.key(.tab, mode: mode))["text"] as? String, "\t")
            XCTAssertEqual(try object(InputEncoder.key(.ctrlC, mode: mode))["text"] as? String, "\u{03}")
        }
    }

    /// Claude Code 用 Shift+Tab（CBT，ESC [ Z）循環權限模式。
    /// （`^D`／EOF `0x04` 已於 R64 整個移除 —— 真機實測沒有作用，序列見 R52。）
    /// 兩者跟方向鍵不同，不受 DECCKM／cursor key mode 影響，在 normal 與
    /// application 兩種模式下都必須送出同一組序列。
    func testShiftTabAndCtrlDIgnoreCursorMode() throws {
        for mode in [CursorKeyMode.normal, .application] {
            XCTAssertEqual(try object(InputEncoder.key(.shiftTab, mode: mode))["text"] as? String, "\u{1b}[Z")
            // R57：DEL（0x7f）不是 BS（0x08）——macOS PTY 預設 erase = ^?，
            // readline／zsh 的 kbs 也是 DEL。也不是 ESC [ 3 ~（那是刪游標右邊）。
            // 跟 CBT／EOF 一樣不受 DECCKM 影響，所以在兩個 mode 下都斷言。
            XCTAssertEqual(try object(InputEncoder.key(.backspace, mode: mode))["text"] as? String, "\u{7f}")
        }
    }

    func testResizeAndScrollAndRelease() throws {
        let resize = try object(InputEncoder.resize(cols: 60, rows: 24))
        XCTAssertEqual(resize["type"] as? String, "terminal.resize")
        XCTAssertEqual(resize["cols"] as? Int, 60)
        XCTAssertEqual(resize["rows"] as? Int, 24)

        let scroll = try object(InputEncoder.scroll(.up, lines: 15))
        XCTAssertEqual(scroll["type"] as? String, "terminal.scroll")
        XCTAssertEqual(scroll["direction"] as? String, "up")
        XCTAssertEqual(scroll["lines"] as? Int, 15)

        XCTAssertEqual(try object(InputEncoder.release())["type"] as? String, "terminal.release")
    }

    /// herdr 的路徑現在來自 `Config/Local.xcconfig`（見 `AppConfiguration`），
    /// 所以不能再對照一個寫死的字串。真正要鎖的契約是**它必須是絕對路徑** ——
    /// SSH 的非互動式 shell 不會載入使用者的 rc 檔，PATH 裡沒有 Homebrew 的
    /// 目錄，相對名稱會 command not found，而且症狀出現在遠端、很難查。
    func testRemoteCommandsUseAbsolutePath() {
        let path = RemoteCommand.herdrPath
        XCTAssertTrue(path.hasPrefix("/"),
                      "herdr 路徑必須是絕對路徑，實際是「\(path)」")
        XCTAssertEqual(RemoteCommand.snapshot().first, path)
        XCTAssertEqual(
            RemoteCommand.control(paneID: "w1:p4", cols: 149, rows: 46),
            [path, "terminal", "session", "control", "w1:p4",
             "--cols", "149", "--rows", "46"]
        )
    }

    func testTakeoverAppendsFlag() {
        XCTAssertEqual(
            RemoteCommand.control(paneID: "w1:p4", cols: 149, rows: 46, takeover: true),
            [RemoteCommand.herdrPath, "terminal", "session", "control", "w1:p4",
             "--cols", "149", "--rows", "46", "--takeover"]
        )
    }

    func testAttachConflictIsRecognisedFromClosedReason() {
        let reason = "terminal attach failed: terminal term_abc already has an attached client; "
            + "retry with --takeover"
        XCTAssertTrue(RemoteCommand.isAttachConflict(reason))
        XCTAssertFalse(RemoteCommand.isAttachConflict("detached"))
    }

    // MARK: - 額外的邊界輸入驗證
    //
    // InputEncoder 把使用者任意輸入的文字塞進 JSON text 欄位，而協定是 NDJSON
    // （一行一則、訊息內不可有內嵌換行）。以下驗證幾種容易出包的輸入形態。

    /// 使用者貼上多行 prompt（文字本身含 \n）。JSONSerialization 依 RFC 8259
    /// 必須把 U+0000–U+001F 的控制字元（含 \n、\r）跳脫成 \n / \r 等序列，
    /// 不會產生原始的 0x0a bytes。所以整個 Data 裡唯一的 0x0a 只會是我們自己
    /// 附加的結尾換行 —— NDJSON 的一行一則不會被使用者輸入打壞。
    func testTextMessageWithEmbeddedNewlinePreservesNDJSONFraming() throws {
        let multilinePrompt = "第一行\n第二行\r\n第三行\n"
        let data = InputEncoder.text(multilinePrompt)
        let newlineCount = data.filter { $0 == 0x0a }.count
        XCTAssertEqual(newlineCount, 1, "訊息內不可有內嵌的原始換行位元組，只能有結尾那一個")
        XCTAssertEqual(try object(data)["text"] as? String, multilinePrompt)
    }

    /// emoji 與跨平面字元（例如 emoji 本身或帶膚色修飾符、國旗的 ZWJ 序列）
    /// 在 UTF-16 上是 surrogate pair，但 Swift String 與 JSONSerialization
    /// 都是以 Unicode scalar / UTF-8 為準操作，不會被拆散或跳脫成非法序列。
    func testTextMessageWithEmojiAndSurrogatePairsRoundTrips() throws {
        let text = "看看這個 👍🏽 emoji，還有國旗 🇹🇼 跟哭笑 😂😂😂"
        let data = InputEncoder.text(text)
        XCTAssertEqual(data.filter { $0 == 0x0a }.count, 1)
        XCTAssertEqual(try object(data)["text"] as? String, text)
    }

    /// 使用者貼上一段含 ESC 的文字（例如複製了帶 ANSI color code 的終端機輸出）。
    /// ESC (0x1B) 屬於 JSON 規定必須跳脫的控制字元範圍，會被編成 \u001b 這種 escape 序列存在 JSON 字串裡，
    /// 不會被誤判成別的訊息邊界，也不會讓 herdr 端把它當成真的跳脫序列來源。
    func testTextMessageWithControlCharactersRoundTrips() throws {
        let text = "\u{1b}[31mred\u{1b}[0m normal \u{07}bell\u{00}nul"
        let data = InputEncoder.text(text)
        XCTAssertEqual(data.filter { $0 == 0x0a }.count, 1)
        XCTAssertEqual(try object(data)["text"] as? String, text)
    }

    /// 極長輸入（例如貼上 10KB 文字）。InputEncoder 不做任何長度限制或截斷，
    /// 只是單純序列化 —— 驗證大輸入不會被截斷或損毀。
    func testTextMessageWithVeryLongInputRoundTrips() throws {
        let text = String(repeating: "資料傳輸測試 abc123 ", count: 500) // 遠超過 10KB
        XCTAssertGreaterThan(text.utf8.count, 10_000)
        let data = InputEncoder.text(text)
        XCTAssertEqual(data.filter { $0 == 0x0a }.count, 1, "極長輸入裡也不該出現內嵌換行")
        XCTAssertEqual(try object(data)["text"] as? String, text)
    }

    /// U+2028（LINE SEPARATOR）、U+2029（PARAGRAPH SEPARATOR）跟 \n、\r 不同：
    /// 它們不落在 U+0000–U+001F 的控制字元範圍內，JSONSerialization *不會*
    /// 把它們跳脫成 \uXXXX，而是照 UTF-8 原樣輸出三個位元組
    /// （U+2028 = 0xE2 0x80 0xA8，U+2029 = 0xE2 0x80 0xA9）。分幀之所以安全，
    /// 純粹是因為這三個位元組裡沒有一個等於 0x0a —— 跟「RFC 8259 控制字元
    /// 跳脫」無關，是 UTF-8 編碼本身的巧合，不是同一個機制。這裡刻意獨立
    /// 驗證，避免日後有人換掉 JSON 函式庫（例如手刻字串拼接）時，在沒被
    /// 上面幾個「控制字元」測試涵蓋到的情況下，悄悄失去這個保證。
    func testTextMessageWithUnicodeLineAndParagraphSeparatorsPreservesNDJSONFraming() throws {
        let text = "第一段\u{2028}第二段\u{2029}第三段"
        let data = InputEncoder.text(text)
        XCTAssertEqual(data.filter { $0 == 0x0a }.count, 1, "U+2028/U+2029 不可產生額外的 0x0a")
        XCTAssertEqual(try object(data)["text"] as? String, text)
    }
}
