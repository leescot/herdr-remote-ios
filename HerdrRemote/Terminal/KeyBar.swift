import SwiftUI

/// 終端是唯讀的（不接鍵盤），所有非文字輸入都靠這條工具列送出。
///
/// 版面是**兩顆獨立膠囊**（R39）：
/// ```
///       [↑]         │  Esc    Tab    ↵
///  [←]  [↓]  [→]    │  片語    ⋯     ⌨
/// ```
/// 左邊是空間簇（方向鍵，倒 T），右邊是指令格（2×3）。刻意不套第三層底把
/// 兩顆糊成一塊 —— 讓終端黑底從中間的縫透出來。
///
/// 內容與政策全部來自 `KeyBarCatalog` / `MoreKeys` / `Phrases`，這裡只負責畫
/// 與接手勢。改動任何一顆鍵的位置之前，先讀 R39 的三條相鄰安全規則。
struct KeyBar: View {
    let onKey: (TerminalKey) -> Void
    let onDismissKeyboard: () -> Void
    let onPhrase: (Phrases.Item) -> Void
    /// R64：「更多」選單裡的斜線指令**選了直接送出**（文字 + Enter），
    /// 跟片語的「填草稿」是相反的語意。接到 `TerminalSession.submit`。
    let onCommand: (String) -> Void

    /// F3：generator 提升成單一實例並 `prepare()`，讓每次觸發的延遲更低，
    /// 也不會因為連續建立／釋放大量 generator 造成不必要的系統負擔。
    private let feedback = UIImpactFeedbackGenerator(style: .light)

    // MARK: - 尺寸（R54）
    //
    // **視覺形狀就是 hit 區域**，不要做「看起來 40pt、再用 contentShape 外擴到
    // 44pt」——列間距只有 6pt，上下各外擴 2pt 之後兩列的 hit 只剩 2pt 縫，
    // 正是誤觸溫床。HIG 的 44pt 是「寬」的下限，高 40pt 在 iOS 底列很常見。

    private static let keyHeight: CGFloat = 40
    private static let minKeyWidth: CGFloat = 44
    /// 方向區內部用 8pt（比右格寬）：`↓` 夾在 `←`／`→` 中間，連點時手指水平
    /// 漂移會誤觸，螢幕又沒有實體鍵帽的間隙可以擋（R38）。
    private static let directionSpacing: CGFloat = 8
    private static let rightSpacing: CGFloat = 4
    private static let capsuleGap: CGFloat = 10
    private static let capsuleCorner: CGFloat = 14

