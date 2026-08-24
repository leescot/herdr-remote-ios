import SwiftUI

struct RootView: View {
    @StateObject private var poller: SnapshotPoller
    @State private var selected: AgentEntry?
    /// Q7（審查回合，Minor／順手）：`.givenUp` 真正的斷線原因（見
    /// `TerminalScreenLoader.onBack`／`TerminalScreen` 的 `.onChange(of:
    /// session.connectionState)`）。之前 `onBack()` 不帶任何參數，`selected
    /// = nil` 讓畫面跳回列表，但「為什麼跳回來」完全沒有傳出去——使用者體驗
    /// 是畫面自己跳回列表、沒有任何說明。這裡存著給 `SessionListView` 顯示。
    @State private var disconnectNotice: String?
    let transport: SSHTransport

    @Environment(\.scenePhase) private var scenePhase
    @State private var backgroundedAt: Date?

    /// Task 13 使用者明確指定的行為：背景超過 5 分鐘就放掉連線，回前景時停在
    /// 列表——手機長時間持有背景 SSH 連線既耗電，也讓 Mac 上的 pane（若仍
    /// 有任何 control channel 開著）一直維持在手機尺寸。
    ///
    /// 可注入（預設仍是 5 分鐘）純粹是為了測試：`RootViewBackgroundReconnectTests`
    /// 用極短的寬限時間驅動真的 `.onChange(of: scenePhase)`，不需要真的等
    /// 5 分鐘。
    private let backgroundGrace: TimeInterval

    /// Q1（審查回合，Critical）：背景超過 `backgroundGrace` 後回前景，交給
    /// 呼叫端（`HerdrRemoteApp.reconnectAfterBackground`）重建一個全新、已
    /// 連線的 `SSHTransport`。原本這裡直接呼叫 `transport.disconnect()`，
    /// 但**沒有任何地方會重新 `connect()`**——`SSHTransport` 是這個 view 的
    /// `let` 常數，`disconnect()` 之後這個 actor 的 `EventLoopGroup` 已經
    /// shutdown（見 R27），回前景後 `SnapshotPoller` 會永遠撞
    /// `TransportError.notConnected`，使用者只能強制關閉 app。`RootView`
    /// 本身不持有、也不知道怎麼建立新的 `SSHTransport`（那需要
    /// `AppConfiguration.credentials()`／`validateHostKey`，都是 app 層級
    /// 的設定），所以把「重新連線」整件事委派給呼叫端，這裡只負責偵測
    /// 「該重連了」跟退回列表兩件事。
    ///
    /// R61：這個閉包現在有**兩個觸發點** —— 背景逾時（自動），以及使用者在
    /// 列表上點「重新連線」／在連線已死的狀態下下拉重整（手動）。委派的理由
    /// 兩邊一樣：只有 app 層拿得到 `AppConfiguration.credentials()`。
    let onReconnect: () async -> Void

    /// R66：使用者從設定頁要求換 SSH 金鑰。跟 `onReconnect` 一樣委派給
    /// app 層 —— 換鑰必須先放掉 transport，而只有 app 層持有它。
    let onChangeKey: () -> Void

    init(
        transport: SSHTransport,
        backgroundGrace: TimeInterval = 300,
        onReconnect: @escaping () async -> Void,
        onChangeKey: @escaping () -> Void = {}
    ) {
        self.transport = transport
        self.backgroundGrace = backgroundGrace
        self.onReconnect = onReconnect
        self.onChangeKey = onChangeKey
        _poller = StateObject(wrappedValue: SnapshotPoller(runner: transport))
    }

