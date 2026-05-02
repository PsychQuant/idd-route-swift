import Foundation

/// One row of `routing-stats.jsonl`. Append-only audit record of a single
/// IDD verify outcome.
///
/// Schema is locked at v0.1.0; new fields can be added as Optional but
/// removing or renaming fields is a breaking change for the JSONL store.
public struct RoutingDecision: Codable, Sendable, Equatable {
    public let ts: Date
    public let issueNumber: Int
    public let issueRepo: String
    public let agent: String
    public let agentVersionResolved: String?
    public let complexity: Complexity
    public let scopeFiles: Int
    public let scopeLOC: Int
    public let scopeSignals: [String]
    public let roundTrips: Int
    public let verifyBlocking: Int
    public let verifyMedium: Int
    public let verifyLow: Int
    public let followupsSpawned: Int
    public let outcome: Outcome
    public let outcomeTs: Date?
    public let recordedBy: String

    enum CodingKeys: String, CodingKey {
        case ts
        case issueNumber = "issue_number"
        case issueRepo = "issue_repo"
        case agent
        case agentVersionResolved = "agent_version_resolved"
        case complexity
        case scopeFiles = "scope_files"
        case scopeLOC = "scope_loc"
        case scopeSignals = "scope_signals"
        case roundTrips = "round_trips"
        case verifyBlocking = "verify_blocking"
        case verifyMedium = "verify_medium"
        case verifyLow = "verify_low"
        case followupsSpawned = "followups_spawned"
        case outcome
        case outcomeTs = "outcome_ts"
        case recordedBy = "recorded_by"
    }

    public init(
        ts: Date,
        issueNumber: Int,
        issueRepo: String,
        agent: String,
        agentVersionResolved: String? = nil,
        complexity: Complexity,
        scopeFiles: Int,
        scopeLOC: Int,
        scopeSignals: [String],
        roundTrips: Int,
        verifyBlocking: Int,
        verifyMedium: Int,
        verifyLow: Int,
        followupsSpawned: Int,
        outcome: Outcome,
        outcomeTs: Date? = nil,
        recordedBy: String
    ) {
        self.ts = ts
        self.issueNumber = issueNumber
        self.issueRepo = issueRepo
        self.agent = agent
        self.agentVersionResolved = agentVersionResolved
        self.complexity = complexity
        self.scopeFiles = scopeFiles
        self.scopeLOC = scopeLOC
        self.scopeSignals = scopeSignals
        self.roundTrips = roundTrips
        self.verifyBlocking = verifyBlocking
        self.verifyMedium = verifyMedium
        self.verifyLow = verifyLow
        self.followupsSpawned = followupsSpawned
        self.outcome = outcome
        self.outcomeTs = outcomeTs
        self.recordedBy = recordedBy
    }
}

extension RoutingDecision {
    /// JSONEncoder configured for the canonical jsonl line format.
    /// - ISO8601 dates with fractional seconds (matches what JSONLStore reads back)
    /// - sortedKeys for deterministic output (test snapshot stability)
    public static var jsonEncoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    public static var jsonDecoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