    var body: some View {
        HStack(alignment: .center, spacing: Self.capsuleGap) {
            directionCapsule
            rightCapsule
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .onAppear { feedback.prepare() }
    }

    // MARK: - 左膠囊：方向鍵

    private var directionCapsule: some View {
        VStack(spacing: 6) {
            ForEach(Array(KeyBarCatalog.leftRows.enumerated()), id: \.offset) { _, row in
                // spacing 0：間距改由每一格後面自己加，因為 `⌫` 後面要比別處寬。
                HStack(spacing: 0) {
                    ForEach(Array(row.enumerated()), id: \.offset) { index, key in
                        if let key {
                            RepeatingKeyButton(
                                systemImage: Self.leftKeyImage(key),
                                accessibilityLabel: Self.leftKeyLabel(key),
                                accessibilityHint: key == .backspace ? "按住可連續刪除" : "按住可連續送出",
                                height: Self.keyHeight,
                                minWidth: Self.minKeyWidth,
                                onFire: { isFirst in
                                    // R40：按下立刻送一鍵 + 一次 haptic；之後的
                                    // 連發**不再震動** —— F3 當初要修的就是連按
                                    // 時的連續嗡嗡聲，每一發都震會比原本更糟。
                                    if isFirst {
                                        feedback.impactOccurred()
                                        feedback.prepare()
                                    }
                                    onKey(key)
                                }
                            )
                        } else {
                            // 倒 T 僅存的負空間（右上角）。用同尺寸的透明佔位撐開，
                            // 讓 ↑ 真的落在中間；不要改成 Spacer 或縮排，那會讓
                            // 兩列對不齊。也不要再填東西進去 —— 兩個角都填掉，
                            // 倒 T 的形狀就完全沒了（R38／R57）。
                            Color.clear
                                .frame(width: Self.minKeyWidth, height: Self.keyHeight)
                                .accessibilityHidden(true)
                        }
                        if index < row.count - 1 {
                            Color.clear.frame(width: Self.spacingAfter(key), height: 1)
                        }
                    }
                }
            }
        }
        .padding(6)
        .background(.regularMaterial, in: .rect(cornerRadius: Self.capsuleCorner))
    }

    /// 左膠囊每一顆鍵的圖示。
    ///
    /// **刻意 exhaustive，不要加 `default:`。** 這兩支原本有
    /// `default: return "questionmark"`，那表示日後有人在左膠囊放一顆新鍵時
    /// **編譯不會擋、真機才會看到問號**。列滿所有 case 之後，新增 `TerminalKey`
    /// 就會在這裡編譯失敗，逼人決定它長什麼樣子。
    /// 右膠囊那幾顆用不到這支，但仍然列出來 —— 少一個 case 就少一道編譯期保護。
    private static func leftKeyImage(_ key: TerminalKey) -> String {
        switch key {
        case .up: return "arrow.up"
        case .down: return "arrow.down"
        case .left: return "arrow.left"
        case .right: return "arrow.right"
        // 刻意**不用紅色**：紅是留給 EOF 的。`⌫` 只刪一個字元，跟結束
        // session 不是同一個量級，用同一種警示色會讓紅色貶值（R57）。
        case .backspace: return "delete.left"
        case .escape: return "escape"
        case .enter: return "return"
        case .tab: return "arrow.right.to.line"
        case .ctrlC: return "c.square"
        case .shiftTab: return "arrow.left.to.line"
        }
    }

    /// 見 `leftKeyImage`：同樣 exhaustive，同樣不要加 `default:`。
    private static func leftKeyLabel(_ key: TerminalKey) -> String {
        switch key {
        case .up: return "上"
        case .down: return "下"
        case .left: return "左"
        case .right: return "右"
        case .backspace: return "刪除"
        case .escape: return "Esc"
        case .enter: return "Enter"
        case .tab: return "Tab"
        case .ctrlC: return "中斷"
        case .shiftTab: return "Shift Tab"
        }
    }

    /// `⌫` 與 `↑` 之間要比方向鍵彼此之間更寬。
    ///
    /// R57 的緩解手段：`⌫` 被放在倒 T 的左上角（使用者指定），它的右鄰是 `↑`、
    /// 下方是 `←`，兩個都會連按，而刪字的破壞是靜默的。既然位置不動，就用
    /// 距離換安全 —— 這是**唯一**擋在「連按方向鍵手指漂移」與「靜默刪字」
    /// 之間的東西，不要為了版面好看把它調回 8pt。
    private static func spacingAfter(_ key: TerminalKey?) -> CGFloat {
        key == .backspace ? 18 : directionSpacing
    }

    // MARK: - 右膠囊：2×3

    private var rightCapsule: some View {
        VStack(spacing: 6) {
            ForEach(Array(KeyBarCatalog.rightRows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: Self.rightSpacing) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, item in
                        rightItem(item)
                    }
                }
            }
        }
        .padding(6)
        .background(.regularMaterial, in: .rect(cornerRadius: Self.capsuleCorner))
    }

    @ViewBuilder
    private func rightItem(_ item: KeyBarCatalog.Item) -> some View {
        switch item {
        case .key(let key):
            plainKeyButton(key)
        case .dismissKeyboard:
            KeyCap(systemImage: "keyboard.chevron.compact.down", text: nil,
                   height: Self.keyHeight, minWidth: Self.minKeyWidth)
                .asButton {
                    feedback.impactOccurred()
                    feedback.prepare()
                    onDismissKeyboard()
                }
                .accessibilityLabel("收起鍵盤")
        case .phrases:
            phrasesMenu
        case .moreKeys:
            moreKeysMenu
        }
    }

    private func plainKeyButton(_ key: TerminalKey) -> some View {
        let label: (image: String?, text: String?) = {
            switch key {
            case .escape: return (nil, "Esc")
            case .tab: return (nil, "Tab")
            case .enter: return ("return", nil)
            default: return (nil, "?")
            }
        }()
        return KeyCap(systemImage: label.image, text: label.text,
                      height: Self.keyHeight, minWidth: Self.minKeyWidth)
            .asButton {
                feedback.impactOccurred()
                feedback.prepare()
                onKey(key)
            }
    }

    /// 片語：`text.quote` 語族，跟「更多」的 `ellipsis.circle` 明確不同 ——
    /// 這是使用者在**點開之前**分辨兩顆相鄰 Menu 的第一道線索（R46）。
    private var phrasesMenu: some View {
        Menu {
            Section(Phrases.sectionTitle) {
                ForEach(Phrases.items, id: \.payload) { item in
                    Button(item.title) {
                        feedback.impactOccurred()
                        feedback.prepare()
                        onPhrase(item)
                    }
                }
            }
        } label: {
            KeyCap(systemImage: "text.quote", text: nil,
                   height: Self.keyHeight, minWidth: Self.minKeyWidth)
        }
        .accessibilityLabel("常用片語")
    }

    /// 更多：`ellipsis.circle`，iOS 的 overflow 慣例。
    ///
    /// **這個選單裡的每一項都是「選了立刻生效」**（R64）——包括排在最上面的
    /// 三個紅字斜線指令。跟片語選單（填草稿、按 ▶ 才送）語意相反，
    /// 兩者靠 icon 語族、section 標題與列的動詞前綴區隔。
    private var moreKeysMenu: some View {
        Menu {
            Section(MoreKeys.sectionTitle) {
                ForEach(MoreKeys.items, id: \.title) { item in
                    Button(item.title, role: item.isDestructive ? .destructive : nil) {
                        feedback.impactOccurred()
                        feedback.prepare()
                        switch item.action {
                        case .key(let key):
                            onKey(key)
                        case .command(let command):
                            // R55：不可逆的送出補一次 .warning —— 比一般按鍵的
                            // .light 重，是「我真的送了」的回饋。這三項沒有
                            // 確認框（使用者判斷二層選單已經夠），觸覺是唯一
                            // 的事後提示。
                            if item.isDestructive {
                                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                            }
                            onCommand(command)
                        }
                    }
                }
            }
        } label: {
            KeyCap(systemImage: "ellipsis.circle", text: nil,
                   height: Self.keyHeight, minWidth: Self.minKeyWidth)
        }
        .accessibilityLabel("更多按鍵")
    }
}

