import Foundation
import Crypto
import NIOCore
import NIOPosix
import NIOSSH
// Q3：`TCP_KEEPALIVE`／`TCP_KEEPINTVL`／`TCP_KEEPCNT` 這三個 socket option
// 常數不在 NIOCore 的 `NIOBSDSocket.Option` 預設集合裡（NIO 只內建
// `so_keepalive` 這個「有沒有開」的開關，不內建平台各自的探測間隔常數），
// 得自己從 Darwin 匯入——這個 target 只建置給 iOS，不需要 `#if
// canImport(Darwin)` 的跨平台分支。
import Darwin

struct SSHCredentials: Sendable {
    let host: String
    let port: Int
    let username: String
    /// OpenSSH 格式的 ed25519 私鑰全文（`-----BEGIN OPENSSH PRIVATE KEY-----` 那種）
    let privateKeyOpenSSH: String
}

// MARK: - 認證與 host key

private final class PublicKeyAuthDelegate: NIOSSHClientUserAuthenticationDelegate {
    private let username: String
    private let privateKey: NIOSSHPrivateKey
    private var offered = false
    /// T7-C1：nio-ssh 0.15.0 的 client 端 `UserAuthenticationStateMachine` 有
    /// 一個 `noFurtherMethods()` 方法會把狀態機轉成 `.authenticationFailed`，
    /// 但查證原始碼發現整個 library **完全沒有任何地方呼叫它**——也就是說，
    /// 當我們（作為 delegate）自己決定放棄、對 `nextChallengePromise` 回
    /// `succeed(nil)` 之後，連線狀態機不會發出任何事件、不會送出任何
    /// disconnect 訊息，就停在原地不動。`hasActivated` 永遠不會變 true，
    /// `NIOSSHHandler.createPendingChannelsIfPossible()` 排隊中的 channel
    /// 建立 promise 永遠不會被 fail。
    ///
    /// 「我們自己決定放棄」的這一刻，是唯一能得知認證失敗的訊號來源，所以在
    /// 這裡呼叫 `onExhausted()` 把消息帶出去給 `connect()`。
    private let onExhausted: @Sendable () -> Void

    init(username: String, privateKey: Curve25519.Signing.PrivateKey, onExhausted: @escaping @Sendable () -> Void) {
        self.username = username
        self.privateKey = NIOSSHPrivateKey(ed25519Key: privateKey)
        self.onExhausted = onExhausted
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        // 只嘗試公鑰一次。失敗就結束，不退回密碼 —— spec §10 明訂不支援密碼登入。
        guard availableMethods.contains(.publicKey), !offered else {
            onExhausted()
            return nextChallengePromise.succeed(nil)
        }
        offered = true
        nextChallengePromise.succeed(
            NIOSSHUserAuthenticationOffer(
                username: username,
                serviceName: "ssh-connection",
                offer: .privateKey(.init(privateKey: privateKey))
            )
        )
    }
}

/// T7-C1：nio-ssh 認證成功時會把 `UserAuthSuccessEvent` 沿著連線 channel 的
/// pipeline 往上送（`NIOSSHHandler.swift` 收到狀態機的 `.event(...)` 就
/// `context.fireUserInboundEventTriggered(event)`），這是官方公開、可靠的
/// 「認證真的成功了」訊號（跟 `hasActivated`/`.active` 狀態轉換同步發生）。
/// 這個 handler 加在 `NIOSSHHandler` 後面，攔到這個事件就 resume `outcome`。
private final class AuthenticationOutcomeHandler: ChannelInboundHandler {
    typealias InboundIn = Any

    private let outcome: SingleResume<Void>

    init(outcome: SingleResume<Void>) {
        self.outcome = outcome
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent {
            outcome.resume(.success(()))
        }
        context.fireUserInboundEventTriggered(event)
    }
}

private final class HostKeyDelegate: NIOSSHClientServerAuthenticationDelegate {
    /// 收到的是 `String(openSSHPublicKey:)` 格式的 "algorithm-id base64"。
    /// nio-ssh 沒有 fingerprint API，TOFU 就釘這個字串。
    private let validate: @Sendable (String) -> Bool

    init(validate: @escaping @Sendable (String) -> Bool) {
        self.validate = validate
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let presented = String(openSSHPublicKey: hostKey)
        if validate(presented) {
            validationCompletePromise.succeed(())
        } else {
            validationCompletePromise.fail(TransportError.hostKeyRejected(presented: presented))
        }
    }
}

