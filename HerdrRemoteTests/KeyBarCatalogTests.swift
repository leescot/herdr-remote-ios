import XCTest
@testable import HerdrRemote

/// 工具列的**佈線層級**測試：哪些鍵在主格、哪些只在選單裡、哪一顆需要再確認、
/// 哪些可以連按。
///
/// 刻意不測座標、圓角、SF Symbol 名稱、膠囊配色、repeat 的 400ms/100ms —— 那些是
/// 視覺，一測就變成佈局快照，改個間距就整批變紅卻抓不到任何真缺陷。
/// 這裡測的每一條都對應一個「改壞了會靜默出事」的事實。
final class KeyBarCatalogTests: XCTestCase {

    // MARK: - 主格上有什麼、沒有什麼

    /// 主格只放四個方向鍵 + Esc / Tab / Enter，加上三個 chrome 項目
    /// （片語、更多、收鍵盤）。
    ///
    /// 這條是**總清單**，不是主防線 —— 它等於把 `barItems` 的常數抄一份，
    /// 有人兩邊一起改就綠了。真正擋 R38／R39 的是下面那些 2D 位置測試與
    /// 「主格不得有破壞性鍵」的政策測試。留著是為了讓「多一顆／少一顆」
    /// 一眼看得出來。
    func testBarItemsAreExactlyTheAgreedSet() {
        XCTAssertEqual(
            KeyBarCatalog.barItems,
            [
                .key(.backspace), .key(.up), .key(.left), .key(.down), .key(.right),
                .key(.escape), .key(.tab), .key(.enter),
                .phrases, .moreKeys, .dismissKeyboard,
            ],
            "主格內容與 R39 定案不符"
        )
    }

    /// **主格上不得出現任何破壞性鍵。**
    ///
    /// `^C` / `^D` / `⇧Tab` 全部只能從「更多」選單進入（R41、R42、R44）。
    /// 負向驗證：有人為了「方便」把 `^C` 放回主格，這裡會紅 —— 那會讓
    /// `⌨`（右下角、很常按）的左鄰變回中斷鍵，正是 R39 規則 3 要擋的事。
    func testNoDestructiveKeyOnTheMainGrid() {
        for key in [TerminalKey.ctrlC, .shiftTab] {
            XCTAssertFalse(
                KeyBarCatalog.barKeys.contains(key),
                "\(key) 不該有主格入口，它只能從『更多』選單進入"
            )
        }
    }

    /// 左膠囊的形狀：兩列、第二列是完整的 `← ↓ →`、第一列中間是 `↑`。
    ///
    /// R57 之前兩個上角都是負空間；現在左上角讓給了 `⌫`（使用者指定位置），
    /// **但右上角仍然不准填** —— 兩個角都填掉，倒 T 就完全變成一塊 3×2 鍵盤，
    /// 左手再也讀不出「這是方向盤」（R38）。
    ///
    /// 這裡刻意分成三條斷言而不是整列比對，是為了讓失敗訊息直接說出**哪一件**
    /// 事被改壞了：形狀、`↑` 的位置、還是最後一個負空間被填掉。
    func testLeftCapsuleShapeAndItsRemainingEmptyCorner() {
        XCTAssertEqual(KeyBarCatalog.leftRows.count, 2,
                       "左膠囊是兩列（倒 T），不是三列的十字")
        XCTAssertEqual(KeyBarCatalog.leftRows[1], [.left, .down, .right],
                       "第二列必須是完整的 ← ↓ →")
        XCTAssertEqual(KeyBarCatalog.leftRows[0][1], .up,
                       "↑ 必須在第一列正中間，否則倒 T 的形狀就沒了")
        XCTAssertEqual(KeyBarCatalog.leftRows[0][0], .backspace,
                       "左上角這一格的許可名單只有 ⌫ —— 放別的鍵進來要紅")
        XCTAssertNil(KeyBarCatalog.leftRows[0][2],
                     "右上角是倒 T 僅存的負空間，不准再填東西進去")
    }

