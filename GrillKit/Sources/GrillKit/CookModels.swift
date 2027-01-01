import Foundation

// Types the relay and the app share: what the cook is set up to watch, and the
// JSON the two exchange.

public enum ProbeRole: String, Codable, Sendable, CaseIterable {
    /// In food; can have a target.
    case food
    /// Measures the air at the grate; shown, never alerted on.
    case ambient
}

public struct ProbeConfig: Codable, Equatable, Sendable {
    public var label: String
    public var role: ProbeRole
    /// Target in °F, for a food probe.
    public var target: Int?
    /// Off for a probe that is plugged in but not in use: it is left out of
    /// the Live Activity and the chart, and it never alerts.
    public var enabled: Bool

    public init(label: String = "", role: ProbeRole = .food, target: Int? = nil, enabled: Bool = true) {
        self.label = label
        self.role = role
        self.target = target
        self.enabled = enabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        role = try c.decodeIfPresent(ProbeRole.self, forKey: .role) ?? .food
        target = try c.decodeIfPresent(Int.self, forKey: .target)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    public func name(index: Int) -> String {
        label.isEmpty ? "Probe \(index + 1)" : label
    }
}

public struct AlertSettings: Codable, Equatable, Sendable {
    /// Warn this many degrees before a probe reaches its target. 0 turns the warning off.
    public var headsUpMargin = 5
    /// Pit this far under the setpoint, for `pitGraceMinutes`, is a problem.
    public var pitLowMargin = 25
    public var pitHighMargin = 50
    public var pitGraceMinutes = 10
    /// A pit that has not come up to the setpoint after this long is a problem.
    public var preheatLimitMinutes = 45
    /// No answer from the grill for this long during a cook is a problem.
    public var offlineMinutes = 5
    public var notifyPreheated = true
    /// Send grill faults and pit-temperature problems as Critical Alerts.
    public var criticalForFaults = false
    /// Send "probe reached target" as a Critical Alert.
    public var criticalForTargets = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AlertSettings()
        headsUpMargin = try c.decodeIfPresent(Int.self, forKey: .headsUpMargin) ?? d.headsUpMargin
        pitLowMargin = try c.decodeIfPresent(Int.self, forKey: .pitLowMargin) ?? d.pitLowMargin
        pitHighMargin = try c.decodeIfPresent(Int.self, forKey: .pitHighMargin) ?? d.pitHighMargin
        pitGraceMinutes = try c.decodeIfPresent(Int.self, forKey: .pitGraceMinutes) ?? d.pitGraceMinutes
        preheatLimitMinutes = try c.decodeIfPresent(Int.self, forKey: .preheatLimitMinutes) ?? d.preheatLimitMinutes
        offlineMinutes = try c.decodeIfPresent(Int.self, forKey: .offlineMinutes) ?? d.offlineMinutes
        notifyPreheated = try c.decodeIfPresent(Bool.self, forKey: .notifyPreheated) ?? d.notifyPreheated
        criticalForFaults = try c.decodeIfPresent(Bool.self, forKey: .criticalForFaults) ?? d.criticalForFaults
        criticalForTargets = try c.decodeIfPresent(Bool.self, forKey: .criticalForTargets) ?? d.criticalForTargets
    }
}

public struct CookConfig: Codable, Equatable, Sendable {
    /// One entry per probe socket.
    public var probes: [ProbeConfig]
    public var alerts: AlertSettings

    public init(probes: [ProbeConfig] = Array(repeating: ProbeConfig(), count: GrillStatus.probeCount),
                alerts: AlertSettings = AlertSettings()) {
        self.probes = probes
        self.alerts = alerts
    }

    /// The same settings with exactly one entry per probe socket.
    public func normalized() -> CookConfig {
        var copy = self
        copy.probes = Array((probes + Array(repeating: ProbeConfig(), count: GrillStatus.probeCount))
            .prefix(GrillStatus.probeCount))
        return copy
    }
}

public enum CookPhase: String, Codable, Sendable {
    /// Coming up (or down) to the setpoint.
    case heating
    /// At the setpoint.
    case holding
    /// The grill reports a fault, or the pit is outside its band.
    case fault
    /// The relay cannot reach the grill.
    case offline
    /// The grill is off.
    case ended
}

/// The fixed part of a cook's Live Activity. The app's `ActivityAttributes`
/// type wraps this, and the relay sends it when it starts an activity by push.
public struct CookAttributes: Codable, Hashable, Sendable {
    public var grillName: String
    /// When the grill was turned on, Unix seconds.
    public var startedAt: Int
    public var celsius: Bool

    public init(grillName: String, startedAt: Int, celsius: Bool) {
        self.grillName = grillName
        self.startedAt = startedAt
        self.celsius = celsius
    }
}

/// What the Live Activity shows. The relay sends this as the push's
/// `content-state`, so every field is a plain JSON value: no `Date`, whose
/// default coding ActivityKit would read as seconds since 2001.
public struct CookContentState: Codable, Hashable, Sendable {
    public struct Probe: Codable, Hashable, Sendable, Identifiable {
        /// Socket number, from 0.
        public var id: Int
        public var label: String
        public var temp: Int
        public var target: Int?
        /// Temperature when the target was set, for the progress bar.
        public var from: Int?
        /// Estimated time of reaching the target, Unix seconds.
        public var eta: Int?
        public var ambient: Bool

