import XCTest
@testable import IDDRoute

final class CommandOutputTests: XCTestCase {
    func testReadsMoreThanAPipeHolds() throws {
        let output = try CommandOutput.of(["sh", "-c", "head -c 1000000 /dev/zero | tr '\\0' 'a'"])
        XCTAssertEqual(output.data.count, 1_000_000)
        XCTAssertEqual(output.status, 0)
    }

    func testGivesTheExitStatusAndWhatWasPrintedBefore() throws {
        let output = try CommandOutput.of(["sh", "-c", "printf partial; exit 3"])
        XCTAssertEqual(String(data: output.data, encoding: .utf8), "partial")
        XCTAssertEqual(output.status, 3)
    }
}
