import XCTest
@testable import HerdrRemote

/// **不對真實主機連線，除非明確提供環境變數。**
///
/// Task 7 的 Step 1-10（`OpenSSHKey` 解析、`FrameDecoder`、`InputEncoder`、
/// `ExecChannel`、`SSHTransport`）到目前為止只用假物件與 `NIOEmbedded` 驗證過，
/// 從沒真的對一台 SSH server 講過話。這個檔案是唯一一次「接真線」的驗證：
///
/// - 認證流程（`PublicKeyAuthDelegate` 只提供一次公鑰、失敗不退回密碼）
/// - `HostKeyDelegate` 拿到的字串格式是否真的適合當 Task 12 TOFU 釘選的依據
/// - `run()` 組裝一份跨多個 TCP 封包的 snapshot stdout（實測約 15KB，遠超單一
///   MTU，第一則 control frame 更大，實測約 135KB）是否完整無漏
/// - `openControlChannel` 對一個真實 pane 開常駐通道，第一則訊息的契約
/// - `allowRemoteHalfClosure` / `close(mode: .output)` 在真實連線上的行為
///
/// 預設情況下（一般 `xcodebuild test`、CI、其他開發者的機器）兩個環境變數都不存在，
/// 每個測試方法第一行就會 `throw XCTSkip(...)`——不連任何網路、不拖慢測試套件、
/// 不會因為別人機器上沒有這把金鑰而讓整個 test plan 變紅。
///
/// 執行方式（金鑰內容只能透過環境變數傳入，絕不能出現在這個檔案或任何 commit 裡）：
/// ```
/// HERDR_INTEGRATION_HOST=your-mac.example.ts.net \
/// HERDR_INTEGRATION_USER="$USER" \
/// HERDR_INTEGRATION_KEY="$(cat ~/.ssh/herdr_ios)" \
/// xcodebuild test -scheme HerdrRemote \
///   -destination 'platform=iOS Simulator,name=iPhone 17' \
///   -skipPackagePluginValidation \
///   -only-testing:HerdrRemoteTests/SSHTransportIntegrationTests
/// ```
///
/// **不要加 `CODE_SIGNING_ALLOWED=NO`**（這裡原本示範過，是錯的）——
/// 它會讓 `KeychainStoreTests` 因為缺 entitlement 而全部靜默 skip，
/// 而輸出仍然是 `** TEST SUCCEEDED **`。見 README 的同名警告。
/// ```
final class SSHTransportIntegrationTests: XCTestCase {
    /// SSH 使用者名稱。跟 host 與金鑰一樣從環境變數來 —— 寫死會把某個人的
    /// Unix 帳號留在公開 repo 裡，而且別人跑這個測試時一定是錯的。
    /// 沒給就退回目前登入的使用者（多數情況下就是對的）。
    private static var username: String {
        ProcessInfo.processInfo.environment["HERDR_INTEGRATION_USER"]
            ?? NSUserName()
    }
    private static let port = 22

    // MARK: - 環境變數守門

    private struct IntegrationEnvironment {
        let host: String
        let key: String
    }

    /// 任一環境變數缺席就 skip，這是唯一允許呼叫真實網路的入口。
    private func requireEnvironment() throws -> IntegrationEnvironment {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["HERDR_INTEGRATION_HOST"], !host.isEmpty,
              let key = env["HERDR_INTEGRATION_KEY"], !key.isEmpty
        else {
            throw XCTSkip(
                "HERDR_INTEGRATION_HOST / HERDR_INTEGRATION_KEY 未設定，"
                + "跳過真實 SSH 連線整合測試（預期行為，見 task-7-report.md 的執行說明）。"
            )
        }
        return IntegrationEnvironment(host: host, key: key)
    }

    private func makeTransport(_ env: IntegrationEnvironment, hostKeyBox: HostKeyBox? = nil) -> SSHTransport {
        SSHTransport(
            credentials: .init(
                host: env.host, port: Self.port, username: Self.username,
                privateKeyOpenSSH: env.key
            ),
            validateHostKey: { presented in
                hostKeyBox?.set(presented)
                // Task 12 才會換成真正的 HostKeyStore 做 TOFU 釘選；這裡先全部接受，
                // 只驗證「回呼有沒有被呼叫、拿到的字串格式對不對」。
                return true
            }
        )
    }

