import XCTest
import UIKit
@testable import HerdrRemote

/// 終端的字級與正文對比（R47／R48）。
///
/// 這兩件事使用者是用眼睛發現的（「字太小」「亮度有差」），但它們各自對應一個
/// **具體的常數**，而且都很容易在日後被靜默弄丟：
/// - 有人把 `TerminalView(frame:font:)` 改回只傳 `frame`，字級悄悄回到 SwiftTerm
///   預設的 12pt，而且**不會有任何編譯錯誤**
/// - 有人「順手」呼叫 `configureNativeColors()`，前景就被系統 label color 蓋掉
///
/// 所以測的是 public API 上讀得到的值，不是渲染出來的像素 —— 對像素斷言會變成
/// 佈局快照，換個 iOS 版本就整批變紅卻抓不到真缺陷。
@MainActor
final class TerminalAppearanceTests: XCTestCase {
    private func makeSession() -> TerminalSession {
        let agent = AgentEntry(
            paneID: "w1:p4", workspaceID: "w1", kind: "claude", title: "t", status: .idle,
            scroll: ScrollInfo(offsetFromBottom: 0, maxOffsetFromBottom: 0, viewportRows: 24),
            geometry: PaneGeometry(cols: 80, rows: 24)
        )
        return TerminalSession(agent: agent,
                               geometry: PaneGeometry(cols: 80, rows: 24),
                               channel: FakeChannel())
    }

    /// 字級必須是那個具名常數，而且要在**建構當下**就生效 —— 這裡沒有呼叫
    /// `attach()`，讀到的就是 `init` 的結果。
    ///
    /// 早於量測這件事本身沒辦法直接斷言，但它是這條測試存在的理由：字級若等到
    /// view 建好之後才改，第一次會用 12pt 量出格數送一次 resize、改完再送第二次，
    /// 遠端 pane 會先縮成一個尺寸再變成另一個（R47）。
    ///
    /// 負向驗證：把 `init` 的 `font:` 參數拿掉，這裡會讀到 SwiftTerm 預設的 12。
    func testTerminalFontIsSetAtConstructionTime() {
        let session = makeSession()
        XCTAssertEqual(session.terminalView.font.pointSize, TerminalSession.terminalFontSize,
                       "終端字級不是設定的常數 —— 檢查 TerminalView(frame:font:) 的 font 有沒有被拿掉")
        XCTAssertEqual(TerminalSession.terminalFontSize, 15,
                       "15pt 是 R47 的定案值。要改請先讀 R47：欄數是字級的下游，"
                       + "改小會讓開發機上那個 pane 在手機連著期間變窄")
    }

    /// 字型必須是等寬的 —— 終端排版完全靠這個前提。
    func testTerminalFontIsMonospaced() {
        let session = makeSession()
        XCTAssertTrue(session.terminalView.font.fontDescriptor
                        .symbolicTraits.contains(.traitMonoSpace),
                      "終端字型必須等寬，否則 agent TUI 的框線與對齊全部會壞掉")
    }

    /// 正文前景必須是那顆近白，不是 SwiftTerm 預設的 54% 灰。
    ///
    /// 負向驗證：把 `init` 裡設 `nativeForegroundColor` 那行拿掉，這裡會讀到
    /// `#8A8A8A`（35389/65535 ≈ 0.54）。
    func testTerminalForegroundIsNearWhiteNotTheDefaultGrey() {
        let session = makeSession()
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        session.terminalView.nativeForegroundColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)

        XCTAssertEqual(red, 229 / 255, accuracy: 0.01, "前景不是 #E5E5E5")
        XCTAssertEqual(green, 229 / 255, accuracy: 0.01, "前景不是 #E5E5E5")
        XCTAssertEqual(blue, 229 / 255, accuracy: 0.01, "前景不是 #E5E5E5")

        // 直接鎖「比預設灰亮很多」這個意圖，而不只是鎖一組數字 —— 有人若改成
        // 別的顏色，至少不能改回原本那種看不清楚的亮度。
        XCTAssertGreaterThan(red, 0.8,
                             "正文前景明顯偏暗。SwiftTerm 預設是 54% 灰（#8A8A8A），"
                             + "在 OLED 黑底上使用者實際回報看不清楚，見 R48")
    }

    /// 背景維持黑。前景改亮之後若有人「順手」也把背景調亮，對比會一起垮掉。
    func testTerminalBackgroundStaysBlack() {
        let session = makeSession()
        var white: CGFloat = 1, alpha: CGFloat = 0
        session.terminalView.nativeBackgroundColor.getWhite(&white, alpha: &alpha)
        XCTAssertLessThan(white, 0.1, "終端背景應該維持黑底")
    }
}
