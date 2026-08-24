import Foundation
import SwiftTerm
import UIKit

@MainActor
final class TerminalSession: ObservableObject {
    @Published private(set) var scrollOffset = 0
    @Published private(set) var maxScrollback: Int

    /// alternate screen 的 pane 沒有 host scrollback，maxScrollback 會是 0
    /// （實測：grok 用 alternate screen，`max_offset_from_bottom` 恆為 0，
    /// 內容不進 host scrollback——這是終端本身的性質，app 端無解）。
    /// `scroll()` 的守衛跟 `TerminalScreen` 的捲軸／手勢都該讀這一個屬性，
    /// 不要各自重複寫一次 `maxScrollback > 0`（控制器補充要求 B：單一來源）。
    var canScroll: Bool { maxScrollback > 0 }

    @Published private(set) var isMobileSize = false
    @Published private(set) var closedReason: String?
    @Published private(set) var cursorKeyMode: CursorKeyMode = .normal

    /// Task 13：連線的宏觀狀態，驅動 `TerminalScreen` 的重連 overlay／退回列表。
    /// `.closed` 訊息（正常關閉）跟 `startPump()` 的 catch（真正的傳輸錯誤）
    /// 都會走 `beginReconnect(reason:)` 進來，先前 `closedReason` 設完全沒有
    /// UI 反應的落差就是靠這個欄位補上。
    @Published private(set) var connectionState: ConnectionState = .live

    /// `TerminalView` 的 `terminal` 屬性是 internal（`iOSTerminalView.swift:254`），
    /// 無法從外部注入 —— 若 session 自己 `Terminal(delegate:options:)` 建一顆，
    /// `TerminalView` 會另建一顆自己的，畫面永遠空白。因此改由 session 持有
    /// view，透過兩個 public 成員互動：`feed(byteArray:)` 餵資料、
    /// `getTerminal()` 讀狀態。
    let terminalView: TerminalView
    let agent: AgentEntry

    var terminal: Terminal { terminalView.getTerminal() }

    private var channel: any StreamChannel
    private let policy: SizeRestorePolicy
    private let reconnectPolicy: ReconnectPolicy
    private let debts: ScrollDebtStore
    private var pump: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var mobileGeometry: PaneGeometry?

    /// 只在「重連」時有意義：重連會建立一個全新的 `SSHTransport`（R27：舊的
    /// 因為 `connect()` 失敗過就自砸了 `EventLoopGroup`，不能重用），這個新
    /// transport 沒有其他人持有——`TerminalScreenLoader` 傳進來的 `channel`
    /// 背後的 transport 是 `RootView` 持有的共用實例，不需要在這裡額外釘住。
    /// 若不持有，`reconnect()` 回傳後這個新 transport 立刻失去所有強參照，
    /// `deinit` 的 `syncShutdownGracefully()` 會把剛建好的 channel 也一併關掉。
    private var channelOwner: AnyObject?

    /// 由呼叫端（`TerminalScreenLoader`）注入：如何取得一條全新的 channel 做
    /// 重連，連同背後需要延長生命週期的持有者（通常是新建的 `SSHTransport`）。
    /// 預設 nil：沒有注入時，`beginReconnect` 只會停在狀態轉換
    /// （`.reconnecting` → 次數用盡後 `.givenUp`），不會真的嘗試重連——測試
    /// 環境或尚未接上真正 transport 的情境用這個分支。
    var reconnect: (() async throws -> (channel: any StreamChannel, owner: AnyObject))?

    /// 控制器補充要求 G2：返回按鈕會顯式呼叫 `detach()`，接著 `onBack()` 讓
    /// `selected = nil` 觸發畫面 pop，又會讓 `TerminalScreen.onDisappear`
    /// 再呼叫一次 `detach()`。與其要求兩個呼叫端互相知道對方、只留一個入口
    /// （返回按鈕之後 UI 動畫期間仍可能有其他路徑意外再呼叫一次，例如未來
    /// Task 13 的背景/被殺情境），不如讓 `detach()` 本身冪等——第二次呼叫
    /// 直接是 no-op，不會重複送出 resize/release，也不會重複關閉 channel。
    private var detached = false

