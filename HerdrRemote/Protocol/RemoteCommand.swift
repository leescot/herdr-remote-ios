import Foundation

/// 遠端 herdr 的呼叫組裝。
///
/// 路徑集中在這裡，而且**必須是絕對路徑** —— SSH 的非互動式 shell 不會載入
/// `.zshrc` / `.bash_profile`，PATH 裡通常沒有 Homebrew 的目錄，寫成 `herdr`
/// 會得到 `command not found`。實際路徑來自 `Config/Local.xcconfig`
/// （見 `AppConfiguration`），在那台 Mac 上跑 `which herdr` 就知道。
enum RemoteCommand {
    static let herdrPath = AppConfiguration.herdrBinaryPath

    static func snapshot() -> [String] {
        [herdrPath, "api", "snapshot"]
    }

    /// --cols / --rows 必須帶該 pane 的實際尺寸；省略會把 Mac 上的畫面改成 120x40。
    ///
    /// 同一 pane 同時只允許一條 control 連線。第二條會立刻收到 terminal.closed，
    /// 此時帶 takeover 重試即可踢掉前一個 client（不會影響 Mac 上 TUI 的焦點）。
    static func control(paneID: String, cols: Int, rows: Int, takeover: Bool = false) -> [String] {
        var argv = [herdrPath, "terminal", "session", "control", paneID,
                    "--cols", String(cols), "--rows", String(rows)]
        if takeover { argv.append("--takeover") }
        return argv
    }

    static func isAttachConflict(_ reason: String) -> Bool {
        reason.contains("already has an attached client")
    }
}