    // MARK: - 主流程：connect → run(snapshot) → control channel → disconnect

    func testFullIntegrationFlow() async throws {
        let env = try requireEnvironment()
        let hostKeyBox = HostKeyBox()
        let transport = makeTransport(env, hostKeyBox: hostKeyBox)

        // --- 1) connect() 成功 ---
        //
        // T7-C1 修好之後：`SSHTransport.connect()` 回傳時，SSH 使用者認證已經
        // 確定成功（等的是 `UserAuthSuccessEvent`，見 SSHTransport.swift 裡
        // `AuthenticationOutcomeHandler` 的說明），不只是 TCP channel 變成
        // active 而已。host key 驗證在 SSH 協定裡發生在使用者認證**之前**
        // （KEX 階段），所以認證成功隱含 host key 也已經驗證過——下面檢查
        // hostKeyBox 不需要再靠「先呼叫一次 run() 側面確認握手跑完」這種
        // workaround 了（這是 T7-C1 修正前的做法，修正前 connect() 不等
        // 認證完成，這裡的檢查若緊接在 connect() 之後做會是 false negative）。
        try await transport.connect()

        // --- 2) run(snapshot) 回傳的 Data 能被 SnapshotParser 解析成非空 [WorkspaceGroup] ---
        // herdr api snapshot 實測約 15KB，遠超單一 TCP 封包（~1500 bytes MTU），
        // 這一步同時驗證 ExecChannel 對多段 stdout 的組裝是否完整；連帶保證下面
        // 檢查 host key 的時間點，握手已經真的完成過。
        let snapshotData: Data
        do {
            snapshotData = try await transport.run(RemoteCommand.snapshot())
        } catch {
            await transport.disconnect()
            throw error
        }
        print("[integration] snapshot bytes:", snapshotData.count)
        XCTAssertGreaterThan(
            snapshotData.count, 10_000,
            "預期 snapshot 約 15KB、跨多個 TCP 封包；只收到 \(snapshotData.count) bytes，組裝可能不完整"
        )
        let groups = try SnapshotParser.parse(snapshotData)
        print("[integration] workspace groups:", groups.count, "total agents:", groups.reduce(0) { $0 + $1.agents.count })
        XCTAssertFalse(groups.isEmpty, "解析出的 WorkspaceGroup 不應為空")

        // --- host key 驗證回呼確實被呼叫過，字串格式看起來合理 ---
        let presented = hostKeyBox.get()
        XCTAssertNotNil(presented, "host key 驗證回呼應該在 SSH 握手過程中被呼叫過")
        let hostKeyString = presented ?? ""
        let parts = hostKeyString.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        XCTAssertEqual(parts.count, 2, "host key 字串應該是 'algorithm-id base64' 兩段，實際：\(hostKeyString)")
        if parts.count == 2 {
            let algorithm = String(parts[0])
            let base64Part = String(parts[1])
            XCTAssertTrue(
                algorithm.hasPrefix("ssh-") || algorithm.hasPrefix("ecdsa-") || algorithm.hasPrefix("rsa-"),
                "algorithm-id 看起來不像合法的 SSH 演算法名稱：\(algorithm)"
            )
            XCTAssertNotNil(
                Data(base64Encoded: base64Part),
                "base64 段應該能被 Data(base64Encoded:) 解碼，前 20 字元：\(base64Part.prefix(20))…"
            )
        }
        // host public key 本身不是敏感資料（跟 known_hosts 裡存的東西一樣），印出來沒有風險。
        print("[integration] host key algorithm:", parts.first.map(String.init) ?? "?")
        print("[integration] host key full string:", hostKeyString)

        // 出了任何差錯都要確保 disconnect()，不留殘留連線；成功路徑最後也會呼叫一次。
        do {
            try await runControlChannelAndSnapshotChecks(env: env, transport: transport, snapshotData: snapshotData)
        } catch {
            await transport.disconnect()
            throw error
        }
        await transport.disconnect()
    }

