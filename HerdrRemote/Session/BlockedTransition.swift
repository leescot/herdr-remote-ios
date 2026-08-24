import Foundation

/// F2（spec §5.1／§8.1 的規格落差補丁）：blocked 代表 agent 在等使用者回應，
/// 列表要附加 haptic，但**只在「新出現的 blocked」才震動**——否則每 3 秒
/// poll 一次、只要還有 pane 停在 blocked 就會一直震。
///
/// 這個「新出現」判斷純粹是集合差異，跟 SwiftUI 生命週期無關，抽成獨立函式
/// 讓它可以脫離 `SessionListView.onChange` 單獨用 XCTest 驗證（見
/// BlockedTransitionTests）。
enum BlockedTransition {
    /// `current` 裡但不在 `previous` 裡的 pane —— 這一批才是「剛開始等你」的，
    /// 值得觸發一次 haptic。持續存在的 blocked（在兩邊都有）不算新出現。
    static func newlyBlocked(previous: Set<String>, current: Set<String>) -> Set<String> {
        current.subtracting(previous)
    }
}
