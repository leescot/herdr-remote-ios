import XCTest
import NIOCore
import NIOEmbedded
import NIOSSH
@testable import HerdrRemote

/// 用 `EmbeddedChannel` 直接驅動 `ExecChannel`（不需要真的建立 TCP／SSH 連線），
/// 驗證它身為 `ChannelInboundHandler` 那一半的職責：分辨 stdout（`.channel`）跟
/// stderr（`.stdErr`）、把 stdout 餵進 FrameDecoder、處理 `ExitStatus` 與
/// `ChannelEvent.inputClosed`。
final class ExecChannelTests: XCTestCase {
    private func frameLine(seq: Int, full: Bool = true, cols: Int = 80, rows: Int = 24, text: String) -> Data {
        let payload = Data(text.utf8).base64EncodedString()
        let object: [String: Any] = [
            "type": "terminal.frame",
            "seq": seq,
            "full": full,
            "width": cols,
            "height": rows,
            "bytes": payload,
        ]
        var data = try! JSONSerialization.data(withJSONObject: object)
        data.append(0x0a)
        return data
    }

    private func byteBuffer(_ data: Data) -> ByteBuffer {
        var buffer = ByteBufferAllocator().buffer(capacity: data.count)
        buffer.writeBytes(data)
        return buffer
    }

    // MARK: - 負向驗證 #3：stdout / stderr 一定要分開處理
    //
    // stderr 裡塞一個「看起來像合法 terminal.frame、seq 也是 1」的內容 —— 如果
    // ExecChannel 沒有照 SSHChannelData.type 分流、把 .stdErr 也餵進了
    // FrameDecoder，這段假造的內容就會先把 decoder 的 lastSeq 佔掉，等真正的
    // stdout frame（seq 同樣是 1）進來時，decoder 會判定成 sequenceGap
    // （expected 2, got 1）而讓整個 messages 串流以錯誤結束 —— 這裡兩個斷言
    // （只收到一則訊息、正好是 seq=1 的那個、串流正常結束不拋錯）任一個都會因此變紅。
    func testStdoutFramesAreNotConfusedWithStderrNoise() async throws {
        let exec = ExecChannel(collectOnly: false)
        let channel = EmbeddedChannel(handlers: [exec])
        exec.attach(channel: channel)

        let collector = Task { () -> [ControlMessage] in
            var result: [ControlMessage] = []
            for try await message in exec.messages { result.append(message) }
            return result
        }

        // 偽裝成合法 terminal.frame 的 stderr 雜訊：type 對、seq 對，但走的是
        // .stdErr 通道，不該被當成控制訊息解析。
        let fakeFrameOnStderr = frameLine(seq: 1, text: "not a real frame")
        try channel.writeInbound(SSHChannelData(type: .stdErr, data: .byteBuffer(byteBuffer(fakeFrameOnStderr))))

        // 真正的第一則 stdout frame，seq 同樣是 1。
        let realFrame = frameLine(seq: 1, text: "hello")
        try channel.writeInbound(SSHChannelData(type: .channel, data: .byteBuffer(byteBuffer(realFrame))))

        channel.pipeline.fireUserInboundEventTriggered(ChannelEvent.inputClosed)

        let messages = try await collector.value
        XCTAssertEqual(messages.count, 1, "stderr 的雜訊不該混進 stdout 的訊息串流")
        guard case .frame(let seq, _, _, _, let bytes) = messages.first else {
            return XCTFail("唯一一則訊息應該是 frame")
        }
        XCTAssertEqual(seq, 1)
        XCTAssertEqual(String(decoding: bytes, as: UTF8.self), "hello")

        // 注意：這裡刻意不呼叫 channel.finish()。EmbeddedEventLoop 只能在建立它
        // 的那條執行緒上使用，但這是一個 async 測試函式，`await` 之後有沒有換
        // 執行緒是 Swift concurrency 排程決定的，不受我們控制；所有會碰
        // `channel`（而非 `exec`）的呼叫都必須留在第一個 await 之前，這裡已經
        // 沒有更多測試需要對 channel 本身做的事了。
    }

    // MARK: - collectOnly 模式：stdout 累積、stderr 只在失敗時當診斷訊息

