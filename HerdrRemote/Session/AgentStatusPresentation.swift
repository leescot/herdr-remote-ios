import SwiftUI

/// `SessionListView` 需要的「狀態 → 顏色」對應表。抽成獨立、不依賴 SwiftUI
/// View 生命週期的 extension，讓這個對應關係可以脫離 UI 直接用 XCTest 驗證
/// （見 AgentStatusPresentationTests）——SwiftUI View 本身很難做邏輯單元測試，
/// 不該把這種純對應關係埋在 `body` 裡。
extension AgentStatus {
    var indicatorColor: Color {
        switch self {
        case .blocked: return .red
        case .working: return .yellow
        case .done:    return .blue
        case .idle:    return .green
        case .unknown: return .gray
        }
    }
}
