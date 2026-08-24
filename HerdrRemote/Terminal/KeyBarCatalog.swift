import Foundation

/// 工具列上「有哪些東西、各自屬於哪一類」的純資料與純函式。
///
/// 抽出來的理由跟當初 `KeyBar.requiresConfirmation` 一樣：佈局、手勢與 SwiftUI
/// Menu 的呈現都沒辦法用一般 XCTest（不是 XCUITest）驗證，但「哪些鍵在主格上、
/// 哪些只在選單裡、哪一顆需要再確認」這種**佈線層級**的事實可以、也應該脫離
/// 視圖單獨測。負向驗證的目標是：有人把 `^D` 從選單搬到主格、或讓它跳過確認
/// 直接送出時，測試要紅。
///
/// 版面（R39）：
/// ```
///       [↑]         │  Esc    Tab    ↵
///  [←]  [↓]  [→]    │  片語    ⋯     ⌨
/// ```
/// 左右是兩顆獨立膠囊，不是同一條裡畫分隔線 —— 左邊是空間簇（方向），
/// 右邊是指令格，性質不同。
enum KeyBarCatalog {
    /// 工具列上一個位置可以是四種東西之一：送 PTY 的按鍵、收鍵盤、
    /// 兩個 Menu 各一。
    ///
    /// 刻意**不**把 `.dismissKeyboard` / `.phrases` / `.moreKeys` 塞進
    /// `TerminalKey`：那個 enum 的契約是「能被 `InputEncoder` 編成位元組送進
    /// PTY」，而這三者一個改 focus、兩個開選單，都編不出來。硬塞會讓
    /// `InputEncoder.sequence(for:)` 出現無法實作的 case（見 R46）。
    enum Item: Equatable {
        case key(TerminalKey)
        case dismissKeyboard
        case phrases
        case moreKeys
    }

    // MARK: - 左膠囊：方向鍵（倒 T）

    /// 左膠囊的兩列。第一列左邊是 `⌫`、中間是 `↑`，**右邊的 `nil` 必須保持空**。
    ///
    /// 原本兩個角都是負空間：倒 T 之所以讀得出「方向簇」就是靠它們，填滿之後
    /// 左手看到的會變成一塊 3×2 鍵盤而不是方向盤（R38）。
    ///
    /// R57 之後左上角讓給 `⌫`（使用者指定位置）。**右上角仍然不准填** ——
    /// 兩個角都填掉，倒 T 的形狀就完全消失了。
    ///
    /// 這一格的已知風險，改動前先讀 R57：`⌫` 的左鄰是 `↑`、下方是 `←`，
    /// 兩個都是會連按的鍵，而**刪字的破壞是靜默的**（不像 `^C` 會看到中斷）。
    /// 緩解手段寫在 `KeyBar` 的間距常數上，不是靠使用者小心。
    static let leftRows: [[TerminalKey?]] = [
        [.backspace, .up, nil],
        [.left, .down, .right],
    ]

    /// 左膠囊上真的存在的鍵，供目錄測試使用。**包含 `⌫`**，所以名字不再只是
    /// 「方向鍵」——留著這個名稱是因為它仍然是「左膠囊的鍵」，改名要動的
    /// 呼叫端比說明清楚的價值高。
    static var leftKeys: [TerminalKey] {
        leftRows.flatMap { $0 }.compactMap { $0 }
    }

    // MARK: - 右膠囊：2×3

    /// 排列受三條相鄰安全規則約束（R39），改動前先讀那一條：
    /// 1. 底列最左緊鄰倒 T 的 `→`，不得放破壞性鍵 —— 這裡是片語（只開選單、
    ///    不送 PTY，誤觸無傷）。
    /// 2. `↵` 與中斷不得同欄 —— 瞄準確認鍵左偏就中斷，比瞄準鍵盤鍵左偏更糟。
    /// 3. `⌨` 釘在右下角（使用者指定），所以它的左鄰也不得是破壞性鍵 ——
    ///    這裡是「更多」選單，同樣只開選單。
    ///
    /// 於是主格上一顆破壞性鍵都沒有：`^C` / `^D` / `⇧Tab` 全部退到「更多」裡。
    static let rightRows: [[Item]] = [
        [.key(.escape), .key(.tab), .key(.enter)],
        [.phrases, .moreKeys, .dismissKeyboard],
    ]

