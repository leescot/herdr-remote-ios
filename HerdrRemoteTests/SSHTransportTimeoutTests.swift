import XCTest
import NIOCore
import NIOPosix
@testable import HerdrRemote

/// T7-C1 的逾時保底不能只靠真實連線的整合測試守住——那個測試需要環境變數，
/// 預設的 `xcodebuild test` 根本不會跑它。這裡起一個只接受 TCP、完全不回應
/// 任何 SSH 交握位元組的本地監聽器（純 loopback，不對外連線、不需要真實金鑰
/// 或網路），驗證 `SSHTransport.connect()` 真的會在有界時間內丟出
/// `TransportError.timedOut`，而不是像 T7-C1 修正前那樣永遠掛住。
///
/// 這個測試本身要花超過 `SSHTransport.operationTimeoutSeconds`（目前 10 秒）
/// 才會結束——這是刻意的：它測的正是「逾時多久才會觸發」這件事本身，沒有
/// 辦法用 `NIOEmbedded` 的 `advanceTime` 加速，因為逾時計時器是掛在
/// Swift concurrency 的 `Task.sleep` 上，不是掛在某個我們能手動推進的
/// `EmbeddedEventLoop` 上。
final class SSHTransportTimeoutTests: XCTestCase {
    private var group: MultiThreadedEventLoopGroup!
    private var listener: Channel!

    override func setUp() async throws {
        group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        listener = try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                // 刻意什麼都不做：接受 TCP 連線之後完全不送任何位元組，模擬
                // 「port 開著、但沒有東西在講 SSH」的情境（例如防火牆只開了
                // port 但服務掛了，或中間有個透明代理只轉發 TCP 卻不轉發資料）。
                channel.eventLoop.makeSucceededVoidFuture()
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
    }

    override func tearDown() async throws {
        try? await listener.close()
        try? await group.shutdownGracefully()
    }

    func testConnectTimesOutWhenServerNeverSpeaksSSH() async throws {
        guard let port = listener.localAddress?.port else {
            return XCTFail("拿不到監聽的 port")
        }

        // 金鑰內容本身不重要——連線根本走不到需要驗證金鑰的那一步（連 SSH
        // 版本交換都不會發生），隨便一把合法格式的 ed25519 金鑰就夠了。
        let seed = Data(repeating: 0x24, count: 32)
        let key = OpenSSHKeyFixture.unencryptedEd25519(seed: seed, comment: "timeout-test@herdr")
        let transport = SSHTransport(
            credentials: .init(host: "127.0.0.1", port: port, username: "nobody", privateKeyOpenSSH: key),
            validateHostKey: { _ in true }
        )

        let start = Date()
        do {
            try await transport.connect()
            XCTFail("對一個不回應 SSH 交握的監聽器，connect() 不應該成功")
        } catch TransportError.timedOut {
            // 預期路徑：T7-C1 的逾時保底觸發。
        }
        let elapsed = Date().timeIntervalSince(start)
        print("[timeout-test] connect() timed out after", elapsed, "seconds")
        XCTAssertLessThan(
            elapsed, 20,
            "connect() 應該在逾時上限（目前 10 秒）附近失敗，實際等了 \(elapsed) 秒——"
                + "遠慢於預期，代表 T7-C1 的逾時保底可能又失效了"
        )

        // 認證/連線失敗後 connect() 內部已經會 shutdown group；這裡再呼叫一次
        // disconnect() 驗證重複呼叫是安全的（不會 crash、不會掛住）。
        await transport.disconnect()
    }
}