    func testCollectOnlySeparatesStdoutFromStderrOnSuccess() async throws {
        let exec = ExecChannel(collectOnly: true)
        let channel = EmbeddedChannel(handlers: [exec])
        exec.attach(channel: channel)

        try channel.writeInbound(SSHChannelData(type: .channel, data: .byteBuffer(byteBuffer(Data("hello ".utf8)))))
        try channel.writeInbound(SSHChannelData(type: .stdErr, data: .byteBuffer(byteBuffer(Data("some warning".utf8)))))
        try channel.writeInbound(SSHChannelData(type: .channel, data: .byteBuffer(byteBuffer(Data("world".utf8)))))
        channel.pipeline.fireUserInboundEventTriggered(SSHChannelRequestEvent.ExitStatus(exitStatus: 0))
        channel.pipeline.fireUserInboundEventTriggered(ChannelEvent.inputClosed)

        let output = try await exec.collectedOutput()
        XCTAssertEqual(output, Data("hello world".utf8), "stderr 的內容不該混進 collectedOutput 的結果")
    }

    func testCollectOnlyReportsStderrOnNonZeroExit() async throws {
        let exec = ExecChannel(collectOnly: true)
        let channel = EmbeddedChannel(handlers: [exec])
        exec.attach(channel: channel)

        try channel.writeInbound(SSHChannelData(type: .channel, data: .byteBuffer(byteBuffer(Data("partial".utf8)))))
        try channel.writeInbound(SSHChannelData(type: .stdErr, data: .byteBuffer(byteBuffer(Data("boom".utf8)))))
        channel.pipeline.fireUserInboundEventTriggered(SSHChannelRequestEvent.ExitStatus(exitStatus: 1))
        channel.pipeline.fireUserInboundEventTriggered(ChannelEvent.inputClosed)

        do {
            _ = try await exec.collectedOutput()
            XCTFail("非 0 結束碼應該要 throw commandFailed")
        } catch TransportError.commandFailed(let status, let stderr) {
            XCTAssertEqual(status, 1)
            XCTAssertEqual(stderr, "boom")
        }
    }

    // MARK: - 負向驗證 #2（透過真正的 ExecChannel，而不只是 FakeChannel）：
    // 第一則下行訊息若是 terminal.closed，awaitFirstMessage() 必須 throw。

    func testAwaitFirstMessageThrowsWhenFirstMessageIsClosed() async throws {
        let exec = ExecChannel(collectOnly: false)
        let channel = EmbeddedChannel(handlers: [exec])
        exec.attach(channel: channel)

        var closedLine = try! JSONSerialization.data(withJSONObject: [
            "type": "terminal.closed",
            "reason": "already has an attached client",
        ] as [String: Any])
        closedLine.append(0x0a)
        try channel.writeInbound(SSHChannelData(type: .channel, data: .byteBuffer(byteBuffer(closedLine))))
        channel.pipeline.fireUserInboundEventTriggered(ChannelEvent.inputClosed)

        do {
            _ = try await exec.awaitFirstMessage()
            XCTFail("第一則訊息是 terminal.closed 時應該要 throw")
        } catch TransportError.channelClosed(let reason) {
            XCTAssertEqual(reason, "already has an attached client")
        }
    }

    func testAwaitFirstMessageReturnsFullFrame() async throws {
        let exec = ExecChannel(collectOnly: false)
        let channel = EmbeddedChannel(handlers: [exec])
        exec.attach(channel: channel)

        // 所有會碰 EmbeddedChannel 本身的呼叫都留在第一個 await 之前 ——
        // EmbeddedEventLoop 只能在建立它的那條執行緒上使用，async 測試函式
        // 在 await 之後有沒有換執行緒不是我們能控制的。
        try channel.writeInbound(SSHChannelData(type: .channel, data: .byteBuffer(byteBuffer(frameLine(seq: 1, text: "hi")))))
        channel.pipeline.fireUserInboundEventTriggered(ChannelEvent.inputClosed)

        let first = try await exec.awaitFirstMessage()
        guard case .frame(let seq, let isFull, _, _, _) = first else {
            return XCTFail("第一則訊息應該是 frame")
        }
        XCTAssertEqual(seq, 1)
        XCTAssertTrue(isFull)

        // awaitFirstMessage 不應該把第一則訊息從 .messages 串流「偷走」——
        // 之後正常消費 .messages 的人還是要看得到它。這裡只碰 exec（自己的鎖
        // 保護狀態），不再碰 channel，所以在 await 之後也是安全的。
        let collector = Task { () -> ControlMessage? in
            for try await message in exec.messages { return message }
            return nil
        }
        let replayed = try await collector.value
        XCTAssertEqual(replayed, first)
    }

