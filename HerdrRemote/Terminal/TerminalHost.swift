import SwiftUI
import SwiftTerm

/// 唯讀終端畫布。刻意不呼叫 becomeFirstResponder、不掛鍵盤 ——
/// SwiftTerm 的中文輸入法有未修復缺陷（issue #170），文字一律走原生 TextField。
///
/// view 由 TerminalSession 持有並直接餵資料，這裡只負責把它放進 SwiftUI 階層。
struct TerminalHost: UIViewRepresentable {
    let terminalView: TerminalView

    func makeUIView(context: Context) -> TerminalView {
        terminalView.backgroundColor = .black
        return terminalView
    }

    func updateUIView(_ view: TerminalView, context: Context) {}
}
