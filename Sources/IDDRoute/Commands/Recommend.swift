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

        @Option(name: .long, help: "Half-life in days for exponential decay (at least 1).")
        var decayHalfLifeDays: Int = 30

        @Option(
            name: .long,
            help: "Minimum finalized outcomes (merged / abandoned / reverted) per candidate before data-driven scoring is used. in_review records do not count."
        )
        var minDataPoints: Int = 5

        @Flag(name: .long, help: "Use exact agent versions (default: roll up minor versions to family).")
        var strictVersion: Bool = false

        @Option(
            name: .long,
            help: "Optional global mirror path. When the per-repo stats give no data-driven recommendation (the static heuristic is used: too few finalized outcomes, or no merged outcome), the same request is tried against this file."
        )
        var globalStatsFile: String? = nil

        func validate() throws {
            // A half-life of 0 made every weight `0.5 ^ (0 / 0)` = NaN, and a
            // negative one made old records weigh more than new ones.
            guard decayHalfLifeDays >= 1 else {
                throw ValidationError("--decay-half-life-days must be at least 1 (got \(decayHalfLifeDays)).")
            }
        }

        mutating func run() async throws {
            let (rec, warnings) = try makeRecommendation()
            for warning in warnings {
                FileHandle.standardError.write(Data("warning: \(warning)\n".utf8))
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

        /// Reads the stats files and runs the engine: per-repo first, then the
        /// global mirror when the per-repo run fell back. Returns the result
        /// and the warnings about lines that could not be read.
        func makeRecommendation() throws -> (recommendation: Recommendation, warnings: [String]) {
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
            let perRepoRec = engine.recommend(
                candidates: flatCandidates,
                complexity: complexity,
                scopeLOCEstimate: scopeLocEstimate,
                signals: flatSignals,
                decisions: perRepoLoad.decisions
            )

            var warnings = perRepoLoad.warnings.map { "\(perRepoStore.url.path): \($0)" }

            // If fallback used and global mirror available → retry against global
            guard perRepoRec.fallbackUsed, let globalPath = globalStatsFile else {
                return (perRepoRec, warnings)
            }
            let globalStore = JSONLStore(path: globalPath)
            let globalLoad = try globalStore.loadAll()
            let globalRec = engine.recommend(
                candidates: flatCandidates,
                complexity: complexity,
                scopeLOCEstimate: scopeLocEstimate,
                signals: flatSignals,
                decisions: globalLoad.decisions
            )
            warnings += globalLoad.warnings.map { "\(globalStore.url.path): \($0)" }
            return (Self.combine(perRepo: perRepoRec, global: globalRec), warnings)
        }

        /// The per-repo result, or the global one when the per-repo run fell
        /// back to the static heuristic.
        static func combine(perRepo: Recommendation, global: Recommendation) -> Recommendation {
            guard perRepo.fallbackUsed else { return perRepo }
            if !global.fallbackUsed {
                // Mark data source as global, keep result
                return Recommendation(
                    recommended: global.recommended,
                    confidence: global.confidence,
                    dataSource: .global,
                    nDataPoints: global.nDataPoints,
                    expected: global.expected,
                    candidates: global.candidates,
                    fallbackUsed: false,
                    reasoning: global.reasoning + " (sourced from global mirror)"
                )
            }
            // Both fell back, so the pick is the same static heuristic either
            // way. Report the run that saw more records: throwing the global
            // run away showed a per-repo "cold start, n: 0" even when the
            // global mirror held records, only none of them finalized (#1).
            guard global.nDataPoints > perRepo.nDataPoints else { return perRepo }
            return Recommendation(
                recommended: global.recommended,
                confidence: global.confidence,
                dataSource: .staticHeuristic,
                nDataPoints: global.nDataPoints,
                expected: nil,
                candidates: global.candidates,
                fallbackUsed: true,
                reasoning: global.reasoning + " (records from global mirror)"
            )
        }
    }
}
