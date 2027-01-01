import Foundation

/// Estimates when a probe will reach its target from its recent rate of rise.
public enum Estimator {
    public static let window: TimeInterval = 20 * 60
    static let minimumSpan: TimeInterval = 5 * 60
    static let minimumSamples = 10
    /// Below this the food is stalled or resting, and any estimate would be noise.
    static let minimumRisePerHour = 2.0
    static let longestEstimate: TimeInterval = 16 * 3600

    /// The recent readings' least-squares slope in degrees per second, with the latest
    /// reading; nil when there are too few readings, over too short a time, to say.
    private static func fit(samples: [(t: Int, v: Int)], now: Int) -> (slope: Double, last: Int)? {
        let recent = samples.filter { Double(now - $0.t) <= window }
        guard recent.count >= minimumSamples, let first = recent.first, let last = recent.last,
              Double(last.t - first.t) >= minimumSpan else { return nil }
        let n = Double(recent.count)
        let meanT = recent.reduce(0.0) { $0 + Double($1.t) } / n
        let meanV = recent.reduce(0.0) { $0 + Double($1.v) } / n
        var num = 0.0, den = 0.0
        for s in recent {
            num += (Double(s.t) - meanT) * (Double(s.v) - meanV)
            den += (Double(s.t) - meanT) * (Double(s.t) - meanT)
        }
        guard den > 0 else { return nil }
        return (num / den, last.v)
    }

    /// How fast a reading is changing, in degrees per hour: positive while rising.
    /// nil when the recent readings are too few to say. It is the rate the finish
    /// time is worked out from, so the two agree.
    public static func ratePerHour(samples: [(t: Int, v: Int)], now: Int) -> Double? {
        fit(samples: samples, now: now).map { $0.slope * 3600 }
    }

    /// The Unix time at which `target` is reached, or nil when the recent
    /// readings do not support an estimate.
    public static func eta(samples: [(t: Int, v: Int)], target: Int, now: Int) -> Int? {
        guard let (slope, lastValue) = fit(samples: samples, now: now), lastValue < target else { return nil }
        guard slope * 3600 >= minimumRisePerHour else { return nil }

        let remaining = Double(target - lastValue) / slope
        guard remaining <= longestEstimate else { return nil }
        return now + Int(remaining.rounded())
    }
}
