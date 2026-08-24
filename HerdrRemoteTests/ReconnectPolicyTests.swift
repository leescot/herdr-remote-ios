import XCTest
@testable import HerdrRemote

final class ReconnectPolicyTests: XCTestCase {
    func testDefaultPolicyHasThreeAttempts() {
        XCTAssertEqual(ReconnectPolicy().maxAttempts, 3)
    }

    func testDelaysFollowTheConfiguredSequence() {
        let policy = ReconnectPolicy()
        XCTAssertEqual(policy.delay(forAttempt: 1), .seconds(1))
        XCTAssertEqual(policy.delay(forAttempt: 2), .seconds(2))
        XCTAssertEqual(policy.delay(forAttempt: 3), .seconds(4))
    }

    /// 超過次數回 nil，代表「不要再試了，退回列表」——
    /// 這是本專案刻意不做無限重連的關鍵，回 nil 而不是回一個很大的延遲。
    func testReturnsNilOnceAttemptsExhausted() {
        let policy = ReconnectPolicy()
        XCTAssertNil(policy.delay(forAttempt: 4))
        XCTAssertNil(policy.delay(forAttempt: 99))
    }

    func testAttemptZeroOrNegativeIsTreatedAsFirstAttempt() {
        let policy = ReconnectPolicy()
        XCTAssertEqual(policy.delay(forAttempt: 0), .seconds(1))
        XCTAssertEqual(policy.delay(forAttempt: -5), .seconds(1))
    }

    func testCustomDelaysAreRespected() {
        let policy = ReconnectPolicy(delays: [.milliseconds(50), .milliseconds(100)])
        XCTAssertEqual(policy.maxAttempts, 2)
        XCTAssertEqual(policy.delay(forAttempt: 2), .milliseconds(100))
        XCTAssertNil(policy.delay(forAttempt: 3))
    }
}
