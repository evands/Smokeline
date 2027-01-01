import Foundation

/// Estimates when a probe will reach its target from its recent rate of rise.
public enum Estimator {
    public static let window: TimeInterval = 20 * 60
    static let minimumSpan: TimeInterval = 5 * 60
    static let minimumSamples = 10
    /// Below this the food is stalled or resting, and any estimate would be noise.
    static let minimumRisePerHour = 2.0
    static let longestEstimate: TimeInterval = 16 * 3600

    /// The Unix time at which `target` is reached, or nil when the recent
    /// readings do not support an estimate.
    public static func eta(samples: [(t: Int, v: Int)], target: Int, now: Int) -> Int? {
        let recent = samples.filter { Double(now - $0.t) <= window }
        guard recent.count >= minimumSamples, let first = recent.first, let last = recent.last,
              Double(last.t - first.t) >= minimumSpan, last.v < target else { return nil }

        // Least-squares slope, degrees per second.
        let n = Double(recent.count)
        let meanT = recent.reduce(0.0) { $0 + Double($1.t) } / n
        let meanV = recent.reduce(0.0) { $0 + Double($1.v) } / n
        var num = 0.0, den = 0.0
        for s in recent {
            num += (Double(s.t) - meanT) * (Double(s.v) - meanV)
            den += (Double(s.t) - meanT) * (Double(s.t) - meanT)
        }
        guard den > 0 else { return nil }
        let slope = num / den
        guard slope * 3600 >= minimumRisePerHour else { return nil }

        let remaining = Double(target - last.v) / slope
        guard remaining <= longestEstimate else { return nil }
        return now + Int(remaining.rounded())
    }
}
