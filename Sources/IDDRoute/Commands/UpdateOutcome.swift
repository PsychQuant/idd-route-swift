import ArgumentParser
import Foundation

extension IDDRoute {
    struct UpdateOutcome: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "update-outcome",
            abstract: "Append a follow-up record finalizing outcome for an issue (called by idd-close)."
        )

        @Option(name: .long, help: "Path to per-repo routing-stats.jsonl.")
        var statsFile: String

        @Option(name: .long, help: "GitHub issue number.")
        var issue: Int

        @Option(name: .long, help: "GitHub repo (owner/repo) — required to disambiguate when reading global mirror.")
        var issueRepo: String

        @Option(name: .long, help: "Final outcome: merged / abandoned / reverted.")
        var outcome: Outcome

        @Option(name: .long, help: "Caller identifier for audit (e.g. idd-close-2.38.0).")
        var recordedBy: String = "update-outcome-cli"

        @Flag(name: .long, help: "Skip mirroring to ~/.cache/idd-route/stats.jsonl.")
        var noGlobal: Bool = false

        mutating func run() async throws {
            let perRepoStore = JSONLStore(path: statsFile)
            let result = try perRepoStore.loadAll()

            // Find the latest record matching (issue_number, issue_repo).
            // If multiple records exist (e.g., earlier in_review + later update),
            // copy from the latest one to preserve cumulative stats updates.
            let matching = result.decisions.filter {
                $0.issueNumber == issue && $0.issueRepo == issueRepo
            }

            guard let latest = matching.last else {
                let response: [String: Any] = [
                    "updated": false,
                    "error": "no record found for issue #\(issue) in \(issueRepo); call `idd-route record` first (typically via idd-verify Step 5d)",
                    "stats_file": perRepoStore.url.path,
                ]
                try emitJSON(response)
                throw ExitCode(1)
            }

            // Build new record copying latest fields, overriding outcome + outcome_ts + ts
            let updated = RoutingDecision(
                ts: Date(),  // when this update was recorded (audit trail)
                issueNumber: latest.issueNumber,
                issueRepo: latest.issueRepo,
                agent: latest.agent,
                agentVersionResolved: latest.agentVersionResolved,
                complexity: latest.complexity,
                scopeFiles: latest.scopeFiles,
                scopeLOC: latest.scopeLOC,
                scopeSignals: latest.scopeSignals,
                roundTrips: latest.roundTrips,
                verifyBlocking: latest.verifyBlocking,
                verifyMedium: latest.verifyMedium,
                verifyLow: latest.verifyLow,
                followupsSpawned: latest.followupsSpawned,
                outcome: outcome,
                outcomeTs: Date(),
                recordedBy: recordedBy
            )

            try perRepoStore.append(updated)

            var globalMirror = false
            if !noGlobal {
                let globalStore = JSONLStore(path: "~/.cache/idd-route/stats.jsonl")
                try globalStore.append(updated)
                globalMirror = true
            }

            let response: [String: Any] = [
                "updated": true,
                "outcome": outcome.rawValue,
                "previous_outcome": latest.outcome.rawValue,
                "stats_file": perRepoStore.url.path,
                "global_mirror": globalMirror,
            ]
            try emitJSON(response)
        }
    }
}
