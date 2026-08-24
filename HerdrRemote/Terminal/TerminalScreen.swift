import SwiftUI

struct TerminalScreen: View {
    @ObservedObject var session: TerminalSession
    /// Q7（審查回合，Minor／順手）：`.givenUp`（重連次數用盡）退回列表時，
    /// 把真正的斷線原因傳出去（見下面 `.onChange(of: session.connectionState)`），
    /// 讓 `RootView` 能顯示給使用者看，而不是像先前的註解宣稱「由列表顯示
    /// 提示」卻其實從未真的傳過去。一般返回按鈕／進背景仍傳 `nil`。
    let onBack: (String?) -> Void

    /// 追蹤清單第 2 項（K3）：先前這個畫面沒有接 `scenePhase`，按 Home 後
    /// control channel 仍開著、Mac 端維持手機尺寸，直到使用者回 app 按返回
    /// 或整個行程被系統殺掉。spec §9 要求進背景即「還原尺寸與捲動、release」。
    @Environment(\.scenePhase) private var scenePhase

    /// 一次手勢期間的累加狀態機（`ScrollGesture.swift` 的 `ScrollDragState`）。
    /// 審查回合 M1：這個狀態機原本直接寫在下面 `onChanged` closure 裡，抽成
    /// 獨立、可測試的值型別，理由跟測試都記在 `ScrollDragState` 的宣告註解。
    @State private var dragState = ScrollDragState()

    /// 是否正在拖曳。控制器補充要求 C：捲軸只在拖曳當下顯示，見
    /// `ScrollOverlayVisibility` 的討論。
    @State private var isDragging = false

    /// 審查回合 M3：合併計時器。慢拖時如果每跨過一行（18pt 或動態算出的真實
    /// 行高）就送一則 `terminal.scroll`，Mac 端那個 pane 會被跳著捲、很吵，
    /// 上行流量也是白花的——`onChanged` 只更新 `dragState`，實際送出交給這個
    /// 週期性 Task，每 `Self.coalesceInterval` 把這段時間內累積的淨行數送出
    /// **一則**。
    @State private var coalesceTask: Task<Void, Never>?

    /// 草稿與 focus 上提到這裡（R46）：片語 Menu 要寫得進輸入框、`⌨` 要收得起
    /// 鍵盤，兩者都在 `KeyBar` 上，而 `KeyBar` 與 `PromptField` 是兄弟 view，
    /// 狀態只能放在共同的父層。
    @State private var draft = ""
    @FocusState private var promptFocused: Bool

    /// 50–100ms 之間取一個值：太短起不到合併效果（跟每行都送差不多），太長
    /// 使用者會覺得畫面跟手指脫節。
    private static let coalesceInterval: Duration = .milliseconds(70)

    var body: some View {
        VStack(spacing: 0) {
            header
            TerminalHost(terminalView: session.terminalView)
                .background(.black)
                .overlay(alignment: .trailing) {
                    if ScrollOverlayVisibility.isVisible(canScroll: session.canScroll, isDragging: isDragging) {
                        ScrollOverlay(offset: session.scrollOffset, maximum: session.maxScrollback)
                    }
                }
                .overlay {
                    if case .reconnecting(let attempt) = session.connectionState {
                        VStack(spacing: 8) {
                            ProgressView()
                            Text("重連中…（第 \(attempt) 次，共 \(ReconnectPolicy().maxAttempts) 次）")
                                .font(.caption)
                        }
                        .padding(16)
                        .background(.ultraThinMaterial, in: .rect(cornerRadius: 12))
                    }
                }
                .gesture(scrollGesture)
            KeyBar(
                onKey: { key in Task { await session.press(key) } },
                onDismissKeyboard: { promptFocused = false },
                // R45：片語**只填草稿**，不送 PTY，也刻意不把 focus 搶過來 ——
                // 使用者選片語是為了看一眼再送，鍵盤這時跳出來只會擋住終端。
                onPhrase: { item in draft = Phrases.apply(item, replacing: draft) },
                // R64：「更多」選單裡的斜線指令直接送出，走跟 ▶ 同一條
                // `submit()`（文字與 Enter 分兩則，見 R58）。
                onCommand: { command in Task { await session.submit(command) } }
            )
            PromptField(text: $draft, focused: $promptFocused) { text in
                Task { await session.submit(text) }
            }
        }
        .navigationBarBackButtonHidden(true)
        .task { await session.attach() }
        .onDisappear { Task { await session.detach() } }
        // 重試次數用盡：直接退回列表，`.givenUp` 本身不需要畫面——真正的
        // 斷線原因透過 onBack(reason) 交給列表顯示（Q7）。
        .onChange(of: session.connectionState) { _, state in
            if case .givenUp(let reason) = state {
                Task { await session.detach(); onBack(reason) }
            }
        }
        // 追蹤清單第 2 項（K3）：進背景立即還原尺寸／捲動、release，並退回
        // 列表——`detach()` 本身已冪等，重複呼叫安全。
        .onChange(of: scenePhase) { _, phase in
            guard phase == .background else { return }
            Task { await session.detach(); onBack(nil) }
        }
    }

