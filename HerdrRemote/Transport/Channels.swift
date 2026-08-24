import Foundation

/// 一次性遠端指令：送出 argv、等它跑完、拿全部 stdout。
protocol CommandRunner: Sendable {
    func run(_ argv: [String]) async throws -> Data
}

/// 常駐雙向通道：持續收 ControlMessage，隨時可送上行 JSON。
protocol StreamChannel: AnyObject, Sendable {
    var messages: AsyncThrowingStream<ControlMessage, any Error> { get }
    func send(_ data: Data) async throws
    func close() async
}

enum TransportError: Error, Equatable {
    case notConnected
    case channelClosed(reason: String)
    case commandFailed(status: Int32, stderr: String)
    case hostKeyRejected(presented: String)
    /// SSH 使用者認證用盡所有方法仍被拒絕（例如金鑰打錯或已被撤銷）。
    case authenticationFailed
    /// 有界逾時保底觸發：連線／認證／開啟 exec channel 任何一個階段等太久
    /// 都會落到這裡，而不是無限期掛住（T7-C1）。
    case timedOut
}

/// 把「誰先完成就贏，只能 resume 一次」包成小工具，跨 EventLoop 執行緒與
/// Swift concurrency 執行緒都能安全呼叫（見 SSHTransport.swift 的
/// AuthenticationOutcomeHandler / PublicKeyAuthDelegate.onExhausted 用法，
/// 兩者都可能在 EventLoop 執行緒呼叫 resume；withTimeout 的逾時分支則在
/// Swift concurrency 執行緒呼叫）。
///
/// 特別處理「resume 先於 wait 呼叫」的情形（用 pendingResult 緩衝），因為
/// unstructured Task 的排程順序不保證，實測過： `withTimeout` 裡兩個
/// `Task { }` 都可能比 `wait()` 真正註冊 continuation 還早開始跑。
final class SingleResume<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var pendingResult: Result<T, Error>?
    private var resolved = false

    func wait() async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            if let pending = pendingResult {
                pendingResult = nil
                lock.unlock()
                cont.resume(with: pending)
                return
            }
            continuation = cont
            lock.unlock()
        }
    }

    func resume(_ result: Result<T, Error>) {
        lock.lock()
        guard !resolved else {
            // 已經有人贏了（例如逾時先觸發，稍後真正的結果才姍姍來遲），
            // 這次呼叫是多餘的，什麼都不做——不能重複 resume 同一個 continuation。
            lock.unlock()
            return
        }
        resolved = true
        if let cont = continuation {
            continuation = nil
            lock.unlock()
            cont.resume(with: result)
        } else {
            pendingResult = result
            lock.unlock()
        }
    }
}

/// 讓一個可能永遠不會完成的非同步操作有一個有界的逾時保底（T7-C1：
/// `connect()` 原本只等 TCP channel 啟用，不等 SSH 認證完成，若認證失敗
/// nio-ssh 0.15.0 完全不會 fail 掉那個 pending 的 channel-creation promise，
/// 會永久 hang；`openExecChannel` 也有同樣性質的風險）。
///
/// 刻意不用 `withThrowingTaskGroup`：structured concurrency 保證要等「所有」
/// child task 真的執行完（不是只是被 `cancel()` 標記）才會返回。如果
/// `operation` 完全不理會 Task 取消（例如底層在等一個永遠不會被 resume 的
/// `EventLoopFuture`），用 TaskGroup 賽跑會讓 TaskGroup 本身被那個卡住的
/// child task 拖住，永遠不會返回——這件事在 Task 7 第二波處理
/// `awaitTaskCancellationHandler` 的負向驗證時實際踩過（`xcodebuild test`
/// 卡了兩分鐘沒有任何輸出，最後要 `kill -9` 才能中止）。改用兩個各自獨立、
/// 彼此不知道對方存在的 unstructured `Task { }`，誰先 resume 這個共用的
/// `SingleResume` 就贏；輸的那個 Task 就放著讓它自生自滅，不需要真的等它結束。
@preconcurrency
func withTimeout<T: Sendable>(
    seconds: Int64,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    let box = SingleResume<T>()
    Task {
        do {
            box.resume(.success(try await operation()))
        } catch {
            box.resume(.failure(error))
        }
    }
    Task {
        try? await Task.sleep(for: .seconds(seconds))
        box.resume(.failure(TransportError.timedOut))
    }
    return try await box.wait()
}