    /// 左膠囊上**唯一**的非方向鍵是 `⌫`。
    ///
    /// 這條跟上面的位置斷言互補：上面鎖「這一格是什麼」，這條鎖「整顆膠囊裡
    /// 不准再混進第二顆非方向鍵」。左膠囊是空間簇，多一顆工具鍵已經是讓步
    /// （R57），再多就變成一塊 3×2 鍵盤了。
    /// 負向驗證：把 `^C` 塞進左膠囊任何一格，這裡會紅。
    func testBackspaceIsTheOnlyNonDirectionKeyOnTheLeftCapsule() {
        let directions: Set<TerminalKey> = [.up, .down, .left, .right]
        let extras = KeyBarCatalog.leftKeys.filter { !directions.contains($0) }
        XCTAssertEqual(extras, [.backspace],
                       "左膠囊除了四個方向鍵之外只能有 ⌫，實際上還有：\(extras)")
    }

    /// `⌫` 有主格入口（R57 推翻了 R43 的「整顆不做」）。
    ///
    /// 這條跟上面那條分開，是因為它們會因為不同的原因變紅：上面是形狀被改壞，
    /// 這裡是**功能被拿掉** —— 沒有這顆鍵，Claude Code 按 Tab 補出來的文字
    /// 就完全清不掉，是死路而不只是不便。
    func testBackspaceIsReachableFromTheBar() {
        XCTAssertTrue(KeyBarCatalog.barKeys.contains(.backspace),
                      "⌫ 必須有主格入口 —— 少了它，Tab 補全塞進來的文字沒有任何辦法刪掉")
    }

    /// **主格與「更多」選單必須把所有 `TerminalKey` 剛好分完，且不重疊。**
    ///
    /// 這條補的是 `allowsRepeat` 那個 exhaustive switch 補不到的缺口：switch
    /// 會逼人替新 case 分類，但**不會逼人給它 UI 入口**。
    /// 用 `TerminalKey.allCases` 而不是手寫清單 —— 手寫清單漏改時兩邊會一起
    /// 缺同一顆鍵，測試仍然綠，等於白測。兩種迴歸靠這條抓：
    /// (a) 有人加了新的 `TerminalKey` 卻哪邊都沒放 → 死碼；
    /// (b) 有人把 `^C` 同時放上主格與選單 → 雙入口，R41 的「第一層沒有中斷鍵」
    ///     就靜默失效了。
    func testEveryTerminalKeyHasExactlyOneEntryPoint() {
        let onBar = Set(KeyBarCatalog.barKeys)
        let inMenu = Set(MoreKeys.keys)
        XCTAssertTrue(onBar.isDisjoint(with: inMenu),
                      "同一顆鍵不該同時有主格與選單入口：\(onBar.intersection(inMenu))")
        XCTAssertEqual(onBar.union(inMenu), Set(TerminalKey.allCases),
                       "有 TerminalKey 沒有任何 UI 入口（死碼）")
    }

    /// 右膠囊是 2×3。改成 2×4 時若只改 `barItems` 的期望值會綠，這條鎖的是
    /// R39 的**形狀**。
    func testRightCapsuleIsTwoByThree() {
        XCTAssertEqual(KeyBarCatalog.rightRows.map(\.count), [3, 3],
                       "右膠囊是 2×3；要改成別的形狀請先回頭讀 R39 的相鄰安全規則")
    }

    // MARK: - 相鄰安全規則（R39）

    /// 倒 T 的 `→` 右邊隔著膠囊縫就是右格底列最左。那一格不得是會送 PTY 的鍵 ——
    /// 方向鍵是連按的，水平漂移一格的機率不低。
    func testCellAdjacentToRightArrowDoesNotSendToPTY() {
        let bottomLeft = KeyBarCatalog.rightRows[1][0]
        XCTAssertEqual(bottomLeft, .phrases,
                       "→ 的右鄰必須是只開選單、不送 PTY 的項目")
    }