    // MARK: - I1：ExitStatus 沒有 inputClosed 跟隨時，保底計時器要能收尾

    private enum RaceOutcome<T: Sendable>: Sendable {
        case finished(T)
        case timedOut
    }

    /// 只允許第一個呼叫者真的 resume continuation，之後的呼叫都是 no-op——
    /// `firstToFinish` 底下兩個互相賽跑的 unstructured Task 都會嘗試 resume，
    /// 用這個擋掉「兩邊都想 resume 同一個 continuation」的重複 resume。
    private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?

        init(_ continuation: CheckedContinuation<T, Error>) {
            self.continuation = continuation
        }

        func resume(_ result: Result<T, Error>) {
            let claimed: CheckedContinuation<T, Error>? = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            claimed?.resume(with: result)
        }
    }

    /// 讓「等一個可能永遠不會發生的事件」的測試在真的卡住時也能在有限時間內
    /// 失敗，而不是掛住整個測試套件。`operation` 贏了就回傳它的結果，
    /// `timeout` 先到就回傳 `.timedOut`。
    ///
    /// 刻意不用 `withThrowingTaskGroup`：structured concurrency 保證
    /// `withThrowingTaskGroup` 要等「所有」child task 真的執行完（不是只是被
    /// `cancel()` 標記）才會返回。I2 的負向驗證測的正是「拿掉
    /// withTaskCancellationHandler 之後，awaitFirstMessage() 完全不理會 Task
    /// 取消」——這種情況下 operation 內部 `await someTask.value` 本來就不會
    /// 因為外層被 cancel 就跟著結束，用 TaskGroup 賽跑會導致 TaskGroup 本身
    /// 卡住等那個永遠不會完成的 child task，白白製造出另一種 hang（測試過程中
    /// 實際遇到：xcodebuild 卡了 2 分鐘沒有任何輸出，最後用 kill -9 才中止）。
    /// 改用兩個各自獨立、彼此不知道對方存在的 unstructured Task，誰先
    /// resume 這個共用的 continuation 就贏；輸的那個 Task 就放著讓它自生自滅
    /// （反正是測試，process 結束時自然會被回收），不需要真的等它結束。
    private func firstToFinish<T: Sendable>(
        timeout: Duration = .milliseconds(500),
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> RaceOutcome<T> {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<RaceOutcome<T>, Error>) in
            let once = ResumeOnce(continuation)
            Task {
                do {
                    let value = try await operation()
                    once.resume(.success(.finished(value)))
                } catch {
                    once.resume(.failure(error))
                }
            }
            Task {
                try? await Task.sleep(for: timeout)
                once.resume(.success(.timedOut))
            }
        }
    }

    func testExitStatusAloneEventuallyFinishesViaGraceTimer() async throws {
        let exec = ExecChannel(collectOnly: false)
        let channel = EmbeddedChannel(handlers: [exec])
        exec.attach(channel: channel)

        // 所有會碰 channel 本身的呼叫留在第一個 await 之前。
        try channel.writeInbound(SSHChannelData(type: .channel, data: .byteBuffer(byteBuffer(frameLine(seq: 1, text: "hi")))))
        channel.pipeline.fireUserInboundEventTriggered(SSHChannelRequestEvent.ExitStatus(exitStatus: 0))
        // 故意不送 inputClosed —— 模擬 herdr fork 出的子行程繼承了 stdout fd、
        // 遠端遲遲不關閉 channel 的情形。把 EmbeddedEventLoop 的時間推進到剛好
        // 等於保底計時器的 grace period，讓它觸發。
        channel.embeddedEventLoop.advanceTime(by: .seconds(2))

        let outcome = try await firstToFinish {
            var result: [ControlMessage] = []
            for try await message in exec.messages { result.append(message) }
            return result
        }

        guard case .finished(let messages) = outcome else {
            return XCTFail(
                "保底計時器到期後串流應該要結束，但等了 0.5 秒還沒結束 —— "
                    + "代表 ExitStatus 之後沒有排保底計時器，通道會永遠掛住"
            )
        }
        XCTAssertEqual(messages.count, 1)
    }

    // MARK: - I2：呼叫端的 Task 被取消時，awaitFirstMessage() 必須 resume 而不是永遠掛著

    func testAwaitFirstMessageResumesWithCancellationErrorWhenTaskCancelled() async throws {
        let exec = ExecChannel(collectOnly: false)
        let channel = EmbeddedChannel(handlers: [exec])
        exec.attach(channel: channel)
        // 刻意不送任何訊息、也不結束 channel —— awaitFirstMessage() 只能靠
        // Task 取消才有辦法脫身。

        let inner = Task { try await exec.awaitFirstMessage() }
        await Task.yield()
        inner.cancel()

        let outcome = try await firstToFinish {
            do {
                _ = try await inner.value
                return "returned a value"
            } catch is CancellationError {
                return "CancellationError"
            } catch {
                return "other error: \(error)"
            }
        }

        guard case .finished(let result) = outcome else {
            return XCTFail(
                "Task 取消後 awaitFirstMessage() 應該要 resume，但等了 0.5 秒還沒有回應 —— "
                    + "代表 continuation 沒有接上 Task 取消，永遠掛著"
            )
        }
        XCTAssertEqual(result, "CancellationError")
    }

    /// `collectedOutput()` 走的是同一套 withTaskCancellationHandler + 鎖的模式，
    /// 補一個對稱的正向測試（I2 的負向驗證挑 `awaitFirstMessage()` 做就夠了，
    /// 這裡不重複跑一次負向驗證，只確認 `collectedOutput()` 這邊接線也是通的）。
    func testCollectedOutputResumesWithCancellationErrorWhenTaskCancelled() async throws {
        let exec = ExecChannel(collectOnly: true)
        let channel = EmbeddedChannel(handlers: [exec])
        exec.attach(channel: channel)
        // 刻意不送任何訊息、也不結束 channel。

        let inner = Task { try await exec.collectedOutput() }
        await Task.yield()
        inner.cancel()

        let outcome = try await firstToFinish {
            do {
                _ = try await inner.value
                return "returned a value"
            } catch is CancellationError {
                return "CancellationError"
            } catch {
                return "other error: \(error)"
            }
        }

        guard case .finished(let result) = outcome else {
            return XCTFail(
                "Task 取消後 collectedOutput() 應該要 resume，但等了 0.5 秒還沒有回應"
            )
        }
        XCTAssertEqual(result, "CancellationError")
    }

    // MARK: - I5：send() / close() 之前完全沒有測試涵蓋

    func testSendWritesChannelDataDownTheChannel() async throws {
        let exec = ExecChannel(collectOnly: false)
        let channel = EmbeddedChannel(handlers: [exec])
        exec.attach(channel: channel)

        try await exec.send(Data("hello".utf8))

        guard let written = try channel.readOutbound(as: SSHChannelData.self) else {
            return XCTFail("send() 應該要把資料寫到 channel 上")
        }
        XCTAssertEqual(written.type, .channel, "上行資料要用 .channel 這個 type，不能誤用 .stdErr")
        guard case .byteBuffer(let buffer) = written.data else {
            return XCTFail("outbound 資料應該是 byteBuffer")
        }
        XCTAssertEqual(Data(buffer.readableBytesView), Data("hello".utf8))
    }

    /// 攔截 outbound 的 close 呼叫、記錄呼叫順序跟每次的 `CloseMode`，用來驗證
    /// `ExecChannel.close()` 真的先 `close(mode: .output)` 送 stdin EOF、
    /// 再整個關閉 channel，而不是只做其中一步。
    private final class CloseModeSpy: ChannelOutboundHandler {
        typealias OutboundIn = Any
        // CloseMode 沒有 Equatable/Hashable conformance，記成字串方便斷言。
        var recordedModes: [String] = []

        func close(context: ChannelHandlerContext, mode: CloseMode, promise: EventLoopPromise<Void>?) {
            switch mode {
            case .output: recordedModes.append("output")
            case .input: recordedModes.append("input")
            case .all: recordedModes.append("all")
            @unknown default: recordedModes.append("unknown")
            }
            context.close(mode: mode, promise: promise)
        }
    }

    func testCloseSendsStdinEOFBeforeFullyClosingChannel() async throws {
        let exec = ExecChannel(collectOnly: false)
        let spy = CloseModeSpy()
        let channel = EmbeddedChannel(handlers: [spy, exec])
        exec.attach(channel: channel)

        await exec.close()

        XCTAssertEqual(
            spy.recordedModes, ["output", "all"],
            "close() 應該先送 .output（stdin EOF），再送 .all（整個關閉），順序也不能反過來"
        )
    }
}
