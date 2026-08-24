import Foundation

/// 連線的宏觀狀態。`TerminalScreen` 依此決定要顯示什麼（重連中的 overlay）
/// 或做什麼（`.givenUp` 時退回列表）。
enum ConnectionState: Equatable {
    case live
    case reconnecting(attempt: Int)
    /// 重試次數用盡。畫面應退回列表，由使用者重新點選進入。
    case givenUp(String)
}

/// 有限次數的重試。刻意不做無限退避 —— 手機長時間持有背景 SSH 連線既耗電，
/// 也讓 Mac 上的 pane 一直維持在手機尺寸。試幾次不成就放掉，退回列表。
///
/// **重要**：`SSHTransport.connect()` 失敗時會關掉自己的 `EventLoopGroup`，
/// 因此每次重試都必須**建立新的 `SSHTransport` 實例**，不能重用同一個。
/// `TerminalScreenLoader.reconnectChannel(agent:geometry:)` 就是這樣做的：
/// 每次呼叫都是全新的 `SSHTransport(credentials:validateHostKey:)`。
struct ReconnectPolicy {
    private let delays: [Duration]

    init(delays: [Duration] = [.seconds(1), .seconds(2), .seconds(4)]) {
        self.delays = delays
    }

    var maxAttempts: Int { delays.count }

    /// 回傳 nil 代表「不要再試了」。
    func delay(forAttempt attempt: Int) -> Duration? {
        let index = max(0, attempt - 1)
        guard index < delays.count else { return nil }
        return delays[index]
    }
}