    /// 終端字級。改這個數字等於改遠端 pane 在手機連著期間的欄數，見 `init` 的
    /// 說明與 R47。
    static let terminalFontSize: CGFloat = 15

    /// 終端未上色正文的前景色（R48）。見 `init` 裡為什麼是這個值。
    static let terminalForegroundColor = UIColor(red: 229 / 255, green: 229 / 255,
                                                 blue: 229 / 255, alpha: 1)

    /// 手機上量不出合理格數時的回退值。跟 `attach()` 的回退順序有關 ——
    /// 見那邊的註解。
    private static let fallbackMobileGeometry = PaneGeometry(cols: 60, rows: 24)

    /// 從 `attach()` 抽出的純函式：`cols <= 0 || rows <= 0` 時回退，否則照量到的值。
    ///
    /// 抽成獨立、不碰 `TerminalView`／SwiftTerm 的純函式，原因跟 Channels.swift
    /// 的 `firstMessageOrThrowIfClosed` 一樣：讓這條「防禦性」分支可以脫離真的
    /// `TerminalView` 單獨測試（負向驗證 E3：拿掉這個 guard，對應測試必須變紅）。
    /// 這也是必要的 —— 實測（見 task-9-report.md F3）發現 `TerminalView` 用
    /// `TerminalSession.init` 給的固定 390×500 frame 呼叫 `layoutIfNeeded()`，
    /// 即使完全沒有加入任何 view hierarchy，也能穩定量出 53×33 這種合理格數；
    /// 就連 frame 是 `.zero` 也不會量出 `cols<=0`，而是維持 SwiftTerm 內建的
    /// 80×25 預設值。也就是說，透過真的 `TerminalView` 沒辦法可靠地讓
    /// `cols <= 0` 這個分支被走到，必須用這個純函式直接測。
    static func mobileGeometry(measuredCols: Int, measuredRows: Int) -> PaneGeometry {
        (measuredCols <= 0 || measuredRows <= 0)
            ? fallbackMobileGeometry
            : PaneGeometry(cols: measuredCols, rows: measuredRows)
    }

