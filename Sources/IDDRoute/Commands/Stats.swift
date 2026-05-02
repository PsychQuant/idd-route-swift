import ArgumentParser
import Foundation

extension IDDRoute {
    struct Stats: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "stats",
            abstract: "Print human-readable markdown summary of routing-stats."
        )

        @Option(name: .long, help: "Path to routing-stats.jsonl.")
        var statsFile: String

        @Option(name: .long, help: "Half-life in days for exponential decay weighting (default 30).")
        var decayHalfLifeDays: Int = 30

        mutating func run() async throws {
            let store = JSONLStore(path: statsFile)
            let result = try store.loadAll()
            let decisions = result.decisions

            print("# Routing Stats — \(store.url.path)")
            print("")
            print("**Total records**: \(decisions.count)")
            if !result.warnings.isEmpty {
                print("**Warnings**: \(result.warnings.count) line(s) failed to parse")
            }
            print("")

            if decisions.isEmpty {
                print("_No data yet._ Cold start — recommendations will use static heuristic.")
                return
            }

            // By agent
            print("## By agent (un-decayed)")
            print("")
            print("| Agent | N | Avg round trips | Avg blocking | Merge rate |")
            print("|-------|---|----------------|-------------|-----------|")

            let byAgent = Dictionary(grouping: decisions, by: \.agent)
            for (agent, group) in byAgent.sorted(by: { $0.key < $1.key }) {
                let n = group.count
                let avgRT = Double(group.map(\.roundTrips).reduce(0, +)) / Double(n)
                let avgBlocking = Double(group.map(\.verifyBlocking).reduce(0, +)) / Double(n)
                let merged = group.filter { $0.outcome == .merged }.count
                let mergeRate = Double(merged) / Double(n)
                print(String(
                    format: "| `%@` | %d | %.2f | %.2f | %.0f%% |",
                    agent, n, avgRT, avgBlocking, mergeRate * 100
                ))
            }

            // By (agent, complexity, scope_class)
            print("")
            print("## By (agent × complexity × scope) — for recommendation engine")
            print("")
            print("| Agent | Complexity | Scope | N | Avg RT | Avg blocking | Merge% |")
            print("|-------|-----------|-------|---|--------|-------------|--------|")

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
            for (b, group) in bucketed.sorted(by: { ($0.key.agent, $0.key.complexity.rawValue, $0.key.scope.rawValue) < ($1.key.agent, $1.key.complexity.rawValue, $1.key.scope.rawValue) }) {
                let n = group.count
                let avgRT = Double(group.map(\.roundTrips).reduce(0, +)) / Double(n)
                let avgBlocking = Double(group.map(\.verifyBlocking).reduce(0, +)) / Double(n)
                let merged = group.filter { $0.outcome == .merged }.count
                let mergeRate = Double(merged) / Double(n)
                print(String(
                    format: "| `%@` | %@ | %@ | %d | %.2f | %.2f | %.0f%% |",
                    b.agent, b.complexity.rawValue, b.scope.rawValue,
                    n, avgRT, avgBlocking, mergeRate * 100
                ))
            }

            print("")
            print("_Decay half-life: \(decayHalfLifeDays) days (used by recommend, not shown here)._")
        }
    }
}
