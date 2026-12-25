import ArgumentParser
import Foundation

extension IDDRoute {
    struct Backfill: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "backfill",
            abstract: "Seed routing-stats.jsonl from past GitHub verify-comment history. Idempotent."
        )

        @Option(name: .long, help: "GitHub repo (owner/repo) to scan.")
        var repo: String

        @Option(name: .long, help: "Path to per-repo routing-stats.jsonl.")
        var statsFile: String

        @Option(name: .long, help: "Earliest issue update date to consider (YYYY-MM-DD). Optional.")
        var since: String?

        @Option(name: .long, help: "Default complexity if can't infer from issue (Simple/Plan/Spectra).")
        var defaultComplexity: Complexity = .simple

        @Flag(name: .long, help: "Print what would be backfilled but don't write to jsonl.")
        var dryRun: Bool = false

        mutating func run() async throws {
            // Pre-flight: gh CLI required
            guard FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/gh")
                || FileManager.default.isExecutableFile(atPath: "/usr/local/bin/gh")
                || FileManager.default.isExecutableFile(atPath: "/usr/bin/gh") else {
                let response: [String: Any] = [
                    "backfilled": 0,
                    "error": "gh CLI not found in /opt/homebrew/bin, /usr/local/bin, or /usr/bin. Install via 'brew install gh' and run 'gh auth login'.",
                ]
                try emitJSON(response)
                throw ExitCode(1)
            }

            // Load existing records to dedupe
            let store = JSONLStore(path: statsFile)
            let existing = try store.loadAll().decisions
            let existingKeys = Set(existing.map { "\($0.issueRepo)#\($0.issueNumber)" })

            // List all closed issues (limit 100 default; tweak as needed).
            // We use --search with state:closed to scope.
            var listArgs: [String] = ["issue", "list", "--repo", repo, "--state", "closed", "--limit", "200", "--json", "number,title,closedAt"]
            if let since {
                listArgs.append(contentsOf: ["--search", "closed:>=\(since)"])
            }

            let issues = try runGH(args: listArgs)
            guard let issuesArray = issues as? [[String: Any]] else {
                throw ExitCode(1)
            }

            var backfilled = 0
            var skippedExisting = 0
            var skippedNoVerify = 0
            var skippedUnparseable = 0

            for issueObj in issuesArray {
                guard let number = issueObj["number"] as? Int else { continue }
                let key = "\(repo)#\(number)"
                if existingKeys.contains(key) {
                    skippedExisting += 1
                    continue
                }

                // Fetch comments for this issue
                let comments = try runGH(args: [
                    "api", "repos/\(repo)/issues/\(number)/comments",
                    "--paginate"
                ])

                guard let commentsArray = comments as? [[String: Any]] else { continue }

                // Find the verify comment (latest one with the verify markdown)
                let verifyComments = commentsArray.compactMap { c -> (String, Date)? in
                    guard let body = c["body"] as? String,
                          BackfillParser.parse(body) != nil,
                          let createdAtStr = c["created_at"] as? String,
                          let createdAt = ISO8601DateFormatter().date(from: createdAtStr) else {
                        return nil
                    }
                    return (body, createdAt)
                }
                guard let (verifyBody, verifyTs) = verifyComments.last else {
                    skippedNoVerify += 1
                    continue
                }

                guard let parsed = BackfillParser.parse(verifyBody) else {
                    skippedUnparseable += 1
                    continue
                }

                // Try to infer agent + branch name from associated PR (if any)
                var agent = BackfillParser.inferAgent(branchName: nil)
                let prSearch = try? runGH(args: [
                    "pr", "list", "--repo", repo, "--state", "all",
                    "--search", "in:body \"#\(number)\"",
                    "--json", "headRefName,number"
                ])
                if let prs = prSearch as? [[String: Any]],
                   let firstPR = prs.first,
                   let branch = firstPR["headRefName"] as? String {
                    agent = BackfillParser.inferAgent(branchName: branch)
                }

                let decision = RoutingDecision(
                    ts: verifyTs,
                    issueNumber: number,
                    issueRepo: repo,
                    agent: agent,
                    agentVersionResolved: nil,
                    complexity: defaultComplexity,
                    scopeFiles: 0,    // unknown from verify comment alone
                    scopeLOC: 0,      // unknown
                    scopeSignals: [],
                    roundTrips: 1,    // assume first-try unless we can infer (heuristic)
                    verifyBlocking: parsed.blocking,
                    verifyMedium: parsed.medium,
                    verifyLow: parsed.low,
                    followupsSpawned: parsed.followupsSpawned,
                    outcome: .merged, // closed issue → assume merged (could refine via PR state)
                    outcomeTs: verifyTs,
                    recordedBy: "backfill-cli"
                )

                if !dryRun {
                    try store.append(decision)
                }
                backfilled += 1
            }

            let response: [String: Any] = [
                "backfilled": backfilled,
                "skipped_existing": skippedExisting,
                "skipped_no_verify": skippedNoVerify,
                "skipped_unparseable": skippedUnparseable,
                "total_scanned": issuesArray.count,
                "stats_file": store.url.path,
                "dry_run": dryRun,
            ]
            try emitJSON(response)
        }

        // MARK: - GH helper

        private func runGH(args: [String]) throws -> Any {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = ["gh"] + args
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.standardError
            try proc.run()
            proc.waitUntilExit()

            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            guard proc.terminationStatus == 0 else {
                FileHandle.standardError.write(Data("gh \(args.joined(separator: " ")) failed (exit \(proc.terminationStatus))\n".utf8))
                throw ExitCode(1)
            }
            // Try JSON parse; fall back to string
            if let json = try? JSONSerialization.jsonObject(with: data) {
                return json
            }
            return String(data: data, encoding: .utf8) ?? ""
        }
    }
}