    /// geometry 由呼叫端傳入且**不可為 nil** —— 沒有它就不該連線。
    /// 早期版本寫 `agent.geometry ?? PaneGeometry(cols: 80, rows: 24)`，
    /// 那個 fallback 會在 snapshot 缺 layout rect 時把 Mac 上的 pane 壓成 80×24，
    /// 正是整個設計要避免的傷害；因此這裡的 `geometry` 參數是必填的，
    /// 呼叫端（`TerminalScreenLoader`）必須先確認 `agent.geometry != nil`
    /// 才能建立 session。
    init(agent: AgentEntry, geometry: PaneGeometry, channel: any StreamChannel,
         reconnectPolicy: ReconnectPolicy = ReconnectPolicy(),
         debts: ScrollDebtStore = ScrollDebtStore()) {
        self.agent = agent
        self.channel = channel
        self.policy = SizeRestorePolicy(original: geometry)
        self.reconnectPolicy = reconnectPolicy
        self.debts = debts
        self.maxScrollback = agent.scroll?.maxOffsetFromBottom ?? 0
        // R47：字級在**建構當下**就設好，必須早於 attach() 的 layoutIfNeeded()
        // 與量測。若等 view 建好之後再改字型，第一次會用 SwiftTerm 預設的 12pt
        // 量出格數、送一次 resize，改完字型再送第二次 —— 遠端 pane 會先被縮成
        // 一個尺寸再變成另一個，使用者在 Mac 上看得到畫面跳一下。
        //
        // 字級決定欄數，而欄數會回頭改變**開發機上那個 pane 的實際寬度**
        // （attach 量測 → 送 resize → detach 時 SizeRestorePolicy 還原）。
        // 15pt 在最窄機約 42 欄、16 Pro Max 約 46–50 欄；40 欄是軟地板，
        // 再窄 agent TUI 的權限框與 diff 會開始爛。這個數字是建議值不是聖旨，
        // 真機看過覺得 TUI 排版壞掉就改 14。
        self.terminalView = TerminalView(
            frame: CGRect(x: 0, y: 0, width: 390, height: 500),
            font: UIFont.monospacedSystemFont(ofSize: Self.terminalFontSize, weight: .regular)
        )
        self.terminalView.isUserInteractionEnabled = false
        // R48：SwiftTerm 的預設前景是 Color.defaultForeground＝
        // Color(red: 35389, green: 35389, blue: 35389)，35389/65535 ≈ 0.54，
        // 也就是 #8A8A8A —— 54% 灰畫在黑底上。WCAG 對比約 6:1（過 AA），
        // 但 OLED 黑底上的觀感就是「看不清楚」，這是使用者實際回報的問題。
        //
        // #E5E5E5 不是隨便挑的：它正是 SwiftTerm Color.xtermColors[7] 的
        // ANSI 白，對比約 16–17:1，看起來是終端白而不是手電筒。純白
        // （#FFFFFF，21:1）在暗室裡看 agent log 會刺眼。
        //
        // **不要改用 configureNativeColors()** —— 那會吃系統 label color，
        // 跟 preferredColorScheme 耦合，而且比較可能落到真白。
        //
        // 只動未上色的正文，**不動 ANSI 16 色盤**：SwiftTerm 預設用的是
        // Terminal.app 那組，黑底上已經可用；整盤現在調沒有對照基準，
        // 容易把 agent 已經在用的語意色（blocked 紅、working 黃）帶偏。
        //
        // **已知會被覆蓋的情況**：遠端若送 OSC 10（設定預設前景色，OSC 11 是背景），
        // SwiftTerm 會照做並改掉 nativeForegroundColor，這裡設的值就在那個
        // session 裡讓路。這是正常的 VT 行為，不是缺陷 —— agent TUI 多半走
        // ANSI SGR（上面那盤），很少發 OSC 10，但某些 shell 主題會。
        // **不要為了「保護亮度」在 delegate 裡吞掉 OSC 10**，那等於跟遠端主題打架。
        // 記在這裡是因為它是「亮度突然變回暗的」唯一線索，光看程式碼查不出來。
        self.terminalView.nativeForegroundColor = Self.terminalForegroundColor
        // 控制器補充要求 G1：接上 terminalDelegate，見下方 extension 的
        // sizeChanged(source:newCols:newRows:) 註解說明收斂機制。
        self.terminalView.terminalDelegate = self
    }

    func attach() async {
        // 審查回合 K2：detach() 之後不該再做任何事（見 detached 的宣告註解，
        // 快速返回可能讓 pop 動畫的佈局變化在 detach 之後才觸發 sizeChanged，
        // 這裡的 guard 是同一類防禦）。
        guard !detached else { return }

        // 讀 view 佈局後真正畫得出來的格數，讓 Herdr 的 PTY 配合手機，而非反過來。
        terminalView.layoutIfNeeded()

        // 控制器補充要求 B：這個回退**必須**發生在把值交給 `SizeRestorePolicy`
        // 之前完成。`SizeRestorePolicy.onResize` 刻意不對 cols/rows 做 clamp，
        // 前提是不合法的尺寸（`cols <= 0 || rows <= 0`）已經在呼叫 policy 之前
        // 被 `Self.mobileGeometry` 擋掉。若把這段挪到 `policy.onAttach(mobile:)`
        // 之後才做，policy 會先用不合法的尺寸算出訊息並送出去，回退就沒有意義了。
        let mobile = Self.mobileGeometry(measuredCols: terminal.cols, measuredRows: terminal.rows)
        mobileGeometry = mobile

        for message in policy.onAttach(mobile: mobile) { await send(message) }
        isMobileSize = mobile != policy.original
        startPump()
    }

