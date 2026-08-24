import Foundation

enum CursorKeyMode: Sendable {
    case normal
    case application
}

/// `CaseIterable` 不是為了列舉方便，而是讓 `KeyBarCatalogTests` 能拿
/// `allCases` 跟「主格 + 更多選單」對帳：新增了 case 卻沒給任何 UI 入口
/// （死碼），或同一顆鍵有兩個入口，都會變紅。手寫一份清單做不到這件事 ——
/// 漏改清單時兩邊會一起缺同一顆，測試仍然綠。
enum TerminalKey: Sendable, CaseIterable {
    case up, down, left, right
    case escape, enter, tab, ctrlC
    /// Claude Code 用 Shift+Tab 循環權限模式（auto-accept 等）。序列是 CBT（ESC [ Z）。
    /// 入口在「更多」選單裡，不在工具列主格上（R44）。
    case shiftTab
    /// 刪掉游標左邊一個字元。序列是 **DEL（0x7f）不是 BS（0x08）** ——
    /// macOS 的 PTY 預設 `erase = ^?`，readline／zsh 與多數現代 TUI 的
    /// `kbs` 也是 DEL。也**不要**送 `ESC [ 3 ~`，那是 Delete-forward
    /// （刪游標右邊），是另一顆鍵（R52）。
    ///
    /// R57 才加進來的：R43 原本決定不做，前提是「不能在 shell 行內插字，
    /// 刪字沒意義」。但 Claude Code 的 Tab 補全會**自己塞文字進去**，
    /// 沒有這顆鍵就完全清不掉，是死路而不只是不便。
    case backspace
}

enum ScrollDirection: String, Sendable {
    case up, down
}

/// 把使用者操作編碼成 herdr stdin 協定的一行 NDJSON。
///
/// stdin 只接受四種 type：terminal.input / terminal.resize / terminal.scroll /
/// terminal.release。terminal.input 的 text 與 bytes 擇一，這裡一律走 text。
enum InputEncoder {
    static func text(_ value: String) -> Data {
        line(["type": "terminal.input", "text": value])
    }

    static func key(_ key: TerminalKey, mode: CursorKeyMode) -> Data {
        text(sequence(for: key, mode: mode))
    }

    static func resize(cols: Int, rows: Int) -> Data {
        line(["type": "terminal.resize", "cols": cols, "rows": rows])
    }

    static func scroll(_ direction: ScrollDirection, lines: Int) -> Data {
        line(["type": "terminal.scroll", "direction": direction.rawValue, "lines": lines])
    }

    static func release() -> Data {
        line(["type": "terminal.release"])
    }

    // MARK: 內部

    /// 方向鍵在 application cursor key mode（DECCKM）下必須送 SS3 而非 CSI，
    /// 否則 agent TUI 的選單不會有反應。
    private static func sequence(for key: TerminalKey, mode: CursorKeyMode) -> String {
        let introducer = mode == .application ? "\u{1b}O" : "\u{1b}["
        switch key {
        case .up:     return introducer + "A"
        case .down:   return introducer + "B"
        case .right:  return introducer + "C"
        case .left:   return introducer + "D"
        case .escape:   return "\u{1b}"
        case .enter:    return "\r"
        case .tab:      return "\t"
        case .ctrlC:    return "\u{03}"
        case .shiftTab: return "\u{1b}[Z"
        // 跟 .tab／.ctrlC／.shiftTab 一樣**不吃 introducer** —— 只有四個方向鍵
        // 受 DECCKM 影響。改這個 switch 時不要「順手」把它併進方向鍵那一組。
        case .backspace: return "\u{7f}"
        }
    }

    /// 產生一行 JSON + 換行。
    ///
    /// 協定是 NDJSON：一則訊息一行，訊息內不可有內嵌換行。JSONSerialization
    /// 依 RFC 8259 會把字串裡的 U+0000–U+001F 控制字元（含 \n、\r）都跳脫成
    /// \uXXXX / \n / \r 等序列，不會產生原始的 0x0a byte，所以就算使用者輸入
    /// 本身含換行、ESC 或其他控制字元，也不會破壞行的邊界 —— 這裡附加的 0x0a
    /// 會是整個 Data 裡唯一的一個。
    private static func line(_ object: [String: Any]) -> Data {
        var data = try! JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
        data.append(0x0a)
        return data
    }
}
