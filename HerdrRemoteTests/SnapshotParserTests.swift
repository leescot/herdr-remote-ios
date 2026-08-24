import XCTest
@testable import HerdrRemote

final class SnapshotParserTests: XCTestCase {
    private func fixture() throws -> Data {
        let bundle = Bundle(for: SnapshotParserTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "snapshot", withExtension: "json"))
        return try Data(contentsOf: url)
    }

    func testParsesRealSnapshot() throws {
        let groups = try SnapshotParser.parse(fixture())
        XCTAssertFalse(groups.isEmpty)
        XCTAssertTrue(groups.allSatisfy { !$0.label.isEmpty }, "workspace label 不可為空")
        XCTAssertTrue(groups.allSatisfy { !$0.agents.isEmpty }, "沒有 agent 的 workspace 應被濾掉")
    }

    /// I1: 只驗證「非空」擋不住 title/kind 對調或恆為空字串這種迴歸。
    /// 這三筆 pane 的值已由兩位審查者各自對照原始 snapshot.json 逐欄核實過。
    func testAgentFieldsMatchRealSnapshotValues() throws {
        let groups = try SnapshotParser.parse(fixture())
        let all = groups.flatMap(\.agents)
        func agent(_ paneID: String) throws -> AgentEntry {
            try XCTUnwrap(all.first { $0.paneID == paneID }, "找不到 \(paneID)")
        }

        let p4 = try agent("w1:p4")
        XCTAssertEqual(p4.kind, "codex")
        XCTAssertEqual(p4.status, .working)
        XCTAssertEqual(p4.title, "demo-project")
        XCTAssertEqual(p4.geometry, PaneGeometry(cols: 149, rows: 46))
        XCTAssertEqual(p4.scroll, ScrollInfo(offsetFromBottom: 0, maxOffsetFromBottom: 948, viewportRows: 46))

        let p1 = try agent("w1:p1")
        XCTAssertEqual(p1.kind, "claude")
        XCTAssertEqual(p1.status, .idle)
        XCTAssertEqual(p1.title, "檢查 Herdr environment 和 skill")
        XCTAssertEqual(p1.geometry, PaneGeometry(cols: 149, rows: 46))
        XCTAssertEqual(p1.scroll, ScrollInfo(offsetFromBottom: 0, maxOffsetFromBottom: 20978, viewportRows: 46))

        let p2 = try agent("w1:p2")
        XCTAssertEqual(p2.kind, "grok")
        XCTAssertEqual(p2.status, .idle)
        XCTAssertEqual(p2.title, "Test MCP Supabase Function Integration - grok")
        XCTAssertEqual(p2.geometry, PaneGeometry(cols: 149, rows: 46))
        XCTAssertEqual(p2.scroll, ScrollInfo(offsetFromBottom: 0, maxOffsetFromBottom: 0, viewportRows: 46))
    }

    func testAgentCarriesGeometryFromLayoutRect() throws {
        let groups = try SnapshotParser.parse(fixture())
        let all = groups.flatMap(\.agents)
        let withGeometry = all.filter { $0.geometry != nil }
        XCTAssertEqual(withGeometry.count, all.count, "每個 agent 都應從 layouts 取得 rect")
        XCTAssertTrue(withGeometry.allSatisfy { $0.geometry!.cols > 0 && $0.geometry!.rows > 0 })
    }

    func testStatusSortRankOrdersBlockedFirst() {
        let ranks = [AgentStatus.blocked, .working, .done, .idle, .unknown].map(\.sortRank)
        XCTAssertEqual(ranks, ranks.sorted(), "blocked 必須排最前，unknown 最後")
    }

    func testAgentsSortedByStatusThenPaneID() throws {
        let entries = [
            AgentEntry(paneID: "w1:p9", workspaceID: "w1", kind: "codex",
                       title: "b", status: .idle, scroll: nil, geometry: nil),
            AgentEntry(paneID: "w1:p2", workspaceID: "w1", kind: "claude",
                       title: "a", status: .blocked, scroll: nil, geometry: nil),
            AgentEntry(paneID: "w1:p1", workspaceID: "w1", kind: "grok",
                       title: "c", status: .idle, scroll: nil, geometry: nil),
        ]
        let sorted = SnapshotParser.sorted(entries)
        XCTAssertEqual(sorted.map(\.paneID), ["w1:p2", "w1:p1", "w1:p9"])
    }

    func testUnrecognisedStatusFallsBackToUnknown() throws {
        let json = """
        {"result":{"snapshot":{
          "agents":[{"pane_id":"w1:p1","workspace_id":"w1","agent":"claude",
                     "agent_status":"teleporting","terminal_title_stripped":"t"}],
          "panes":[],"workspaces":[{"workspace_id":"w1","label":"demo"}],"layouts":[]
        }}}
        """.data(using: .utf8)!
        let groups = try SnapshotParser.parse(json)
        let agent = try XCTUnwrap(groups.first?.agents.first)
        XCTAssertEqual(agent.status, .unknown)
        // I3: 這份 JSON 剛好是「agent 存在但對應 pane 不在 panes[]/layouts[]」的情境
        // （pane 剛被關閉、poll 與關閉之間的 race），scroll 與 geometry 都應該是 nil，
        // 而不是預設值或 crash。
        XCTAssertNil(agent.scroll, "pane 不在 panes[] 裡時 scroll 應為 nil")
        XCTAssertNil(agent.geometry, "pane 不在 layouts[] 裡時 geometry 應為 nil")
    }

    /// I2a: 用真實 fixture 證明 parse() 真的呼叫了 sorted(_:) —— 不是只有
    /// SnapshotParser.sorted(_:) 這個純函式本身被獨立測試到而已。
    /// w1 的原始 agents[] 順序是 p1,p2,p3,p4,p6,p7,pA（pane_id 字典序），
    /// 但 p4 是唯一 .working 的（其餘皆 .idle），排序後應該排到最前面。
    func testParseSortsAgentsWithinWorkspace() throws {
        let groups = try SnapshotParser.parse(fixture())
        let w1 = try XCTUnwrap(groups.first { $0.workspaceID == "w1" })
        XCTAssertEqual(w1.agents.first?.paneID, "w1:p4",
                        "w1 唯一 working 的 agent 應該排最前面，證明 parse() 有呼叫 sorted(_:)")
    }

    /// I2b: 真實 fixture 裡三個 workspace 的最高優先狀態全部都是 .working（rank 平手），
    /// 所以光靠 fixture 測不到「依 workspace 最高優先狀態排序」這個分支——它只會走到
    /// label fallback。這裡用合成資料讓 rank 比較分支真的被執行到：
    /// wA 的 label 刻意排在字母序後面（"zzz"）但含一個 .blocked agent（rank 0），
    /// wB 的 label 排在字母序前面（"aaa"）但只有 .idle agent（rank 3）。
    /// 若排序只看 label，wB 會排最前；若真的照 rank 排，wA 才該排最前。
    func testParseOrdersWorkspacesByHighestPriorityStatus() throws {
        let json = """
        {"result":{"snapshot":{
          "agents":[
            {"pane_id":"wA:p1","workspace_id":"wA","agent":"claude",
             "agent_status":"blocked","terminal_title_stripped":"a"},
            {"pane_id":"wB:p1","workspace_id":"wB","agent":"claude",
             "agent_status":"idle","terminal_title_stripped":"b"}
          ],
          "panes":[],
          "workspaces":[
            {"workspace_id":"wA","label":"zzz"},
            {"workspace_id":"wB","label":"aaa"}
          ],
          "layouts":[]
        }}}
        """.data(using: .utf8)!
        let groups = try SnapshotParser.parse(json)
        XCTAssertEqual(groups.map(\.workspaceID), ["wA", "wB"],
                        "wA 含 blocked（rank 0）應排在 wB 的 idle（rank 3）之前，即使 label 字母序相反")
    }

    /// I4: agent_status 視為必要欄位（見 SnapshotParser.RawAgent 上的註解）。
    /// 完全缺少這個 key 時，JSONDecoder 在 keyed container 階段就會丟 keyNotFound，
    /// 根本不會走到 AgentStatus.init(from:) 的容錯邏輯 —— parse() 應該整批 throw，
    /// 而不是靜默用 .unknown 頂替。降級行為由 SnapshotPoller（Task 8）負責。
    func testMissingAgentStatusKeyThrows() throws {
        let json = """
        {"result":{"snapshot":{
          "agents":[{"pane_id":"w1:p1","workspace_id":"w1","agent":"claude",
                     "terminal_title_stripped":"t"}],
          "panes":[],"workspaces":[{"workspace_id":"w1","label":"demo"}],"layouts":[]
        }}}
        """.data(using: .utf8)!
        XCTAssertThrowsError(try SnapshotParser.parse(json)) { error in
            guard case DecodingError.keyNotFound = error else {
                XCTFail("預期 DecodingError.keyNotFound，實際是 \(error)")
                return
            }
        }
    }

    // MARK: - 別名（agent name）

    /// fixture 裡只有 `w1:p1` 有 `"name": "codex-1"`，其餘十筆沒有這個 key ——
    /// 兩條路都要有真實資料覆蓋，不能只測有名字的那條。
    func testParsesAgentNameWhenPresentAndNilWhenAbsent() throws {
        let groups = try SnapshotParser.parse(fixture())
        let all = groups.flatMap(\.agents)

        let named = try XCTUnwrap(all.first { $0.paneID == "w1:p1" })
        XCTAssertEqual(named.name, "codex-1")

        let unnamed = all.filter { $0.paneID != "w1:p1" }
        XCTAssertFalse(unnamed.isEmpty, "測試前提：fixture 裡要有沒取名的 agent")
        for agent in unnamed {
            XCTAssertNil(agent.name, "\(agent.paneID) 沒有 name key，應該是 nil")
        }
    }

    /// `null` 與空白字串都要當成「沒有別名」。
    ///
    /// `herdr agent rename` 允許把名字清掉，清掉之後畫面不該出現
    /// 「· codex · idle」這種前面缺一塊的空洞。
    func testBlankAndNullAgentNamesAreTreatedAsAbsent() throws {
        let json = """
        {"id":"x","result":{"snapshot":{
            "agents":[
                {"pane_id":"w1:p1","workspace_id":"w1","agent":"claude","agent_status":"idle","terminal_title_stripped":"a","name":null},
                {"pane_id":"w1:p2","workspace_id":"w1","agent":"codex","agent_status":"idle","terminal_title_stripped":"b","name":"   "},
                {"pane_id":"w1:p3","workspace_id":"w1","agent":"grok","agent_status":"idle","terminal_title_stripped":"c","name":"  有空白但有內容  "}
            ],
            "panes":[],
            "workspaces":[{"workspace_id":"w1","label":"test"}],
            "layouts":[]
        }}}
        """
        let agents = try SnapshotParser.parse(Data(json.utf8)).flatMap(\.agents)
        XCTAssertNil(agents.first { $0.paneID == "w1:p1" }?.name, "null 要當成沒有別名")
        XCTAssertNil(agents.first { $0.paneID == "w1:p2" }?.name, "整串空白要當成沒有別名")
        XCTAssertEqual(agents.first { $0.paneID == "w1:p3" }?.name, "有空白但有內容",
                       "有內容的別名要 trim 前後空白後保留")
    }

    /// 列表第二行的文案。
    ///
    /// **pane ID 一定要在**（R62）：那是使用者拿去打
    /// `herdr agent prompt w1:p8 …` 的定址 handle，也是他一眼要找的東西。
    /// 別名可有可無 —— 只有取過名的 agent 才有。
    func testSubtitleAlwaysLeadsWithPaneIDAndAddsAliasOnlyWhenPresent() {
        func entry(name: String?) -> AgentEntry {
            AgentEntry(paneID: "w1:p8", workspaceID: "w1", kind: "codex", title: "t",
                       status: .working, scroll: nil, geometry: nil, name: name)
        }
        XCTAssertEqual(SnapshotParser.subtitle(for: entry(name: nil)),
                       "codex · w1:p8 · working",
                       "沒有別名時不該留下多餘的分隔點，但 pane ID 一定要在")
        XCTAssertEqual(SnapshotParser.subtitle(for: entry(name: "codex-1")),
                       "codex-1 · codex · w1:p8 · working",
                       "有別名時排在 kind 前面 —— 兩者都是「這是哪一個 agent」的資訊")
    }

    /// **pane ID 不准被任何改版擠掉，狀態永遠在最後。**
    ///
    /// 這條跟上面那條分開寫，因為它鎖的是不同的東西：上面鎖完整格式，
    /// 這裡鎖「不管別名有沒有、狀態是什麼，pane ID 永遠出現」這個不變量。
    /// 使用者要它的理由是拿去指定 session 互相對話，少了就等於這個功能沒了。
    func testPaneIDSurvivesEveryCombination() {
        for name in [nil, "ios-claude", "a"] as [String?] {
            for status in [AgentStatus.blocked, .working, .done, .idle, .unknown] {
                let entry = AgentEntry(paneID: "w9:p42", workspaceID: "w9", kind: "grok",
                                       title: "t", status: status, scroll: nil,
                                       geometry: nil, name: name)
                let subtitle = SnapshotParser.subtitle(for: entry)
                XCTAssertTrue(subtitle.contains("w9:p42"),
                              "pane ID 必須永遠出現（name=\(name ?? "nil") status=\(status)）")
                XCTAssertTrue(subtitle.hasSuffix(status.rawValue),
                              "狀態必須永遠在最後 —— 它每幾秒就變，放前面會讓眼睛先讀到會動的東西")
            }
        }
    }
}
