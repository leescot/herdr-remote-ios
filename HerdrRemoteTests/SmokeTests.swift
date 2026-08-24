import XCTest
@testable import HerdrRemote

final class SmokeTests: XCTestCase {
    func testFixturesAreBundled() throws {
        let bundle = Bundle(for: SmokeTests.self)
        let url = try XCTUnwrap(
            bundle.url(forResource: "snapshot", withExtension: "json"),
            "snapshot.json 沒有被打包進測試 bundle"
        )
        let data = try Data(contentsOf: url)
        XCTAssertGreaterThan(data.count, 1000)
    }
}