    func detach() async {
        // 控制器補充要求 G2：冪等。見上面 `detached` 的宣告註解。
        guard !detached else { return }
        detached = true

        reconnectTask?.cancel()
        reconnectTask = nil
        pump?.cancel()
        pump = nil
        // 順序不可調換：SizeRestorePolicy.onDetach 保證回傳「先捲回底部、
        // 再還原尺寸」的順序（捲動不會自動還原、必須趁連線還活著先送；尺寸
        // 則有 server 端 ~0.75 秒的兜底，順序反過來還原不了正確的捲動位置）。
        //
        // 審查回合 K1：margin 用「手機當下 viewport 的 rows」（`mobileGeometry`，
        // attach() 量到、之後可能被 sizeChanged 修正過的值），墊底吸收
        // scrollOffset 這個本地估計值跟真實 offset 之間的漂移。詳細理由見
        // `SizeRestorePolicy.onDetach` 的參數註解。session 從未 attach 過時
        // `mobileGeometry` 是 nil，margin 退化成 0（等同沒有 margin，因為
        // scrollOffset 這種情況下也一定是 0，不會真的送 scroll 訊息）。
        for message in policy.onDetach(scrollOffset: scrollOffset, margin: mobileGeometry?.rows ?? 0) {
            await send(message)
        }
        scrollOffset = 0
        await channel.close()
    }

    func send(_ data: Data) async {
        try? await channel.send(data)
    }

    func toggleSize() async {
        // 審查回合 K2：detach() 之後不該再送任何 resize。
        guard !detached else { return }
        guard let mobile = mobileGeometry else { return }
        let target = isMobileSize ? policy.original : mobile
        for message in policy.onResize(to: target) { await send(message) }
        isMobileSize.toggle()
    }

    /// 按鍵列送出的按鍵，一律用 `cursorKeyMode` 決定方向鍵送 CSI 還是 SS3
    /// （見 `InputEncoder.key`）——寫死 `.normal` 會讓 agent TUI 進入
    /// application cursor key mode 時方向鍵完全沒有反應。
    func press(_ key: TerminalKey) async {
        // 控制器補充要求 D：跟 Task 9 其他方法一致，detach() 之後不該再送。
        guard !detached else { return }
        await send(InputEncoder.key(key, mode: cursorKeyMode))
    }

    /// 文字一律加上 CR 送出 —— 使用者按的是「送出」，不是「輸入一段字」。
    ///
    /// **內嵌換行會被轉成單一空格，不會原封不動送出。** 這行看起來像可以
    /// 刪掉的多餘處理，其實刪掉會讓多行 prompt 整個壞掉——已經用真實
    /// agent pane（`w1:p8`）實測過：對它送一則內含 `\n` 的 `terminal.input`，
    /// shell 端把它當成「兩次分開輸入 + 兩次 Enter」各自執行，不是「一則
    /// 多行訊息」（pane 內容是兩行各自的指令跟各自的輸出，不是一行）。對
    /// agent TUI 情況更糟：第一行送出後 agent 就開始回應，後續行會落到
    /// 一個「正在回應中」的輸入框，甚至可能被當成中斷訊號——使用者打的
    /// 一段三行的話，agent 可能只看到第一行。
    ///
    /// `PromptField` 用 `axis: .vertical` 讓使用者打多行只是排版方便，
    /// 使用者的意圖是「一段完整的話」而不是「連續下好幾個指令」，所以在
    /// 送出前把所有換行（`\n`、`\r`、`\r\n`、U+2028、U+2029，`Character.isNewline`
    /// 涵蓋的都算）收斂成單一空格，讓 agent 收到一則語意完整、真正單行的
    /// prompt。連續多個換行只收斂成一個空格，不會產生一長串空白。
    ///
    /// 沒有走 bracketed paste（`ESC[200~`…`ESC[201~`）包住真換行送出，是
    /// 因為那條路需要先確認目標 agent TUI 支不支援——猜錯的代價是這兩段
    /// escape 序列原封不動顯示成亂碼，使用者第一次嘗試多行輸入就看到亂碼，
    /// 代價不對稱（見 task-10-report.md F1 的完整討論）。轉空格則是零風險：
    /// 不依賴任何終端能力，agent 收到的必定是純文字。
    /// 送出 `\r` 之前要等多久（R58）。
    ///
    /// 這是**經驗值，不是從規格推導出來的**：太短仍會跟文字併成同一批、
    /// 太長使用者會感覺送出有頓挫。真機若仍需要再按一次 Enter，先調大這個數字，
    /// 不要急著改成其他做法。
    static let submitEnterDelay: Duration = .milliseconds(80)

