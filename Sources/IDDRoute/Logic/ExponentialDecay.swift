import Foundation

/// `weight = 0.5 ^ (age_days / half_life_days)`. Recent decisions weight 1.0,
/// at the half-life mark weight is 0.5, etc.
public enum ExponentialDecay {
    public static func weight(for ts: Date, now: Date = Date(), halfLifeDays: Int) -> Double {
        // A record dated in the future counts as new (weight 1), not as more
        // than new: without the floor, a record decades ahead made the weight
        // infinite and `inf / inf` a NaN confidence (#1).
        let ageDays = max(0, now.timeIntervalSince(ts) / 86_400.0)
        // `recommend` rejects a half-life below 1 day; the floor here keeps a
        // library caller from getting `0 / 0` = NaN weights.
        let halfLife = Double(max(halfLifeDays, 1))
        return pow(0.5, ageDays / halfLife)
    }
}
