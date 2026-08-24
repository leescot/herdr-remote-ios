import XCTest
import NIOCore
@testable import HerdrRemote

/// R61：連線錯誤的人話對照與「能不能重連」的判斷。
///
/// 這一組測試的存在理由是一個真實事故：使用者在真機上看到列表頂端出現
/// 一條橘色警告，內容只有 **`notFound`** —— 那是 `ChannelPipelineError.notFound`
/// 被 `String(describing:)` 直接畫出來。對使用者毫無意義，而且畫面上沒有
/// 任何復原路徑。
final class ConnectionErrorPresentationTests: XCTestCase {

    // MARK: - 這一組測試的起因

    /// **畫面上永遠不准出現光禿的 `notFound`。**
    ///
    /// 這是整組測試裡最重要的一條，直接對應使用者回報的畫面。
    func testTheReportedNotFoundNeverReachesTheUserAsIs() {
        let presentation = ConnectionErrorPresentation.present(ChannelPipelineError.notFound)
        XCTAssertNotEqual(presentation.message, "notFound")
        XCTAssertEqual(presentation.message, "與開發機的連線已中斷，請重新連線。")
        XCTAssertTrue(presentation.canReconnect)
    }

    /// 沒見過的錯誤也不准只剩英文 —— 對照表一定會漏，漏掉的那些仍然要能讀。
    ///
    /// 負向驗證：若有人把 fallback 改回 `String(describing: error)`，這裡會紅。
    func testUnknownErrorsStillGetAnActionableChineseSentence() {
        struct SomethingNobodyAnticipated: Error {}
        let presentation = ConnectionErrorPresentation.present(SomethingNobodyAnticipated())

        XCTAssertTrue(presentation.message.hasPrefix("連線可能已中斷，請重新連線。"),
                      "沒見過的錯誤也必須以可行動的中文開頭，實際是「\(presentation.message)」")
        XCTAssertTrue(presentation.message.contains("SomethingNobodyAnticipated"),
                      "原文要保留在後面 —— 那是我們日後查問題的唯一線索")
        XCTAssertTrue(presentation.canReconnect)
    }

    // MARK: - 型別判斷，不是字串比對

    /// `KeychainError.notFound` 與 `ChannelPipelineError.notFound` 的
    /// `String(describing:)` **都是 `"notFound"`**，但處置完全不同：
    /// 一個要重新匯入金鑰，一個要重連。
    ///
    /// 負向驗證：若有人把 `isTransportDead` 改成字串比對，這裡會紅。
    func testKeychainNotFoundIsNotConfusedWithPipelineNotFound() {
        XCTAssertEqual(String(describing: KeychainError.notFound),
                       String(describing: ChannelPipelineError.notFound),
                       "測試前提：這兩個的 describing 字串確實一樣，所以不能用字串分辨")

        XCTAssertTrue(ConnectionErrorPresentation.isTransportDead(ChannelPipelineError.notFound))
        XCTAssertFalse(ConnectionErrorPresentation.isTransportDead(KeychainError.notFound),
                       "Keychain 找不到金鑰跟連線死掉是兩回事，重連解決不了")
    }

    // MARK: - 各類錯誤

    func testDeadConnectionErrorsOfferReconnect() {
        let dead: [Error] = [
            TransportError.notConnected,
            TransportError.channelClosed(reason: "eof"),
            ChannelPipelineError.notFound,
            ChannelPipelineError.alreadyRemoved,
            ChannelError.ioOnClosedChannel,
            ChannelError.alreadyClosed,
        ]
        for error in dead {
            XCTAssertTrue(ConnectionErrorPresentation.isTransportDead(error),
                          "\(error) 應該被判定為連線已死")
            XCTAssertTrue(ConnectionErrorPresentation.present(error).canReconnect)
        }
    }

    func testTimeoutMentionsTailscaleAndOffersReconnect() {
        let presentation = ConnectionErrorPresentation.present(TransportError.timedOut)
        XCTAssertTrue(presentation.message.contains("Tailscale"),
                      "逾時最常見的原因是不在同一個 tailnet 上，訊息要講出來")
        XCTAssertTrue(presentation.canReconnect)
    }