    func submit(_ text: String) async {
        // 控制器補充要求 D：detach() 之後不該再送。
        guard !detached else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let normalized = trimmed.split(whereSeparator: { $0.isNewline }).joined(separator: " ")

        // R58：文字與 Enter **必須分兩次送**，中間隔一小段時間。
        //
        // 原本是 `InputEncoder.text(normalized + "\r")` 一則送完，實測（使用者
        // 在真機上、Claude Code pane）的結果是：文字落在輸入行，游標跳到下一行，
        // **還要再按一次 Enter 才會送出**。原因是 agent TUI 會把「短時間內一大塊
        // 字元」判定成貼上，尾端那個 CR 就變成貼上內容的一部分（插入換行），
        // 而不是一次按鍵。
        //
        // herdr 自己的 CLI 也是這樣處理的 —— `herdr agent prompt` 的說明寫著
        // 它「送出文字後隔一小段延遲才送編碼過的 Enter」，並且會參考該 pane 的
        // bracketed-paste 狀態。若這個延遲版本在某些 TUI 上仍然不夠，下一步是
        // 用 bracketed paste 標記把文字包起來（`terminal.bracketedPasteMode`
        // 是 SwiftTerm 現成的公開狀態，跟 `applicationCursor` 同一個機制），
        // 那條路順帶能解除 R31 把多行折成空格的限制。
        //
        // **不要為了「少一次往返」把這兩則合併回去。** 合併就是這個 bug 本身。
        await send(InputEncoder.text(normalized))
        try? await Task.sleep(for: Self.submitEnterDelay)
        // 睡醒之後畫面可能已經離開了（使用者按完送出立刻返回列表），
        // 這裡要重新檢查 —— 這是 `detached` 守衛在 async 邊界之後必須再驗一次的
        // 標準情況，跟 `attach()` 裡那幾處同理。
        guard !detached else { return }
        await send(InputEncoder.key(.enter, mode: cursorKeyMode))
    }

    func scroll(_ direction: ScrollDirection, lines: Int) async {
        // 審查回合 K2：detach() 之後不該再送任何 scroll。
        guard !detached else { return }
        guard canScroll, lines > 0 else { return }
        let delta = direction == .up
            ? min(lines, maxScrollback - scrollOffset)
            : min(lines, scrollOffset)
        guard delta > 0 else { return }
        await send(InputEncoder.scroll(direction, lines: delta))
        scrollOffset += direction == .up ? delta : -delta
        // 一旦離開底部就記債；回到底部才銷帳。`detach()` 刻意不做這件事——
        // 見 R29／`ScrollDebtStore` 的宣告註解：`scrollOffset` 只是本地估計值，
        // 真正的銷帳權威是列表 poller 用 snapshot 的真實 offset 驗證過的結果。
        if scrollOffset > 0 {
            debts.record(paneID: agent.paneID)
        } else {
            debts.clear(paneID: agent.paneID)
        }
    }

