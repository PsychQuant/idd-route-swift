import ArgumentParser
import Foundation

extension IDDRoute {
    struct Record: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "record",
            abstract: "Append an IDD verify outcome to the routing-stats jsonl."
        )

        @Option(name: .long, help: "Path to per-repo routing-stats.jsonl.")
        var statsFile: String

        @Option(name: .long, help: "GitHub issue number.")
        var issue: Int

        @Option(name: .long, help: "GitHub repo (owner/repo) — required to disambiguate when mirrored to global.")
        var issueRepo: String

        @Option(name: .long, help: "Agent identifier (e.g. codex-gpt-5.5-xhigh).")
        var agent: String

        @Option(name: .long, help: "Resolved version string from API (optional).")
        var versionResolved: String?

        @Option(name: .long, help: "Complexity tier: Simple / Plan / Spectra.")
        var complexity: Complexity

        @Option(name: .long, help: "Files changed count.")
        var scopeFiles: Int

        @Option(name: .long, help: "Lines changed count (additions + deletions).")
        var scopeLoc: Int

        @Option(
            name: .long,
            parsing: .upToNextOption,
            help: "Comma-separated or repeated --signals. See references/signal-vocabulary.md."
        )
        var signals: [String] = []

        @Option(name: .long, help: "Implement→verify cycles before pass (1 if first try).")
        var roundTrips: Int

        @Option(name: .long, help: "Blocking findings count from 6-AI verify.")
        var verifyBlocking: Int

        @Option(name: .long, help: "MEDIUM-severity follow-up count.")
        var verifyMedium: Int

        @Option(name: .long, help: "LOW/P3 follow-up count.")
        var verifyLow: Int

        @Option(name: .long, help: "Follow-up issues spawned.")
        var followups: Int

        @Option(name: .long, help: "Initial outcome (usually in_review at idd-verify time).")
        var outcome: Outcome = .inReview

        @Option(name: .long, help: "Caller identifier for audit (e.g. idd-verify-2.38.0).")
        var recordedBy: String

        @Flag(name: .long, help: "Skip mirroring to ~/.cache/idd-route/stats.jsonl.")
        var noGlobal: Bool = false

        mutating func run() async throws {
            // Flatten signals: support both --signals a,b,c and --signals a --signals b
            let flatSignals = signals
                .flatMap { $0.split(separator: ",") }
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }

            let decision = RoutingDecision(
                ts: Date(),
                issueNumber: issue,
                issueRepo: issueRepo,
                agent: agent,
                agentVersionResolved: versionResolved,
                complexity: complexity,
                scopeFiles: scopeFiles,
                scopeLOC: scopeLoc,
                scopeSignals: flatSignals,
                roundTrips: roundTrips,
                verifyBlocking: verifyBlocking,
                verifyMedium: verifyMedium,
                verifyLow: verifyLow,
                followupsSpawned: followups,
                outcome: outcome,
                outcomeTs: outcome == .inReview ? nil : Date(),
                recordedBy: recordedBy
            )

            let perRepoStore = JSONLStore(path: statsFile)
            try perRepoStore.append(decision)

            var globalMirror = false
            if !noGlobal {
                let globalPath = "~/.cache/idd-route/stats.jsonl"
                let globalStore = JSONLStore(path: globalPath)
                try globalStore.append(decision)
                globalMirror = true
            }

            let response: [String: Any] = [
                "recorded": true,
                "stats_file": perRepoStore.url.path,
                "global_mirror": globalMirror,
            ]
            try emitJSON(response)
        }
    }
}

// MARK: - JSON output helper

func emitJSON(_ object: [String: Any]) throws {
    let data = try JSONSerialization.data(
        withJSONObject: object,
        options: [.prettyPrinted, .sortedKeys]
    )
    if let s = String(data: data, encoding: .utf8) {
        print(s)
    }
}
