import Foundation

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

enum SnapshotParser {
    // MARK: 對應 herdr api snapshot 的線上格式

    private struct Envelope: Decodable {
        let result: ResultBox
        struct ResultBox: Decodable { let snapshot: Snapshot }
    }

    private struct Snapshot: Decodable {
        let agents: [RawAgent]
        let panes: [RawPane]
        let workspaces: [RawWorkspace]
        let layouts: [RawLayout]
    }

    private struct RawAgent: Decodable {
        let paneID: String
        let workspaceID: String
        let agent: String
        // agent_status 視為必要欄位：缺少這個 key 會在 keyed container 階段就讓
        // JSONDecoder 丟 keyNotFound，整份 snapshot 解析直接失敗（不會走到
        // AgentStatus.init(from:) 的「未知值回退 .unknown」容錯邏輯 —— 那只處理
        // 「值存在但無法辨識」，不處理「值不存在」）。這是刻意的協定契約，不是疏漏：
        // 缺欄位代表 herdr 端回傳的資料格式本身有問題，優雅降級（保留前一次列表、
        // 顯示錯誤）由呼叫端 SnapshotPoller（Task 8）負責，不該在這裡靜默吞掉。
        let agentStatus: AgentStatus
        let terminalTitleStripped: String?
        /// 別名。`AgentInfo.name` 在 herdr 的 schema 裡是 `["string", "null"]`，
        /// 而且沒取名的 agent 會**整個省略這個 key**（實測本機 snapshot），
        /// 所以這裡是 optional，缺 key 與 `null` 都自然變成 `nil`。
        let name: String?

        enum CodingKeys: String, CodingKey {
            case paneID = "pane_id"
            case workspaceID = "workspace_id"
            case agent
            case agentStatus = "agent_status"
            case terminalTitleStripped = "terminal_title_stripped"
            case name
        }
    }

    private struct RawPane: Decodable {
        let paneID: String
        let scroll: ScrollInfo?

        enum CodingKeys: String, CodingKey {
            case paneID = "pane_id"
            case scroll
        }
    }

    private struct RawWorkspace: Decodable {
        let workspaceID: String
        let label: String

        enum CodingKeys: String, CodingKey {
            case workspaceID = "workspace_id"
            case label
        }
    }

    private struct RawLayout: Decodable {
        let panes: [LayoutPane]
        struct LayoutPane: Decodable {
            let paneID: String
            let rect: Rect
            enum CodingKeys: String, CodingKey {
                case paneID = "pane_id"
                case rect
            }
        }
        struct Rect: Decodable {
            let width: Int
            let height: Int
        }
    }

    // MARK: 公開介面

    static func parse(_ data: Data) throws -> [WorkspaceGroup] {
        // 刻意不用 .convertFromSnakeCase：它會先把 JSON 的 "pane_id" 轉成 "paneId"，
        // 再去比對 CodingKey 的 stringValue。我們的 CodingKeys 宣告的是 "pane_id"，
        // 屬性名又是 paneID（大寫 ID），兩邊都對不上。全部走顯式 CodingKeys 最可靠。
        let decoder = JSONDecoder()
        let snapshot = try decoder.decode(Envelope.self, from: data).result.snapshot

        let scrollByPane = Dictionary(
            snapshot.panes.map { ($0.paneID, $0.scroll) },
            uniquingKeysWith: { first, _ in first }
        )
        // pane 的網格尺寸只存在於 layouts[].panes[].rect，panes[] 沒有 cols。
        var geometryByPane: [String: PaneGeometry] = [:]
        for layout in snapshot.layouts {
            for pane in layout.panes {
                geometryByPane[pane.paneID] = PaneGeometry(cols: pane.rect.width, rows: pane.rect.height)
            }
        }
        let labelByWorkspace = Dictionary(
            snapshot.workspaces.map { ($0.workspaceID, $0.label) },
            uniquingKeysWith: { first, _ in first }
        )

        let entries = snapshot.agents.map { raw in
            AgentEntry(
                paneID: raw.paneID,
                workspaceID: raw.workspaceID,
                kind: raw.agent,
                title: raw.terminalTitleStripped ?? raw.agent,
                status: raw.agentStatus,
                scroll: scrollByPane[raw.paneID] ?? nil,
                geometry: geometryByPane[raw.paneID],
                // 空白字串當成沒有別名 —— `herdr agent rename` 允許清空，
                // 清空之後畫面不該出現一個「· · kind · status」的空洞。
                name: raw.name?.trimmingCharacters(in: .whitespacesAndNewlines)
                    .nilIfEmpty
            )
        }

        let grouped = Dictionary(grouping: entries, by: \.workspaceID)
        return grouped
            .map { workspaceID, agents in
                WorkspaceGroup(
                    workspaceID: workspaceID,
                    label: labelByWorkspace[workspaceID] ?? workspaceID,
                    agents: sorted(agents)
                )
            }
            .sorted { lhs, rhs in
                let l = lhs.agents.first?.status.sortRank ?? Int.max
                let r = rhs.agents.first?.status.sortRank ?? Int.max
                return l == r ? lhs.label < rhs.label : l < r
            }
    }

    /// 列表第二行的文案。
    ///
    /// 抽成純函式而不是寫在 view 裡，是為了讓各種組合都測得到 —— 這種
    /// 一行字串的分支最容易在改版時被靜默改壞。
    ///
    /// 第一行維持 `title`（`terminal_title_stripped`，也就是「正在做什麼」）；
    /// 「這是哪一格」的資訊全部放第二行。對調的話，正在跑的中文任務會被擠掉。
    ///
    /// 順序是 **agent 資訊 → pane ID → 狀態**（R62，使用者指定）：
    /// ```
    /// ios-claude · claude · w1:p1 · working     ← 有別名
    /// codex · w1:p8 · idle                      ← 沒別名
    /// ```
    /// - 別名與 kind 都算「這是哪一個 agent」，兩者都保留 —— 使用者明確說
    ///   agent 名仍需要知道
    /// - `paneID` 是拿去打指令的定址 handle（`herdr agent prompt w1:p8 …`），
    ///   **一定存在**，所以它是這行裡唯一保證出現的識別碼
    /// - 狀態放最後：它每幾秒就會變，放前面會讓眼睛每次都先讀到會動的東西
    static func subtitle(for agent: AgentEntry) -> String {
        var parts: [String] = []
        if let name = agent.name { parts.append(name) }
        parts.append(agent.kind)
        parts.append(agent.paneID)
        parts.append(agent.status.rawValue)
        return parts.joined(separator: " · ")
    }

    static func sorted(_ entries: [AgentEntry]) -> [AgentEntry] {
        entries.sorted { lhs, rhs in
            lhs.status.sortRank == rhs.status.sortRank
                ? lhs.paneID < rhs.paneID
                : lhs.status.sortRank < rhs.status.sortRank
        }
    }
}
