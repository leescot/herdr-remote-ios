import XCTest
@testable import HerdrRemote

final class FakeChannelTests: XCTestCase {
    func testFakeChannelDeliversInjectedMessages() async throws {
        let channel = FakeChannel()
        let collected = Task { () -> [ControlMessage] in
            var result: [ControlMessage] = []
            for try await message in channel.messages { result.append(message) }
            return result
        }

        channel.emit(.frame(seq: 1, isFull: true, cols: 80, rows: 24, bytes: [0x41]))
        channel.emit(.closed(reason: "detached"))
        channel.finish()

        let messages = try await collected.value
        XCTAssertEqual(messages, [
            .frame(seq: 1, isFull: true, cols: 80, rows: 24, bytes: [0x41]),
            .closed(reason: "detached"),
        ])
    }

    func testFakeChannelRecordsSentMessages() async throws {
        let channel = FakeChannel()
        try await channel.send(InputEncoder.resize(cols: 60, rows: 24))
        try await channel.send(InputEncoder.release())
        XCTAssertEqual(channel.sentTypes, ["terminal.resize", "terminal.release"])
    }

    func testFakeRunnerReturnsScriptedSnapshot() async throws {
        let runner = FakeCommandRunner(response: Data("{}".utf8))
        let data = try await runner.run(RemoteCommand.snapshot())
        XCTAssertEqual(data, Data("{}".utf8))
        XCTAssertEqual(runner.invocations.first?.first, RemoteCommand.herdrPath)
    }

    // MARK: - openControlChannel 契約
    //
    // 這個契約（第一則下行訊息若是 .closed 就必須 throw，而不是回傳一條已經死掉的
    // 通道）真正的實作在 SSHTransport.openControlChannel / ExecChannel.awaitFirstMessage，
    // 兩邊都需要真實或至少 embedded 的 NIO channel 才能驅動。但「拿到第一則訊息後
    // 該不該 throw」這個判斷本身是純邏輯，跟 NIO 無關 —— 所以拆成
    // `firstMessageOrThrowIfClosed(_:)`（Channels.swift），production 端
    // （ExecChannel.awaitFirstMessage）跟這裡的測試呼叫同一份函式。這樣一來，
    // 只要有人把 SSHTransport.openControlChannel 或 ExecChannel 裡「第一則是
    // closed 就 throw」的邏輯拿掉／改壞，這裡就會先變紅。
    //
    // 用 FakeChannel 產生 ControlMessage（模擬第一則下行就是 .closed），而不是
    // 憑空手造一個 enum case，確保測試真的走過 StreamChannel 這條路徑。

    func testFirstMessageContractThrowsWhenFirstMessageIsClosed() async throws {
        let channel = FakeChannel()
        channel.emit(.closed(reason: "already has an attached client"))
        channel.finish()

        var iterator = channel.messages.makeAsyncIterator()
        let first = try await iterator.next()

        XCTAssertThrowsError(try firstMessageOrThrowIfClosed(first!)) { error in
            XCTAssertEqual(error as? TransportError, .channelClosed(reason: "already has an attached client"))
        }
    }

    func testFirstMessageContractPassesThroughFrameMessages() async throws {
        let channel = FakeChannel()
        let frame = ControlMessage.frame(seq: 1, isFull: true, cols: 80, rows: 24, bytes: [0x41])
        channel.emit(frame)
        channel.finish()

        var iterator = channel.messages.makeAsyncIterator()
        let first = try await iterator.next()

        XCTAssertEqual(try firstMessageOrThrowIfClosed(first!), frame)
    }

    // MARK: - Q5（審查回合，Important）：拋錯／取消時必須主動 close() channel
    //
    // `SSHTransport.openControlChannel`／`run()` 都用 `closingChannelOnFailure`
    // 包住等待結果的那一步（`awaitFirstMessage()`／`collectedOutput()`）。這兩個
    // 呼叫都支援 Task 取消，取消或本身拋錯時，如果沒有人主動 close() 這條
    // channel，它會被 NIO pipeline 強持有、遠端對應的常駐行程（例如 herdr
    // `terminal session control`）繼續掛著。這裡直接測 `closingChannelOnFailure`
    // 本身（`SSHTransport` 兩個呼叫點共用的同一份邏輯），用 `FakeChannel.isClosed`
    // 驗證，不需要真的 SSH 連線。

    func testClosingChannelOnFailureClosesChannelWhenOperationThrows() async throws {
        let channel = FakeChannel()
        XCTAssertFalse(channel.isClosed, "測試前提：一開始沒有被關閉過")

        do {
            _ = try await closingChannelOnFailure(channel) {
                throw TransportError.notConnected
            }
            XCTFail("預期 closingChannelOnFailure 把 operation 拋出的錯誤原封不動往外丟")
        } catch TransportError.notConnected {
            // 預期路徑。
        }

        XCTAssertTrue(
            channel.isClosed,
            "operation 拋錯之後必須主動 close() channel，不能留給呼叫端自己忘記收尾——"
            + "否則使用者在「連線中…」按返回取消掉 awaitFirstMessage() 時，"
            + "這條 channel 會被 NIO pipeline 強持有，Mac 端對應的常駐行程永遠不會被清掉"
        )
    }

    func testClosingChannelOnFailureDoesNotCloseChannelWhenOperationSucceeds() async throws {
        let channel = FakeChannel()
        let result = try await closingChannelOnFailure(channel) { 42 }
        XCTAssertEqual(result, 42)
        XCTAssertFalse(channel.isClosed, "operation 成功時不該關閉 channel——呼叫端還要繼續用它")
    }
}
