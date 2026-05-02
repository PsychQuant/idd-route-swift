import ArgumentParser
import Foundation

extension IDDRoute {
    struct Summarize: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "summarize",
            abstract: "Print machine-readable JSON aggregates by (agent, complexity, scope_class)."
        )

        @Option(name: .long, help: "Path to routing-stats.jsonl.")
        var statsFile: String

        @Option(name: .long, help: "Half-life in days for exponential decay.")
        var decayHalfLifeDays: Int = 30

        mutating func run() async throws {
            let store = JSONLStore(path: statsFile)
            let result = try store.loadAll()
            let decisions = result.decisions
            let now = Date()

            struct Bucket: Hashable {
                let agent: String
                let complexity: Complexity
                let scope: ScopeClass
            }
            let bucketed = Dictionary(grouping: decisions) { d in
                Bucket(
                    agent: d.agent,
                    complexity: d.complexity,
                    scope: ScopeClassifier.classify(loc: d.scopeLOC)
                )
            }

            var aggregates: [[String: Any]] = []
            for (b, group) in bucketed {
                let weights = group.map { d -> Double in
                    let ageDays = now.timeIntervalSince(d.ts) / 86_400.0
                    return pow(0.5, ageDays / Double(decayHalfLifeDays))
                }
                let totalWeight = weights.reduce(0, +)
                let avgRT = zip(weights, group).map { $0 * Double($1.roundTrips) }.reduce(0, +) / totalWeight
                let avgBlocking = zip(weights, group).map { $0 * Double($1.verifyBlocking) }.reduce(0, +) / totalWeight
                let mergeRate = zip(weights, group)
                    .filter { $1.outcome == .merged }
                    .map { $0.0 }
                    .reduce(0, +) / totalWeight

                aggregates.append([
                    "agent": b.agent,
                    "complexity": b.complexity.rawValue,
                    "scope_class": b.scope.rawValue,
                    "n": group.count,
                    "weighted_n": totalWeight,
                    "avg_round_trips": avgRT,
                    "avg_blocking": avgBlocking,
                    "merge_rate": mergeRate,
                ])
            }

            let response: [String: Any] = [
                "stats_file": store.url.path,
                "total_records": decisions.count,
                "warning_count": result.warnings.count,
                "decay_half_life_days": decayHalfLifeDays,
                "aggregates": aggregates,
            ]
            try emitJSON(response)
        }
    }
}