    /// 認證失敗**不該**給重連按鈕 —— 再連一次還是會失敗，該做的是重新匯入金鑰。
    func testAuthenticationFailureDoesNotOfferReconnect() {
        let presentation = ConnectionErrorPresentation.present(TransportError.authenticationFailed)
        XCTAssertFalse(presentation.canReconnect)
        XCTAssertTrue(presentation.message.contains("金鑰"))
    }

    /// host key 不符：訊息維持既有那段，而且**不得包含 key 內容本身**。
    func testHostKeyRejectionKeepsItsMessageAndNeverPrintsTheKey() {
        let presented = "SHA256:AAAABBBBCCCCDDDD這是不該出現在畫面上的指紋"
        let presentation = ConnectionErrorPresentation.present(
            TransportError.hostKeyRejected(presented: presented)
        )
        XCTAssertFalse(presentation.canReconnect, "host key 變更不是重連能解決的，而且不該鼓勵使用者重試")
        XCTAssertTrue(presentation.message.contains("host key 已變更"))
        XCTAssertFalse(presentation.message.contains(presented),
                       "錯誤訊息不得洩漏 host key 內容")
    }

    /// 遠端指令真的執行了但失敗 —— 連線是好的，重連沒有幫助。
    func testRemoteCommandFailureDoesNotOfferReconnect() {
        let presentation = ConnectionErrorPresentation.present(
            TransportError.commandFailed(status: 127, stderr: "herdr: command not found")
        )
        XCTAssertFalse(presentation.canReconnect,
                       "指令失敗代表連線是通的，重連解決不了問題")
        XCTAssertTrue(presentation.message.contains("127"))
        XCTAssertTrue(presentation.message.contains("command not found"),
                      "stderr 要帶出來，那是使用者唯一能據以判斷的線索")
    }

    // MARK: - isTransportDead 與 canReconnect 是兩件事

    /// 未知錯誤：**給按鈕（`canReconnect`）但不主動升級下拉（`isTransportDead`）**。
    ///
    /// 這個區分不是潔癖：下拉重整是使用者的「刷新」手勢，把它升級成重建
    /// transport 會跳 Face ID。為了一個我們根本不確定原因的錯誤就彈生物辨識，
    /// 比原本的 notFound 更惱人。按鈕是使用者明確的意圖，那時彈才合理。
    ///
    /// 負向驗證：若有人把這兩個欄位合併成一個，這裡會紅。
    func testUnknownErrorOffersTheButtonButDoesNotHijackPullToRefresh() {
        struct Mystery: Error {}
        let presentation = ConnectionErrorPresentation.present(Mystery())
        XCTAssertTrue(presentation.canReconnect, "按鈕要給 —— 使用者可能就是想重連")
        XCTAssertFalse(presentation.isTransportDead,
                       "但不確定連線死了就不該把下拉升級成重建（那會跳 Face ID）")
    }

    /// snapshot 解析失敗是「連線好好的、資料有問題」，兩個旗標的意義在這裡最清楚。
    func testDecodingFailureDoesNotClaimTheConnectionIsDead() {
        struct Dummy: Decodable { let x: Int }
        let error: Error
        do {
            _ = try JSONDecoder().decode(Dummy.self, from: Data("{}".utf8))
            return XCTFail("測試前提：這段 JSON 應該解析失敗")
        } catch let caught {
            error = caught
        }
        XCTAssertFalse(ConnectionErrorPresentation.isTransportDead(error),
                       "解析失敗跟連線死掉是兩回事 —— 對著好好的連線重建會白跳一次 Face ID")
    }

    /// 確定死掉的那些，下拉就該直接重建。
    func testConfirmedDeadConnectionsUpgradePullToRefresh() {
        for error in [ChannelPipelineError.notFound as Error, TransportError.notConnected, TransportError.timedOut] {
            XCTAssertTrue(ConnectionErrorPresentation.present(error).isTransportDead,
                          "\(error) 已經確定連不上了，再 refreshOnce() 一次只會拿到同一個錯誤")
        }
    }
}
