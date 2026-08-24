import Foundation

enum AgentStatus: String, Decodable, Hashable, Sendable {
    case blocked, working, done, idle, unknown

    /// 排序權重。數字小的排前面 —— blocked 代表 agent 正在等使用者，最需要被看到。
    var sortRank: Int {
        switch self {
        case .blocked: return 0
        case .working: return 1
        case .done:    return 2
        case .idle:    return 3
        case .unknown: return 4
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AgentStatus(rawValue: raw) ?? .unknown
    }
}

struct ScrollInfo: Decodable, Equatable, Hashable, Sendable {
    let offsetFromBottom: Int
    let maxOffsetFromBottom: Int
    let viewportRows: Int

    enum CodingKeys: String, CodingKey {
        case offsetFromBottom = "offset_from_bottom"
        case maxOffsetFromBottom = "max_offset_from_bottom"
        case viewportRows = "viewport_rows"
    }

    /// scrollback 為 0 時 UI 不該顯示捲軸，也不該接受上滑手勢。
    var hasScrollback: Bool { maxOffsetFromBottom > 0 }
}

struct PaneGeometry: Equatable, Hashable, Sendable {
    let cols: Int
    let rows: Int
}

/// Hashable：Task 8 的 `RootView` 用 `.navigationDestination(item: $selected)`
/// 導頁，這個 SwiftUI API 要求 item 型別是 `Hashable`（不只 `Identifiable`）。
struct AgentEntry: Identifiable, Equatable, Hashable, Sendable {
    var id: String { paneID }
    let paneID: String
    let workspaceID: String
    let kind: String
    let title: String
    let status: AgentStatus
    let scroll: ScrollInfo?
    let geometry: PaneGeometry?
    /// herdr 給這個 agent 的別名（`herdr agent start <name>` / `agent rename` 設的）。
    ///
    /// 大部分 pane 沒有別名 —— 手動起的 agent 就是 `nil`。**不要**把它當必要欄位：
    /// 缺 key、`null`、空白字串都一律視為沒有（見 `SnapshotParser`）。
    /// 這跟 `agent_status` 的契約不同，那個缺了就該整份解析失敗。
    ///
    /// 注意它跟 `PaneInfo.label`（`rename_pane` 設的 pane 標籤）是**兩個不同的東西**，
    /// 我們只讀 agent 別名。
    var name: String? = nil
}

struct WorkspaceGroup: Identifiable, Equatable, Sendable {
    var id: String { workspaceID }
    let workspaceID: String
    let label: String
    let agents: [AgentEntry]
}
