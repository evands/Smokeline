import Foundation

public enum AlertKind: String, Codable, Sendable {
    case probeTarget, probeHeadsUp, probeLost
    case pitLow, pitHigh, pitRecovered, preheatSlow, preheated
    case fault, offline, online
    case cookStarted, cookEnded
    case timer
}

/// How hard an alert interrupts. Maps onto the notification interruption levels.
public enum AlertLevel: String, Codable, Sendable, Comparable {
    /// Delivered quietly.
    case passive
    /// An ordinary notification.
    case active
    /// Breaks through Focus and notification summaries.
    case timeSensitive
    /// Sounds even when the phone is muted. Needs Apple's Critical Alerts entitlement.
    case critical

    private var rank: Int {
        switch self {
        case .passive: return 0
        case .active: return 1
        case .timeSensitive: return 2
        case .critical: return 3
        }
    }

    public static func < (a: AlertLevel, b: AlertLevel) -> Bool { a.rank < b.rank }
}

public struct AlertEvent: Codable, Equatable, Sendable {
    public var kind: AlertKind
    public var level: AlertLevel
    public var title: String
    public var body: String
    /// Probe socket the alert is about, from 0.
    public var probe: Int?

    public init(kind: AlertKind, level: AlertLevel, title: String, body: String, probe: Int? = nil) {
        self.kind = kind
        self.level = level
        self.title = title
        self.body = body
        self.probe = probe
    }

    /// Alerts that say a standing problem is over clear the Live Activity's headline.
    public var clearsHeadline: Bool {
        kind == .pitRecovered || kind == .online
    }
}

/// What the engine remembers between readings. All times are Unix seconds.
public struct AlertEngineState: Codable, Equatable, Sendable {
    public enum PitProblem: String, Codable, Sendable { case low, high }

    var wasOn: Bool?
    var lastSeen: Int?
    var offlineAlerted = false
    var activeFaults: [GrillFault] = []

    var setTemp: Int?
    var setSince: Int?
    public internal(set) var reachedSetpoint = false
    var preheatedAnnounced = false
    var preheatSlowAlerted = false
    var lowSince: Int?
    var highSince: Int?
    public internal(set) var pitProblem: PitProblem?

    /// Probe socket → the target it has already alerted for.
    var targetFired: [Int: Int] = [:]
    var headsUpFired: [Int: Int] = [:]
    var probeMissingSince: [Int: Int] = [:]
    var probeLostAlerted: Set<Int> = []
    /// Sockets that have given a reading during this cook.
    var probeSeen: Set<Int> = []

    public init() {}

    public var offline: Bool { offlineAlerted }
    public var faults: [GrillFault] { activeFaults }
}

/// Decides which alerts a new reading calls for.
///
/// Each condition alerts once when it begins and is re-armed when it ends, so
/// a reading repeated every few seconds does not repeat the alert.
public enum AlertEngine {
    /// The pit counts as "at the setpoint" inside this band.
    static let reachedBelow = 10
    static let reachedAbove = 15
    /// A probe that has alerted re-arms once it reads this far under its target.
    static let rearmDrop = 15
    static let probeLostSeconds = 90

    /// - Parameter status: the new reading, or nil when the grill did not answer.
    public static func evaluate(state s: inout AlertEngineState, status: GrillStatus?, config: CookConfig,
                                now: Int) -> [AlertEvent] {
        let alerts = config.alerts
        let faultLevel: AlertLevel = alerts.criticalForFaults ? .critical : .timeSensitive
        var events: [AlertEvent] = []

        guard let status else {
            if s.wasOn == true, !s.offlineAlerted, let seen = s.lastSeen,
               now - seen >= alerts.offlineMinutes * 60 {
                s.offlineAlerted = true
                events.append(AlertEvent(
                    kind: .offline, level: faultLevel, title: "Grill is not responding",
                    body: "No reading for \(alerts.offlineMinutes) minutes. Alerts are paused until it answers again."))
            }
            return events
        }

        if s.offlineAlerted {
            s.offlineAlerted = false
            events.append(AlertEvent(kind: .online, level: .active, title: "Grill is back online",
                                     body: "Readings and alerts have resumed."))
        }
        s.lastSeen = now

        // Faults are worth an alert whether or not a cook is running.
        let newFaults = status.faults.filter { !s.activeFaults.contains($0) }
        s.activeFaults = status.faults
        for fault in newFaults {
            events.append(AlertEvent(kind: .fault, level: faultLevel, title: fault.title,
                                     body: "The grill reports: \(fault.title.lowercased()). Check it now."))
        }

        if let wasOn = s.wasOn, wasOn != status.isOn {
            resetCook(&s)
            events.append(status.isOn
                ? AlertEvent(kind: .cookStarted, level: .passive, title: "Grill is on",
                             body: status.setTemp.map { "Heating to \($0)°." } ?? "Heating up.")
                : AlertEvent(kind: .cookEnded, level: .active, title: "Grill is off",
                             body: "The grill was switched off and is cooling down."))
        }
        s.wasOn = status.isOn
        guard status.isOn else { return events }

        events += pitEvents(&s, status: status, alerts: alerts, level: faultLevel, now: now)
        events += probeEvents(&s, status: status, config: config, now: now)
        return events
    }