    /// 追蹤清單 A1：`maxScrollback` 原本只在 `attach()` 量一次就凍結——長時間
    /// 停留在吵的 pane（agent 持續輸出）時，`scroll()` 的 clamp 會用這個過期的
    /// 上限提早擋下使用者的上滑手勢（連 `terminal.scroll` 都不會送出）。由呼叫端
    /// （`TerminalScreenLoader` 的定期 snapshot 輪詢）餵入即時的 `ScrollInfo`，
    /// 讓上限跟著 Herdr server 端的真實 `max_offset_from_bottom` 走。
    func refreshMaxScrollback(from scroll: ScrollInfo) {
        guard !detached else { return }
        maxScrollback = scroll.maxOffsetFromBottom
        // Q6（審查回合，Important）：`scroll.offsetFromBottom` 是這次 snapshot
        // 從 herdr server 拿到的**權威真值**，不是本地估計——`scrollOffset`
        // 原本只靠 `scroll()` 自己累加，使用者停在吵的 pane 時會漂移（實測
        // 2.5 秒可漂 216 行）。這裡蓋掉本地估計值的漂移一次，`onDetach()` 的
        // margin 猜測、捲軸顯示、`ScrollDebtStore` 這三套原本各自為了補償
        // 漂移而蓋的機制因此同時變準，不需要各自處理——真值就在手上，沒有
        // 理由繼續放著漂移不管。
        scrollOffset = scroll.offsetFromBottom
    }

    private func startPump() {
        // F1：`channel.messages` 這個 `AsyncThrowingStream` 的值是從
        // `ExecChannel`（NIO 的 `ChannelInboundHandler`）在 EventLoop 執行緒
        // 呼叫 `continuation.yield(message)` 產生的（見 SSHTransport.swift 的
        // 註解：「AsyncThrowingStream.Continuation 的 yield/finish 本身就是
        // 執行緒安全的」）。這個 `Task { }` 建立在 `@MainActor` 隔離的
        // `startPump()` 內，依 Swift concurrency 的規則會繼承呼叫端的
        // actor 隔離，在 MainActor 上執行；`for try await` 掛起時真正等的是
        // continuation 的 resume，resume 後排程回到 Task 綁定的 MainActor
        // executor，`self.handle(message)` 因此穩定在 MainActor 上執行，
        // 不會有資料競爭。
        pump = Task { [weak self] in
            guard let self else { return }
            do {
                for try await message in self.channel.messages {
                    self.handle(message)
                }
                // Q2（審查回合，Critical）：`for try await` 迴圈結束但沒有拋
                // 錯，代表底層串流是「乾淨」結束的——`ExecChannel` 在
                // `channelInactive`（乾淨的 TCP FIN）或 `inputClosed`（無錯誤
                // 的遠端 EOF）都會呼叫 `finish(error: nil)`，對應
                // `continuation.finish()`（不帶 error）。這正是 Mac 端
                // `herdr terminal session control` 行程正常結束（herdr
                // server 重啟、pane 被關、被第三方 takeover 時 server 主動
                // 關閉這條 channel 但沒有送 `.closed` 訊息）的路徑——這條
                // channel 已經不能用了，跟下面 `catch` 分支裡的傳輸錯誤是
                // 同一件事，必須走同一套 `beginReconnect` 狀態機，不能任由
                // 這個 Task 就這樣悄悄結束，不然 `connectionState` 永遠停在
                // `.live`、畫面凍結在最後一幀、按鍵被 `send()` 的 `try?` 吞掉。
                guard !self.detached else { return }
                self.beginReconnect(reason: "connection closed")
            } catch {
                // Task 13：真正的傳輸錯誤（decode 失敗、NIO 錯誤）走有限重試，
                // 不再只是悄悄設一個沒人看的 closedReason。detach() 之後 pump
                // 被取消也會落到這裡（AsyncThrowingStream 被取消時多半以
                // CancellationError 收尾）——已經 detached 就不該再重連。
                self.closedReason = String(describing: error)
                guard !self.detached else { return }
                self.beginReconnect(reason: String(describing: error))
            }
        }
    }