        public init(id: Int, label: String, temp: Int, target: Int? = nil, from: Int? = nil,
                    eta: Int? = nil, ambient: Bool = false) {
            self.id = id
            self.label = label
            self.temp = temp
            self.target = target
            self.from = from
            self.eta = eta
            self.ambient = ambient
        }

        /// 0…1 toward the target, or nil without a target.
        public var progress: Double? {
            guard let target else { return nil }
            let start = min(from ?? temp, target - 1)
            return min(max(Double(temp - start) / Double(target - start), 0), 1)
        }
    }

    /// The next timer to go off.
    public struct TimerChip: Codable, Hashable, Sendable {
        public var name: String
        /// Unix seconds.
        public var due: Int

        public init(name: String, due: Int) {
            self.name = name
            self.due = due
        }
    }

    public var pit: Int?
    public var set: Int?
    public var phase: CookPhase
    public var probes: [Probe]
    /// The newest alert still worth showing, if any.
    public var headline: String?
    public var timer: TimerChip?
    /// When the relay took this reading, Unix seconds.
    public var updated: Int

    public init(pit: Int?, set: Int?, phase: CookPhase, probes: [Probe], headline: String? = nil,
                timer: TimerChip? = nil, updated: Int) {
        self.timer = timer
        self.pit = pit
        self.set = set
        self.phase = phase
        self.probes = probes
        self.headline = headline
        self.updated = updated
    }

    /// The food probe to feature where there is room for one: the one nearest its target.
    public var leadProbe: Probe? {
        let food = probes.filter { !$0.ambient }
        return food.filter { $0.target != nil }.max { ($0.progress ?? 0) < ($1.progress ?? 0) } ?? food.first
    }
}

// MARK: - Relay API

public struct HistoryPoint: Codable, Equatable, Sendable {
    /// Unix seconds.
    public var t: Int
    public var pit: Int?
    public var set: Int?
    public var probes: [Int?]

    public init(t: Int, pit: Int?, set: Int?, probes: [Int?]) {
        self.t = t
        self.pit = pit
        self.set = set
        self.probes = probes
    }
}

public struct RelayState: Codable, Sendable {
    public var status: GrillStatus?
    /// False when the relay's latest poll of the grill failed.
    public var online: Bool
    /// When the relay last heard from the grill, Unix seconds.
    public var lastSeen: Int?
    /// When the grill was turned on, Unix seconds; nil when it is off.
    public var cookStarted: Int?
    public var config: CookConfig
    public var live: CookContentState
    /// Whether the relay has what it needs to send pushes.
    public var pushReady: Bool
    public var grillName: String
    /// The grill's own address on the home network, so a phone can read it directly
    /// when the relay is out of reach. Nil from a relay too old to say.
    public var grillHost: String?
    public var recentAlerts: [SentAlert]
    /// Saved timers.
    public var presets: [TimerPreset]
    /// Timers counting down now.
    public var timers: [RunningTimer]

    public init(status: GrillStatus?, online: Bool, lastSeen: Int?, cookStarted: Int?, config: CookConfig,
                live: CookContentState, pushReady: Bool, grillName: String, recentAlerts: [SentAlert],
                presets: [TimerPreset] = [], timers: [RunningTimer] = [], grillHost: String? = nil) {
        self.grillHost = grillHost
        self.presets = presets
        self.timers = timers
        self.grillName = grillName
        self.status = status
        self.online = online
        self.lastSeen = lastSeen
        self.cookStarted = cookStarted
        self.config = config
        self.live = live
        self.pushReady = pushReady
        self.recentAlerts = recentAlerts
    }
}

public struct SentAlert: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var at: Int
    public var event: AlertEvent

    public init(id: String, at: Int, event: AlertEvent) {
        self.id = id
        self.at = at
        self.event = event
    }
}

/// What a phone tells the relay about itself. Tokens are hex text.
public struct DeviceRegistration: Codable, Sendable {
    public var deviceID: String
    /// "development" for a build run from Xcode, "production" otherwise.
    public var environment: String
    public var alertToken: String?
    public var pushToStartToken: String?
    public var activityToken: String?
    /// True when the phone's Live Activity has ended and its token should be dropped.
    public var activityEnded: Bool?
    public var celsius: Bool?
    /// Whether the phone allows this app Critical Alerts.
    public var criticalAllowed: Bool?

    public init(deviceID: String, environment: String, alertToken: String? = nil, pushToStartToken: String? = nil,
                activityToken: String? = nil, activityEnded: Bool? = nil, celsius: Bool? = nil,
                criticalAllowed: Bool? = nil) {
        self.criticalAllowed = criticalAllowed
        self.deviceID = deviceID
        self.environment = environment
        self.alertToken = alertToken
        self.pushToStartToken = pushToStartToken
        self.activityToken = activityToken
        self.activityEnded = activityEnded
        self.celsius = celsius
    }
}

public enum Temperature {
    public static func display(_ fahrenheit: Int, celsius: Bool) -> Int {
        celsius ? Int((Double(fahrenheit - 32) / 1.8).rounded()) : fahrenheit
    }

    public static func text(_ fahrenheit: Int?, celsius: Bool) -> String {
        guard let fahrenheit else { return "––" }
        return "\(display(fahrenheit, celsius: celsius))°"
    }
}
