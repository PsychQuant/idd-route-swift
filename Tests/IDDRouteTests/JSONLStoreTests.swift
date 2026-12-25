import XCTest
@testable import IDDRoute

final class JSONLStoreTests: XCTestCase {
    var tmp: URL!
    var store: JSONLStore!

    override func setUp() {
        super.setUp()
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("idd-route-test-\(UUID().uuidString)")
        store = JSONLStore(url: tmp.appendingPathComponent("stats.jsonl"))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tmp)
        super.tearDown()
    }

    func testLoadEmptyFileReturnsEmptyArray() throws {
        let result = try store.loadAll()
        XCTAssertEqual(result.decisions.count, 0)
        XCTAssertEqual(result.warnings.count, 0)
    }

    func testAppendThenReadRoundTrips() throws {
        let d = makeDecision(issueNumber: 42, agent: "codex-gpt-5.5-xhigh")
        try store.append(d)
        let result = try store.loadAll()
        XCTAssertEqual(result.decisions.count, 1)
        XCTAssertEqual(result.decisions[0].issueNumber, 42)
        XCTAssertEqual(result.decisions[0].agent, "codex-gpt-5.5-xhigh")
    }

    func testMultipleAppendsPreserveOrder() throws {
        for i in 1...5 {
            try store.append(makeDecision(issueNumber: i, agent: "test"))
        }
        let result = try store.loadAll()
        XCTAssertEqual(result.decisions.count, 5)
        XCTAssertEqual(result.decisions.map(\.issueNumber), [1, 2, 3, 4, 5])
    }

    func testMalformedLineProducesWarningButDoesntCrash() throws {
        try store.append(makeDecision(issueNumber: 1, agent: "test"))
        // Append a corrupted line manually
        let handle = try FileHandle(forWritingTo: store.url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not a valid json line\n".utf8))
        try handle.close()
        try store.append(makeDecision(issueNumber: 2, agent: "test"))

        let result = try store.loadAll()
        XCTAssertEqual(result.decisions.count, 2)
        XCTAssertEqual(result.warnings.count, 1)
    }

    func testBlankLinesIgnored() throws {
        try store.append(makeDecision(issueNumber: 1, agent: "test"))
        let handle = try FileHandle(forWritingTo: store.url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n\n   \n".utf8))
        try handle.close()
        let result = try store.loadAll()
        XCTAssertEqual(result.decisions.count, 1)
        XCTAssertEqual(result.warnings.count, 0)
    }

    /// A line that is not valid UTF-8 made the whole file unreadable, so
    /// `recommend` and `stats` exited 1. It is one malformed line: a warning.
    func testNonUTF8LineProducesWarningButDoesntCrash() throws {
        try store.append(makeDecision(issueNumber: 1, agent: "test"))
        let handle = try FileHandle(forWritingTo: store.url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0x7B, 0xFF, 0xFE, 0x7D, 0x0A]))  // "{", invalid bytes, "}"
        try handle.close()
        try store.append(makeDecision(issueNumber: 2, agent: "test"))

        let result = try store.loadAll()
        XCTAssertEqual(result.decisions.map(\.issueNumber), [1, 2])
        XCTAssertEqual(result.warnings.count, 1)
        XCTAssertTrue(result.warnings.first?.hasPrefix("line 2:") ?? false, "\(result.warnings)")
    }

    /// With CRLF line ends, `"\r\n"` is one `Character`, so splitting the
    /// text on `"\n"` saw the whole file as a single line and lost every record.
    func testCRLFLineEndsAreRead() throws {
        let lines = try [1, 2, 3].map { n -> Data in
            try RoutingDecision.jsonEncoder.encode(makeDecision(issueNumber: n, agent: "test"))
        }
        var data = Data()
        for line in lines {
            data.append(line)
            data.append(contentsOf: [0x0D, 0x0A])
        }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try data.write(to: store.url)

        let result = try store.loadAll()
        XCTAssertEqual(result.decisions.map(\.issueNumber), [1, 2, 3])
        XCTAssertEqual(result.warnings.count, 0)
    }

    private func makeDecision(issueNumber: Int, agent: String) -> RoutingDecision {
        RoutingDecision(
            ts: Date(timeIntervalSince1970: 1_700_000_000),
            issueNumber: issueNumber,
            issueRepo: "PsychQuant/test",
            agent: agent,
            agentVersionResolved: nil,
            complexity: .simple,
            scopeFiles: 1,
            scopeLOC: 50,
            scopeSignals: ["explicit_acceptance"],
            roundTrips: 1,
            verifyBlocking: 0,
            verifyMedium: 0,
            verifyLow: 0,
            followupsSpawned: 0,
            outcome: .inReview,
            outcomeTs: nil,
            recordedBy: "test"
        )
    }
}