    /// Task 13：有限次數的重試狀態機。`.closed` 訊息（server 主動關閉，例如
    /// 被其他 client takeover）跟這裡的 pump 錯誤都走這條路徑——兩者都代表
    /// 「這條 channel 已經不能用了」，UI 反應（重連 overlay／退回列表）不需要
    /// 分辨兩種原因。
    private func beginReconnect(reason: String) {
        guard !detached else { return }
        let attempt: Int
        if case .reconnecting(let n) = connectionState { attempt = n + 1 } else { attempt = 1 }
        guard let delay = reconnectPolicy.delay(forAttempt: attempt) else {
            // 試完了就放掉，退回列表 —— 不做無限重連（使用者明確指定的行為，
            // 見 ReconnectPolicy 的宣告註解）。
            connectionState = .givenUp(reason)
            return
        }
        connectionState = .reconnecting(attempt: attempt)

        // 沒有人注入重連方式：停在狀態轉換就好，不是這個測試/情境該做的事
        // （例如尚未接上 TerminalScreenLoader 的單元測試）。
        guard let reconnect else { return }

        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, !self.detached else { return }
            do {
                let (newChannel, owner) = try await reconnect()
                guard !self.detached else {
                    await newChannel.close()
                    return
                }
                // 審查回合 N1：新 channel 連上時，遠端 pane 是用
                // `TerminalScreenLoader.reconnectChannel` 傳的原始（Mac）
                // geometry 開起來的（比照 spec §6.1／`attach()` 的 attachGeometry，
                // 連線那一刻不動 Mac 上的畫面）。因此重連成功後必須比照
                // `attach()` 再送一次 `policy.onAttach(mobile:)`，把遠端 pane
                // 縮回手機尺寸——`mobileGeometry` 是 `attach()` 當下量過的值，
                // view 尺寸沒變，重連時直接沿用、不需要重新量測。少了這一步，
                // Mac 端會停在原始尺寸，手機端則被 `handle(_:)` 收到的 `.frame`
                // 撐成 Mac 的欄數，字會小到看不清。
                //
                // N3：先明確關掉舊 channel 再切換——它多半已經因為錯誤死掉，
                // 但這裡不依賴「它反正壞了」這個假設，收尾乾淨一點。
                let oldChannel = self.channel
                self.channel = newChannel
                self.channelOwner = owner
                await oldChannel.close()
                if let mobile = self.mobileGeometry {
                    for message in self.policy.onAttach(mobile: mobile) { await self.send(message) }
                }
                self.connectionState = .live
                self.startPump()
            } catch {
                self.beginReconnect(reason: String(describing: error))
            }
        }
    }

    private func handle(_ message: ControlMessage) {
        switch message {
        case .frame(_, _, let cols, let rows, let bytes):
            if terminal.cols != cols || terminal.rows != rows {
                terminal.resize(cols: cols, rows: rows)
            }
            // full 幀自帶 ESC[2J，增量幀直接續接，兩者都只要照序餵進 VT parser。
            // 注意：TerminalView.feed 收 ArraySlice，Terminal.feed(byteArray:) 收 [UInt8]。
            terminalView.feed(byteArray: bytes[...])
            // F2：`TerminalView.feed(byteArray:)` 內部呼叫
            // `feedPrepare() → terminal.feed(buffer:) → feedFinish()`，VT parser
            // 的執行在 `terminal.feed` 這一步就同步完成（`feedFinish()` 之後才做
            // 的只有畫面重繪的排程／節流，不影響已經解析完的狀態）。所以這裡
            // 讀 `terminal.applicationCursor` 反映的是這一幀「解析完之後」的
            // 值，不會讀到還沒解析完的舊值。
            cursorKeyMode = terminal.applicationCursor ? .application : .normal
        case .closed(let reason):
            // 追蹤清單第 5 項（closedReason 沒有 UI 反應）：這則訊息代表 channel
            // 被 server 主動關閉（例如被其他 client `--takeover`）。與
            // `startPump()` 的 catch 共用同一條 `beginReconnect` 狀態機，讓
            // `connectionState` 驅動 UI，而不是隻設一個沒人讀的欄位。
            closedReason = reason
            beginReconnect(reason: reason)
        }
    }
}

// MARK: - TerminalViewDelegate（控制器補充要求 G1）