    /// 工具列上（不含選單內部）所有的項目。
    static var barItems: [Item] {
        leftKeys.map { Item.key($0) } + rightRows.flatMap { $0 }
    }

    /// 主格上直接送進 PTY 的鍵。選單裡的鍵不算在內。
    static var barKeys: [TerminalKey] {
        barItems.compactMap { if case .key(let key) = $0 { return key } else { return nil } }
    }

    // MARK: - 連按

    /// 按住可以連送的鍵。只有方向鍵。
    ///
    /// 使用者的實際用法是「連續按 ↓」，連點不如按住準 —— 尤其 `↓` 夾在
    /// `←` 與 `→` 中間，每點一次都是一次誤觸機會（R40）。
    ///
    /// 節奏寫死在視圖層：按下立刻送一鍵 + 一次 `.light` haptic，400ms 後
    /// 每 100ms 連送。**repeat 期間不再震動** —— F3 當初要修的就是連按時的
    /// 連續嗡嗡聲，若每一發都震會比原本更糟。
    ///
    /// 負向驗證：把 repeat 接到整條 bar（例如讓這個函式回傳 `true`），
    /// 對應測試會紅。
    /// `⌫` 也可以連按：刪一個長參數時連刪是剛需，而且**沒有 repeat 使用者會
    /// 狂點**，狂點反而更容易漂移到隔壁的 `↑`／`←`。代價是誤觸的後果從
    /// 「刪一個字」變成「刪一串」，這個取捨記在 R57。
    static func allowsRepeat(_ key: TerminalKey) -> Bool {
        switch key {
        case .up, .down, .left, .right, .backspace: return true
        case .escape, .enter, .tab, .ctrlC, .shiftTab: return false
        }
    }
}

// MARK: - 「更多」選單

/// 主格放不下、又不值得為它佔一格的按鍵。
///
/// `^C` 降到這裡的理由不是它不重要，而是 **`Esc` 才是 agent TUI 的一 tap
/// 中斷**（各 agent 的提示同時有 `esc to interrupt` 與 `ctrl+c to interrupt`），
/// 而 `Esc` 就在第一層最左。分工是：中斷 agent 回合走 `Esc`；shell 的 SIGINT
/// （`npm test`、編譯）、TUI 已死不吃 Esc（卡在子行程、pager、vim）、
/// readline 取消當行，才走這裡的 `^C`（R41）。
enum MoreKeys {
    /// 選單的 section 標題。跟 `Phrases.sectionTitle` 成對，是「這一族會立刻
    /// 生效、那一族只填草稿」的第一道說明；當常數而不是在 UI 層手寫，是為了
    /// 讓它跟下面 `title` 的動詞前綴綁在一起改（R46）。
    static let sectionTitle = "送出按鍵"

    /// 這個選單裡的項目**混了兩種動作**（R64）：
    /// - `.key`：送一個按鍵序列（`^C`、`⇧Tab`）
    /// - `.command`：送一整行斜線指令（文字 + Enter，走 `TerminalSession.submit`）
    ///
    /// 分成兩個 case 而不是把指令硬塞進 `TerminalKey`：那個 enum 的契約是
    /// 「能被 `InputEncoder` 編成位元組」，一行 `/clear` 不屬於按鍵。
    enum Action: Equatable {
        case key(TerminalKey)
        case command(String)
    }

    struct Item: Equatable {
        /// 帶動詞的文案。跟片語選單的「填入 …」對照，讓人一眼看出這一族是
        /// **送出**、那一族是**填草稿**（R46）。
        let title: String
        let action: Action
        /// 紅字。
        let isDestructive: Bool
    }