    var body: some View {
        NavigationStack {
            SessionListView(
                poller: poller,
                notice: disconnectNotice,
                onReconnect: { await onReconnect() },
                onChangeKey: onChangeKey
            ) { agent in
                disconnectNotice = nil
                selected = agent
            }
            .navigationDestination(item: $selected) { agent in
                TerminalScreenLoader(agent: agent, transport: transport) { reason in
                    disconnectNotice = reason.map { "「\(agent.title)」的連線已結束：\($0)" }
                    selected = nil
                }
            }
        }
        // Task 8 已經在 SessionListView 綁 scenePhase 做基本的 poller start/
        // stop；這裡只額外加「背景太久就放掉連線」的邏輯，不重複實作那部分。
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                if let since = backgroundedAt, Date().timeIntervalSince(since) > backgroundGrace {
                    selected = nil
                    Task { await onReconnect() }
                }
                backgroundedAt = nil
            case .background:
                backgroundedAt = Date()
            default:
                break
            }
        }
        // 追蹤清單第 3 項（R29）：每次列表拿到新的 snapshot，就檢查有沒有
        // 記在案、還沒真正捲回底部的 pane，用這次 snapshot 的即時真實
        // offset_from_bottom 結算——detach() 本身不清 debt，見
        // TerminalSession.scroll()／SnapshotPoller.settleScrollDebts 的註解。
        .onChange(of: poller.groups) { _, _ in
            Task { await poller.settleScrollDebts(using: settleScrollDebt) }
        }
    }

    /// 補救動作本身不能造成新的傷害（controller 補充要求 E1）：`geometry` 是
    /// 呼叫端（`settleScrollDebts`）從**這次 snapshot** 讀到的 pane 當下真實
    /// rect，不是猜測值；用它開 control channel 就不需要另外送
    /// `terminal.resize`，全程只送 `terminal.scroll(down)` + `terminal.release`。
    /// 不帶 `--takeover`：若這個 pane 目前正被別的裝置（例如 Mac 上另一個
    /// herdr client）控制中，`openControlChannel` 會直接失敗，這裡當成
    /// 「這次結算不了，留給下一輪 poll 再試」而不是搶走別人的連線。
    private func settleScrollDebt(paneID: String, geometry: PaneGeometry, offset: Int) async -> Bool {
        do {
            let argv = RemoteCommand.control(paneID: paneID, cols: geometry.cols, rows: geometry.rows)
            let channel = try await transport.openControlChannel(argv: argv)
            try await channel.send(InputEncoder.scroll(.down, lines: offset))
            try await channel.send(InputEncoder.release())
            await channel.close()
            return true
        } catch {
            return false
        }
    }
}

/// 控制器補充要求 D：`SessionListView` 在 `.onDisappear` 停止輪詢
/// （進到這個畫面時）、在 `.task` 重新 `start()`（退回列表時）。這裡不需要
/// 額外呼叫 `refreshOnce()` ——`SnapshotPoller.start()` 的迴圈是
/// 「先 `await refreshOnce()`、再 `sleep(interval)`」，所以退回列表時
/// `.task` 重新觸發 `start()` 會立刻做一次 refresh，等待的只是一次網路
/// 往返（見 SnapshotPollerTests.testRestartAfterStopRefreshesImmediately），
/// 不是完整的 3 秒輪詢間隔。停留在終端畫面期間也不再消耗輪詢的網路／SSH
/// 資源，這是刻意的取捨（使用者當下看不到列表）。
struct TerminalScreenLoader: View {
    let agent: AgentEntry
    let transport: SSHTransport
    /// Q7：`reason` 非 nil 代表這次退回列表是因為 `.givenUp`（重連次數用盡）
    /// ——把真正的斷線原因往上交給 `RootView` 顯示，不再是使用者體感上「畫面
    /// 自己跳回列表、沒有任何說明」。一般返回按鈕／背景逾時仍傳 nil。
    let onBack: (String?) -> Void

    @State private var session: TerminalSession?
    @State private var failure: String?

    /// 追蹤清單第 1 項：`maxScrollback` 只在 attach() 當下量一次就凍結，長時間
    /// 停留在吵的 pane 會讓 `scroll()` 的 clamp 過早擋住往上捲。跟列表那個
    /// 「僅在前景執行」的 `SnapshotPoller` 是分開的兩件事、刻意不共用它——
    /// 那個 poller 在使用者進到這個畫面時就 `stop()` 了（見上面的長註解）。
    ///
    /// 審查回合 N2 的修正：協定上沒有「只查一個 pane」的指令（`RemoteCommand`
    /// 只有整機群的 `snapshot()` 跟單一 pane 的 `control()`），這裡實際呼叫的
    /// 是**跟列表輪詢完全相同**的 `herdr api snapshot`（約 15KB，含所有
    /// workspace／pane），只是把其他 pane 的結果丟棄、只取這個 paneID 的
    /// `scroll`。不是比列表輪詢更輕量的指令，只是**複用同一支全量指令、把
    /// 頻率降到 5 秒一次**——這是協定限制下的折衷，不是刻意設計的省流量版本。
    private static let maxScrollbackRefreshInterval: Duration = .seconds(5)