    /// `⌨` 釘在右下角（使用者指定），它的左鄰同樣不得是會送 PTY 的鍵 ——
    /// 收鍵盤是很常按的動作，每次伸過去都會經過左鄰那一格。
    func testDismissKeyboardSitsBottomRightWithHarmlessNeighbour() {
        XCTAssertEqual(KeyBarCatalog.rightRows[1].last, .dismissKeyboard,
                       "收鍵盤必須在右下角")
        XCTAssertEqual(KeyBarCatalog.rightRows[1][1], .moreKeys,
                       "收鍵盤的左鄰必須是只開選單、不送 PTY 的項目")
    }

    /// `↵`（確認）與中斷不得同欄：瞄準確認鍵左偏就中斷，比瞄準鍵盤鍵左偏更糟 ——
    /// 後者發生在「我要看畫面」，前者發生在「我要同意選單」。
    ///
    /// 主格已經沒有中斷鍵，所以這條退化成「`↵` 那一欄底下不是會送 PTY 的鍵」。
    func testEnterColumnHasNoPTYKeyBelowIt() throws {
        let column = try XCTUnwrap(KeyBarCatalog.rightRows[0].firstIndex(of: .key(.enter)),
                                   "↵ 應該在右格第一列")
        if case .key(let key) = KeyBarCatalog.rightRows[1][column] {
            XCTFail("↵ 正下方不該是會送 PTY 的 \(key)")
        }
    }

    // MARK: - 連按

    /// 只有四個方向鍵可以按住連送。
    ///
    /// 負向驗證：有人把 repeat 接到整條 bar，這裡會紅 —— `Esc` / `↵` / `^C`
    /// 連發的後果是使用者按著不放就送出一串中斷或確認。
    func testOnlyDirectionKeysAndBackspaceAllowRepeat() {
        for key in [TerminalKey.up, .down, .left, .right] {
            XCTAssertTrue(KeyBarCatalog.allowsRepeat(key), "\(key) 是連按的主力，必須支援按住連送")
        }
        XCTAssertTrue(KeyBarCatalog.allowsRepeat(.backspace),
                      "⌫ 要能按住連刪 —— 沒有 repeat 使用者會狂點，狂點更容易漂移到隔壁的 ↑／←")
        for key in [TerminalKey.escape, .enter, .tab, .ctrlC, .shiftTab] {
            XCTAssertFalse(KeyBarCatalog.allowsRepeat(key), "\(key) 連發會出事，不該支援按住連送")
        }
    }

    // MARK: - 「更多」選單

    /// 內容、順序與**完整文案**。
    ///
    /// R64 之後順序是**破壞性的三個在最上面**（使用者指定，違反 iOS 慣例）。
    /// 文案鎖整句而不是只查前綴：`hasPrefix("送出")` 對「送出隨便」也會綠。
    func testMoreKeysMenuContentsOrderAndTitles() {
        XCTAssertEqual(
            MoreKeys.items.map(\.action),
            [.command("/exit"), .command("/clear"), .command("/compact"),
             .key(.shiftTab), .key(.ctrlC)],
            "更多選單的內容或順序與 R64 定案不符"
        )
        XCTAssertEqual(MoreKeys.items.map(\.title),
                       ["送出 /exit", "送出 /clear", "送出 /compact",
                        "送出 Shift+Tab", "送出中斷（^C）"],
                       "選單文案是契約，改了會讓兩顆 Menu 的區辨線索失效")
        XCTAssertEqual(MoreKeys.items.map(\.isDestructive),
                       [true, true, true, false, false],
                       "三個斜線指令是不可逆的，必須標紅")
    }

    /// **破壞性項目在最上面**是使用者指定的（R64），違反 iOS 慣例。
    ///
    /// 單獨鎖這一條，是因為它很可能被日後某個「順手照慣例修正」的改動翻掉 ——
    /// 那不是修正，那是推翻使用者的決定。要改請先讀 R64。
    func testDestructiveCommandsAreAtTheTopNotTheBottom() {
        let firstSafe = MoreKeys.items.firstIndex { !$0.isDestructive }
        let lastDestructive = MoreKeys.items.lastIndex { $0.isDestructive }
        XCTAssertNotNil(firstSafe)
        XCTAssertNotNil(lastDestructive)
        XCTAssertLessThan(lastDestructive!, firstSafe!,
                          "破壞性項目必須全部排在安全項目之前（R64，使用者指定）")
    }

