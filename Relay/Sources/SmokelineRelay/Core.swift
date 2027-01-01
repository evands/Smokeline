import Foundation
import GrillKit

struct Device: Codable {
    var id: String
    var environment: String
    var alertToken: String?
    var pushToStartToken: String?
    var activityToken: String?
    /// When the current Live Activity began, Unix seconds.
    var activityStarted: Int?
    /// When the relay last asked the phone to start an activity.
    var startRequested: Int?
    var celsius = false
    var criticalAllowed = false

    init(id: String, environment: String) {
        self.id = id
        self.environment = environment
    }

    // Reads files written by an earlier version, which may lack newer fields.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        environment = try c.decode(String.self, forKey: .environment)
        alertToken = try c.decodeIfPresent(String.self, forKey: .alertToken)
        pushToStartToken = try c.decodeIfPresent(String.self, forKey: .pushToStartToken)
        activityToken = try c.decodeIfPresent(String.self, forKey: .activityToken)
        activityStarted = try c.decodeIfPresent(Int.self, forKey: .activityStarted)
        startRequested = try c.decodeIfPresent(Int.self, forKey: .startRequested)
        celsius = try c.decodeIfPresent(Bool.self, forKey: .celsius) ?? false
        criticalAllowed = try c.decodeIfPresent(Bool.self, forKey: .criticalAllowed) ?? false
    }
}

/// Everything the relay keeps across restarts.
struct Persisted: Codable {
    struct Baseline: Codable {
        var target: Int
        var from: Int
    }

    struct Headline: Codable {
        var text: String
        var at: Int
    }

    var devices: [String: Device] = [:]
    var cook = CookConfig()
    var engine = AlertEngineState()
    var cookStarted: Int?
    var baselines: [Int: Baseline] = [:]
    var headline: Headline?
    var recentAlerts: [SentAlert] = []
    var presets: [TimerPreset] = []
    var timers: [RunningTimer] = []

    init() {}

    // Each part is read on its own, so a file from an earlier version, or one
    // with a part this version cannot read, still yields the rest. Losing the
    // phones' tokens to an unrelated field would silence every alert.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            do {
                return try c.decodeIfPresent(T.self, forKey: key) ?? fallback
            } catch {
                log("Saved state: could not read “\(key.stringValue)” (\(error)); using the default.")
                return fallback
            }
        }
        devices = read(.devices, [:])
        cook = read(.cook, CookConfig())
        engine = read(.engine, AlertEngineState())
        cookStarted = read(.cookStarted, nil)
        baselines = read(.baselines, [:])
        headline = read(.headline, nil)
        recentAlerts = read(.recentAlerts, [])
        presets = read(.presets, [])
        timers = read(.timers, [])
    }
}