    /// 控制器補充要求 D：`TerminalHost` 底下的 `TerminalView` 為了唯讀畫布把
    /// `isUserInteractionEnabled` 設成 `false`，但這不影響掛在祖先 view 上的
    /// SwiftUI `.gesture()`——沒被 `terminalView` 吃掉的觸控會落到它的祖先
    /// （也就是這裡掛 `.gesture()` 的那層）。這點已經用真的
    /// `UIHostingController` + `hitTest` 實測過，見
    /// `TerminalScreenGestureHostingTests`，不是憑空假設；該測試在審查回合
    /// M2 收窄過斷言範圍，細節見那個檔案跟 task-11-report.md 的 M2 節。
    ///
    /// 控制器補充要求 G：位移換算成行數、方向該往哪邊、該不該顯示捲軸，都是
    /// 純邏輯，抽進 `ScrollGesture`／`ScrollDragState`，這裡只負責接線跟维護
    /// `dragState`/`isDragging`/`coalesceTask` 這幾個 UI 狀態。
    ///
    /// 順手修的 minor：水平方向為主的拖曳（例如使用者想左右滑）不該被當成
    /// 捲動——只有垂直位移嚴格大於水平位移才接受。
    private var scrollGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                // 控制器補充要求 A：沒有 scrollback 的 pane 不接受上滑手勢——
                // 這裡提早 return，不送任何 scroll 訊息，也不進入拖曳狀態，
                // `ScrollOverlayVisibility` 因此也不會顯示捲軸。
                guard session.canScroll else { return }
                guard ScrollGesture.isVerticallyDominant(translation: value.translation) else { return }
                if !isDragging {
                    isDragging = true
                    dragState = ScrollDragState(lineHeight: currentLineHeight())
                    startCoalesceLoop()
                }
                dragState.onChanged(translationHeight: value.translation.height)
            }
            .onEnded { _ in
                stopCoalesceLoopAndFlushRemainder()
            }
    }

    /// 控制器補充要求 M4：動態算出真實行高，取代寫死的 18pt。
    /// `TerminalView.cellDimension` 是 SwiftTerm internal 拿不到，但
    /// `bounds.height`（`UIView` 公開）跟 `terminal.rows`（`public
    /// private(set)`）都是 public API，兩者相除就能反推，見
    /// `ScrollGesture.lineHeight(viewportHeight:rows:)` 的完整討論。
    private func currentLineHeight() -> CGFloat {
        ScrollGesture.lineHeight(viewportHeight: session.terminalView.bounds.height, rows: session.terminal.rows)
    }

    private func startCoalesceLoop() {
        coalesceTask?.cancel()
        coalesceTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.coalesceInterval)
                guard !Task.isCancelled else { return }
                flushPending()
            }
        }
    }

    /// `onEnded`：合併計時器停掉，但**不能吞掉**這段時間內還沒送出的殘餘——
    /// 立刻 `flushPending()` 一次，再把 `dragState` 歸零。
    private func stopCoalesceLoopAndFlushRemainder() {
        coalesceTask?.cancel()
        coalesceTask = nil
        flushPending()
        dragState.reset()
        isDragging = false
    }

    private func flushPending() {
        guard let step = dragState.flush() else { return }
        Task { await session.scroll(step.direction, lines: step.lines) }
    }

    private var header: some View {
        HStack {
            Button(action: { Task { await session.detach(); onBack(nil) } }) {
                Label("返回", systemImage: "chevron.left").labelStyle(.titleAndIcon)
            }
            Spacer()
            Text(session.agent.title).font(.caption).lineLimit(1)
            Spacer()
            Button { Task { await session.toggleSize() } } label: {
                Text("\(session.terminal.cols)×\(session.terminal.rows)")
                    .font(.caption.monospaced())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }
}