    /// 這個選單裡**沒有任何需要額外確認的項目**（R64：^D 整個移除）。
    ///
    /// 三個斜線指令選了就送，保護只剩「要先點開選單」這一層 —— 這是使用者
    /// 判斷後接受的代價，不是漏做。
    func testMoreKeysMenuHasNoEOFEntryAnyMore() {
        XCTAssertFalse(MoreKeys.items.contains { $0.title.contains("EOF") },
                       "^D 已移除（真機實測沒有作用），不該再出現在選單裡")
    }

    /// 「更多」選單裡的斜線指令**不得自帶換行**。
    ///
    /// 跟片語那條同樣的理由（R53／R58）：CR 一律由 `submit()` 加，而且它是
    /// 分開送的第二則訊息。指令自帶 `\r` 會變成雙 CR，或被換行轉空格的邏輯
    /// 吃掉，兩種都不是使用者要的。
    func testMoreKeysCommandsContainNoNewline() {
        for item in MoreKeys.items {
            guard case .command(let command) = item.action else { continue }
            XCTAssertFalse(command.contains { $0.isNewline },
                           "「\(command)」含換行 —— 送出用的 CR 由 submit() 分開加")
            XCTAssertTrue(command.hasPrefix("/"),
                          "這一族是斜線指令，「\(command)」看起來不像")
        }
    }

    /// 兩個選單的 section 標題必須成對而且語意相反 —— 這是使用者在**點開之前**
    /// 唯一能分辨兩顆相鄰 Menu 的線索之一（另外兩道是 icon 語族與列的動詞前綴）。
    func testMenuSectionTitlesStateOppositeSemantics() {
        XCTAssertEqual(Phrases.sectionTitle, "填入指令")
        XCTAssertEqual(MoreKeys.sectionTitle, "送出按鍵")
        XCTAssertNotEqual(Phrases.sectionTitle, MoreKeys.sectionTitle,
                          "兩顆相鄰的 Menu 若用同一個標題，就失去了打開前的區辨線索")
    }

    // MARK: - 片語選單

    /// 清單本身。`/usage` 不是 `/usuage`（使用者原話的筆誤）。
    func testPhrasePayloads() {
        XCTAssertEqual(
            Phrases.items.map(\.payload),
            ["/usage", "/status", "/model", "/resume", "/herdr", "/kimi-webbridge"],
            "片語清單與 R45 定案不符"
        )
    }

    /// 片語文案必須正好是「填入 <payload>」—— 動詞前綴跟「更多」的「送出 …」
    /// 形成對照，而且 title 與 payload 綁死，避免顯示的跟實際填進去的不一致。
    func testPhraseTitleAlwaysMatchesItsPayload() {
        for item in Phrases.items {
            XCTAssertEqual(item.title, "填入 \(item.payload)",
                           "片語文案必須是「填入 <payload>」，否則使用者看到的跟填進草稿的會不一樣")
        }
    }

    /// **payload 不得含換行。**
    ///
    /// 有人可能覺得「片語應該自己帶 Enter」而寫成 `"/clear\r"`。那會出事：
    /// 片語只填草稿（R45），CR 一律由 `submit()` 加（R53）——自帶 CR 會變成
    /// 雙 CR，或被 R31 的換行轉空格邏輯吃掉，兩種都不是使用者要的。
    func testPhrasePayloadsContainNoNewline() {
        for item in Phrases.items {
            XCTAssertFalse(item.payload.contains { $0.isNewline },
                           "「\(item.payload)」含換行 —— 片語只填草稿，送出用的 CR 由 submit() 加")
        }
    }

    /// 套用片語是**整行取代**，不是附加。斜線指令必須是整行。
    func testApplyingPhraseReplacesTheWholeDraft() throws {
        let model = try XCTUnwrap(Phrases.items.first { $0.payload == "/model" })
        XCTAssertEqual(Phrases.apply(model, replacing: ""), "/model")
        XCTAssertEqual(Phrases.apply(model, replacing: "打到一半的中文草稿"), "/model",
                       "已有草稿時必須整行取代 —— 附加會產生無效的指令行")
    }
}
