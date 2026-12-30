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
            // With a half-life of 0 every weight was `0.5 ^ infinity` = 0, so
            // the weighted averages divided 0 by 0 (NaN); a negative one made
            // old records weigh more than new ones.
            guard decayHalfLifeDays >= 1 else {
                throw ValidationError("--decay-half-life-days must be at least 1 (got \(decayHalfLifeDays)).")
            }
        }

        mutating func run() async throws {
            // Lines that could not be read are skipped without a word, as in
            // 0.3.0: callers such as `idd-diagnose` read stdout and stderr
            // together (`2>&1`) and parse it as JSON, and a closed stderr
            // must not stop the output (#1).
            let rec = try makeRecommendation().recommendation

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
        /// and the warnings about lines that could not be read (`run()` does
        /// not print them).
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
            // way and only the reasoning differs. Keep the per-repo run when
            // the repo has any record of a candidate, or when the global run
            // found no record in this bucket (a missing or empty mirror has
            // nothing to add); otherwise report the global run, which holds
            // records the repo does not (an empty per-repo file said "cold
            // start" next to a global mirror full of `in_review` records, #1).
            let repoHasCandidateRecords = perRepo.candidates.contains { $0.n > 0 }
            guard !repoHasCandidateRecords, global.nDataPoints > 0 else { return perRepo }
            return Recommendation(
                recommended: global.recommended,
                confidence: global.confidence,
                dataSource: .staticHeuristic,
                nDataPoints: global.nDataPoints,
                expected: nil,
                candidates: global.candidates,
                fallbackUsed: true,
                reasoning: global.reasoning + " (from global mirror)"
            )
        }
    }
}