extension TerminalSession: TerminalViewDelegate {
    /// SwiftTerm 的 `layoutSubviews()` 只要偵測到 view 的實際像素 `bounds.size`
    /// 改變（例如 `TerminalScreen` 真正完成 SwiftUI 佈局、扣掉 header 之後的
    /// 第一次佈局，或之後的裝置轉向／Split View／Stage Manager），就會同步呼叫
    /// `processSizeChange`：先用實際像素跟字型量出 `newCols`/`newRows`、呼叫
    /// `terminal.resize(cols:rows:)`，才呼叫這個 delegate 方法通知我們
    /// （見 SwiftTerm `Apple/AppleTerminalView.swift` 的 `processSizeChange`）。
    ///
    /// `attach()` 建 session 當下用固定 390×500 的 placeholder frame 量到的格數
    /// 只是「暫時的猜測」（見 task-9-report.md 附加章節的 G1 實測）；一旦真的
    /// 排進 `TerminalScreen` 的 VStack（扣掉 header）觸發真正的佈局，這裡就會
    /// 收到「真正可繪」的格數，送一次修正的 resize 給遠端——這正是 brief 說的
    /// 「讓 Herdr 的 PTY 去配合手機真正畫得出來的格數，而不是反過來」。
    ///
    /// **為什麼不會形成無限迴圈（收斂只需要一次來回）**：這個回呼只在
    /// `layoutSubviews()` 偵測到「view 的實際 bounds 真的改變」時才觸發；
    /// `TerminalSession.handle(_:)` 收到遠端 frame 時呼叫的
    /// `terminal.resize(cols:rows:)` 是直接呼叫 `Terminal` 的方法，不經過
    /// `TerminalView.processSizeChange`，因此不會反過來觸發這個 delegate。
    /// 本地佈局驅動（這裡）跟遠端 frame 驅動（`handle()`）這兩條 resize 路徑
    /// 彼此不會觸發對方：本地量到新格數 → 送一次 resize → 遠端回一個匹配的
    /// frame → `handle()` 用 `terminal.resize` 對齊，過程中不會再產生新的
    /// `sizeChanged` 回呼。`guard corrected != current` 另外擋掉「量到的格數
    /// 跟已經送給遠端的一樣」這種不需要動作的呼叫（例如同一次佈局迴圈裡
    /// `layoutSubviews` 被呼叫多次但 bounds 沒再變）。
    ///
    /// `nonisolated` + `Task { @MainActor in }`：`layoutSubviews()` 保證在
    /// UIKit 的 main thread 上執行，但呼叫路徑（透過 `TerminalViewDelegate`
    /// 這個平常的 protocol）不足以讓 Swift 靜態證明已經在 MainActor 上，
    /// 所以這裡明確用 `Task { @MainActor in }` 跳回 `TerminalSession` 所在的
    /// actor，而不是依賴呼叫端剛好在正確的執行緒上這個事實性但編譯器看不到
    /// 的保證。
    nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        Task { @MainActor [weak self] in
            guard let self, !self.detached, let current = self.mobileGeometry else {
                // 審查回合 K2：`detached == true` 時直接 return——快速返回時，
                // pop 動畫的佈局變化可能在 `detach()` 已經送出 orig resize/
                // release 之後才觸發這個回呼，不該再送一次手機尺寸的 resize
                // 把剛還原的狀態又弄髒。
                //
                // attach() 還沒跑過（mobileGeometry 還是 nil）：也不需要在這裡
                // 做任何事——SwiftTerm 已經同步把 terminal.cols/rows 更新成
                // 最新值了，attach() 稍後量測時會直接讀到這個已經修正過的值。
                return
            }
            let corrected = PaneGeometry(cols: newCols, rows: newRows)
            guard corrected != current else { return }
            self.mobileGeometry = corrected
            self.isMobileSize = corrected != self.policy.original
            for message in self.policy.onResize(to: corrected) { await self.send(message) }
        }
    }

    // 以下都是唯讀畫布用不到的 delegate 方法（不接鍵盤/剪貼簿/連結），
    // 全部維持空實作；TerminalViewDelegate 沒有給這幾個預設實作，conformance
    // 必須全部補齊。
    nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {}
    nonisolated func scrolled(source: TerminalView, position: Double) {}
    nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
