import Foundation

/// Parse signals out of an IDD verify-comment markdown body.
///
/// Verify comments follow a known structure (since v2.34+):
///   ## Verify Report — PR #PPP   (or  ## Verify: #NNN)
///   ### Engine
///   ### Aggregate / Findings table
///   | # | Severity | ...
///
/// We extract:
///   - blocking / medium / low counts (from Action column or Severity)
///   - agent identity (from PR head branch prefix or commit author)
///   - complexity (from earlier diagnosis comment in same issue, if available;
///     this parser receives just the verify body so falls back to "Simple")
public enum BackfillParser {

    public struct ParsedVerify {
        public let blocking: Int
        public let medium: Int
        public let low: Int
        public let followupsSpawned: Int  // count of "Follow-up" actions in findings table
    }

    /// Returns nil if the body doesn't look like an IDD verify comment.
    public static func parse(_ body: String) -> ParsedVerify? {
        // Heuristic: must contain "Verify" header
        guard body.contains("Verify Report") || body.contains("Verify:") || body.contains("Verify (via PR") else {
            return nil
        }

        // Count rows in findings tables. Findings rows look like:
        //   | 1 | P1 | ... | team:logic | Blocking |
        //   | 2 | MEDIUM | ... | team:regression | Follow-up |
        //
        // We scan all lines, extract the Severity (column 3) and Action (last column)
        // when present, and tally.

        var blocking = 0, medium = 0, low = 0, followups = 0
        let lines = body.split(separator: "\n")
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // Findings row: starts with | <int> | <severity>
            guard trimmed.hasPrefix("|") else { continue }
            // String.split(separator:) drops empty subsequences by default,
            // so "| 1 | P1 | ... |" → ["1", "P1", ...] (no leading/trailing empty).
            let cols = trimmed.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            // Need at least 2 columns: num, severity. cols[0] should be int (row number).
            guard cols.count >= 2, Int(cols[0]) != nil else { continue }

            let severity = cols[1].uppercased()
            if severity.contains("P1") || severity.hasPrefix("BLOCKING") {
                blocking += 1
            } else if severity.contains("P2") || severity == "MEDIUM" {
                medium += 1
            } else if severity.contains("P3") || severity == "LOW" {
                low += 1
            }

            // Action column (last col) — count "Follow-up"
            if let lastCol = cols.last, lastCol.lowercased().contains("follow-up") || lastCol.lowercased().contains("followup") {
                followups += 1
            }
        }

        return ParsedVerify(blocking: blocking, medium: medium, low: low, followupsSpawned: followups)
    }

    /// The agent of a round whose branch does not name codex. A branch name does
    /// not say which Claude model did the work, so no model is named.
    public static let unknownClaudeAgent = "claude"

    /// Infer agent from PR head branch name. Convention from PsychQuant:
    ///   codex/* → codex-xhigh
    ///   any other, or no branch → `unknownClaudeAgent`
    public static func inferAgent(branchName: String?) -> String {
        guard let branch = branchName else { return unknownClaudeAgent }
        if branch.hasPrefix("codex/") || branch.contains("codex-") {
            return "codex-xhigh"
        }
        return unknownClaudeAgent
    }
}