/// Polls the grill, decides what to alert on, and keeps the phones current.
actor RelayCore {
    private static let pollSeconds: UInt64 = 2
    private static let historyStep = 10
    private static let historyLimit = 24 * 3600 / historyStep
    /// The system ends a Live Activity after 8 hours; replace it a little before.
    private static let activityLifetime = 7 * 3600 + 45 * 60
    private static let headlineLifetime = 30 * 60

    /// When each failure message was last written, so a fault that repeats
    /// every few seconds does not fill the log.
    private var failureLogged: [String: Int] = [:]

    private func logFailure(_ message: String) {
        let now = Int(Date().timeIntervalSince1970)
        if let last = failureLogged[message], now - last < 600 { return }
        failureLogged[message] = now
        let hint = message.contains("TopicDisallowed")
            ? " Apple accepted the key but not this app ID for push; running the app on an iPhone from Xcode once usually registers it."
            : ""
        log(message + hint + " (repeats are logged every 10 minutes)")
    }

    private var config: RelayConfig
    private var advertiser: Advertiser?
    private var grill: GrillClient
    /// When the grill stopped answering, and how many times it has been looked for since.
    private var silentSince: Int?
    private var searches = 0
    private var searching = false
    private var learningID = false
    private let apns: APNs?
    private let stateFile = RelayConfig.directory.appendingPathComponent("state.json")
    private let historyFile = RelayConfig.directory.appendingPathComponent("history.json")

    private var p = Persisted()
    private var desk = PairingDesk()
    private var codeWindow = CodeWindow()
    private var history: [HistoryPoint] = []
    private var status: GrillStatus?
    private var online = false
    private var lastSeen: Int?
    private var failures = 0
    private var lastLive: CookContentState?
    private var lastLiveSent = 0
    private var dirty = false
    private var lastSaved = 0
    private var lastHistorySaved = 0

    init(config: RelayConfig, apns: APNs?) {
        self.config = config
        self.apns = apns
        grill = GrillClient(host: config.grillHost)
        if let data = try? Data(contentsOf: stateFile) {
            do {
                p = try JSONDecoder().decode(Persisted.self, from: data)
                p.cook = p.cook.normalized()
            } catch {
                log("Could not read \(stateFile.lastPathComponent) (\(error)); starting with empty state.")
            }
        }
        if let data = try? Data(contentsOf: historyFile),
           let saved = try? JSONDecoder().decode([HistoryPoint].self, from: data) {
            history = saved
        }
    }

    private var now: Int { Int(Date().timeIntervalSince1970) }

    // MARK: - Polling

    func run() async {
        log("Polling the grill at \(config.grillHost) every \(RelayCore.pollSeconds) s.")
        while !Task.isCancelled {
            await tick()
            try? await Task.sleep(nanoseconds: RelayCore.pollSeconds * 1_000_000_000)
        }
        save(force: true)
    }

    private func tick() async {
        let now = self.now
        // Timers run on the clock alone: they go off whether or not the grill answers.
        var events = TimerEngine.advance(&p.timers, now: now)
        var started = false, ended = false

        do {
            if let reading = try await grill.status() {
                if !online { log("Grill is answering: \(describe(reading)).") }
                failures = 0
                online = true
                silentSince = nil
                searches = 0
                learnGrillID()
                // Logged so the time the grill takes to act on a new setting can be read back.
                if let before = status?.setTemp, let after = reading.setTemp, before != after {
                    log("The grill now reports a set temperature of \(after)° (was \(before)°).")
                }
                status = reading
                lastSeen = now
                events += AlertEngine.evaluate(state: &p.engine, status: reading, config: p.cook, now: now)
                (started, ended) = trackCook(reading, now: now)
                record(reading, now: now)
            }
            // Otherwise the module has blanked its frames after a command; wait for the next reading.
        } catch {
            failures += 1
            // One lost request on Wi-Fi is not an outage.
            if failures >= 3 {
                // Say why at the start of an outage, then every ten minutes while it lasts.
                if online || failures % 300 == 3 {
                    log("Grill at \(config.grillHost) is not answering: \(error.localizedDescription)")
                }
                online = false
                if silentSince == nil { silentSince = now }
                searchIfDue(now: now)
                events += AlertEngine.evaluate(state: &p.engine, status: nil, config: p.cook, now: now)
            }
        }

        for event in events { await deliver(event, now: now) }
        if started {
            await startActivities(now: now)
        } else if ended {
            await endActivities(now: now)
        } else {
            await renewActivities(now: now)
            await pushLive(now: now, urgent: events.contains { $0.level >= .timeSensitive || $0.clearsHeadline })
        }
        save(force: !events.isEmpty || started || ended)
    }

    // MARK: - Following the grill

    /// Changes the settings in memory and in `relay.json`. The file is read again
    /// first, so that an edit made to it since this relay started is not undone.
    private func persist(_ change: (inout RelayConfig) -> Void) throws {
        var onDisk = (try? JSONDecoder().decode(RelayConfig.self, from: Data(contentsOf: RelayConfig.file))) ?? config
        change(&onDisk)
        try onDisk.save()
        change(&config)
    }

    /// Asks the grill for its module's name, once, so it can be recognised at a new address.
    private func learnGrillID() {
        guard config.grillID == nil, !learningID else { return }
        learningID = true
        let client = grill, host = config.grillHost
        Task {
            let id = try? await client.moduleID()
            self.learned(id, at: host)
        }
    }

    private func learned(_ id: String?, at host: String) {
        // Leave `learningID` set when the grill gave no name: asking again every two seconds helps no one.
        guard let id, host == config.grillHost else { return }
        learningID = false
        do {
            try persist { $0.grillID = id }
            log("This grill is \(id). If its address changes, the relay will look for it by that name.")
        } catch {
            log("Could not save the grill's name (\(error)).")
        }
    }

    /// While the grill is silent, looks for it elsewhere on the network now and then.
    private func searchIfDue(now: Int) {
        guard let id = config.grillID, let since = silentSince, !searching,
              now - since >= FollowSchedule.due(afterSearches: searches) else { return }
        searching = true
        searches += 1
        let first = searches == 1
        Task {
            let found = await Scanner.scan(Scanner.networks())
            self.searched(found, for: id, first: first)
        }
    }

    private func searched(_ found: [FoundGrill], for id: String, first: Bool) {
        searching = false
        // Only ever follow the same grill. Another grill on the network is not a substitute.
        guard id == config.grillID, let match = found.first(where: { $0.id == id }) else {
            if first {
                log("Looked for \(id) elsewhere on the network and did not find it. It is probably unplugged; "
                    + "the relay keeps trying \(config.grillHost) and will look around again, less and less often.")
            }
            return
        }
        guard match.address != config.grillHost else { return }
        let old = config.grillHost
        do {
            try persist { $0.grillHost = match.address }
        } catch {
            log("Found \(id) at \(match.address) but could not save that (\(error)).")
            return
        }
        grill = GrillClient(host: match.address)
        log("The grill's address changed from \(old) to \(match.address). Following it.")
    }

    private func describe(_ s: GrillStatus) -> String {
        let probes = s.probes.map { $0.map(String.init) ?? "–" }.joined(separator: " ")
        return "\(s.isOn ? "on" : "off"), pit \(s.pitTemp.map(String.init) ?? "–")°, "
            + "set \(s.setTemp.map(String.init) ?? "–")°, probes \(probes)"
    }

    /// Follows the grill's power state. Returns whether a cook just started or ended.
    private func trackCook(_ s: GrillStatus, now: Int) -> (started: Bool, ended: Bool) {
        var started = false, ended = false
        if s.isOn, p.cookStarted == nil {
            p.cookStarted = now
            started = true
            TimerEngine.startCookTimers(presets: p.presets, timers: &p.timers, now: now)
            log("Cook started.")
        } else if !s.isOn, p.cookStarted != nil {
            p.cookStarted = nil
            p.baselines = [:]
            p.headline = nil
            // Targets belong to the food that was on; names and roles carry over.
            for i in p.cook.probes.indices { p.cook.probes[i].target = nil }
            // A repeating timer belongs to the cook. A one-off, such as a rest, runs out its time.
            p.timers.removeAll { $0.repeats }
            ended = true
            log("Cook ended.")
        }
        refreshBaselines(s)
        return (started, ended)
    }

    /// Remembers each probe's temperature when its target was set, for the progress bars.
    private func refreshBaselines(_ s: GrillStatus) {
        for (i, probe) in p.cook.probes.enumerated() {
            guard probe.enabled, probe.role == .food, let target = probe.target else {
                p.baselines[i] = nil
                continue
            }
            if p.baselines[i]?.target != target, let temp = s.probes[i] {
                p.baselines[i] = .init(target: target, from: min(temp, target - 1))
            }
        }
    }

    private func record(_ s: GrillStatus, now: Int) {
        guard s.isOn || s.probes.contains(where: { $0 != nil }) else { return }
        if let last = history.last, now - last.t < RelayCore.historyStep { return }
        history.append(HistoryPoint(t: now, pit: s.pitTemp, set: s.isOn ? s.setTemp : nil, probes: s.probes))
        if history.count > RelayCore.historyLimit { history.removeFirst(history.count - RelayCore.historyLimit) }
    }

    // MARK: - Live Activity content

    private func liveState(now: Int) -> CookContentState {
        if let headline = p.headline, now - headline.at > RelayCore.headlineLifetime { p.headline = nil }

        var probes: [CookContentState.Probe] = []
        if let status {
            for (i, temp) in status.probes.enumerated() {
                let cfg = p.cook.probes[i]
                // A probe switched off is plugged in but not in use; showing it would be noise.
                guard let temp, cfg.enabled else { continue }
                let target = cfg.role == .food ? cfg.target : nil
                probes.append(.init(
                    id: i, label: cfg.name(index: i), temp: temp, target: target,
                    from: target == nil ? nil : p.baselines[i]?.from,
                    eta: target.flatMap { eta(probe: i, target: $0, now: now) },
                    ambient: cfg.role == .ambient))
            }
        }

        let phase: CookPhase
        if !online || status == nil {
            phase = .offline
        } else if status?.isOn != true {
            phase = .ended
        } else if !p.engine.faults.isEmpty || p.engine.pitProblem != nil {
            phase = .fault
        } else {
            phase = p.engine.reachedSetpoint ? .holding : .heating
        }
        return CookContentState(pit: status?.pitTemp, set: status?.isOn == true ? status?.setTemp : nil,
                                phase: phase, probes: probes, headline: p.headline?.text,
                                timer: TimerEngine.next(p.timers).map { .init(name: $0.name, due: $0.due) },
                                updated: lastSeen ?? now)
    }

    private func eta(probe: Int, target: Int, now: Int) -> Int? {
        let cutoff = now - Int(Estimator.window)
        let samples = history.lazy.filter { $0.t >= cutoff }.compactMap { point in
            point.probes.indices.contains(probe) ? point.probes[probe].map { (t: point.t, v: $0) } : nil
        }
        // Whole minutes: an estimate is not better than that, and it keeps the pushes fewer.
        return Estimator.eta(samples: Array(samples), target: target, now: now).map { ($0 + 30) / 60 * 60 }
    }

    /// Whether `new` differs from what the phones show by enough to be worth a push.
    private func worthSending(_ new: CookContentState, over old: CookContentState) -> Bool {
        if new.phase != old.phase || new.headline != old.headline || new.set != old.set
            || new.timer != old.timer { return true }
        if abs((new.pit ?? 0) - (old.pit ?? 0)) >= 3 || (new.pit == nil) != (old.pit == nil) { return true }
        guard new.probes.count == old.probes.count else { return true }
        for (a, b) in zip(new.probes, old.probes) {
            if a.id != b.id || a.label != b.label || a.temp != b.temp || a.target != b.target
                || a.ambient != b.ambient || (a.eta == nil) != (b.eta == nil) { return true }
            if let x = a.eta, let y = b.eta, abs(x - y) >= 300 { return true }
        }
        return false
    }

    // MARK: - Pushes

    private func pushLive(now: Int, urgent: Bool) async {
        guard p.cookStarted != nil else { return }
        let state = liveState(now: now)
        let elapsed = now - lastLiveSent
        let changed = lastLive.map { worthSending(state, over: $0) } ?? true
        // Routine changes at most every 20 s; with no change, every 5 min so the phones know the relay is alive.
        guard urgent || (changed && elapsed >= 20) || elapsed >= 300 else { return }
        lastLive = state
        lastLiveSent = now
        for device in p.devices.values {
            guard let token = device.activityToken else { continue }
            await sendActivity(event: "update", state: state, device: device, token: token, now: now,
                               priority: urgent ? 10 : 5)
        }
    }

    private func startActivities(now: Int) async {
        let state = liveState(now: now)
        lastLive = state
        lastLiveSent = now
        for device in p.devices.values where device.activityToken == nil {
            await startActivity(on: device, state: state, now: now)
        }
    }

    private func startActivity(on device: Device, state: CookContentState, now: Int) async {
        guard let token = device.pushToStartToken, let started = p.cookStarted else { return }
        p.devices[device.id]?.startRequested = now
        let attributes = CookAttributes(grillName: config.grillName, startedAt: started, celsius: device.celsius)
        let body = state.set.map { "Heating to \(Temperature.display($0, celsius: device.celsius))°." } ?? "Cook in progress."
        await sendActivity(event: "start", state: state, device: device, token: token, now: now, priority: 10,
                           extra: ["attributes-type": "CookActivityAttributes",
                                   "attributes": jsonObject(attributes),
                                   "alert": ["title": "\(config.grillName) is on", "body": body]])
    }

    private func endActivities(now: Int) async {
        let state = liveState(now: now)
        lastLive = nil
        for device in p.devices.values {
            guard let token = device.activityToken else { continue }
            await sendActivity(event: "end", state: state, device: device, token: token, now: now, priority: 10,
                               extra: ["dismissal-date": now + 15 * 60])
            p.devices[device.id]?.activityToken = nil
            p.devices[device.id]?.activityStarted = nil
        }
    }

    /// Replaces activities that are about to reach the system's 8-hour limit.
    private func renewActivities(now: Int) async {
        guard p.cookStarted != nil else { return }
        for device in p.devices.values {
            guard let token = device.activityToken, let started = device.activityStarted,
                  now - started >= RelayCore.activityLifetime, device.pushToStartToken != nil else { continue }
            log("Replacing the Live Activity on \(device.id.prefix(8)) before it expires.")
            let state = liveState(now: now)
            await sendActivity(event: "end", state: state, device: device, token: token, now: now, priority: 10,
                               extra: ["dismissal-date": now])
            p.devices[device.id]?.activityToken = nil
            p.devices[device.id]?.activityStarted = nil
            await startActivity(on: device, state: state, now: now)
        }
    }

    private func sendActivity(event: String, state: CookContentState, device: Device, token: String, now: Int,
                              priority: Int, extra: [String: Any] = [:]) async {
        var aps: [String: Any] = [
            "timestamp": now,
            "event": event,
            "content-state": jsonObject(state),
            // Past this the activity marks itself out of date instead of showing an old number as current.
            "stale-date": now + 15 * 60,
        ]
        aps.merge(extra) { _, new in new }
        guard let apns else {
            if event != "update" { log("Push not configured; would send Live Activity \(event).") }
            return
        }
        let outcome = await apns.send(payload: ["aps": aps], to: token, environment: device.environment,
                                      liveActivity: true, priority: priority)
        switch outcome {
        case .delivered:
            break
        case .tokenGone:
            log("Live Activity token for \(device.id.prefix(8)) is no longer valid; dropping it.")
            if event == "start" {
                p.devices[device.id]?.pushToStartToken = nil
            } else {
                p.devices[device.id]?.activityToken = nil
                p.devices[device.id]?.activityStarted = nil
            }
        case .failed(let why):
            logFailure("Live Activity \(event) push to \(device.id.prefix(8)) failed: \(why)")
        }
    }

    private func deliver(_ event: AlertEvent, now: Int) async {
        log("Alert [\(event.level.rawValue)] \(event.title) — \(event.body)")
        p.recentAlerts.insert(SentAlert(id: UUID().uuidString, at: now, event: event), at: 0)
        if p.recentAlerts.count > 50 { p.recentAlerts.removeLast(p.recentAlerts.count - 50) }
        if event.clearsHeadline || event.kind == .cookEnded {
            p.headline = nil
        } else if event.level >= .timeSensitive {
            p.headline = .init(text: event.kind == .timer ? "Timer: \(event.title)" : event.title, at: now)
        }
        await notify(event)
    }

    /// Sends one notification to every phone. Returns how many Apple accepted.
    @discardableResult
    private func notify(_ event: AlertEvent) async -> Int {
        guard let apns else {
            log("Push not configured; the alert was recorded but not sent.")
            return 0
        }
        var delivered = 0
        for device in p.devices.values {
            guard let token = device.alertToken else { continue }
            // Without the entitlement a critical payload is not honored; time-sensitive is the most it can be.
            let level = event.level == .critical && !device.criticalAllowed ? AlertLevel.timeSensitive : event.level
            var aps: [String: Any] = [
                "alert": ["title": event.title, "body": localized(event.body, celsius: device.celsius)],
                "thread-id": "cook",
            ]
            switch level {
            case .passive:
                aps["interruption-level"] = "passive"
            case .active:
                aps["interruption-level"] = "active"
                aps["sound"] = "default"
            case .timeSensitive:
                aps["interruption-level"] = "time-sensitive"
                aps["sound"] = "default"
                aps["relevance-score"] = 1.0
            case .critical:
                aps["interruption-level"] = "critical"
                aps["sound"] = ["critical": 1, "name": "default", "volume": 1.0] as [String: Any]
                aps["relevance-score"] = 1.0
            }
            let outcome = await apns.send(
                payload: ["aps": aps, "kind": event.kind.rawValue], to: token, environment: device.environment,
                liveActivity: false, priority: level == .passive ? 5 : 10,
                collapseID: "\(event.kind.rawValue)-\(event.probe ?? -1)")
            switch outcome {
            case .delivered:
                delivered += 1
            case .tokenGone:
                log("Notification token for \(device.id.prefix(8)) is no longer valid; dropping it.")
                p.devices[device.id]?.alertToken = nil
            case .failed(let why):
                logFailure("Notification push to \(device.id.prefix(8)) failed: \(why)")
            }
        }
        return delivered
    }

    /// Alert text is written in °F; rewrite the numbers for a phone set to °C.
    private func localized(_ body: String, celsius: Bool) -> String {
        guard celsius else { return body }
        var out = ""
        var digits = ""
        for ch in body {
            if ch.isNumber {
                digits.append(ch)
            } else {
                if !digits.isEmpty {
                    out += ch == "°" ? String(Temperature.display(Int(digits) ?? 0, celsius: true)) : digits
                    digits = ""
                }
                out.append(ch)
            }
        }
        return out + digits
    }

    private func jsonObject<T: Encodable>(_ value: T) -> Any {
        (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(value))) ?? [:]
    }

    // MARK: - Persistence

    private func save(force: Bool = false) {
        let now = self.now
        if force || now - lastSaved >= 60 {
            lastSaved = now
            write(p, to: stateFile)
        }
        if now - lastHistorySaved >= 300 || (force && Task.isCancelled) {
            lastHistorySaved = now
            write(history, to: historyFile)
        }
    }

    private func write<T: Encodable>(_ value: T, to file: URL) {
        do {
            try JSONEncoder().encode(value).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            log("Could not save \(file.lastPathComponent): \(error)")
        }
    }

    // MARK: - API

    func state() -> RelayState {
        RelayState(status: status, online: online, lastSeen: lastSeen, cookStarted: p.cookStarted,
                   config: p.cook, live: liveState(now: now), pushReady: apns != nil,
                   grillName: config.grillName, recentAlerts: p.recentAlerts,
                   presets: p.presets, timers: p.timers.sorted { $0.due < $1.due },
                   grillHost: config.grillHost)
    }

    func history(since: Int) -> [HistoryPoint] {
        history.filter { $0.t > since }
    }

    func setConfig(_ new: CookConfig) async -> CookConfig {
        p.cook = new.normalized()
        if let status { refreshBaselines(status) }
        save(force: true)
        await pushLive(now: now, urgent: true)
        return p.cook
    }

    // MARK: Grill name and discovery

    enum NameProblem: Error { case empty }

    /// Renames the grill for every phone. Returns the name as kept.
    func setGrillName(_ raw: String) throws -> String {
        let name = cleanedName(raw)
        guard !name.isEmpty else { throw NameProblem.empty }
        guard name != config.grillName else { return name }
        try persist { $0.grillName = name }
        log("The grill is now called “\(name)”.")
        advertise()
        return name
    }

    /// Announces this relay on the local network, under the grill's current name.
    func advertise() {
        let url = config.advertise.first { URL(string: $0)?.host?.hasSuffix(".local") == true } ?? config.advertise.first
        advertiser = nil
        advertiser = url.flatMap { Advertiser(port: config.port, grillName: config.grillName, url: $0) }
        if advertiser == nil {
            log("Could not advertise on the local network; pair with “smokeline-relay pair” instead.")
        }
    }

    // MARK: Pairing

    /// Opens a pairing request and shows its code on this computer.
    func pairRequest(_ request: Pairing.Request) throws -> Pairing.Ticket {
        let open: PairingDesk.Open
        do {
            open = try desk.request(deviceName: request.deviceName, now: Int(Date().timeIntervalSince1970))
        } catch {
            if case .paused = error as? PairingDesk.Problem {
                logFailure("Pairing is paused for up to an hour: too many wrong codes were sent.")
            }
            throw error
        }
        log("Pairing code for “\(open.deviceName)”: \(Pairing.spaced(open.code)). It lasts \(PairingDesk.lifetime / 60) minutes.")
        if !codeWindow.show(deviceName: open.deviceName, code: open.code, seconds: PairingDesk.lifetime) {
            log("Could not show the code on this Mac's screen. Use the one in this log.")
        }
        return Pairing.Ticket(id: open.id, expiresIn: PairingDesk.lifetime)
    }

    /// Hands the relay's secret to a phone that sent the right code.
    func pairConfirm(_ confirmation: Pairing.Confirmation) throws -> Pairing.Grant {
        let name = desk.open?.deviceName ?? "a phone"
        do {
            try desk.confirm(id: confirmation.id, code: confirmation.code, now: Int(Date().timeIntervalSince1970))
        } catch {
            if desk.open == nil { codeWindow.close() }
            if error as? PairingDesk.Problem == .locked {
                log("Pairing with “\(name)” was refused after \(PairingDesk.attempts) wrong codes.")
            }
            throw error
        }
        codeWindow.close()
        log("Paired with “\(name)”.")
        return Pairing.Grant(token: config.authToken, urls: config.advertise)
    }

    // MARK: Timers

    enum TimerProblem: Error {
        case noSuchPreset, noSuchTimer, incomplete, tooMany
    }

    func setPresets(_ presets: [TimerPreset]) -> [TimerPreset] {
        p.presets = presets.prefix(40).map { $0.normalized() }
        save(force: true)
        return p.presets
    }

    func startTimer(_ request: TimerStart) async throws -> RunningTimer {
        guard p.timers.count < 20 else { throw TimerProblem.tooMany }
        let preset: TimerPreset
        if let id = request.presetID {
            guard let saved = p.presets.first(where: { $0.id == id }) else { throw TimerProblem.noSuchPreset }
            preset = saved
        } else {
            guard let name = request.name, let minutes = request.minutes else { throw TimerProblem.incomplete }
            preset = TimerPreset(name: name, minutes: minutes, repeats: request.repeats ?? false).normalized()
        }
        var timer = RunningTimer(preset: preset, now: now)
        if request.presetID == nil { timer.presetID = nil }
        p.timers.append(timer)
        log("Timer started: \(timer.name), \(TimerEngine.durationText(minutes: timer.minutes))\(timer.repeats ? ", repeating" : "").")
        await timersChanged()
        return timer
    }

    func stopTimer(id: String) async throws {
        guard p.timers.contains(where: { $0.id == id }) else { throw TimerProblem.noSuchTimer }
        p.timers.removeAll { $0.id == id }
        await timersChanged()
    }

    /// Starts a timer's countdown over from now, as after mopping early.
    func resetTimer(id: String) async throws -> RunningTimer {
        guard let i = p.timers.firstIndex(where: { $0.id == id }) else { throw TimerProblem.noSuchTimer }
        p.timers[i].due = now + p.timers[i].minutes * 60
        let timer = p.timers[i]
        await timersChanged()
        return timer
    }

    private func timersChanged() async {
        save(force: true)
        await pushLive(now: now, urgent: true)
    }

    func command(_ command: GrillCommand) async throws {
        try await grill.send(command)
        log("Sent command to the grill: \(command)")
    }

    func register(_ r: DeviceRegistration) async {
        var device = p.devices[r.deviceID] ?? Device(id: r.deviceID, environment: r.environment)
        let isNew = p.devices[r.deviceID] == nil
        device.environment = r.environment
        if let t = r.alertToken { device.alertToken = t }
        if let t = r.pushToStartToken { device.pushToStartToken = t }
        if let c = r.celsius { device.celsius = c }
        if let c = r.criticalAllowed { device.criticalAllowed = c }
        var newActivity = false
        if let t = r.activityToken, t != device.activityToken {
            device.activityToken = t
            device.activityStarted = now
            newActivity = true
        }
        if r.activityEnded == true {
            device.activityToken = nil
            device.activityStarted = nil
        }
        p.devices[r.deviceID] = device
        if isNew { log("Registered phone \(r.deviceID.prefix(8)) (\(r.environment)).") }
        save(force: true)
        if newActivity, p.cookStarted != nil {
            // Bring the new activity up to date right away.
            lastLive = nil
            await pushLive(now: now, urgent: true)
        }
    }

    /// Sends a sample notification at the given level. Returns how many phones Apple accepted it for.
    func testAlert(level: AlertLevel) async -> Int {
        await notify(AlertEvent(kind: .probeTarget, level: level, title: "Test alert",
                                body: "This is what a \(level.rawValue) alert from Smokeline looks like."))
    }
}