    /// **破壞性的三個排在最上面**（R64，使用者指定）。
    ///
    /// 這違反 iOS 慣例（破壞性項目通常排最後），也違反本專案先前的
    /// R42／R45 —— 那兩條的理由是「不可逆的東西不能一下就送出去」。
    /// 使用者的論證是「要先點開選單才選得到，二層選單本身就是保護」，
    /// 而且這是他每天在用的操作。
    ///
    /// **代價（刻意接受，不是沒想到）**：這三項現在**選了立刻生效**，
    /// 沒有填草稿那道反悔的機會；而且它們就在手指展開選單後最先碰到的位置。
    /// `/clear` 選錯一次，agent 的上下文就沒了。
    /// 要改回來的話，動的是這個陣列的順序與 `Phrases`，不是什麼結構。
    static let items: [Item] = [
        .init(title: "送出 /exit", action: .command("/exit"), isDestructive: true),
        .init(title: "送出 /clear", action: .command("/clear"), isDestructive: true),
        .init(title: "送出 /compact", action: .command("/compact"), isDestructive: true),
        .init(title: "送出 Shift+Tab", action: .key(.shiftTab), isDestructive: false),
        .init(title: "送出中斷（^C）", action: .key(.ctrlC), isDestructive: false),
    ]

    /// 這個選單裡會直接送進 PTY 的按鍵，供目錄測試跟 `TerminalKey` 對帳。
    static var keys: [TerminalKey] {
        items.compactMap { if case .key(let key) = $0.action { return key } else { return nil } }
    }
}

// MARK: - 片語選單

/// 常用的斜線指令。選了**只填進 PromptField 的草稿，不送 PTY**。
///
/// 清單裡有三個不可逆（`/exit` 結束 session > `/clear` 清上下文 >
/// `/compact` 壓縮對話）。若點了直接送，手指在選單上偏一格 session 就沒了，
/// 比原本 `^D` 的長按更容易誤觸。填草稿 → 使用者看見 → 按 ▶ 才送，
/// 本身就是一道確認，**不必再彈 alert**（選單 + 對話框 + ▶ 三步太重）(R45)。
enum Phrases {
    /// 見 `MoreKeys.sectionTitle`。
    static let sectionTitle = "填入指令"

    struct Item: Equatable {
        /// 帶動詞：「填入 …」。見 `MoreKeys.Item.title` 的對照說明。
        let title: String
        /// 真正寫進草稿的字串。
        let payload: String
    }

    /// **這裡只放安全的指令。**
    ///
    /// R64 之後 `/exit`／`/clear`／`/compact` 搬到「更多」選單並改成直接送出，
    /// 所以這個清單裡不再有任何不可逆的東西 —— `isDestructive` 這個欄位也
    /// 跟著移除（沒有 `true` 的分支就是死碼）。若日後要加破壞性片語，
    /// 先想清楚它該不該待在「填草稿」這一族。
    ///
    /// 這些是 Claude Code 的斜線指令（含使用者自己的 skill）。
    /// codex / grok 的 pane 一樣會填進去，送出後多半被當成未知指令；
    /// shell pane 更不會有作用。依 agent 切換清單這版刻意不做（R45）。
    static let items: [Item] = [
        .init(title: "填入 /usage", payload: "/usage"),
        .init(title: "填入 /status", payload: "/status"),
        .init(title: "填入 /model", payload: "/model"),
        .init(title: "填入 /resume", payload: "/resume"),
        .init(title: "填入 /herdr", payload: "/herdr"),
        .init(title: "填入 /kimi-webbridge", payload: "/kimi-webbridge"),
    ]

    /// 套用一則片語到現有草稿。
    ///
    /// **整行取代**，不是附加、也不是「空才填、有字就拒絕」—— 斜線指令本來
    /// 就必須是整行；做成拒絕會讓人以為片語壞了。使用者在按 ▶ 之前看得到
    /// 被換掉的內容，所以取代是安全的（R45）。
    ///
    /// 參數標籤用 `replacing:` 而不是 `to:`，是為了讓呼叫端讀起來就是取代：
    /// `draft = Phrases.apply(item, replacing: draft)`。
    /// 舊草稿在實作裡用不到，但**不要把參數刪掉** —— 沒有它就寫不出
    /// 「舊草稿真的被丟掉」這個斷言，呼叫端也看不出這個函式跟現有草稿有關係。
    static func apply(_ item: Item, replacing _: String) -> String {
        item.payload
    }
}
