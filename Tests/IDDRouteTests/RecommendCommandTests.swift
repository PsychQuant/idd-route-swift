import XCTest
@testable import IDDRoute

/// Runs `recommend` from its parsed arguments through reading the stats
/// files, the per-repo run and the global retry (issue #1, verify report on
/// PR #2).
final class RecommendCommandTests: XCTestCase {
    var tmp: URL!

    override func setUp() {
        super.setUp()
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("idd-route-recommend-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tmp)
        super.tearDown()
    }

    /// The issue's own scenario: the per-repo file is empty and the global
    /// mirror has 11 `in_review` records. Both runs fall back, and the global
    /// one was thrown away, so the output said "cold start" with `n: 0`.
    func testGlobalFallbackReportsTheGlobalRecords() throws {
        let perRepo = tmp.appendingPathComponent("repo.jsonl")
        try Data().write(to: perRepo)
        let global = tmp.appendingPathComponent("global.jsonl")
        let store = JSONLStore(url: global)
        for i in 0..<11 {
            try store.append(makeDecision(issueNumber: i, agent: "codex", outcome: .inReview))
        }

        let cmd = try IDDRoute.Recommend.parse([
            "--stats-file", perRepo.path,
            "--global-stats-file", global.path,
            "--complexity", "Simple",
            "--scope-loc-estimate", "120",
            "--candidates", "claude-opus-5-5,codex",
        ])
        let rec = try cmd.makeRecommendation().recommendation

        XCTAssertTrue(rec.fallbackUsed)
        XCTAssertEqual(rec.dataSource, .staticHeuristic)
        XCTAssertEqual(rec.confidence, 0.5)
        XCTAssertEqual(rec.nDataPoints, 11)
        XCTAssertFalse(rec.reasoning.contains("cold start"), rec.reasoning)
        XCTAssertTrue(rec.reasoning.contains("in_review"), rec.reasoning)
        XCTAssertTrue(rec.reasoning.contains("global mirror"), rec.reasoning)
        let codexStat = try XCTUnwrap(rec.candidates.first { $0.agent == "codex" })
        XCTAssertEqual(codexStat.n, 11)
        XCTAssertNoThrow(try RoutingDecision.jsonEncoder.encode(rec))
    }

    /// A scored global result still replaces a per-repo fallback.
    func testScoredGlobalResultReplacesPerRepoFallback() throws {
        let perRepo = tmp.appendingPathComponent("missing.jsonl")
        let global = tmp.appendingPathComponent("global.jsonl")
        let store = JSONLStore(url: global)
        for i in 0..<5 {
            try store.append(makeDecision(issueNumber: i, agent: "codex", outcome: .merged))
        }

        let cmd = try IDDRoute.Recommend.parse([
            "--stats-file", perRepo.path,
            "--global-stats-file", global.path,
            "--complexity", "Simple",
            "--scope-loc-estimate", "120",
            "--candidates", "claude-opus-5-5,codex",
        ])
        let rec = try cmd.makeRecommendation().recommendation

        XCTAssertFalse(rec.fallbackUsed)
        XCTAssertEqual(rec.dataSource, .global)
        XCTAssertEqual(rec.recommended, "codex")
        XCTAssertTrue(rec.reasoning.hasSuffix("(sourced from global mirror)"), rec.reasoning)
    }

    /// A stats file with a line that is not UTF-8 is read with a warning,
    /// and `recommend` still answers from the other lines.
    func testNonUTF8LineIsAWarningNotAFailure() throws {
        let perRepo = tmp.appendingPathComponent("repo.jsonl")
        let store = JSONLStore(url: perRepo)
        for i in 0..<5 {
            try store.append(makeDecision(issueNumber: i, agent: "codex", outcome: .merged))
        }
        let handle = try FileHandle(forWritingTo: perRepo)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0xFF, 0xFE, 0x0A]))
        try handle.close()

        let cmd = try IDDRoute.Recommend.parse([
            "--stats-file", perRepo.path,
            "--complexity", "Simple",
            "--scope-loc-estimate", "120",
            "--candidates", "codex",
        ])
        let result = try cmd.makeRecommendation()

        XCTAssertFalse(result.recommendation.fallbackUsed)
        XCTAssertEqual(result.recommendation.recommended, "codex")
        XCTAssertEqual(result.warnings.count, 1, "\(result.warnings)")
    }

    /// A half-life below 1 day is rejected with a clear message instead of
    /// producing NaN weights.
    func testHalfLifeBelowOneIsRejected() {
        for value in ["0", "-3"] {
            XCTAssertThrowsError(try IDDRoute.Recommend.parse([
                "--stats-file", "unused.jsonl",
                "--complexity", "Simple",
                "--scope-loc-estimate", "120",
                "--candidates", "codex",
                "--decay-half-life-days", value,
            ])) { error in
                let message = IDDRoute.Recommend.message(for: error)
                XCTAssertTrue(message.contains("--decay-half-life-days"), message)
            }
        }
    }

    // MARK: - Verify report on PR #2, round 2

    /// When both runs fall back, the per-repo run is kept as soon as the
    /// repo has any record of a candidate, whatever the global mirror holds.
    /// Choosing by the bucket's record count replaced these per-repo records
    /// with the global ones.
    func testBothFallBackKeepsRepoRecordsOfACandidate() throws {
        struct Case {
            let name: String
            let repo: [(String, Outcome)]
            let global: [(String, Outcome)]
        }
        let cases = [
            Case(name: "3 in_review vs 10 of another agent",
                 repo: Array(repeating: ("codex", .inReview), count: 3),
                 global: Array(repeating: ("gemini-pro", .merged), count: 10)),
            Case(name: "5 abandoned vs 6 in_review",
                 repo: Array(repeating: ("codex", .abandoned), count: 5),
                 global: Array(repeating: ("codex", .inReview), count: 6)),
            Case(name: "4 merged vs 6 in_review",
                 repo: Array(repeating: ("codex", .merged), count: 4),
                 global: Array(repeating: ("codex", .inReview), count: 6)),
        ]

        for c in cases {
            let perRepo = tmp.appendingPathComponent("repo-\(UUID().uuidString).jsonl")
            let global = tmp.appendingPathComponent("global-\(UUID().uuidString).jsonl")
            for (i, r) in c.repo.enumerated() {
                try JSONLStore(url: perRepo).append(makeDecision(issueNumber: i, agent: r.0, outcome: r.1))
            }
            for (i, r) in c.global.enumerated() {
                try JSONLStore(url: global).append(makeDecision(issueNumber: 100 + i, agent: r.0, outcome: r.1))
            }

            let cmd = try IDDRoute.Recommend.parse([
                "--stats-file", perRepo.path,
                "--global-stats-file", global.path,
                "--complexity", "Simple",
                "--scope-loc-estimate", "120",
                "--candidates", "claude-opus-5-5,codex",
            ])
            let rec = try cmd.makeRecommendation().recommendation

            XCTAssertTrue(rec.fallbackUsed, c.name)
            XCTAssertEqual(rec.nDataPoints, c.repo.count, c.name)
            XCTAssertFalse(rec.reasoning.contains("global mirror"), "\(c.name): \(rec.reasoning)")
            XCTAssertFalse(rec.reasoning.contains("cold start"), "\(c.name): \(rec.reasoning)")
            let codexStat = try XCTUnwrap(rec.candidates.first { $0.agent == "codex" }, c.name)
            XCTAssertEqual(codexStat.n, c.repo.count, c.name)
        }
    }

    /// A global mirror that is missing, or present but empty, has nothing to
    /// add, so the per-repo result stays. It was replaced by a "cold start"
    /// with `n: 0` marked "(from global mirror)", even when the repo's bucket
    /// had records (here of `claude`, the agent `backfill` writes, which is
    /// not a candidate).
    func testGlobalMirrorWithoutRecordsKeepsTheRepoResult() throws {
        let emptyMirror = tmp.appendingPathComponent("empty.jsonl")
        try Data().write(to: emptyMirror)
        let mirrors = [
            ("missing mirror", tmp.appendingPathComponent("missing.jsonl")),
            ("empty mirror", emptyMirror),
        ]

        for (mirrorName, global) in mirrors {
            for repoCount in [12, 0] {
                let name = "\(mirrorName), \(repoCount) repo records"
                let perRepo = tmp.appendingPathComponent("repo-\(UUID().uuidString).jsonl")
                for i in 0..<repoCount {
                    try JSONLStore(url: perRepo).append(makeDecision(issueNumber: i, agent: "claude", outcome: .merged))
                }

                let cmd = try IDDRoute.Recommend.parse([
                    "--stats-file", perRepo.path,
                    "--global-stats-file", global.path,
                    "--complexity", "Simple",
                    "--scope-loc-estimate", "120",
                    "--candidates", "claude-opus-5-5,codex",
                ])
                let rec = try cmd.makeRecommendation().recommendation

                XCTAssertTrue(rec.fallbackUsed, name)
                XCTAssertEqual(rec.dataSource, .staticHeuristic, name)
                XCTAssertEqual(rec.nDataPoints, repoCount, name)
                XCTAssertFalse(rec.reasoning.contains("global mirror"), "\(name): \(rec.reasoning)")
                // Only a repo without records in the bucket is a cold start.
                XCTAssertEqual(rec.reasoning.contains("cold start"), repoCount == 0, "\(name): \(rec.reasoning)")
            }
        }
    }

    /// `idd-diagnose` reads `recommend` with stdout and stderr together
    /// (`2>&1`) and parses the result as JSON. A broken line in the stats
    /// file must not add anything to that output.
    func testRunOutputWithBrokenLineIsJSONOnly() async throws {
        let perRepo = tmp.appendingPathComponent("repo.jsonl")
        let store = JSONLStore(url: perRepo)
        for i in 0..<5 {
            try store.append(makeDecision(issueNumber: i, agent: "codex", outcome: .merged))
        }
        let handle = try FileHandle(forWritingTo: perRepo)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{broken\n".utf8))
        try handle.close()

        var cmd = try IDDRoute.Recommend.parse([
            "--stats-file", perRepo.path,
            "--complexity", "Simple",
            "--scope-loc-estimate", "120",
            "--candidates", "codex",
        ])

        // Send both stdout and stderr to one file, like `2>&1`.
        let outURL = tmp.appendingPathComponent("out.txt")
        let fd = open(outURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        XCTAssertGreaterThanOrEqual(fd, 0)
        fflush(nil)  // every C output stream, stdout and stderr included
        let savedOut = dup(1)
        let savedErr = dup(2)
        dup2(fd, 1)
        dup2(fd, 2)
        var thrown: Error?
        do {
            try await cmd.run()
        } catch {
            thrown = error
        }
        fflush(nil)
        dup2(savedOut, 1)
        dup2(savedErr, 2)
        close(savedOut)
        close(savedErr)
        close(fd)

        // Exit 0: no error, not even ExitCode(3), since codex is scored.
        XCTAssertNil(thrown, "\(String(describing: thrown))")
        let output = try Data(contentsOf: outURL)
        let json = try XCTUnwrap(
            try? JSONSerialization.jsonObject(with: output) as? [String: Any],
            String(decoding: output, as: UTF8.self)
        )
        XCTAssertEqual(json["recommended"] as? String, "codex")
        XCTAssertEqual(json["fallback_used"] as? Bool, false)
    }

    private func makeDecision(issueNumber: Int, agent: String, outcome: Outcome) -> RoutingDecision {
        RoutingDecision(
            ts: Date(),
            issueNumber: issueNumber,
            issueRepo: "test/repo",
            agent: agent,
            agentVersionResolved: nil,
            complexity: .simple,
            scopeFiles: 1,
            scopeLOC: 120,
            scopeSignals: [],
            roundTrips: 1,
            verifyBlocking: 0,
            verifyMedium: 0,
            verifyLow: 0,
            followupsSpawned: 0,
            outcome: outcome,
            outcomeTs: outcome == .inReview ? nil : Date(),
            recordedBy: "test"
        )
    }
}