    private static func resetCook(_ s: inout AlertEngineState) {
        s.setTemp = nil
        s.setSince = nil
        s.reachedSetpoint = false
        s.preheatedAnnounced = false
        s.preheatSlowAlerted = false
        s.lowSince = nil
        s.highSince = nil
        s.pitProblem = nil
        s.targetFired = [:]
        s.headsUpFired = [:]
        s.probeMissingSince = [:]
        s.probeLostAlerted = []
        s.probeSeen = []
    }

    private static func pitEvents(_ s: inout AlertEngineState, status: GrillStatus, alerts: AlertSettings,
                                  level: AlertLevel, now: Int) -> [AlertEvent] {
        guard let pit = status.pitTemp, let set = status.setTemp else { return [] }
        var events: [AlertEvent] = []

        if s.setTemp != set {
            // A new setpoint starts a new approach; the old band no longer applies.
            s.setTemp = set
            s.setSince = now
            s.reachedSetpoint = false
            s.preheatSlowAlerted = false
            s.lowSince = nil
            s.highSince = nil
            s.pitProblem = nil
        }

        if !s.reachedSetpoint {
            if pit >= set - reachedBelow, pit <= set + reachedAbove {
                s.reachedSetpoint = true
                if alerts.notifyPreheated, !s.preheatedAnnounced {
                    events.append(AlertEvent(kind: .preheated, level: .active, title: "Pit is up to temperature",
                                             body: "\(pit)°, set to \(set)°."))
                }
                s.preheatedAnnounced = true
            } else if pit < set - alerts.pitLowMargin, !s.preheatSlowAlerted, let since = s.setSince,
                      now - since >= alerts.preheatLimitMinutes * 60 {
                s.preheatSlowAlerted = true
                events.append(AlertEvent(
                    kind: .preheatSlow, level: level, title: "Pit is not heating",
                    body: "Still \(pit)° after \(alerts.preheatLimitMinutes) minutes, set to \(set)°. Check the fire and the pellets."))
            }
            return events
        }

        let low = pit < set - alerts.pitLowMargin
        let high = pit > set + alerts.pitHighMargin
        s.lowSince = low ? (s.lowSince ?? now) : nil
        s.highSince = high ? (s.highSince ?? now) : nil

        // A hot pit can be a grease fire, so it gets half the patience of a cool one.
        if low, s.pitProblem != .low, let since = s.lowSince, now - since >= alerts.pitGraceMinutes * 60 {
            s.pitProblem = .low
            events.append(AlertEvent(
                kind: .pitLow, level: level, title: "Pit temperature is dropping",
                body: "\(pit)°, set to \(set)°. The fire may be out or the hopper empty."))
        } else if high, s.pitProblem != .high, let since = s.highSince,
                  now - since >= max(alerts.pitGraceMinutes * 30, 120) {
            s.pitProblem = .high
            events.append(AlertEvent(
                kind: .pitHigh, level: level, title: "Pit is running hot",
                body: "\(pit)°, set to \(set)°. Check for a flare-up."))
        } else if !low, !high, s.pitProblem != nil {
            s.pitProblem = nil
            events.append(AlertEvent(kind: .pitRecovered, level: .active, title: "Pit is back in range",
                                     body: "\(pit)°, set to \(set)°."))
        }
        return events
    }

    private static func probeEvents(_ s: inout AlertEngineState, status: GrillStatus, config: CookConfig,
                                    now: Int) -> [AlertEvent] {
        var events: [AlertEvent] = []
        let targetLevel: AlertLevel = config.alerts.criticalForTargets ? .critical : .timeSensitive

        for (i, probe) in config.probes.enumerated() where i < status.probes.count {
            guard probe.enabled, probe.role == .food, let target = probe.target else {
                s.targetFired[i] = nil
                s.headsUpFired[i] = nil
                s.probeMissingSince[i] = nil
                s.probeLostAlerted.remove(i)
                continue
            }
            let name = probe.name(index: i)

            guard let temp = status.probes[i] else {
                // Only a probe that was reading earlier in this cook can be "lost".
                guard s.probeSeen.contains(i), !s.probeLostAlerted.contains(i) else { continue }
                let since = s.probeMissingSince[i] ?? now
                s.probeMissingSince[i] = since
                if now - since >= probeLostSeconds {
                    s.probeLostAlerted.insert(i)
                    events.append(AlertEvent(
                        kind: .probeLost, level: .timeSensitive, title: "\(name): probe disconnected",
                        body: "No reading from the probe, so its \(target)° alert cannot fire.", probe: i))
                }
                continue
            }
            s.probeSeen.insert(i)
            s.probeMissingSince[i] = nil
            s.probeLostAlerted.remove(i)

            if s.targetFired[i] == target {
                if temp <= target - rearmDrop {
                    s.targetFired[i] = nil
                    s.headsUpFired[i] = nil
                }
            } else if temp >= target {
                s.targetFired[i] = target
                s.headsUpFired[i] = target
                events.append(AlertEvent(kind: .probeTarget, level: targetLevel, title: "\(name): target reached",
                                         body: "\(temp)°, target \(target)°.", probe: i))
            } else if config.alerts.headsUpMargin > 0, s.headsUpFired[i] != target,
                      temp >= target - config.alerts.headsUpMargin {
                s.headsUpFired[i] = target
                events.append(AlertEvent(kind: .probeHeadsUp, level: .timeSensitive,
                                         title: "\(name): \(target - temp)° to go",
                                         body: "\(temp)°, target \(target)°.", probe: i))
            }
        }
        return events
    }
}
