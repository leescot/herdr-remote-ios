import CoreGraphics

/// 把 `DragGesture` 的垂直位移換算成「該送出幾行、往哪個方向捲動」的純邏輯。
///
/// 控制器補充要求 G：手勢本身難以單元測試，但這個換算是純邏輯，抽出來獨立於
/// `.gesture` 的 closure 之外才測得到——不要把它埋在 `TerminalScreen` 裡。
enum ScrollGesture {
    /// 量不出真實行高時的回退值（例如 `rows <= 0` 這種理論上不該發生、但別讓
    /// 除以零把整個手勢弄壞的防禦情境）。抓錯一兩成不影響操作手感。
    static let fallbackLineHeight: CGFloat = 18

    /// 審查回合 M4：真實行高不是 18pt。
    ///
    /// SwiftTerm 的 `TerminalView.cellDimension` 是 internal，外部拿不到；
    /// 但 `terminalView.bounds.height`（`UIView` 公開）跟 `Terminal.rows`
    /// （`public private(set)`）都是 public API，兩者相除就能反推出真實行高
    /// ——不需要碰任何 internal 成員。task-9-report.md 實測過一組真實版面：
    /// `terminalView.bounds` 是 393×761.67pt、`rows == 50`，761.67 / 50 ≈
    /// 15.23pt，比寫死的 18pt 少了快 18%。用 18 的後果不是「手感稍微不準」
    /// 而是方向性的偏差：使用者滑滿一個螢幕高度的距離，只換算成
    /// `761.67/18 ≈ 42` 行，但螢幕實際顯示 50 行——滑一整個螢幕的距離，捲不到
    /// 一整個螢幕的內容，手感偏鈍。
    ///
    /// `rows <= 0` 是理論上不該發生的防禦情境（`Terminal` 有內建預設值，見
    /// task-9-report.md B 節的實測），回退到 `fallbackLineHeight`，不做除以
    /// 零。
    static func lineHeight(viewportHeight: CGFloat, rows: Int) -> CGFloat {
        guard rows > 0 else { return fallbackLineHeight }
        return viewportHeight / CGFloat(rows)
    }

    /// 控制器補充要求 E：方向語意。
    ///
    /// iOS 的標準捲動慣例是「內容跟著手指走」（跟 `UIScrollView`、trackpad 的
    /// natural scrolling 一致，蘋果系統從 10.7／iOS 一開始就是這個方向）：
    /// - 手指往**下**拖 → 內容跟著往下移 → 露出原本在畫面**上方**、更早出現
    ///   的內容 → 對應 herdr 協定的 `direction: up`（scrollback 往回、看更舊
    ///   的內容，這是 herdr 協定對「up」的定義，見 InputEncoder.swift）。
    /// - 手指往**上**拖 → 內容跟著往上移 → 露出原本在畫面**下方**、更新的
    ///   內容，直到回到即時輸出的底部 → 對應 `direction: down`。
    ///
    /// brief 草稿寫的是「往上滑 = 看更早的內容 = direction: up」——這剛好是
    /// **反過來**的：那個寫法等於「反自然捲動」，使用者手指往上滑，預期看到
    /// 更新的內容（因為這是所有 iOS app 的肌肉記憶），實際卻會被送去看更舊的
    /// 內容，每次滑動都會覺得方向錯了。這裡刻意採用跟 brief 草稿相反的映射，
    /// 完整討論見 task-11-report.md 的 E 節。
    ///
    /// `lineHeight` 預設 `fallbackLineHeight`，方便既有測試／呼叫端在不關心
    /// M4 動態行高時照樣能用；`TerminalScreen` 實際接線時會傳入
    /// `lineHeight(viewportHeight:rows:)` 算出來的真實值。
    ///
    /// 回傳 `nil` 代表位移還不到一行，這次不用送出任何捲動。
    static func step(
        delta: CGFloat,
        lineHeight: CGFloat = fallbackLineHeight
    ) -> (direction: ScrollDirection, lines: Int)? {
        let lines = Int(abs(delta) / lineHeight)
        guard lines > 0 else { return nil }
        return (delta > 0 ? .up : .down, lines)
    }

    /// Minor：水平方向為主的拖曳（使用者想左右滑）不該被當成捲動接受，否則
    /// 只要 `|dy| >= lineHeight` 就會誤觸——就算這次拖曳其實主要是橫向的。
    /// 嚴格大於（不是 `>=`）：45 度角這種模稜兩可的情況，寧可當作「還沒決定」
    /// 而不接受，等使用者拖得更垂直一點再開始捲動。
    static func isVerticallyDominant(translation: CGSize) -> Bool {
        abs(translation.height) > abs(translation.width)
    }
}

