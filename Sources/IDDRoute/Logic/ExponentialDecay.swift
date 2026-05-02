import Foundation

/// `weight = 0.5 ^ (age_days / half_life_days)`. Recent decisions weight 1.0,
/// at the half-life mark weight is 0.5, etc.
public enum ExponentialDecay {
    public static func weight(for ts: Date, now: Date = Date(), halfLifeDays: Int) -> Double {
        let ageDays = now.timeIntervalSince(ts) / 86_400.0
        return pow(0.5, ageDays / Double(halfLifeDays))
    }
}