    /// 拆成獨立函式方便用 do/catch 包住確保 disconnect()，本體維持一個線性流程。
    /// `snapshotData` 沿用 `testFullIntegrationFlow` 已經拿到的那一份，不重複打一次 exec。
    private func runControlChannelAndSnapshotChecks(
        env: IntegrationEnvironment, transport: SSHTransport, snapshotData: Data
    ) async throws {

        // --- 3) 從原始 snapshot 找一個純 shell pane（不在 agents[] 裡），記錄原始狀態 ---
        // SnapshotParser 只回傳 agents[] 裡有的項目，純 shell pane 不會出現在
        // [WorkspaceGroup] 裡——這裡直接解析原始 JSON 找 pane_id 在 panes[] 但不在
        // agents[] 的那些（目前是 w1:p8、w1:p9），並從 layouts[] 取得它們的實際 rect。
        let raw = try RawSnapshot.decode(snapshotData)
        guard let target = raw.firstShellOnlyPane() else {
            throw XCTSkip(
                "目前 snapshot 裡找不到「不在 agents[] 裡」的純 shell pane，"
                + "跳過 control channel 驗證——不要為了硬跑測試去碰有 agent 在跑的 pane。"
            )
        }
        let originalScroll = target.scroll
        let originalRect = target.rect
        print("[integration] target pane:", target.paneID, "rect:", target.rect, "scroll:", String(describing: target.scroll))

        // --- 4) openControlChannel：帶該 pane 實際的 rect，不送任何 resize/scroll ---
        let channel = try await transport.openControlChannel(
            argv: RemoteCommand.control(paneID: target.paneID, cols: target.rect.cols, rows: target.rect.rows)
        )
        let reader = MessageReader(channel.messages)

        guard let first = try await reader.next(timeoutSeconds: 15) else {
            XCTFail("control channel 開通後沒有收到任何訊息（pane \(target.paneID)）")
            await channel.close()
            return
        }
        guard case .frame(let seq, let isFull, _, _, let bytes) = first else {
            XCTFail("第一則訊息不是 .frame：\(first)")
            await channel.close()
            return
        }
        XCTAssertEqual(seq, 1, "第一則 frame 的 seq 應該是 1")
        XCTAssertTrue(isFull, "第一則 frame 應該是 full frame")
        let rendered = String(decoding: bytes, as: UTF8.self)
        print("[integration] first frame: seq=\(seq) full=\(isFull) bytes=\(bytes.count)")
        XCTAssertTrue(
            rendered.contains("\u{1b}[2J"),
            "full frame 應該含 ESC[2J 清屏序列；bytes 前 200 字元：\(rendered.prefix(200))"
        )

        // --- 5) 送 InputEncoder.release()，確認串流乾淨結束（不拋錯） ---
        try await channel.send(InputEncoder.release())
        var drainError: Error?
        do {
            while try await reader.next(timeoutSeconds: 15) != nil {}
        } catch {
            drainError = error
        }
        XCTAssertNil(drainError, "release 之後串流應該乾淨結束，不應該拋錯：\(String(describing: drainError))")
        print("[integration] stream drained cleanly after release, drainError:", String(describing: drainError))

        await channel.close()

        // --- 6) 用一條全新連線重新抓 snapshot，確認 pane 完全沒被這次測試動過 ---
        let verifyTransport = makeTransport(env)
        try await verifyTransport.connect()
        let verifyData = try await verifyTransport.run(RemoteCommand.snapshot())
        await verifyTransport.disconnect()

        let verifyRaw = try RawSnapshot.decode(verifyData)
        guard let verifyTarget = verifyRaw.pane(id: target.paneID) else {
            XCTFail("測試後在 snapshot 裡找不到 pane \(target.paneID) 了")
            return
        }
        XCTAssertEqual(
            verifyTarget.scroll, originalScroll,
            "pane \(target.paneID) 的 scroll 狀態被改動了！測試前 \(String(describing: originalScroll))，"
            + "測試後 \(String(describing: verifyTarget.scroll))"
        )
        XCTAssertEqual(
            verifyTarget.rect, originalRect,
            "pane \(target.paneID) 的 rect 被改動了！測試前 \(originalRect)，測試後 \(verifyTarget.rect)"
        )
        print("[integration] pane \(target.paneID) 狀態確認未被動過：rect=\(verifyTarget.rect) scroll=\(String(describing: verifyTarget.scroll))")
    }

    // MARK: - 認證行為：公鑰失敗不會退回密碼、不會卡住

