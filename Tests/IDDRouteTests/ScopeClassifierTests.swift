import XCTest
@testable import IDDRoute

final class ScopeClassifierTests: XCTestCase {
    func testSmallBoundaries() {
        XCTAssertEqual(ScopeClassifier.classify(loc: 0), .small)
        XCTAssertEqual(ScopeClassifier.classify(loc: 99), .small)
    }

    func testMediumBoundaries() {
        XCTAssertEqual(ScopeClassifier.classify(loc: 100), .medium)
        XCTAssertEqual(ScopeClassifier.classify(loc: 499), .medium)
    }

    func testLargeBoundaries() {
        XCTAssertEqual(ScopeClassifier.classify(loc: 500), .large)
        XCTAssertEqual(ScopeClassifier.classify(loc: 10_000), .large)
    }
}