// MARK: - 鍵帽

/// 一顆鍵的外觀。**形狀就是 hit 區域**（R54）：`contentShape` 用的圓角矩形跟
/// 畫出來的背景是同一個，不多不少。
private struct KeyCap: View {
    let systemImage: String?
    let text: String?
    let height: CGFloat
    let minWidth: CGFloat

    var body: some View {
        Group {
            if let systemImage {
                Image(systemName: systemImage)
            } else if let text {
                Text(text).font(.footnote.monospaced())
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minWidth: minWidth, minHeight: height, maxHeight: height)
        .background(Color.primary.opacity(0.08), in: .rect(cornerRadius: 8))
        .contentShape(.rect(cornerRadius: 8))
    }
}

private extension View {
    /// 去掉 `.bordered` 的內建 inset —— 那正是原本十顆鍵需要 532pt 的主因。
    func asButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) { self }.buttonStyle(.plain)
    }
}

// MARK: - 可連按的鍵

/// 按下立刻送一次，按住超過門檻後開始連送，放開立刻停（R40）。
///
/// 用 `DragGesture(minimumDistance: 0)` 而不是 `Button` + `onLongPressGesture`：
/// 需要「按下」與「放開」兩個時點，而 `Button` 的 action 只在放開時才觸發，
/// `onLongPressGesture` 又只給單次 `perform`，兩者都做不出持續連發。
///
/// 計時本身不用 XCTest 測（跟原本 `^D` 的 0.6s 長按同理）；被測的是
/// `KeyBarCatalog.allowsRepeat` 這個分類。
private struct RepeatingKeyButton: View {
    let systemImage: String
    let accessibilityLabel: String
    let accessibilityHint: String
    let height: CGFloat
    let minWidth: CGFloat
    /// `isFirst` 為真代表這是按下當下的第一發，觸覺回饋只在那一發給。
    let onFire: (_ isFirst: Bool) -> Void

    /// 按住多久才開始連送。太短會讓「想按一下」變成連發。
    private static let repeatDelay: Duration = .milliseconds(400)
    /// 連送間隔，10 鍵／秒。
    private static let repeatInterval: Duration = .milliseconds(100)

    @State private var repeatTask: Task<Void, Never>?
    @State private var isPressed = false

    var body: some View {
        Image(systemName: systemImage)
            .frame(maxWidth: .infinity)
            .frame(minWidth: minWidth, minHeight: height, maxHeight: height)
            .background(Color.primary.opacity(isPressed ? 0.18 : 0.08), in: .rect(cornerRadius: 8))
            .contentShape(.rect(cornerRadius: 8))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        // onChanged 會在按住期間持續觸發，用 repeatTask 當旗標
                        // 確保只在真正的「按下」那一次啟動。
                        guard repeatTask == nil else { return }
                        isPressed = true
                        onFire(true)
                        repeatTask = Task { @MainActor in
                            try? await Task.sleep(for: Self.repeatDelay)
                            while !Task.isCancelled {
                                onFire(false)
                                try? await Task.sleep(for: Self.repeatInterval)
                            }
                        }
                    }
                    // 已知限制，刻意不修：
                    // (a) 按住之後把手指滑出這顆鍵的範圍，仍然繼續連送同一顆，
                    //     直到抬起手指才停。這跟實體鍵盤與系統鍵盤一致 ——
                    //     手勢綁在按下的那一顆。若改成「位移超出 bounds 就取消」，
                    //     連點 ↓ 時手指的輕微位移會被誤判成放開，比現在更糟。
                    // (b) 兩根手指同時按兩顆方向鍵的行為未定義。單手操作倒 T
                    //     不會有這個情境，做互斥要在 KeyBar 加共享 lock，
                    //     是範圍蔓延。
                    .onEnded { _ in
                        repeatTask?.cancel()
                        repeatTask = nil
                        isPressed = false
                    }
            )
            .onDisappear {
                // 返回列表時若手指還按著，Task 會繼續 onFire。`press()` 在
                // detach 之後雖然是 no-op，但不該靠那個守衛收尾。
                repeatTask?.cancel()
                repeatTask = nil
            }
            // 這不是 `Button`，VoiceOver 預設不會把它當可操作元件 —— 少了這兩行
            // 四顆方向鍵對 VO 使用者等於不存在。VO 只做單次送出，不做連發。
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default) { onFire(true) }
            .accessibilityLabel(accessibilityLabel)
            .accessibilityHint(accessibilityHint)
    }
}