    /// `PublicKeyAuthDelegate.nextAuthenticationType` 只在 `!offered` 時提供一次公鑰，
    /// 第二次呼叫一律 `succeed(nil)`。這個測試用一把**沒有加進 authorized_keys**、
    /// 當場產生的一次性金鑰驗證：真實 server 上這條路徑確實會快速失敗，
    /// 不會卡住等密碼（就算 sshd 本身開著 PasswordAuthentication 也一樣，
    /// 因為是我們的 delegate 主動拒絕提供密碼，不是 server 端拒絕）。
    ///
    /// **T7-C1 修好之後的行為**（這個測試原本驗證的是繞過 bug 的逃生手段，
    /// 現在驗證的是真正修好的行為）：`connect()` 本身就會等到認證真的確定
    /// 失敗（`PublicKeyAuthDelegate` 放棄重試時透過 `onExhausted()` 送出訊號）
    /// 或逾時（`SSHTransport.operationTimeoutSeconds`，目前 10 秒）才回傳，
    /// 不再需要另開一個 watchdog Task 從外部呼叫 `disconnect()` 才能逃生。
    /// 舊版這裡量到 20 秒（watchdog 的逃生時限）；修好之後應該在伺服器實際
    /// 拒絕公鑰的那一刻（正常情況下遠低於 10 秒逾時上限）就結束。
    func testPublicKeyAuthFailureDoesNotHangWaitingForPassword() async throws {
        let env = try requireEnvironment()
        let bogusSeed = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        let bogusKey = OpenSSHKeyFixture.unencryptedEd25519(seed: bogusSeed, comment: "throwaway@integration-test")
        let transport = makeTransport(IntegrationEnvironment(host: env.host, key: bogusKey))

        let start = Date()
        do {
            try await transport.connect()
            XCTFail("用未授權的一次性金鑰不應該能 connect() 成功")
        } catch TransportError.authenticationFailed {
            // 預期路徑：伺服器明確拒絕公鑰，PublicKeyAuthDelegate 放棄重試、
            // onExhausted() 觸發，connect() 乾淨地拋出可辨識的錯誤。
        } catch TransportError.timedOut {
            // 退而求其次也接受：代表 UserAuthSuccessEvent／onExhausted() 這組
            // 訊號在這個環境沒有如預期觸發，但逾時保底仍然守住了「有界時間內
            // 一定會有錯誤」這個承諾，沒有真的無限期掛住。
        }
        let elapsed = Date().timeIntervalSince(start)
        print("[integration] auth failure surfaced after", elapsed, "seconds")
        XCTAssertLessThan(
            elapsed, 15,
            "connect() 對未授權金鑰應該在有界時間內失敗（目前逾時上限 10 秒 + 一些餘裕），"
                + "實際等了 \(elapsed) 秒——遠慢於預期，代表認證完成訊號或逾時保底可能又失效了"
        )

        // connect() 失敗時內部已經會 shutdown group（見 SSHTransport.connect()
        // 的 catch 區塊）；這裡再呼叫一次 disconnect() 驗證重複呼叫是安全的。
        await transport.disconnect()
    }
}

// MARK: - 逾時工具

private struct IntegrationTimeoutError: Error {}

/// 把 `ControlMessage` 串流的 `AsyncIterator` 包成 class，讓它可以安全地跨
/// `withThrowingTaskGroup` 的子 task 邊界被參照——實際存取仍然永遠只發生在單一
/// task（呼叫端不會同時呼叫兩次 `next(timeoutSeconds:)`），`@unchecked Sendable`
/// 描述的正是這個「參照可以跨執行緒傳遞，但存取本身序列化」的事實，跟
/// `ExecChannel`／`FakeChannel` 用同一把鎖統一保護狀態是同樣的道理。
private final class MessageReader: @unchecked Sendable {
    private var iterator: AsyncThrowingStream<ControlMessage, any Error>.AsyncIterator

    init(_ stream: AsyncThrowingStream<ControlMessage, any Error>) {
        iterator = stream.makeAsyncIterator()
    }

    func next(timeoutSeconds: TimeInterval) async throws -> ControlMessage? {
        try await withThrowingTaskGroup(of: ControlMessage?.self) { group in
            group.addTask { try await self.iterator.next() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                throw IntegrationTimeoutError()
            }
            guard let result = try await group.next() else { throw IntegrationTimeoutError() }
            group.cancelAll()
            return result
        }
    }
}

