import Foundation

/// Output of `idd-route recommend`. Returned as JSON on stdout.
public struct Recommendation: Codable, Sendable {
    public let recommended: String
    public let confidence: Double
    public let dataSource: DataSource
    public let nDataPoints: Int
    public let expected: Expected?
    public let candidates: [AgentStats]
    public let fallbackUsed: Bool
    public let reasoning: String

    public enum DataSource: String, Codable, Sendable {
        case perRepo = "per_repo"
        case global = "global"
        case staticHeuristic = "static_heuristic"
    }

    public struct Expected: Codable, Sendable {
        public let roundTrips: Double
        public let blocking: Double
        public let mergeRate: Double

        enum CodingKeys: String, CodingKey {
            case roundTrips = "round_trips"
            case blocking
            case mergeRate = "merge_rate"
        }
    }

    enum CodingKeys: String, CodingKey {
        case recommended
        case confidence
        case dataSource = "data_source"
        case nDataPoints = "n_data_points"
        case expected
        case candidates
        case fallbackUsed = "fallback_used"
        case reasoning
    }
}

/// Per-candidate aggregate stats. Used inside `Recommendation.candidates`.
public struct AgentStats: Codable, Sendable {
    public let agent: String
    public let n: Int
    public let roundTrips: Double?
    public let blocking: Double?
    public let mergeRate: Double?
    public let score: Double?
    public let status: Status?

    public enum Status: String, Codable, Sendable {
        case insufficientData = "insufficient_data"
    }

    enum CodingKeys: String, CodingKey {
        case agent
        case n
        case roundTrips = "round_trips"
        case blocking
        case mergeRate = "merge_rate"
        case score
        case status
    }
}