/// `openControlChannel` 的核心契約：等到第一則下行訊息，若它是 `.closed(reason:)`
/// （代表 pane 已有其他 client 佔用），就必須 throw `TransportError.channelClosed`，
/// 不能把一條「表面上還活著、其實已經死掉」的通道交給呼叫端 —— Task 9 靠這個錯誤
/// 決定要不要用 `--takeover` 重試。
///
/// 抽成獨立的純函式（不碰 NIO、不碰 actor），讓這個判斷式可以脫離真實 SSH 連線用
/// `FakeChannel` 測試（見 FakeChannelTests），也讓 `ExecChannel.awaitFirstMessage()`
/// 跟測試共用同一份邏輯，不會兩邊分岔、改壞一邊卻沒改到另一邊。
func firstMessageOrThrowIfClosed(_ first: ControlMessage) throws -> ControlMessage {
    if case .closed(let reason) = first {
        throw TransportError.channelClosed(reason: reason)
    }
    return first
}

/// Q5（審查回合，Important）：`ExecChannel.awaitFirstMessage()`／
/// `collectedOutput()` 都支援 Task 取消（見 `ExecChannel` 的說明），但若呼叫
/// 端取消或它們本身拋錯，先前沒有人主動 `close()` 這條 channel——它被 NIO
/// pipeline 強持有，不會被 ARC 回收，遠端對應的常駐行程（例如 herdr
/// `terminal session control`）繼續掛著。典型情境：使用者點進一個 agent、
/// 「連線中…」還沒好就按返回，`openControlChannel` 內部等待第一則訊息的
/// `Task` 被取消、拋出 `CancellationError`，若沒有人接手 close，這個 pane
/// 在 Mac 上就永遠維持「已有 attached client」，往後（含 `settleScrollDebt`
/// 刻意不帶 `--takeover` 的補救通道）都連不進去。
///
/// 抽成獨立、不碰 actor／不碰真實 NIO 連線的 helper，讓「操作拋錯就要收尾
/// channel」這件事可以脫離真實 SSH 連線單獨測試（用 `FakeChannel.isClosed`
/// 驗證）。`SSHTransport.openControlChannel`／`run()` 都呼叫這同一份邏輯，
/// 不會兩邊分岔、改壞一邊卻沒改到另一邊。
func closingChannelOnFailure<C: StreamChannel, T>(
    _ channel: C,
    _ operation: () async throws -> T
) async throws -> T {
    do {
        return try await operation()
    } catch {
        await channel.close()
        throw error
    }
}

// MARK: - 測試替身
//
// 放在 app target 而非測試 target，讓上層 view model 的測試可以直接使用。

final class FakeChannel: StreamChannel, @unchecked Sendable {
    let messages: AsyncThrowingStream<ControlMessage, any Error>
    private let continuation: AsyncThrowingStream<ControlMessage, any Error>.Continuation
    private let lock = NSLock()
    private var sent: [Data] = []
    private var closed = false

    init() {
        var capture: AsyncThrowingStream<ControlMessage, any Error>.Continuation!
        messages = AsyncThrowingStream { capture = $0 }
        continuation = capture
    }

    func emit(_ message: ControlMessage) { continuation.yield(message) }
    func finish() { continuation.finish() }
    func fail(_ error: any Error) { continuation.finish(throwing: error) }

    func send(_ data: Data) async throws {
        // NSLock.lock()/unlock() 在較新的 SDK 上被標記 unavailableFromAsync（怕在持鎖
        // 期間跨越 suspension point）。這裡的臨界區完全同步、不含 await，用
        // withLock 包起來只是為了滿足這個限制，行為跟裸 lock/unlock 相同。
        lock.withLock { sent.append(data) }
    }

    func close() async {
        lock.withLock { closed = true }
        continuation.finish()
    }

    var isClosed: Bool {
        lock.withLock { closed }
    }

    var sentMessages: [Data] {
        lock.withLock { sent }
    }

    var sentTypes: [String] {
        sentMessages.compactMap { data in
            let object = (try? JSONSerialization.jsonObject(with: data.dropLast())) as? [String: Any]
            return object?["type"] as? String
        }
    }
}

final class FakeCommandRunner: CommandRunner, @unchecked Sendable {
    private let response: Data
    private let lock = NSLock()
    private var recorded: [[String]] = []

    init(response: Data) { self.response = response }

    func run(_ argv: [String]) async throws -> Data {
        lock.withLock { recorded.append(argv) }
        return response
    }

    var invocations: [[String]] {
        lock.withLock { recorded }
    }
}
