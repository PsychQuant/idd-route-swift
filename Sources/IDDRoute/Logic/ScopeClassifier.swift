import Foundation

/// Bucketize raw lines-of-code into a coarse class for recommendation
/// aggregation. Three classes balance bucket fill rate vs precision.
public enum ScopeClass: String, Codable, Sendable, CaseIterable {
    case small   // < 100 LOC
    case medium  // 100..<500
    case large   // >= 500
}

public enum ScopeClassifier {
    public static func classify(loc: Int) -> ScopeClass {
        if loc < 100 { return .small }
        if loc < 500 { return .medium }
        return .large
    }
}
