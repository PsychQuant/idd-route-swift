import ArgumentParser
import Foundation

extension IDDRoute {
    struct Recommend: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "recommend",
            abstract: "Recommend an agent for a new IDD issue based on observed track record."
        )

        @Option(name: .long, help: "Path to per-repo routing-stats.jsonl.")
        var statsFile: String

        @Option(name: .long, help: "Issue's diagnosed complexity tier.")
        var complexity: Complexity

        @Option(name: .long, help: "Estimated lines of code the implementation will touch.")
        var scopeLocEstimate: Int

        @Option(
            name: .long,
            parsing: .upToNextOption,
            help: "Comma-separated or repeated --signals. See references/signal-vocabulary.md."
        )
        var signals: [String] = []

        @Option(
            name: .long,
            parsing: .upToNextOption,
            help: "Comma-separated or repeated agent candidates. Order matters for ties."
        )
        var candidates: [String]

        @Option(name: .long, help: "Half-life in days for exponential decay.")
        var decayHalfLifeDays: Int = 30

        @Option(name: .long, help: "Minimum data points per candidate before data-driven scoring is used.")
        var minDataPoints: Int = 5

        @Flag(name: .long, help: "Use exact agent versions (default: roll up minor versions to family).")
        var strictVersion: Bool = false

        @Option(
            name: .long,
            help: "Optional global mirror path. If per-repo stats has fewer than min-data-points matches, falls back to this file."
        )
        var globalStatsFile: String? = nil

        mutating func run() async throws {
            // Flatten comma-separated args
            let flatSignals = signals
                .flatMap { $0.split(separator: ",") }
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            let flatCandidates = candidates
                .flatMap { $0.split(separator: ",") }
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }

            let engine = RecommendationEngine(
                decayHalfLifeDays: decayHalfLifeDays,
                minDataPoints: minDataPoints,
                strictVersion: strictVersion
            )

            // Try per-repo first
            let perRepoStore = JSONLStore(path: statsFile)
            let perRepoLoad = try perRepoStore.loadAll()
            var rec = engine.recommend(
                candidates: flatCandidates,
                complexity: complexity,
                scopeLOCEstimate: scopeLocEstimate,
                signals: flatSignals,
                decisions: perRepoLoad.decisions
            )

            // If fallback used and global mirror available → retry against global
            if rec.fallbackUsed, let globalPath = globalStatsFile {
                let globalStore = JSONLStore(path: globalPath)
                let globalLoad = try globalStore.loadAll()
                let globalRec = engine.recommend(
                    candidates: flatCandidates,
                    complexity: complexity,
                    scopeLOCEstimate: scopeLocEstimate,
                    signals: flatSignals,
                    decisions: globalLoad.decisions
                )
                if !globalRec.fallbackUsed {
                    // Mark data source as global, keep result
                    rec = Recommendation(
                        recommended: globalRec.recommended,
                        confidence: globalRec.confidence,
                        dataSource: .global,
                        nDataPoints: globalRec.nDataPoints,
                        expected: globalRec.expected,
                        candidates: globalRec.candidates,
                        fallbackUsed: false,
                        reasoning: globalRec.reasoning + " (sourced from global mirror)"
                    )
                }
            }

            let data = try RoutingDecision.jsonEncoder.encode(rec)
            // Pretty-print for human readability
            if let parsed = try? JSONSerialization.jsonObject(with: data),
               let pretty = try? JSONSerialization.data(withJSONObject: parsed, options: [.prettyPrinted, .sortedKeys]),
               let s = String(data: pretty, encoding: .utf8) {
                print(s)
            } else {
                print(String(data: data, encoding: .utf8)!)
            }

            // Exit code 3 for fallback (signals to caller "low-confidence recommendation")
            if rec.fallbackUsed {
                throw ExitCode(3)
            }
        }
    }
}