    var body: some View {
        Group {
            if let session {
                TerminalScreen(session: session, onBack: onBack)
                    .task { await pollMaxScrollback(for: session) }
            } else if let failure {
                ContentUnavailableView("無法開啟", systemImage: "xmark.octagon",
                                       description: Text(failure))
            } else {
                ProgressView("連線中…")
            }
        }
        .task { await open() }
    }

    private func open() async {
        guard session == nil else { return }
        guard let geometry = agent.geometry else {
            failure = "snapshot 沒有這個 pane 的 layout rect"
            return
        }
        do {
            // 同一 pane 只允許一條 control 連線。先照規矩來，被拒才 takeover ——
            // 直接 takeover 會無條件踢掉可能還在用的另一個 client。
            let channel = try await attach(geometry: geometry, takeover: false)
            session = makeSession(channel: channel, geometry: geometry)
        } catch TransportError.channelClosed(let reason) where RemoteCommand.isAttachConflict(reason) {
            do {
                let channel = try await attach(geometry: geometry, takeover: true)
                session = makeSession(channel: channel, geometry: geometry)
            } catch {
                failure = String(describing: error)
            }
        } catch {
            failure = String(describing: error)
        }
    }

    private func makeSession(channel: any StreamChannel, geometry: PaneGeometry) -> TerminalSession {
        let newSession = TerminalSession(agent: agent, geometry: geometry, channel: channel)
        // 追蹤清單第 4 項（R27）：每次真正嘗試重連都呼叫這個閉包，閉包內部
        // 每次都建立全新的 SSHTransport——不能重用 RootView 傳進來的共用
        // `transport`（那個給列表輪詢用，若整條 SSH 連線已經斷了，繼續在它
        // 上面開新 channel 只會拿到 TransportError.notConnected；`SSHTransport
        // .connect()` 失敗過的實例本身也已經自砸了 EventLoopGroup，見
        // ReconnectPolicy 的宣告註解）。
        newSession.reconnect = { try await Self.reconnectChannel(agent: agent, geometry: geometry) }
        return newSession
    }

    private func attach(geometry: PaneGeometry, takeover: Bool) async throws -> any StreamChannel {
        let argv = RemoteCommand.control(paneID: agent.paneID,
                                         cols: geometry.cols, rows: geometry.rows,
                                         takeover: takeover)
        return try await transport.openControlChannel(argv: argv)
    }

    /// R27 的實作：全新的 SSHTransport、全新的 connect()、全新的 control
    /// channel（帶 `--takeover`，因為舊的 channel 從我們這端的角度看已經死了，
    /// 值得搶回控制權）。回傳的 `owner` 是這個新建的 transport 本身——
    /// `TerminalSession` 必須持有它到下一次重連或 detach()，否則這個函式一
    /// 返回，`transport` 就失去所有強參照，`deinit` 會把剛建好的 channel 也
    /// 一併關掉。
    private static func reconnectChannel(
        agent: AgentEntry, geometry: PaneGeometry
    ) async throws -> (channel: any StreamChannel, owner: AnyObject) {
        let credentials = try await AppConfiguration.credentials()
        let fresh = SSHTransport(credentials: credentials, validateHostKey: AppConfiguration.validateHostKey)
        try await fresh.connect()
        let argv = RemoteCommand.control(paneID: agent.paneID,
                                         cols: geometry.cols, rows: geometry.rows,
                                         takeover: true)
        let channel = try await fresh.openControlChannel(argv: argv)
        return (channel, fresh)
    }

    /// 追蹤清單第 1 項：定期用 `herdr api snapshot` 刷新這一個 pane 的
    /// `maxScrollback`，避免它永遠停在 attach() 當下量到的值。`.task` 掛在
    /// `TerminalScreen` 這個 view 上，view 消失（返回列表／背景退避）時
    /// SwiftUI 會自動取消，不需要另外接 onDisappear。
    private func pollMaxScrollback(for session: TerminalSession) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.maxScrollbackRefreshInterval)
            guard !Task.isCancelled else { return }
            // 審查回合 N3：連線不是 .live（重連中／已放棄）時，這個 pane 的
            // scroll 狀態本來就不可靠，沒必要每 5 秒還打一次全量 snapshot。
            guard session.connectionState == .live else { continue }
            guard let data = try? await transport.run(RemoteCommand.snapshot()) else { continue }
            guard let groups = try? SnapshotParser.parse(data) else { continue }
            guard let scroll = groups.flatMap(\.agents).first(where: { $0.paneID == agent.paneID })?.scroll else {
                continue
            }
            session.refreshMaxScrollback(from: scroll)
        }
    }
}
