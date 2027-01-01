import Foundation

/// A timer the user has saved to use again, such as "Mop" every 45 minutes.
public struct TimerPreset: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var minutes: Int
    /// Starts over each time it goes off, until stopped or the cook ends.
    public var repeats: Bool
    /// Starts by itself whenever the grill is turned on.
    public var startsWithCook: Bool

    public init(id: String = UUID().uuidString, name: String, minutes: Int, repeats: Bool,
                startsWithCook: Bool = false) {
        self.id = id
        self.name = name
        self.minutes = minutes
        self.repeats = repeats
        self.startsWithCook = startsWithCook
    }

    public static let minutesRange = 1...(24 * 60)

    /// The same preset with a usable name and length.
    public func normalized() -> TimerPreset {
        var copy = self
        copy.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        if copy.name.isEmpty { copy.name = "Timer" }
        copy.minutes = min(max(minutes, TimerPreset.minutesRange.lowerBound), TimerPreset.minutesRange.upperBound)
        return copy
    }
}

/// A timer that is counting down.
public struct RunningTimer: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// The saved timer this was started from, if any.
    public var presetID: String?
    public var name: String
    public var minutes: Int
    public var repeats: Bool
    /// When it next goes off, Unix seconds.
    public var due: Int
    /// How many times it has gone off.
    public var fired: Int

    public init(id: String = UUID().uuidString, presetID: String? = nil, name: String, minutes: Int,
                repeats: Bool, due: Int, fired: Int = 0) {
        self.id = id
        self.presetID = presetID
        self.name = name
        self.minutes = minutes
        self.repeats = repeats
        self.due = due
        self.fired = fired
    }

    public init(preset: TimerPreset, now: Int) {
        self.init(presetID: preset.id, name: preset.name, minutes: preset.minutes, repeats: preset.repeats,
                  due: now + preset.minutes * 60)
    }
}

/// What the app sends to start a timer: a saved one by id, or a one-off.
public struct TimerStart: Codable, Sendable {
    public var presetID: String?
    public var name: String?
    public var minutes: Int?
    public var repeats: Bool?

    public init(presetID: String) {
        self.presetID = presetID
    }

    public init(name: String, minutes: Int, repeats: Bool) {
        self.name = name
        self.minutes = minutes
        self.repeats = repeats
    }
}

public enum TimerEngine {
    /// "45 min", "1 h", "1 h 30 min".
    public static func durationText(minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m) min" }
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    /// Moves the timers forward to `now` and returns an alert for each that went off.
    ///
    /// A one-off timer is removed when it goes off. A repeating one is set to
    /// its next time; if several of its times have passed, as after the relay
    /// was stopped for a while, it alerts once, not once per missed time.
    public static func advance(_ timers: inout [RunningTimer], now: Int) -> [AlertEvent] {
        var events: [AlertEvent] = []
        var kept: [RunningTimer] = []
        for var timer in timers {
            guard timer.due <= now else {
                kept.append(timer)
                continue
            }
            let length = durationText(minutes: timer.minutes)
            if timer.repeats {
                let interval = max(timer.minutes, 1) * 60
                timer.due += ((now - timer.due) / interval + 1) * interval
                timer.fired += 1
                kept.append(timer)
                events.append(AlertEvent(kind: .timer, level: .timeSensitive, title: timer.name,
                                         body: "\(length) are up. Next one in \(length)."))
            } else {
                events.append(AlertEvent(kind: .timer, level: .timeSensitive, title: timer.name,
                                         body: "The \(length) timer is done."))
            }
        }
        timers = kept
        return events
    }

    /// Starts the saved timers marked to run with each cook, unless already running.
    public static func startCookTimers(presets: [TimerPreset], timers: inout [RunningTimer], now: Int) {
        for preset in presets where preset.startsWithCook {
            if !timers.contains(where: { $0.presetID == preset.id }) {
                timers.append(RunningTimer(preset: preset, now: now))
            }
        }
    }

    /// The timer that goes off soonest.
    public static func next(_ timers: [RunningTimer]) -> RunningTimer? {
        timers.min { $0.due < $1.due }
    }
}