// MARK: - Transport

actor SSHTransport: CommandRunner {
    private let credentials: SSHCredentials
    private let validateHostKey: @Sendable (String) -> Bool
    private let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private var connection: Channel?

    init(credentials: SSHCredentials, validateHostKey: @escaping @Sendable (String) -> Bool) {
        self.credentials = credentials
        self.validateHostKey = validateHostKey
    }

    /// 安全網（I4）：正常路徑是呼叫端主動呼叫 `disconnect()`，那裡已經會
    /// `shutdownGracefully()`。但 `connect()` 半路失敗（host key 被拒、認證
    /// 失敗）或呼叫端忘了呼叫 `disconnect()` 就讓這個 actor 被釋放時，`group`
    /// 擁有的那條 EventLoop 執行緒會一直洩漏下去（NIO 自己的 leak 偵測會印
    /// 警告）。`deinit` 不能 `await`，所以這裡用阻塞版的
    /// `syncShutdownGracefully()`——此時已經沒有任何人持有這個 actor 的參照，
    /// 阻塞「最後釋放它的那個執行緒」片刻是可接受的代價。`shutdownGracefully`
    /// 系列方法的文件明講「重複呼叫是安全的、保證會執行 handler」，所以就算
    /// `disconnect()` 已經呼叫過一次，這裡再呼叫一次不會出錯，不需要額外的
    /// 「有沒有 shutdown 過」旗標。
    deinit {
        try? group.syncShutdownGracefully()
    }

    /// T7-C1 的有界逾時保底。連線／認證／開啟 exec channel 三個階段各自獨立
    /// 使用這個值（不是共用一個逾時預算）：它們是性質不同的網路操作，各自
    /// 失敗都值得單獨診斷。10 秒的理由：整合測試裡認證失敗那條路徑在沒有
    /// 保底機制、純粹靠 `disconnect()` 逃生的舊實作下量到 20 秒；就算走
    /// Tailscale 這種 overlay 網路、在行動網路上有幾趟額外的 round trip
    /// （SSH version exchange、KEX、service request/accept、auth
    /// request/response，正常情況下數趟 RTT 就能走完），10 秒也綽綽有餘，
    /// 同時比「使用者盯著一個轉不完的圈」的舊行為明顯快上許多、能更快浮現
    /// 錯誤。
    private static let operationTimeoutSeconds: Int64 = 10

    /// Q3（審查回合，Important）：半開連線（iPhone 從 Wi-Fi 切行動網路、離開
    /// Tailscale 覆蓋、Mac 睡眠）不會產生 FIN 或 RST，`channelInactive` /
    /// `errorCaught` 都不會觸發——沒有這組 keepalive，control channel 的
    /// pump 只能乾等到某個上層逾時，跟 Q2 合起來讓 spec §9「網路中斷 →
    /// 1/2/4 秒重試」在最常見的兩種斷線型態下完全不可達。
    ///
    /// 參數選擇：閒置 30 秒後開始探測、探測間隔 10 秒、3 次沒回應才判定死亡
    /// ——最差情況約 30 + 3×10 = 60 秒內就能讓 `channelInactive`／
    /// `errorCaught` 觸發，接上 `TerminalSession.beginReconnect` 的有限重試
    /// （1/2/4 秒，總共再等 7 秒）。30 秒的閒置門檻同時有第二個作用：這台
    /// app 走 Tailscale overlay，NAT／行動網路的連線追蹤表通常在 30–60 秒
    /// 閒置後就會回收對應的映射，這組探測頻率順便讓 NAT 映射保持存活，不是
    /// 純粹用來偵測死線的被動機制。沒有選擇更短的間隔（例如 5 秒），是因為
    /// 這是一個常駐的 SSH control channel，過於頻繁的探測封包對電量／行動
    /// 網路數據用量不必要；60 秒的偵測上限相對於使用者「以為連線活著、實際
    /// 按鍵沒有任何反應」的體感已經足夠快。
    private static let keepAliveIdleSeconds: Int32 = 30
    private static let keepAliveIntervalSeconds: Int32 = 10
    private static let keepAliveProbeCount: Int32 = 3

    func connect() async throws {
        guard connection == nil else { return }

        do {
            let key = try OpenSSHKey.parseEd25519(credentials.privateKeyOpenSSH)
            let hostKey = HostKeyDelegate(validate: validateHostKey)
            // 逃出 actor isolation：底下傳給 withTimeout 的 closure 是
            // @Sendable，捕捉 self.credentials（actor-isolated 的 let）會需要
            // 額外的隔離處理，先在這裡把值抓出來比較單純。
            let host = credentials.host
            let port = credentials.port
            let username = credentials.username

            // T7-C1 的核心修正：認證結果只有兩個訊號來源會 resume 這個
            // outcome —— 成功由 AuthenticationOutcomeHandler 攔到
            // UserAuthSuccessEvent，失敗由 PublicKeyAuthDelegate 自己決定
            //放棄時呼叫 onExhausted()。兩者都可能在 EventLoop 執行緒被呼叫，
            // withTimeout 的逾時分支則在 Swift concurrency 執行緒——
            // SingleResume 保證三者只有第一個算數。
            let outcome = SingleResume<Void>()
            let auth = PublicKeyAuthDelegate(username: username, privateKey: key) {
                outcome.resume(.failure(TransportError.authenticationFailed))
            }

            let bootstrap = ClientBootstrap(group: group)
                .channelInitializer { channel in
                    channel.pipeline.addHandlers([
                        NIOSSHHandler(
                            role: .client(.init(userAuthDelegate: auth, serverAuthDelegate: hostKey)),
                            allocator: channel.allocator,
                            inboundChildChannelInitializer: nil
                        ),
                        AuthenticationOutcomeHandler(outcome: outcome),
                    ])
                }
                .channelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
                // Q3：開啟 TCP keepalive 並帶上平台的探測間隔選項，理由與
                // 參數見 `keepAliveIdleSeconds` 等常數的宣告註解。
                .channelOption(ChannelOptions.socketOption(.so_keepalive), value: 1)
                .channelOption(
                    ChannelOptions.tcpOption(NIOBSDSocket.Option(rawValue: TCP_KEEPALIVE)),
                    value: Self.keepAliveIdleSeconds
                )
                .channelOption(
                    ChannelOptions.tcpOption(NIOBSDSocket.Option(rawValue: TCP_KEEPINTVL)),
                    value: Self.keepAliveIntervalSeconds
                )
                .channelOption(
                    ChannelOptions.tcpOption(NIOBSDSocket.Option(rawValue: TCP_KEEPCNT)),
                    value: Self.keepAliveProbeCount
                )

            let channel = try await withTimeout(seconds: Self.operationTimeoutSeconds) {
                try await bootstrap.connect(host: host, port: port).get()
            }

            do {
                // 這裡等的不是「TCP channel 啟用」（那個在上面就已經完成了），
                // 是「SSH 使用者認證真的成功」——這正是 T7-C1 修正前缺的那一步。
                try await withTimeout(seconds: Self.operationTimeoutSeconds) {
                    try await outcome.wait()
                }
            } catch {
                try? await channel.close()
                throw error
            }

            connection = channel
        } catch {
            // 逾時或認證失敗之後，這個 SSHTransport 實例視為報廢：把 group
            // 關掉釋放 EventLoop 執行緒，不留給 deinit 那個「理應很少觸發」的
            // 安全網去晚點才做。呼叫端要重試就建立新的 SSHTransport（credentials
            // 打錯或金鑰被撤銷本來就不該原地重試，換一組新的物件語意更清楚）。
            try? await group.shutdownGracefully()
            throw error
        }
    }

    func disconnect() async {
        // NIOCore 幫 Channel.close() 補了 async 版本（見 AsyncAwaitSupport.swift），
        // 不需要再手動 .get()——這點跟 brief 表格假設「全庫都要自己包 EventLoopFuture」
        // 不完全一致，NIOCore（而非 NIOSSH）其實已經提供部分 async 便利方法。
        try? await connection?.close()
        connection = nil
        try? await group.shutdownGracefully()
    }

    // MARK: CommandRunner

    func run(_ argv: [String]) async throws -> Data {
        let channel = try await openExecChannel(command: shellQuoted(argv), collectOnly: true)
        // Q5：`collectedOutput()` 拋錯（含 Task 取消）時必須主動 close()，
        // 不留一條沒人管的 channel——見 `closingChannelOnFailure` 的說明。
        return try await closingChannelOnFailure(channel) {
            try await channel.collectedOutput()
        }
    }

    // MARK: 常駐通道

    func openControlChannel(argv: [String]) async throws -> any StreamChannel {
        let channel = try await openExecChannel(command: shellQuoted(argv), collectOnly: false)
        // 契約：等第一則訊息。若立刻是 closed，代表 pane 已有其他 client。
        // Q5（審查回合，Important）：`awaitFirstMessage()` 支援取消（例如
        // 使用者在「連線中…」畫面按返回），拋錯（含 `CancellationError`）時
        // 必須主動 close() 這條 channel，否則它會被 NIO pipeline 強持有、
        // 永遠不會被 ARC 回收，Mac 端對應的 `herdr terminal session control`
        // 行程繼續掛著——往後（含 `settleScrollDebt` 刻意不帶 `--takeover`
        // 的補救通道）都連不進這個 pane。
        return try await closingChannelOnFailure(channel) {
            _ = try await channel.awaitFirstMessage()
            return channel
        }
    }

    /// T7-C1 要求 #3：就算 connect() 已經修好，遠端若在 channel 建立階段
    /// （createChannel 的 promise、或送出 exec request 之後等 wantReply）
    /// 卡住，一樣不能無限期等——同一套 withTimeout 保底。
    private func openExecChannel(command: String, collectOnly: Bool) async throws -> ExecChannel {
        guard let connection else { throw TransportError.notConnected }
        let handler = try await connection.pipeline.handler(type: NIOSSHHandler.self).get()
        let exec = ExecChannel(collectOnly: collectOnly)

        try await withTimeout(seconds: Self.operationTimeoutSeconds) {
            let child: Channel = try await withCheckedThrowingContinuation { continuation in
                connection.eventLoop.execute {
                    let promise = connection.eventLoop.makePromise(of: Channel.self)
                    promise.futureResult.whenComplete { continuation.resume(with: $0) }
                    // createChannel 必須在該 channel 的 EventLoop 上呼叫。
                    handler.createChannel(promise, channelType: .session) { child, _ in
                        // 沒有這個選項就收不到遠端 EOF。
                        child.setOption(ChannelOptions.allowRemoteHalfClosure, value: true)
                            .flatMap { child.pipeline.addHandler(exec) }
                    }
                }
            }

            // Channel.triggerUserOutboundEvent 也有 NIOCore 提供的 async 版本，不需要 .get()。
            try await child.triggerUserOutboundEvent(
                SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)
            )
            exec.attach(channel: child)
            // 注意：若上面任何一步逾時，這裡建立到一半的 child channel（如果
            // 已經建立）就沒有人再去主動 close 它了——這是刻意的取捨，不是
            // 遺漏：child channel 是 SSH multiplexer 底下的邏輯通道，不持有
            // 自己的 OS file descriptor，呼叫端收到逾時錯誤後合理的下一步是
            // 對整個 SSHTransport 呼叫 disconnect()，那會關掉 parent
            // connection、連帶清掉所有 child channel，不需要在這裡額外追蹤
            // 一個可能還沒建立完成的 child channel 參照。
        }

        return exec
    }

    /// argv 轉成單一 shell 指令字串。pane_id 含冒號，不引號會被 shell 誤解。
    private nonisolated func shellQuoted(_ argv: [String]) -> String {
        argv.map { "'" + $0.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
            .joined(separator: " ")
    }
}

