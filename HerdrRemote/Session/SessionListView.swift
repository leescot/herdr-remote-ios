import SwiftUI

struct SessionListView: View {
    @ObservedObject var poller: SnapshotPoller
    /// Q7（審查回合，Minor／順手）：終端畫面因為 `.givenUp`（重連次數用盡）
    /// 退回列表時的斷線原因，由 `RootView` 傳入。`nil` 時完全不顯示這個
    /// section——一般的返回按鈕／進背景退回列表不算「意外」，不需要說明。
    let notice: String?
    /// R61：重建整條連線。列表自己**做不到**這件事 —— `SnapshotPoller` 的 runner
    /// 是建構時傳進來的那個 `SSHTransport`，而只有 app 層拿得到
    /// `AppConfiguration.credentials()`。所以這裡只負責觸發。
    let onReconnect: () async -> Void
    /// 換 SSH 金鑰。委派上去的理由跟 `onReconnect` 一樣：列表拿不到
    /// `AppConfiguration.credentials()`，也不能自己放掉 transport。
    let onChangeKey: () -> Void
    let onSelect: (AgentEntry) -> Void

    @State private var showingSettings = false
    @Environment(\.scenePhase) private var scenePhase

    /// R59：摺疊狀態。`@State` 只是畫面用的鏡像，真正的來源是
    /// `WorkspaceCollapseStore`（`UserDefaults`）—— 兩者在 `.task` 與每次
    /// 切換時同步。放 `@State` 是因為 `UserDefaults` 不會觸發 SwiftUI 更新。
    @State private var collapsed: Set<String> = []
    private let collapseStore: WorkspaceCollapseStore

    init(poller: SnapshotPoller,
         notice: String? = nil,
         collapseStore: WorkspaceCollapseStore = WorkspaceCollapseStore(),
         onReconnect: @escaping () async -> Void = {},
         onChangeKey: @escaping () -> Void = {},
         onSelect: @escaping (AgentEntry) -> Void) {
        self.poller = poller
        self.notice = notice
        self.collapseStore = collapseStore
        self.onReconnect = onReconnect
        self.onChangeKey = onChangeKey
        self.onSelect = onSelect
    }

    var body: some View {
        List {
            if let notice {
                Section {
                    Label(notice, systemImage: "arrow.uturn.backward.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let error = poller.lastError {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(error.message, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        // R61：**只有訊息沒有出路**是原本最大的問題 —— 連線死掉之後
                        // 使用者只能把 app 殺掉重開。有救的錯誤一律附一顆按鈕。
                        if error.canReconnect {
                            Button {
                                Task { await onReconnect() }
                            } label: {
                                Label("重新連線", systemImage: "arrow.clockwise")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            ForEach(poller.groups) { group in
                Section {
                    // R59：摺疊只是不畫內容，不是把 group 從清單拿掉 ——
                    // header 必須永遠在，否則使用者摺起來之後就再也找不到它了。
                    if !collapsed.contains(group.workspaceID) {
                        ForEach(group.agents) { agent in
                            Button { onSelect(agent) } label: { row(agent) }
                                .buttonStyle(.plain)
                        }
                    }
                } header: {
                    sectionHeader(group)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Herdr Remote")
        // 標題用 inline 而不是預設的 large：large 標題會自己佔一整排，
        // toolbar 的按鈕被推到它「上面」那條窄列去，跟標題不同排。
        // inline 讓標題與齒輪落在同一排（使用者指定齒輪要在標題那排的最右側）。
        // 代價是標題字變小、置中，不再是那個大字 —— 這是刻意的取捨。
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("設定")
            }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView(onChangeKey: onChangeKey)
        }
        // R61：下拉在**確定連線已死**時升級成重建，否則維持一般重整。
        // 兩種失敗不能混：對著已經拆掉的 pipeline 再 refreshOnce() 一次只會
        // 拿到同一個錯誤；反過來，為了一個 snapshot 解析錯誤就重建 transport
        // 會跳 Face ID，那是不能接受的（所以用 isTransportDead 而不是
        // canReconnect —— 未知錯誤給按鈕但不主動升級下拉）。
        .refreshable {
            if poller.lastError?.isTransportDead == true {
                await onReconnect()
            } else {
                await poller.refreshOnce()
            }
        }
        .task {
            collapsed = collapseStore.collapsed
            poller.start()
        }
        // 每次收到新的 snapshot 就把已經不存在的 workspace 銷帳，避免 id
        // 在 UserDefaults 裡累積。**空 snapshot 不做** —— 剛連上還沒收到資料
        // 時 groups 是空的，那時 prune 會把使用者摺好的一整份設定清光
        // （見 WorkspaceCollapseStoreTests.testPruneWithEmptySetWipesEverything）。
        .onChange(of: poller.groups.map(\.workspaceID)) { _, ids in
            guard !ids.isEmpty else { return }
            collapseStore.prune(existing: Set(ids))
            collapsed = collapseStore.collapsed
        }
        .onDisappear { poller.stop() }
        // .task/.onDisappear 只對應 view 進出導覽階層，不會在 app 進背景時觸發。
        // spec §5.1 要求「poll 僅在前景執行」，必須另外綁 scenePhase。
        // start() 已有 guard task == nil 防重入，.task 與 .active 同時觸發
        // 不會跑出兩個迴圈（見 SnapshotPollerTests.testStartCalledTwiceDoesNotCreateSecondLoop）。
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:     poller.start()
            case .background: poller.stop()
            default:          break
            }
        }
        // spec §5.1／§8.1：blocked 代表 agent 在等使用者回應，要附加 haptic。
        // 只在「新出現的 blocked」才震動——否則每 3 秒 poll 一次會一直震。
        // 判斷邏輯抽在 BlockedTransition.newlyBlocked(previous:current:)，可脫離
        // View 單獨測試（見 BlockedTransitionTests）。
        .onChange(of: poller.blockedPaneIDs) { previous, current in
            guard !BlockedTransition.newlyBlocked(previous: previous, current: current).isEmpty else { return }
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
    }

    /// 可點的 section header。整條都是 hit 區域（不只 chevron），
    /// 小螢幕上只給箭頭那幾點的話很難按。
    private func sectionHeader(_ group: WorkspaceGroup) -> some View {
        let isCollapsed = collapsed.contains(group.workspaceID)
        return Button {
            collapseStore.setCollapsed(!isCollapsed, for: group.workspaceID)
            collapsed = collapseStore.collapsed
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                Text(group.label)
                Spacer()
                // 摺起來之後看不到內容，數量是唯一還看得到的線索 ——
                // 「這一份摺疊的裡面還有幾個 agent」。
                if isCollapsed {
                    Text("\(group.agents.count)")
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(group.label)
        .accessibilityValue(isCollapsed ? "已摺疊，\(group.agents.count) 個 agent" : "已展開")
        .accessibilityHint("點兩下切換摺疊")
    }

    private func row(_ agent: AgentEntry) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(agent.status.indicatorColor)
                .frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.title).lineLimit(1)
                Text(SnapshotParser.subtitle(for: agent))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }
}