/// 捲軸指示器該不該顯示。抽成純函式方便負向驗證（見 task-11-report.md F1）。
///
/// 控制器補充要求 C：`scrollOffset`／`maxScrollback` 都是本地估計、會隨時間
/// 漂移的值（`maxScrollback` 在 `attach()` 當下就凍結，`scrollOffset` 只在
/// 使用者手勢時才加減，agent 持續輸出時不會跟著真實 offset 走）。恆常顯示
/// 只會讓指示器越來越不準，甚至在使用者根本沒在捲動時也擺著一個過時的位置。
/// 這裡選擇「只在使用者正在拖曳的當下顯示」：呈現的是「這次手勢剛剛移動了
/// 多少」的相對位置，drift 還來不及在一次手勢的時間尺度內累積到使用者能
/// 感知的量級；權威的漂移修正留給 Task 13 的 ScrollDebtStore，這裡不重複
/// 實作那套。
///
/// 沒有 scrollback 的 pane（`canScroll == false`）任何情況都不該顯示，這條
/// 優先於是否正在拖曳。
enum ScrollOverlayVisibility {
    static func isVisible(canScroll: Bool, isDragging: Bool) -> Bool {
        canScroll && isDragging
    }
}

/// 一次手勢期間的累加狀態機。純值型別，不碰時間、不碰 SwiftUI、不碰網路——
/// `TerminalScreen` 只負責在 `onChanged`／合併計時器到期／`onEnded` 呼叫這裡
/// 的方法，把回傳的 `(direction, lines)` 丟給 `session.scroll()`。
///
/// 審查回合 M1：這段累加邏輯原本直接寫在 `TerminalScreen.scrollGesture` 的
/// `onChanged` closure 裡，三項負向驗證（F1/F2/F3）都沒有碰到它——如果有人
/// 把正負號寫錯（例如兩個方向都用 `+= consumed`），不會有任何測試變紅。抽成
/// 這個獨立型別，才能直接單元測試「連續同方向拖曳」「中途反向拖曳」這些序列。
///
/// 審查回合 M3：慢拖時如果每跨過一行就送一則 `terminal.scroll`，Mac 端那個
/// pane 會被跳著捲、很吵，上行流量也是白花的。這裡的 `pendingNetLines`
/// 負責「合併」——`onChanged` 只更新狀態，不直接觸發送出；由呼叫端（合併計時
/// 器到期，或放開手指）呼叫 `flush()` 才真正兌現成**一則**要送出的訊息。
struct ScrollDragState: Equatable {
    /// 這次手勢用的行高（M4：由呼叫端傳入動態量出來的值，測試預設用
    /// `fallbackLineHeight`）。
    let lineHeight: CGFloat

    /// 目前已經「兌現」成整行的位移基準：`translation.height - accumulator`
    /// 決定 `onChanged` 這次呼叫又多跨過了幾行。這個基準不因為 `flush()` 而
    /// 歸零——它是位移量的記帳，跟「送出過幾次網路訊息」是兩件事；只有整個
    /// 手勢結束（`reset()`）才會歸零。
    private(set) var accumulator: CGFloat = 0

    /// 尚未送出、已經合併在一起的淨行數。正數＝淨往上（更舊）、負數＝淨往下
    /// （更新）；中途反向拖曳時，新的行數會把之前的抵銷掉，`flush()` 送出的
    /// 是「這段時間淨移動了多少」而不是「來回共移動了多少」。
    private(set) var pendingNetLines: Int = 0

    init(lineHeight: CGFloat = ScrollGesture.fallbackLineHeight) {
        self.lineHeight = lineHeight
    }

    /// 對應一次 `DragGesture.onChanged`：換算新增的整行位移、疊進
    /// `pendingNetLines`。不送出任何訊息——送出交給 `flush()`。
    mutating func onChanged(translationHeight: CGFloat) {
        let delta = translationHeight - accumulator
        guard let step = ScrollGesture.step(delta: delta, lineHeight: lineHeight) else { return }
        let consumed = CGFloat(step.lines) * lineHeight
        accumulator += step.direction == .up ? consumed : -consumed
        pendingNetLines += step.direction == .up ? step.lines : -step.lines
    }

    /// 合併視窗到期，或放開手指：把目前累積的淨行數兌現成一則
    /// `(direction, lines)`，並清空 `pendingNetLines`。回傳 `nil` 代表這段
    /// 時間淨位移抵銷成 0（例如來回拖曳剛好互相抵銷），不用送。
    mutating func flush() -> (direction: ScrollDirection, lines: Int)? {
        defer { pendingNetLines = 0 }
        guard pendingNetLines != 0 else { return nil }
        return (pendingNetLines > 0 ? .up : .down, abs(pendingNetLines))
    }

    /// `onEnded`：整個手勢結束，兩個欄位都回到初始值，下一次手勢從頭算。
    mutating func reset() {
        accumulator = 0
        pendingNetLines = 0
    }
}
