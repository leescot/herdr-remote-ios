import Foundation
import NIOCore

/// 把連線相關的錯誤翻成使用者看得懂的句子，並判斷「這個錯誤能不能靠重新連線解決」。
///
/// 起因是使用者在真機上看到列表頂端出現一條橘色警告寫著 **`notFound`** ——
/// 那是 `ChannelPipelineError.notFound`（NIOCore：「ChannelHandler was not found」）
/// 被 `String(describing:)` 直接畫到畫面上。連線閒置死掉之後，poller 每 3 秒
/// 拿著已經拆掉的 pipeline 去 `run()`，就是這個結果。對使用者來說那是一個
/// 沒有任何意義的英文字，而且畫面上沒有任何辦法復原（R61）。
///
/// **兩層設計，刻意不追求窮舉**：NIO / NIOSSH 的錯誤型別很多，任何對照表都
/// 一定會漏。所以已知的幾類給完整中文，其餘保留原文**但一定補上一句可行動的
/// 中文**——光禿的 enum case 名不准單獨出現在畫面上。
enum ConnectionErrorPresentation {
    struct Presentation: Equatable {
        /// 給使用者看的訊息。永遠是中文開頭，永遠可讀。
        let message: String
        /// 這個錯誤是否可能靠「重新連線」解決。決定畫面上要不要給重連按鈕。
        let canReconnect: Bool
        /// 我們**確定**底層連線已經死了（不是「也許」）。
        ///
        /// 跟 `canReconnect` 分開的理由很具體：下拉重整是使用者的「刷新」手勢，
        /// 只有在確定連線已死時才可以把它升級成「重建 transport」——重建會跳
        /// Face ID，為了一個 snapshot 解析錯誤就彈生物辨識是不能接受的。
        /// 未知錯誤 `canReconnect` 是 true（按鈕給他按）但這個是 false
        /// （不主動升級他的下拉動作）。
        let isTransportDead: Bool
    }

    /// 判斷這個錯誤代表「連線已經死了」。
    ///
    /// 用**型別**判斷，不要用字串比對 —— `KeychainError.notFound` 與
    /// `ChannelPipelineError.notFound` 的 `String(describing:)` 都是 `"notFound"`，
    /// 但兩者的處置完全不同（一個要重新匯入金鑰，一個要重連）。
    static func isTransportDead(_ error: Error) -> Bool {
        switch error {
        case TransportError.notConnected, TransportError.channelClosed:
            return true
        case ChannelPipelineError.notFound, ChannelPipelineError.alreadyRemoved:
            // 連線死掉之後 pipeline 上的 handler 已經被拆掉，再去用它就是這個。
            return true
        case is IOError:
            // broken pipe / connection reset 之類。
            return true
        case ChannelError.ioOnClosedChannel, ChannelError.alreadyClosed,
             ChannelError.outputClosed, ChannelError.inputClosed:
            return true
        default:
            return false
        }
    }

    static func present(_ error: Error) -> Presentation {
        if case TransportError.hostKeyRejected = error {
            // 既有訊息，一字不改；**不要**把 host key 內容印出來（spec §安全）。
            return Presentation(
                message: "遠端主機的 host key 已變更，為安全起見連線已中止。"
                    + "這可能代表主機重灌或 sshd 重新產生了金鑰，也可能是中間人攻擊——"
                    + "請先在 Mac 上確認 host key 沒有異常後再處理。",
                canReconnect: false, isTransportDead: false
            )
        }
        if case TransportError.authenticationFailed = error {
            return Presentation(message: "認證失敗，請重新匯入 SSH 金鑰。",
                                canReconnect: false, isTransportDead: false)
        }
        if case TransportError.timedOut = error {
            return Presentation(
                message: "連線逾時。請確認手機與開發機都在同一個 Tailscale 網路上，然後重新連線。",
                canReconnect: true,
                // 逾時之後那條連線多半已經沒救了，下拉時直接重建比再打一次快。
                isTransportDead: true
            )
        }
        if case TransportError.commandFailed(let status, let stderr) = error {
            // 這是遠端真的執行了指令但失敗 —— 連線是好的，重連不會有幫助。
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return Presentation(
                message: "遠端指令執行失敗（結束碼 \(status)）。"
                    + (detail.isEmpty ? "" : "\n\(detail)"),
                canReconnect: false, isTransportDead: false
            )
        }
        if isTransportDead(error) {
            return Presentation(message: "與開發機的連線已中斷，請重新連線。",
                                canReconnect: true, isTransportDead: true)
        }
        // 沒見過的錯誤：**保留原文給開發者查，但前面一定有一句中文**。
        // 原文放在第二行是因為它對使用者沒有意義，卻是我們日後查問題的唯一線索。
        return Presentation(
            message: "連線可能已中斷，請重新連線。\n（\(String(describing: error))）",
            canReconnect: true,
            // 我們不知道 —— 所以不主動把使用者的下拉升級成重建（會跳 Face ID）。
            isTransportDead: false
        )
    }
}
