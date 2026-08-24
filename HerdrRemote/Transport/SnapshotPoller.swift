import Foundation
import SwiftUI

@MainActor
final class SnapshotPoller: ObservableObject {
    @Published private(set) var groups: [WorkspaceGroup] = []
    /// 最近一次 poll 失敗的呈現方式（訊息 + 能不能重連）。
    ///
    /// R61：原本這裡是 `String?`，內容是 `String(describing: error)` ——
    /// 使用者因此在畫面上看到光禿的 `notFound`。現在存的是分類過的結果，
    /// 讓 UI 能同時決定「顯示什麼句子」與「要不要給重新連線按鈕」。
    @Published private(set) var lastError: ConnectionErrorPresentation.Presentation?

    private let runner: any CommandRunner
    private let interval: Duration
    private var task: Task<Void, Never>?

    init(runner: any CommandRunner, interval: Duration = .seconds(3)) {
        self.runner = runner
        self.interval = interval
    }

    /// 防重入：`SessionListView.task` 跟 `scenePhase == .active` 的監看都可能各自
    /// 呼叫一次（見 F1：spec §5.1 要求 poll 僅在前景執行，`.task`/`.onDisappear`
    /// 只對應 view 進出導覽階層、不會在 app 進背景時觸發，所以另外綁了
    /// `scenePhase`）。`self` 是 `@MainActor`，這個 guard-then-assign 在同一次
    /// 呼叫棧內同步完成，不會被另一次 `start()` 呼叫插隊，所以第二次呼叫穩定是
    /// no-op（見 SnapshotPollerTests.testStartCalledTwiceDoesNotCreateSecondLoop）。
    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshOnce()
                guard let interval = self?.interval else { return }
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// 進背景就停止 poll，不在使用者看不到的時候消耗網路與電力。
    ///
    /// 這裡的迴圈結構本身是單一 Task 依序 `await refreshOnce()` 再排下一次
    /// `sleep`，所以就算某次 `run()` 耗時超過 `interval`（網路慢），也不會疊出
    /// 兩個同時進行中的請求——下一次 poll 必須等這一次真正完成才會開始（見
    /// testSlowRunDoesNotOverlapWithNextPoll）。`stop()` 呼叫 `task?.cancel()`
    /// 之後，若當下正好卡在 `refreshOnce()` 裡等一個 cancellation-aware 的
    /// 呼叫（例如 `SSHTransport.run()` 底層的 `collectedOutput()`，或這裡測試用
    /// 的 `Task.sleep`），該呼叫會盡快被打斷丟出 `CancellationError`——但這不是
    /// 保證：如果卡在不理會 Task 取消的階段（例如 nio-ssh 建立 exec channel時
    /// 內部用 unstructured Task 賽跑逾時的那一小段），要等到那個階段自然結束或
    /// 各自的逾時保底觸發（`SSHTransport.operationTimeoutSeconds`，目前 10 秒）
    /// 才會停下來。`refreshOnce()` 已特別處理「取消」不算一種要顯示給使用者的
    /// 錯誤（見下方）。
    func stop() {
        task?.cancel()
        task = nil
    }

    /// 目前處於 blocked 的 pane。`SessionListView` 用它判斷「有新的 agent 開始
    /// 等你」以觸發 haptic（spec §5.1／§8.1）——比較集合差異，而不是每次 poll
    /// 都震。實際的「新出現」判斷抽在 `BlockedTransition.newlyBlocked(previous:current:)`。
    var blockedPaneIDs: Set<String> {
        Set(groups.flatMap(\.agents).filter { $0.status == .blocked }.map(\.paneID))
    }

    /// 追蹤清單第 3 項（R29）：`TerminalSession.detach()` 刻意不清 debt——
    /// `scrollOffset` 是本地估計值，可能少捲。這裡用「這次 poll 拿到的真實
    /// `offset_from_bottom`」結算：已經是 0 就直接銷帳；還沒到底就開一條
    /// 短命 control channel 把它捲回去。
    ///
    /// Task 14 審查追加（P2）：`open()` 回傳成功**不**代表銷帳。agent 持續
    /// 輸出時，從「這次 poll 讀到 offset」到「送出 scroll down」之間畫面
    /// 還會再漂（實測過 2.5 秒漂 216 行）——如果 `open()` 一成功就銷帳，
    /// 可能剛好少捲了卻照樣被清掉，而且債務一旦清除就再也不會重試，殘留
    /// 就永遠留在 Mac 上。所以銷帳的唯一條件收斂成「這次 snapshot 讀到的
    /// `offset_from_bottom` 就是 0」：`open()` 這條路徑只負責送出補救指令，
    /// 驗證交給下一輪 poll 用新的 snapshot 判斷——若那時還沒歸零，`debts`
    /// 仍然記著這筆，下一輪會再試一次。
    ///
    /// `open` 的三個參數依序是 paneID、pane 目前**真實**的 rect（不是猜的
    /// mobile geometry）、要往下捲的行數；回傳「有沒有成功捲到底」。呼叫端
    /// （`RootView`）帶的 geometry 必須是這次 snapshot 量到的當下尺寸——用
    /// 這個尺寸開 control channel 就不需要另外送 resize，補救動作本身不會
    /// 改動 pane 尺寸（controller 補充要求 E1）。
    ///
    /// `debts` 預設用 `.standard`，跟 `TerminalSession` 共用同一份持久化
    /// 儲存；改成可注入參數是為了測試不污染真實裝置的 UserDefaults。
    func settleScrollDebts(
        using open: @escaping (String, PaneGeometry, Int) async -> Bool,
        debts: ScrollDebtStore = ScrollDebtStore()
    ) async {
        for paneID in debts.debts {
            guard let entry = groups.flatMap(\.agents).first(where: { $0.paneID == paneID }) else {
                // pane 已不存在，債務失效。
                debts.clear(paneID: paneID)
                continue
            }
            guard let geometry = entry.geometry, let offset = entry.scroll?.offsetFromBottom else { continue }
            if offset == 0 {
                debts.clear(paneID: paneID)
            } else {
                // 成功也不銷帳——只送出補救指令，下一輪 poll 的新 snapshot
                // 若驗證到 offset == 0 才會走進上面那個分支清掉。
                _ = await open(paneID, geometry, offset)
            }
        }
    }

    func refreshOnce() async {
        do {
            let data = try await runner.run(RemoteCommand.snapshot())
            groups = try SnapshotParser.parse(data)
            lastError = nil
        } catch is CancellationError {
            // stop() 造成的取消不是「錯誤」——不寫入 lastError，避免進背景那一刻
            // 畫面短暫閃過一則使用者看不懂的 CancellationError 訊息。
        } catch {
            // 單次失敗保留既有列表，只顯示錯誤 —— 網路抖動不該讓畫面變空白。
            lastError = ConnectionErrorPresentation.present(error)
        }
    }
}