// MARK: - ExecChannel
//
// 同時是 NIO 的 ChannelInboundHandler（活在 child channel 的 EventLoop 執行緒）
// 與上層看到的 StreamChannel（activation 來自任意 Swift concurrency 執行緒，例如
// SSHTransport 這個 actor 的 executor，或呼叫端的 Task）。
//
// 併發安全性分析（見 task-7-report.md 完整版本）：
// - FrameDecoder 是 struct、feed 是 mutating：只要保證它自始至終只在拿到 `lock`
//   的情況下被讀寫，就是安全的。這裡選擇把它跟其他狀態放進同一個 `State`、用單一
//   NSLock 保護。（更正：先前這裡寫的理由是「attach(channel:) 會跟 channelRead
//   競爭寫入 channel 欄位」，經 code review 查證不準確——channelRead /
//   userInboundEventTriggered / channelInactive / errorCaught 這四個 NIO
//   callback 都不會讀寫 state.channel，它們是透過參數帶進來的 `context` 操作
//   channel，不需要碰 `state.channel`。目前呼叫序列也保證 attach() 一定先於
//   任何 send()/close() 呼叫，所以現況下並不存在真正的競爭。用同一把鎖統一保護
//   整包狀態，是為了降低「未來改動不小心引入真實競爭」的風險，而不是在描述一個
//   現在就存在的 race。）
// - AsyncThrowingStream.Continuation 的 yield/finish 本身就是執行緒安全的（Apple
//   文件保證可以從任何執行緒呼叫且會自行序列化），所以直接從 channelRead
//   （EventLoop 執行緒）呼叫不需要額外上鎖。`onTermination` 同理是執行緒安全的
//   callback，用來在消費者提前放棄串流（Task 取消、for-await 提早 break）時
//   通知我們去關閉底層 channel，見 I3。
// - CheckedContinuation（awaitFirstMessage / collectedOutput 用來讓 async 呼叫端
//   等待 EventLoop 執行緒送來的結果）必須放進上鎖的 State：它們会被兩個執行緒
//   競爭寫入／讀取（EventLoop 執行緒要在資料就緒時 resume 它，Swift concurrency
//   那邊要在呼叫當下決定「已經有值了就直接回傳」還是「先登記、之後再被 resume」）。
//   現在又多了第三個可能 resume 它們的執行緒：Task 取消時 withTaskCancellationHandler
//   的 onCancel（見 I2）。三邊都必須透過同一把鎖「誰先拿到 continuation 就由誰
//   resume」，確保不會重複 resume。
final class ExecChannel: ChannelInboundHandler, StreamChannel, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    typealias OutboundOut = SSHChannelData

    private struct State {
        var channel: Channel?
        var decoder = FrameDecoder()
        let collectOnly: Bool
        var stdoutBuffer = Data()
        var stderrBuffer = Data()
        var exitStatus: Int32?
        var finished = false
        var firstMessage: ControlMessage?
        var firstMessageContinuation: CheckedContinuation<ControlMessage, Error>?
        /// Task 在 continuation 註冊之前就被取消時設 true（見 I2）：註冊當下發現
        /// 已經是 true，就不登記、直接 throw CancellationError，避免永遠等不到
        /// 任何人來 resume。
        var firstMessageCancelled = false
        var collectedOutputContinuation: CheckedContinuation<Data, Error>?
        var collectedOutputCancelled = false
        /// I1：收到 ExitStatus 後的保底計時器。herdr 會 fork 常駐行程，若子行程
        /// 繼承了 stdout fd 導致遠端遲遲不送 EOF（`ChannelEvent.inputClosed`），
        /// 這個計時器到期會強制收尾，避免 run()/collectedOutput()/
        /// awaitFirstMessage() 永遠掛住。正常路徑（inputClosed 準時到達）會在
        /// finish() 裡把它取消掉。
        var graceTimer: Scheduled<Void>?
    }

    let messages: AsyncThrowingStream<ControlMessage, any Error>
    private let continuation: AsyncThrowingStream<ControlMessage, any Error>.Continuation
    private let lock = NSLock()
    private var state: State

    /// exit status 之後、若遲遲收不到遠端 EOF，等多久才強制收尾。
    private static let exitStatusGracePeriod: TimeAmount = .seconds(2)

    init(collectOnly: Bool) {
        var capture: AsyncThrowingStream<ControlMessage, any Error>.Continuation!
        messages = AsyncThrowingStream { capture = $0 }
        continuation = capture
        state = State(collectOnly: collectOnly)

        // I3：消費者提前放棄串流（Task 取消）時，AsyncThrowingStream 預設不會
        // 通知 producer，channelRead 會繼續把訊息無限期 yield 進一個沒人讀的
        // buffer、底層 SSH child channel 也繼續開著——記憶體跟連線雙重洩漏。
        // onTermination 是執行緒安全的 callback，這裡讓它去關閉底層 channel
        // （等同 close() 的效果，但 onTermination 本身不是 async，不能在這裡
        // await，所以走 fire-and-forget 的 promise: nil 版本；channelInactive
        // 之後 finish() 仍會照常被呼叫、收尾其餘狀態）。
        //
        // 只在 `.cancelled` 時才動手，`.finished` 不處理：`.finished` 也會在
        // 我們自己的 finish() 呼叫 continuation.finish() 時觸發（那是「正常
        // 收尾」，channel 早就在關閉中了）。實測發現：如果不分辨兩者，
        // 「channel 已經在關閉」→ finish() → continuation.finish() →
        // onTermination(.finished) → 又呼叫一次 close() → 若這次 close 又造成
        // channel 狀態變化就可能再繞一圈——形成不必要的重複關閉呼叫（用
        // EmbeddedChannel + 攔截 close 呼叫次數的測試證實過這個回饋迴圈，見
        // task-7-report.md）。只在 `.cancelled` 時關閉，才是這裡真正要處理的
        // 情境：消費者主動放棄，producer 端才需要「額外」去關 channel；producer
        // 自己正常結束的路徑本來就會照順序關好，不需要 onTermination 插手。
        continuation.onTermination = { [weak self] termination in
            guard case .cancelled = termination else { return }
            self?.handleStreamTermination()
        }
    }

    /// 由 SSHTransport 在 child channel 建立、exec request 送出後呼叫。
    func attach(channel: Channel) {
        lock.withLock { state.channel = channel }
    }

    // MARK: ChannelInboundHandler

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let ssh = unwrapInboundIn(data)
        guard case .byteBuffer(var buffer) = ssh.data else { return }
        let bytes = Data(buffer.readBytes(length: buffer.readableBytes) ?? [])

        // 分辨 stdout（.channel）跟 stderr（.stdErr）是這個 handler 的核心職責：
        // stdout 才是 NDJSON 控制訊息（或 collectOnly 模式下的指令輸出），stderr
        // 只是診斷用途，絕對不能被送進 FrameDecoder —— 否則會被當成協定訊息解析，
        // 輕則產生假的 sequenceGap，重則讓使用者的終端輸出被 stderr 雜訊污染。
        switch ssh.type {
        case .channel:
            handleStdout(bytes)
        case .stdErr:
            handleStderr(bytes)
        default:
            break
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let channelEvent = event as? ChannelEvent, channelEvent == .inputClosed {
            finish(error: nil)
            return
        }
        if let exit = event as? SSHChannelRequestEvent.ExitStatus {
            // exitStatus 是 Int，理論上可以超出 Int32 範圍；對面送一個誇張的值
            // 不該讓我們直接 trap crash，優雅降級成 Int32.max（仍然是「非 0」，
            // collectResult 那邊照樣會判定成失敗，語意上是對的）。
            let status = Int32(exactly: exit.exitStatus) ?? Int32.max
            lock.withLock { state.exitStatus = status }

            // I1：herdr 會 fork 常駐行程，若子行程繼承了 stdout fd，遠端可能在
            // 送出 exit status 之後遲遲不關閉 channel（不送 inputClosed）。這裡
            // 刻意不在收到 ExitStatus 當下就立刻 finish()——那樣會截斷「exit
            // status 送達之後、channel 真正關閉之前」還在路上的尾端 stdout。
            // 改成排一個保底計時器：多等 exitStatusGracePeriod，正常情況下
            // inputClosed 會先到、finish() 會把這個計時器取消掉；真的卡住了
            // 才由它強制收尾，讓 run()/collectedOutput()/awaitFirstMessage()
            // 不會無限期掛住。
            let scheduled = context.eventLoop.scheduleTask(in: Self.exitStatusGracePeriod) { [weak self] () -> Void in
                guard let self else { return }
                self.finish(error: nil)
            }
            lock.withLock { state.graceTimer = scheduled }
            return
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        finish(error: nil)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        finish(error: error)
    }

    // MARK: StreamChannel

    func send(_ data: Data) async throws {
        guard let channel = currentChannel() else { throw TransportError.notConnected }
        var buffer = channel.allocator.buffer(capacity: data.count)
        buffer.writeBytes(data)
        // writeAndFlush 也有 async 版本（NIOCore/AsyncAwaitSupport.swift），不需要 .get()。
        try await channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer)))
    }

    func close() async {
        guard let channel = currentChannel() else { return }
        // 先送 stdin EOF，讓遠端 herdr 知道不會再有輸入；再整個關閉這條 child channel。
        try? await channel.close(mode: .output)
        try? await channel.close()
    }

    // MARK: awaitFirstMessage / collectedOutput

    /// 等第一則 ControlMessage；若是 `.closed(reason:)` 就丟出
    /// `TransportError.channelClosed(reason:)`——判斷邏輯跟 FakeChannelTests 共用
    /// `firstMessageOrThrowIfClosed`（見 Channels.swift），不要在這裡重複寫一份。
    ///
    /// 只能對同一個 `ExecChannel` 呼叫一次（`SSHTransport.openControlChannel`
    /// 就是這樣用的）。同時呼叫兩次會讓後一次的 continuation 覆蓋前一次、讓前一次
    /// 永遠不會被 resume，所以用 precondition 擋住，而不是靜默覆蓋。
    func awaitFirstMessage() async throws -> ControlMessage {
        // I2：呼叫端的 Task 可能被取消（例如使用者在連線畫面按返回）。裸的
        // withCheckedThrowingContinuation 不會自動處理取消，continuation 會永遠
        // 掛著。用 withTaskCancellationHandler 包住，取消時 resume
        // CancellationError；onCancel 有可能跟 handleStdout/finish()（EventLoop
        // 執行緒）同時想 resume 同一個 continuation，用同一把鎖保證「誰先拿到
        // continuation 就由誰 resume」，拿不到（已經是 nil）就什麼都不做，避免
        // 重複 resume。onCancel 也可能在 operation 的 closure 把 continuation
        // 註冊進 state 之前就先被呼叫（Task 進入這個函式之前就已經被取消的情況）
        // ——這時只設 firstMessageCancelled 旗標，operation 那邊註冊前會先檢查
        // 這個旗標，發現已經取消就直接 throw，不會真的卡進去等一個不會再被叫醒
        // 的 continuation。
        //
        // lock.lock()/unlock() 在較新 SDK 上被標記 unavailableFromAsync，只要
        // 呼叫發生在「async 函式本身的詞法作用域」就會被擋，即使實際上沒有跨越
        // 任何 suspension point。withCheckedThrowingContinuation 的 callback 跟
        // withTaskCancellationHandler 的 onCancel 都是一般同步 closure，不受這個
        // 限制；把「檢查目前狀態、必要時同步 resume、否則登記 continuation」整段
        // 包進同一個上鎖區間，也同時避免了「檢查」跟「登記」中間留出一個訊息可能
        // 插進來的競爭窗口。在 callback 裡同步呼叫 `resume` 是 Swift 官方支援的
        // 合法用法（closure 還沒返回前 resume 都算數）。
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<ControlMessage, Error>) in
                lock.lock()
                if let first = state.firstMessage {
                    lock.unlock()
                    cont.resume(with: Result { try firstMessageOrThrowIfClosed(first) })
                    return
                }
                if state.finished {
                    lock.unlock()
                    cont.resume(throwing: TransportError.channelClosed(reason: ""))
                    return
                }
                if state.firstMessageCancelled {
                    lock.unlock()
                    cont.resume(throwing: CancellationError())
                    return
                }
                precondition(state.firstMessageContinuation == nil, "awaitFirstMessage() 不可重複呼叫")
                state.firstMessageContinuation = cont
                lock.unlock()
            }
        } onCancel: {
            let claimed: CheckedContinuation<ControlMessage, Error>? = lock.withLock {
                state.firstMessageCancelled = true
                let waiter = state.firstMessageContinuation
                state.firstMessageContinuation = nil
                return waiter
            }
            claimed?.resume(throwing: CancellationError())
        }
    }

    /// collectOnly 模式下等 channel 結束並回傳完整 stdout；exit status 非 0 時
    /// 丟出 `TransportError.commandFailed(status:stderr:)`。跟 `awaitFirstMessage()`
    /// 一樣：只能呼叫一次、支援 Task 取消，理由同上。
    func collectedOutput() async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                lock.lock()
                if state.finished {
                    let result = Self.collectResult(state)
                    lock.unlock()
                    cont.resume(with: result)
                    return
                }
                if state.collectedOutputCancelled {
                    lock.unlock()
                    cont.resume(throwing: CancellationError())
                    return
                }
                precondition(state.collectedOutputContinuation == nil, "collectedOutput() 不可重複呼叫")
                state.collectedOutputContinuation = cont
                lock.unlock()
            }
        } onCancel: {
            let claimed: CheckedContinuation<Data, Error>? = lock.withLock {
                state.collectedOutputCancelled = true
                let waiter = state.collectedOutputContinuation
                state.collectedOutputContinuation = nil
                return waiter
            }
            claimed?.resume(throwing: CancellationError())
        }
    }

    // MARK: 內部

    private func currentChannel() -> Channel? {
        lock.withLock { state.channel }
    }

    /// I3：`AsyncThrowingStream` 的 `onTermination` callback 呼叫這個——消費者
    /// 提前放棄串流時，把底層 SSH child channel 關掉，等同 `close()` 的效果。
    /// `onTermination` 本身不是 async，不能在這裡 `await`；`Channel.close(mode:
    /// promise:)` 是 fire-and-forget 版本，不需要等它完成，NIO 保證同一個
    /// channel 上排進去的操作會依序執行，所以「先關 output、再整個關閉」的順序
    /// 還是會被保留。後續 channel 真正變成 inactive 時，`channelInactive` 一樣
    /// 會照常呼叫 `finish()` 收尾其餘狀態（decoder.finish()、continuation 之類），
    /// 這裡不需要重複做。
    private func handleStreamTermination() {
        guard let channel = currentChannel() else { return }
        channel.close(mode: .output, promise: nil)
        channel.close(promise: nil)
    }

    private func handleStdout(_ bytes: Data) {
        lock.lock()
        if state.collectOnly {
            state.stdoutBuffer.append(bytes)
            lock.unlock()
            return
        }

        var decoded: [ControlMessage] = []
        var decodeError: Error?
        do {
            decoded = try state.decoder.feed(bytes)
        } catch {
            decodeError = error
        }

        // 只有 decoded 裡最早的一則、且目前還沒有任何「第一則訊息」時才算數；
        // 抓到之後不需要繼續看剩下的訊息，改成 if let（原本用
        // `for ... where state.firstMessage == nil` 少了 break，抓到第一則之後
        // 還是會把整個 decoded 陣列跑完，雖然 where 條件會讓後續迭代都是
        // no-op，但沒有必要空跑）。
        var firstToResume: (ControlMessage, CheckedContinuation<ControlMessage, Error>)?
        if let message = decoded.first, state.firstMessage == nil {
            state.firstMessage = message
            if let waiter = state.firstMessageContinuation {
                state.firstMessageContinuation = nil
                firstToResume = (message, waiter)
            }
        }
        lock.unlock()

        for message in decoded { continuation.yield(message) }
        if let (message, waiter) = firstToResume {
            resume(waiter, with: message)
        }
        if let decodeError {
            finish(error: decodeError)
        }
    }

    private func handleStderr(_ bytes: Data) {
        lock.withLock { state.stderrBuffer.append(bytes) }
    }

    private func resume(_ waiter: CheckedContinuation<ControlMessage, Error>, with message: ControlMessage) {
        do {
            waiter.resume(returning: try firstMessageOrThrowIfClosed(message))
        } catch {
            waiter.resume(throwing: error)
        }
    }

    private func finish(error: Error?) {
        lock.lock()
        guard !state.finished else { lock.unlock(); return }
        state.finished = true

        // 正常路徑（inputClosed 準時到達，或串流本身出錯）取消 I1 的保底計時器，
        // 避免它晚點又白白觸發一次（finish() 本身有 `!state.finished` 擋著，
        // 所以就算沒取消也不會出錯，這裡取消純粹是不要留一個沒用的計時器空轉）。
        let graceTimer = state.graceTimer
        state.graceTimer = nil

        var streamError = error
        if streamError == nil, !state.collectOnly {
            do { try state.decoder.finish() } catch { streamError = error }
        }

        let collectOnly = state.collectOnly
        let collectResult = Self.collectResult(state)
        let firstWaiter = state.firstMessageContinuation
        state.firstMessageContinuation = nil
        let collectedWaiter = state.collectedOutputContinuation
        state.collectedOutputContinuation = nil
        lock.unlock()

        graceTimer?.cancel()

        if let streamError {
            continuation.finish(throwing: streamError)
            firstWaiter?.resume(throwing: streamError)
            collectedWaiter?.resume(throwing: streamError)
            return
        }

        if !collectOnly {
            continuation.finish()
        }

        // 通道在送出任何訊息之前就正常結束了（沒有 terminal.closed、也沒有任何
        // frame）：視同不預期關閉，讓 awaitFirstMessage 的呼叫端不會永遠掛住。
        firstWaiter?.resume(throwing: TransportError.channelClosed(reason: ""))

        switch collectResult {
        case .success(let data):
            collectedWaiter?.resume(returning: data)
        case .failure(let error):
            collectedWaiter?.resume(throwing: error)
        }
    }

    private static func collectResult(_ state: State) -> Result<Data, Error> {
        if let exitStatus = state.exitStatus, exitStatus != 0 {
            let stderrText = String(data: state.stderrBuffer, encoding: .utf8) ?? ""
            return .failure(TransportError.commandFailed(status: exitStatus, stderr: stderrText))
        }
        return .success(state.stdoutBuffer)
    }
}