/// 執行緒安全的單一字串容器，用來從 `@Sendable` 的 host key 驗證回呼裡把
/// 收到的字串帶出來給測試斷言用。做法跟 `Channels.swift` 裡 `FakeChannel`
/// 用 `NSLock` 保護狀態的模式一致。
private final class HostKeyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    func set(_ newValue: String) { lock.withLock { value = newValue } }
    func get() -> String? { lock.withLock { value } }
}

// MARK: - 原始 snapshot 解析（只給這個測試檔用）
//
// `SnapshotParser` 是以 agents[] 為中心的產品用解析器：純 shell pane（`agent`
// 欄位不存在）根本不會出現在它回傳的 `[WorkspaceGroup]` 裡。這裡的測試需要反過來
// 找「不在 agents[] 裡的 pane」，所以另外寫一份只給這個檔案用的最小解析，
// 直接對應 `herdr api snapshot` 的線上格式（跟 SnapshotParser.swift 裡的
// private Envelope/Snapshot/RawAgent/RawPane/RawLayout 是同一份 schema 的另一種切法）。

private struct RawSnapshot {
    struct Pane: Equatable {
        let paneID: String
        let scroll: ScrollInfo?
    }

    struct ShellPane {
        let paneID: String
        let scroll: ScrollInfo?
        let rect: PaneGeometry
    }

    let agentPaneIDs: Set<String>
    let panes: [Pane]
    let rectByPane: [String: PaneGeometry]

    static func decode(_ data: Data) throws -> RawSnapshot {
        let decoded = try JSONDecoder().decode(Envelope.self, from: data)
        let snapshot = decoded.result.snapshot

        let agentPaneIDs = Set(snapshot.agents.map(\.paneID))
        let panes = snapshot.panes.map { Pane(paneID: $0.paneID, scroll: $0.scroll) }

        var rectByPane: [String: PaneGeometry] = [:]
        for layout in snapshot.layouts {
            for pane in layout.panes {
                rectByPane[pane.paneID] = PaneGeometry(cols: pane.rect.width, rows: pane.rect.height)
            }
        }

        return RawSnapshot(agentPaneIDs: agentPaneIDs, panes: panes, rectByPane: rectByPane)
    }

    /// 第一個「pane_id 不在 agents[] 裡、且有已知 rect」的 pane——目前的環境裡是
    /// w1:p8 / w1:p9 這種閒置 shell pane。找不到就回傳 nil（呼叫端要 XCTSkip，
    /// 不能為了硬跑測試去挑一個有 agent 在跑的 pane）。
    func firstShellOnlyPane() -> ShellPane? {
        for pane in panes where !agentPaneIDs.contains(pane.paneID) {
            guard let rect = rectByPane[pane.paneID] else { continue }
            return ShellPane(paneID: pane.paneID, scroll: pane.scroll, rect: rect)
        }
        return nil
    }

    func pane(id: String) -> ShellPane? {
        guard let pane = panes.first(where: { $0.paneID == id }), let rect = rectByPane[id] else { return nil }
        return ShellPane(paneID: pane.paneID, scroll: pane.scroll, rect: rect)
    }

    private struct Envelope: Decodable {
        let result: ResultBox
        struct ResultBox: Decodable { let snapshot: Snapshot }
    }

    private struct Snapshot: Decodable {
        let agents: [RawAgent]
        let panes: [RawPane]
        let layouts: [RawLayout]
    }

    private struct RawAgent: Decodable {
        let paneID: String
        enum CodingKeys: String, CodingKey { case paneID = "pane_id" }
    }

    private struct RawPane: Decodable {
        let paneID: String
        let scroll: ScrollInfo?
        enum CodingKeys: String, CodingKey { case paneID = "pane_id"; case scroll }
    }

    private struct RawLayout: Decodable {
        let panes: [LayoutPane]
        struct LayoutPane: Decodable {
            let paneID: String
            let rect: Rect
            enum CodingKeys: String, CodingKey { case paneID = "pane_id"; case rect }
        }
        struct Rect: Decodable { let width: Int; let height: Int }
    }
}
