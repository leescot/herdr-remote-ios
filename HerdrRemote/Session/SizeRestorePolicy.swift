import Foundation

/// Herdr 的 pane 只有一份 PTY，尺寸與捲動都是手機與 Mac 共享的狀態。
/// 這個型別決定進入／離開 pane 時要送出哪些訊息、依什麼順序。
///
/// 不需要持久化還原：實測 client 被 SIGKILL 後，Herdr server 約 0.75 秒
/// 會偵測到 client 消失並自行還原 viewport。但捲動不會自動還原，而且會持續
/// 往上漂（agent 每輸出一行就再往上加一），所以 `onDetach` 必須在連線還活著時
/// 先把畫面捲回底部，尺寸的還原則是保險 —— 就算漏送，server 端也會兜底。
struct SizeRestorePolicy {
    let original: PaneGeometry

    init(original: PaneGeometry) {
        self.original = original
    }

    /// 連線時帶原始尺寸，讓 Mac 上的畫面在連線那一刻不受影響。
    var attachGeometry: PaneGeometry { original }

    /// mobile 由 TerminalView 佈局後量得，因此以參數傳入而非由 policy 保管。
    func onAttach(mobile: PaneGeometry) -> [Data] {
        mobile == original ? [] : onResize(to: mobile)
    }

    /// 離開 pane：先把捲動位置還原到底部（不會自動還原，必須趁連線還活著送），
    /// 再還原尺寸（server 端有 ~0.75 秒的兜底機制，這裡送出只是加速/保險），
    /// 最後才 release 控制權。順序不可調換 —— release 之後就再也送不到訊息了。
    ///
    /// - Parameter margin: 審查回合 K1：`scrollOffset` 是呼叫端（`TerminalSession`）
    ///   本地累加出來的估計值，**不是** snapshot 當下的即時真實 offset。使用者停在
    ///   歷史位置時，agent 每輸出一行，真實 offset 就 +1（實測 2.5 秒可以漂
    ///   200+ 行）；本地估計值只在使用者主動 `scroll()` 時才更新，永遠追不上這個
    ///   漂移，所以單送 `scrollOffset` 常常「少捲」，Mac 端停在歷史位置繼續往上漂。
    ///
    ///   實測 herdr 對「送太多」下捲量的容忍度：適度超量會被 clamp 到底部
    ///   （offset 5 送 `down 6` → 變成 0）；但荒謬的超大值會被**整個忽略**
    ///   （送 `down 99999`，offset 完全不動）。所以不能用超大值偷懶，必須送一個
    ///   溫和的 margin——呼叫端傳「手機當下 viewport 的 rows」（通常幾十行），
    ///   在「大機率真的捲得到底」跟「不要大到被 herdr 整個忽略」之間取平衡。
    ///
    ///   **這只是 best-effort**：drift 仍然可能超過這個 margin（例如使用者在
    ///   detach 前很久就開始往回捲、或 agent 輸出特別快）。權威修復是 Task 13 的
    ///   `ScrollDebtStore`，用 snapshot 的即時真實 `offset_from_bottom` 結算，
    ///   不是靠「本地估計值 + 猜測的 margin」這種盡力而為的做法。
    ///
    ///   預設 0（等同沒有 margin），維持既有呼叫端／測試（`onDetach(scrollOffset:)`）
    ///   的行為不變。
    func onDetach(scrollOffset: Int, margin: Int = 0) -> [Data] {
        var messages: [Data] = []
        if scrollOffset > 0 {
            messages.append(InputEncoder.scroll(.down, lines: scrollOffset + max(margin, 0)))
        }
        messages.append(InputEncoder.resize(cols: original.cols, rows: original.rows))
        messages.append(InputEncoder.release())
        return messages
    }

    func onResize(to target: PaneGeometry) -> [Data] {
        [InputEncoder.resize(cols: target.cols, rows: target.rows)]
    }
}
