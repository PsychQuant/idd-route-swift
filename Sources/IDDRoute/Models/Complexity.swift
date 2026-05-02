import Foundation
import ArgumentParser

/// IDD complexity tier from `idd-diagnose` Step 3.5.
///
/// Matches the 3-tier routing introduced in `issue-driven-dev` v2.36.0:
/// Simple = mechanical fix, Plan = decision-heavy with EnterPlanMode gate,
/// Spectra = public API / spec contract.
public enum Complexity: String, Codable, CaseIterable, Sendable, ExpressibleByArgument {
    case simple = "Simple"
    case plan = "Plan"
    case spectra = "Spectra"
}

/// Final IDD outcome for a routing decision. `inReview` is the initial
/// state recorded at idd-verify time; `merged` / `abandoned` / `reverted`
/// are appended by idd-close as separate records (jsonl is append-only).
public enum Outcome: String, Codable, CaseIterable, Sendable, ExpressibleByArgument {
    case inReview = "in_review"
    case merged = "merged"
    case abandoned = "abandoned"
    case reverted = "reverted"
}
