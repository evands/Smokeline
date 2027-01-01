import Foundation
import GrillKit
import Observation
import os
import UIKit
import UserNotifications

/// Connection timings, readable in Console or Xcode when something is slow.
private let connectionLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "smokeline", category: "connection")

/// The app's state: where the readings come from, what they are, and the
/// phone's registration with the relay.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    enum Link: Equatable {
        case unconfigured
        case connecting
        /// Through the relay, at this address.
        case relay(String)
        /// Straight to the grill. No alerts and no Live Activity pushes this way.
        case direct
        case failed(String)
    }

    struct Settings: Codable, Equatable {
        /// The relay's addresses, in the order to try them.
        var relayURLs: [String] = []
        /// The grill's own address, used when the relay cannot be reached.
        var grillHost = ""
        var celsius = Locale.current.measurementSystem != .us
        var autoStartActivity = true
        /// The grill's name when there is no relay to keep it. Optional so older saved settings still load.
        var grillName: String?
        /// True when `grillHost` was filled in from the relay and not typed here.
        var grillHostFromRelay: Bool?
        /// The relay address that answered last, kept so the next launch starts with it.
        var lastRelayURL: String?
    }

    private(set) var settings: Settings
    private(set) var hasToken: Bool
    private(set) var link: Link = .unconfigured
    private(set) var state: RelayState?
    private(set) var history: [HistoryPoint] = []
    private(set) var notificationStatus: UNAuthorizationStatus = .notDetermined
    private(set) var criticalAllowed = false
    private(set) var timeSensitiveAllowed = false
    /// How iOS shows this app's banners while the phone is in use. Only the person can change it.
    private(set) var bannerStyle: UNAlertStyle = .banner
    /// Why this phone cannot receive pushes, when it cannot.
    private(set) var pushProblem: String?
    var errorMessage: String?
    /// A set temperature that was sent and the grill has not reported back yet.
    private(set) var pendingSetpoint: PendingSetpoint?

    struct PendingSetpoint: Equatable {
        var value: Int
        var since: Date
    }

    /// How long the grill gets to report a new setting before the app says it has not.
    /// A real grill has been seen to take about half a minute.
    private static let setpointPatience: TimeInterval = 90
    /// Past this, whatever the grill now reads is simply shown: the moment to report on has gone.
    private static let setpointForgotten: TimeInterval = 300

    let deviceID: String
    private var token: String?
    private var activeURL: String?
    private var alertToken: String?
    private var pushToStartToken: String?
    private var activityToken: String?
    private var pollTask: Task<Void, Never>?
    private var directConfig = CookConfig()
    private let defaults = UserDefaults.standard

    private init() {
        if let data = defaults.data(forKey: "settings"),
           let saved = try? JSONDecoder().decode(Settings.self, from: data) {
            settings = saved
        } else {
            settings = Settings()
        }
        if let id = defaults.string(forKey: "deviceID") {
            deviceID = id
        } else {
            deviceID = UUID().uuidString
            defaults.set(deviceID, forKey: "deviceID")
        }
        let saved = Keychain.readToken()
        token = saved
        hasToken = saved != nil
    }

    var celsius: Bool { settings.celsius }
    var isConfigured: Bool { (hasToken && !settings.relayURLs.isEmpty) || !settings.grillHost.isEmpty }
    var usingRelay: Bool {
        if case .relay = link { return true }
        return false
    }

    func update(_ change: (inout Settings) -> Void) {
        var copy = settings
        change(&copy)
        guard copy != settings else { return }
        let unitChanged = copy.celsius != settings.celsius
        settings = copy
        defaults.set(try? JSONEncoder().encode(copy), forKey: "settings")
        if unitChanged { Task { await registerDevice() } }
    }

    // MARK: - Pairing

    /// Takes a `smokeline://pair?url=…&token=…` link. Returns false when it is not one.
    @discardableResult
    func pair(with url: URL) -> Bool {
        guard url.scheme == "smokeline", url.host == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let secret = items.first(where: { $0.name == "token" })?.value, !secret.isEmpty else { return false }
        return pair(urls: items.filter { $0.name == "url" }.compactMap(\.value), token: secret)
    }

    /// Connects to a relay at these addresses with its secret. Returns false when no address is usable.
    @discardableResult
    func pair(urls candidates: [String], token secret: String) -> Bool {
        let urls = candidates.filter { URL(string: $0)?.host != nil }
        guard !urls.isEmpty, !secret.isEmpty else { return false }
        Keychain.saveToken(secret)
        token = secret
        hasToken = true
        activeURL = nil
        // Whatever was on screen came from the relay this phone was paired with before.
        state = nil
        history = []
        pendingSetpoint = nil
        update {
            $0.relayURLs = urls
            $0.lastRelayURL = nil
        }
        link = .connecting
        Task {
            await refresh(includeHistory: true)
            await requestNotifications()
            await registerDevice()
        }
        return true
    }

    func unpair() {
        Keychain.saveToken(nil)
        token = nil
        hasToken = false
        activeURL = nil
        state = nil
        history = []
        update {
            $0.relayURLs = []
            $0.lastRelayURL = nil
            // An address that came from that relay goes with it, so the app returns to setup.
            if $0.grillHostFromRelay == true { $0.grillHost = "" }
            $0.grillHostFromRelay = nil
        }
        link = isConfigured ? .connecting : .unconfigured
    }

    // MARK: - Polling

    func start() {
        guard pollTask == nil, isConfigured else { return }
        pollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                await self?.refresh(includeHistory: tick % 15 == 0)
                tick += 1
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// True while the numbers on screen are an old reading, not the grill right now.
    var readingIsStale: Bool {
        switch link {
        case .failed: return state?.status != nil
        case .relay: return state?.online == false
        default: return false
        }
    }

    /// The relay address to start with: the one in use, or the one that worked before the app was closed.
    private var rememberedURL: String? {
        let url = activeURL ?? settings.lastRelayURL
        return url.flatMap { settings.relayURLs.contains($0) ? $0 : nil }
    }

    private func clients() -> [RelayClient] {
        guard let token else { return [] }
        // The address that worked last time goes first.
        let known = rememberedURL
        let ordered = ([known].compactMap { $0 } + settings.relayURLs.filter { $0 != known })
        return ordered.compactMap { URL(string: $0) }.map { RelayClient(baseURL: $0, token: token) }
    }

    /// One try at one of the relay's addresses, timed for the log.
    private struct Attempt: Sendable {
        var client: RelayClient
        var state: RelayState?
        var problem: String?
    }

    private static func attempt(_ client: RelayClient) async -> Attempt {
        let host = client.baseURL.host ?? client.baseURL.absoluteString
        let began = Date()
        do {
            let state = try await client.state()
            // Routine polls stay out of the log; a slow answer is what someone will come looking for.
            let took = Date().timeIntervalSince(began)
            if took >= 1 {
                connectionLog.notice("Relay at \(host, privacy: .public) was slow to answer: \(took, format: .fixed(precision: 2)) s")
            } else {
                connectionLog.debug("Relay at \(host, privacy: .public) answered in \(took, format: .fixed(precision: 2)) s")
            }
            return Attempt(client: client, state: state, problem: nil)
        } catch {
            let cancelled = (error as? URLError)?.code == .cancelled || error is CancellationError
            if !cancelled {
                connectionLog.error("Relay at \(host, privacy: .public) failed after \(Date().timeIntervalSince(began), format: .fixed(precision: 2)) s: \(error.localizedDescription, privacy: .public)")
            }
            return Attempt(client: client, state: nil, problem: cancelled ? nil : "\(host): \(error.localizedDescription)")
        }
    }

    /// How long the remembered address gets to answer before the others are tried alongside it.
    private static let headStart = Duration.milliseconds(750)

    /// Reads the relay's state. The address that worked last time, even before the app was
    /// closed, is tried first and by itself. Only if it fails or has not answered after a
    /// moment are the other addresses tried, all at once; the first to answer wins.
    private func reachRelay() async -> (winner: Attempt?, problems: [String]) {
        var rest = clients()
        guard !rest.isEmpty else { return (nil, []) }
        let remembered = rememberedURL != nil && rest.first?.baseURL.absoluteString == rememberedURL
        let known = remembered ? rest.removeFirst() : nil
        let others = rest
        // A nil result is the head start running out.
        return await withTaskGroup(of: Attempt?.self) { group in
            var problems: [String] = []
            var othersStarted = false
            if let known {
                group.addTask { await AppModel.attempt(known) }
                group.addTask {
                    try? await Task.sleep(for: AppModel.headStart)
                    return nil
                }
            } else {
                othersStarted = true
                for client in others { group.addTask { await AppModel.attempt(client) } }
            }
            for await result in group {
                if let result {
                    if result.state != nil {
                        group.cancelAll()
                        return (result, problems)
                    }
                    if let problem = result.problem { problems.append(problem) }
                }
                if !othersStarted {
                    othersStarted = true
                    if !others.isEmpty {
                        connectionLog.notice("The relay's usual address \(known?.baseURL.host ?? "", privacy: .public) \(result == nil ? "has not answered yet" : "failed", privacy: .public); trying the other \(others.count)")
                    }
                    for client in others { group.addTask { await AppModel.attempt(client) } }
                }
            }
            return (nil, problems)
        }
    }

    func refresh(includeHistory: Bool) async {
        // With no fresh readings there is nothing to judge a pending change by; just stop showing an old one.
        if let pending = pendingSetpoint, Date().timeIntervalSince(pending.since) > AppModel.setpointForgotten {
            pendingSetpoint = nil
        }
        var lastError: Error?
        let reached = await reachRelay()
        if let winner = reached.winner, let fresh = winner.state {
            let client = winner.client
            do {
                if activeURL != client.baseURL.absoluteString {
                    connectionLog.notice("Connected to the relay at \(client.baseURL.host ?? "", privacy: .public)")
                }
                activeURL = client.baseURL.absoluteString
                update { $0.lastRelayURL = client.baseURL.absoluteString }
                state = fresh
                settleSetpoint()
                // The relay knows where the grill is; keep that as this phone's fallback.
                if let host = fresh.grillHost, !host.isEmpty {
                    update {
                        $0.grillHost = host
                        $0.grillHostFromRelay = true
                    }
                }
                link = .relay(client.baseURL.host ?? client.baseURL.absoluteString)
                if includeHistory || history.isEmpty {
                    let newer = try await client.history(since: history.last?.t ?? 0)
                    history = Array((history + newer).suffix(9000))
                }
                LiveActivityManager.shared.sync(with: fresh, settings: settings, viaRelay: true)
                return
            } catch {
                // The readings arrived; only the history did not. Stay connected and fetch it next time.
                connectionLog.error("History from \(client.baseURL.host ?? "", privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                LiveActivityManager.shared.sync(with: fresh, settings: settings, viaRelay: true)
                return
            }
        } else if !reached.problems.isEmpty {
            // Every address failed: look for another way in, and say why for each.
            activeURL = nil
            lastError = RelayClient.Failure.http(0, reached.problems.joined(separator: "\n"))
        }
        if !settings.grillHost.isEmpty, await refreshDirect() { return }
        if let lastError {
            link = .failed(lastError.localizedDescription)
        } else if !isConfigured {
            link = .unconfigured
        }
    }

    /// Reads the grill itself. Returns false when it did not answer.
    private func refreshDirect() async -> Bool {
        do {
            guard let status = try await GrillClient(host: settings.grillHost).status() else { return link == .direct }
            let now = Int(Date().timeIntervalSince1970)
            let config = state?.config ?? directConfig
            var probes: [CookContentState.Probe] = []
            for (i, temp) in status.probes.enumerated() {
                let cfg = config.probes[i]
                guard let temp, cfg.enabled else { continue }
                probes.append(.init(id: i, label: cfg.name(index: i), temp: temp,
                                    target: cfg.role == .food ? cfg.target : nil, ambient: cfg.role == .ambient))
            }
            let live = CookContentState(pit: status.pitTemp, set: status.isOn ? status.setTemp : nil,
                                        phase: status.isOn ? (status.faults.isEmpty ? .holding : .fault) : .ended,
                                        probes: probes, updated: now)
            let fresh = RelayState(status: status, online: true, lastSeen: now,
                                   cookStarted: status.isOn ? (state?.cookStarted ?? now) : nil, config: config,
                                   live: live, pushReady: false, grillName: settings.grillName ?? state?.grillName ?? "Smoker",
                                   recentAlerts: state?.recentAlerts ?? [])
            state = fresh
            settleSetpoint()
            link = .direct
            if history.last.map({ now - $0.t >= 10 }) ?? true {
                history.append(HistoryPoint(t: now, pit: status.pitTemp, set: status.setTemp, probes: status.probes))
            }
            LiveActivityManager.shared.sync(with: fresh, settings: settings, viaRelay: false)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Actions

    func send(_ command: GrillCommand) async {
        Haptics.press()
        if case .setTemperature(let value) = command {
            pendingSetpoint = PendingSetpoint(value: value, since: Date())
        }
        do {
            if usingRelay, let client = clients().first {
                try await client.command(command)
            } else if !settings.grillHost.isEmpty {
                try await GrillClient(host: settings.grillHost).send(command)
            } else {
                throw URLError(.cannotConnectToHost)
            }
            // A new temperature shows as "Setting to" until the grill reports it; the regular
            // refresh picks that up. Other commands wait here for their effect.
            if case .setTemperature = command { return }
            // The module blanks its readings for a moment after a command.
            try? await Task.sleep(for: .seconds(3))
            await refresh(includeHistory: false)
        } catch {
            pendingSetpoint = nil
            errorMessage = error.localizedDescription
        }
    }

    /// Drops the "Setting to" once the grill reports that temperature, and says so if it does not.
    ///
    /// Call this only with readings that have just arrived. Judging by what was on screen
    /// before, such as on returning to the app, reports a change as missing when it is not.
    private func settleSetpoint() {
        guard let pending = pendingSetpoint else { return }
        let waited = Date().timeIntervalSince(pending.since)
        let status = state?.status
        if status?.setTemp == pending.value {
            pendingSetpoint = nil
            if waited < AppModel.setpointForgotten { Haptics.success() }
        } else if status?.isOn == false || waited > AppModel.setpointForgotten {
            pendingSetpoint = nil
        } else if waited > AppModel.setpointPatience, state?.online != false, let now = status?.setTemp {
            // The grill is answering, has had long enough, and reads something else.
            pendingSetpoint = nil
            errorMessage = "The grill has not changed to \(Temperature.text(pending.value, celsius: celsius)). It is still set to \(Temperature.text(now, celsius: celsius))."
        }
    }

    func setConfig(_ config: CookConfig) async {
        if usingRelay, let client = clients().first {
            do {
                state?.config = try await client.setConfig(config)
            } catch {
                errorMessage = error.localizedDescription
            }
        } else {
            // Without the relay there is nowhere to keep this but here, and nothing to alert from.
            directConfig = config.normalized()
            state?.config = directConfig
        }
    }

    /// Renames the grill: on the relay, for every phone, or on this phone when there is no relay.
    func renameGrill(_ raw: String) async {
        let name = cleanedName(raw)
        guard !name.isEmpty else { return }
        if usingRelay, let client = clients().first {
            do {
                state?.grillName = try await client.setGrillName(name)
            } catch {
                errorMessage = error.localizedDescription
            }
        } else if hasToken {
            errorMessage = "The name is kept on the relay, which this phone cannot reach right now."
        } else {
            update { $0.grillName = name }
            state?.grillName = name
        }
    }

    // MARK: - Timers

    /// Timers run on the relay, so that they go off with the app closed.
    /// True when the relay did it.
    @discardableResult
    private func timerCall(_ work: (RelayClient) async throws -> Void) async -> Bool {
        guard usingRelay, let client = clients().first else {
            errorMessage = "Timers run on the relay, which this phone cannot reach right now."
            return false
        }
        do {
            try await work(client)
            await refresh(includeHistory: false)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func savePresets(_ presets: [TimerPreset]) async {
        await timerCall { client in
            let saved = try await client.setPresets(presets)
            self.state?.presets = saved
        }
    }

    func startTimer(_ start: TimerStart) async {
        if await timerCall({ try await $0.startTimer(start) }) { Haptics.success() }
    }

    func stopTimer(_ timer: RunningTimer) async {
        if await timerCall({ try await $0.stopTimer(id: timer.id) }) { Haptics.limit() }
    }

    func resetTimer(_ timer: RunningTimer) async {
        if await timerCall({ try await $0.resetTimer(id: timer.id) }) { Haptics.tap() }
    }

    /// Sends a sample notification through the relay and says what happened.
    func sendTestAlert(_ level: AlertLevel) async -> String {
        guard usingRelay, let client = clients().first else { return "Not connected to the relay." }
        do {
            let delivered = try await client.testAlert(level: level)
            if delivered > 0 { return "Sent. It should arrive within a few seconds." }
            return state?.pushReady == true
                ? "The relay has no notification token for this phone yet. Allow notifications, then try again."
                : "The relay has no Apple push key yet, so nothing was sent."
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - Notifications and registration

    func requestNotifications() async {
        let center = UNUserNotificationCenter.current()
        do {
            // Critical is granted only if the app carries Apple's entitlement; asking without it is harmless.
            _ = try await center.requestAuthorization(options: [.alert, .sound, .badge, .criticalAlert])
        } catch {
            pushProblem = error.localizedDescription
        }
        await refreshNotificationSettings()
        if notificationStatus == .authorized || notificationStatus == .provisional {
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    func refreshNotificationSettings() async {
        let current = await UNUserNotificationCenter.current().notificationSettings()
        notificationStatus = current.authorizationStatus
        criticalAllowed = current.criticalAlertSetting == .enabled
        timeSensitiveAllowed = current.timeSensitiveSetting == .enabled
        bannerStyle = current.alertStyle
        if current.authorizationStatus == .authorized {
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    func didRegister(alertToken: String) {
        pushProblem = nil
        guard alertToken != self.alertToken else { return }
        self.alertToken = alertToken
        Task { await registerDevice() }
    }

    func didFailToRegister(_ error: Error) {
        pushProblem = error.localizedDescription
    }

    func didReceive(pushToStartToken: String) {
        guard pushToStartToken != self.pushToStartToken else { return }
        self.pushToStartToken = pushToStartToken
        Task { await registerDevice() }
    }

    func didReceive(activityToken: String) {
        guard activityToken != self.activityToken else { return }
        self.activityToken = activityToken
        Task { await registerDevice() }
    }

    func activityEnded() {
        activityToken = nil
        Task { await registerDevice(activityEnded: true) }
    }

    /// Tells the relay this phone's tokens and preferences.
    func registerDevice(activityEnded: Bool = false) async {
        guard !clients().isEmpty else { return }
        #if DEBUG
        let environment = "development"
        #else
        let environment = "production"
        #endif
        let registration = DeviceRegistration(
            deviceID: deviceID, environment: environment, alertToken: alertToken,
            pushToStartToken: pushToStartToken, activityToken: activityToken,
            activityEnded: activityEnded ? true : nil, celsius: settings.celsius, criticalAllowed: criticalAllowed)
        for client in clients() {
            if (try? await client.register(registration)) != nil { return }
        }
    }
}
