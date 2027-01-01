import GrillKit
import SwiftUI

struct DashboardView: View {
    @Environment(AppModel.self) private var model
    @State private var editingProbe: ProbeSelection?
    @State private var showingSetpoint = false
    @State private var showingSettings = false
    @State private var showingTimers = false
    @State private var confirmingShutdown = false
    @State private var activityMessage: String?

    struct ProbeSelection: Identifiable {
        let id: Int
    }

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    ConnectionBanner()
                    if let state = model.state, let status = state.status {
                        content(state: state, status: status)
                            .opacity(model.readingIsStale ? 0.45 : 1)
                    } else {
                        waiting
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(model.state?.grillName ?? "Smokeline")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
            }
            .refreshable { await model.refresh(includeHistory: true) }
            .sheet(item: $editingProbe) { ProbeSheet(index: $0.id) }
            .sheet(isPresented: $showingSetpoint) { SetpointSheet() }
            .sheet(isPresented: $showingSettings) { SettingsView() }
            .sheet(isPresented: $showingTimers) { TimersSheet() }
            .confirmationDialog("Shut the grill down?", isPresented: $confirmingShutdown, titleVisibility: .visible) {
                Button("Shut down", role: .destructive) { Task { await model.send(.powerOff) } }
            } message: {
                Text("The grill starts its cool-down cycle. It cannot be turned back on from the app.")
            }
            .alert("Live Activity", isPresented: Binding(
                get: { activityMessage != nil }, set: { if !$0 { activityMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(activityMessage ?? "")
            }
        }
    }

    private var waiting: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(model.link == .connecting || model.state == nil ? "Looking for the grill…" : "No reading yet")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
    }

    @ViewBuilder
    private func content(state: RelayState, status: GrillStatus) -> some View {
        if !status.faults.isEmpty {
            FaultBanner(faults: status.faults)
        }

        PitCard(status: status, live: state.live, cookStarted: state.cookStarted, celsius: model.celsius,
                pendingSet: model.pendingSetpoint?.value) {
            showingSetpoint = true
        }

        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(0..<GrillStatus.probeCount, id: \.self) { i in
                Button { editingProbe = ProbeSelection(id: i) } label: {
                    ProbeCard(index: i, config: state.config.probes[i], temp: status.probes[i],
                              reading: state.live.probes.first { $0.id == i }, celsius: model.celsius)
                }
                .buttonStyle(.plain)
            }
        }

        TimersCard(timers: state.timers, available: model.usingRelay) { showingTimers = true }

        if model.history.count > 2 {
            HistoryCard(history: model.history, config: state.config, celsius: model.celsius)
        }

        controls(state: state, status: status)

        if !state.recentAlerts.isEmpty {
            AlertsCard(alerts: Array(state.recentAlerts.prefix(6)))
        }
    }

    private func controls(state: RelayState, status: GrillStatus) -> some View {
        let activityRunning = LiveActivityManager.shared.isRunning
        return HStack(spacing: 12) {
            ControlButton(title: activityRunning ? "On Lock Screen" : "Lock Screen",
                          symbol: activityRunning ? "lock.iphone" : "iphone", active: activityRunning) {
                if activityRunning {
                    LiveActivityManager.shared.stop(cookStarted: state.cookStarted)
                } else {
                    activityMessage = LiveActivityManager.shared.start(
                        state: state, celsius: model.celsius, viaRelay: model.usingRelay)
                }
            }
            .disabled(state.cookStarted == nil)
            ControlButton(title: "Shut down", symbol: "power", active: false, tint: .red) {
                confirmingShutdown = true
            }
            .disabled(!status.isOn)
        }
    }
}

// MARK: - Pieces

struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

private struct ConnectionBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let text = message {
            if model.readingIsStale {
                Label(text.0, systemImage: text.1)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color.orange, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                Label(text.0, systemImage: text.1)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
        }
    }

    /// "Last reading 10:41 AM." when there is one on screen.
    private var lastReading: String {
        guard let seen = model.state?.lastSeen, model.state?.status != nil else { return "" }
        return " Last reading \(seen.asDate.formatted(date: .omitted, time: .shortened))."
    }

    private var message: (String, String)? {
        switch model.link {
        case .failed(let why):
            return ("Can't reach the relay or the grill. \(why)\(lastReading)", "wifi.exclamationmark")
        case .direct:
            return (model.hasToken
                    ? "Relay unreachable. Showing the grill directly; alerts depend on the relay."
                    : "Connected straight to the grill. Alerts and timers need the relay.", "dot.radiowaves.left.and.right")
        case .relay:
            if model.state?.online == false {
                return ("The relay can't reach the grill.\(lastReading)", "wifi.slash")
            }
            if model.state?.pushReady == false {
                return ("The relay has no Apple push key yet, so it can't send alerts.", "bell.slash")
            }
            if model.notificationStatus == .denied {
                return ("Notifications are off for Smokeline in Settings.", "bell.slash")
            }
            return nil
        case .connecting, .unconfigured:
            return nil
        }
    }
}

private struct FaultBanner: View {
    let faults: [GrillFault]

    var body: some View {
        Label(faults.map(\.title).joined(separator: " · "), systemImage: "exclamationmark.triangle.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CookPhase.fault.color, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct PitCard: View {
    let status: GrillStatus
    let live: CookContentState
    let cookStarted: Int?
    let celsius: Bool
    /// A new set temperature the grill has not reported yet.
    let pendingSet: Int?
    let onChange: () -> Void

    /// How far the pit is toward its setpoint, 0…1.
    private var fraction: Double {
        guard status.isOn, let pit = status.pitTemp, let set = status.setTemp, set > 0 else { return 0 }
        return min(max(Double(pit) / Double(set), 0), 1)
    }

    var body: some View {
        Card {
            HStack(spacing: 18) {
                ZStack {
                    Circle()
                        .trim(from: 0, to: 0.75)
                        .stroke(Theme.track, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                        .rotationEffect(.degrees(135))
                    Circle()
                        .trim(from: 0, to: 0.75 * fraction)
                        .stroke(live.phase.color.gradient, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                        .rotationEffect(.degrees(135))
                        .animation(.easeOut(duration: 0.6), value: fraction)
                    VStack(spacing: 0) {
                        Text(Temperature.text(status.pitTemp, celsius: celsius))
                            .font(.system(size: 42, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text("PIT")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 148, height: 148)
                .accessibilityElement(children: .combine)

                VStack(alignment: .leading, spacing: 10) {
                    Label(live.phase.label, systemImage: live.phase.symbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(live.phase.color)

                    if status.isOn {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(pendingSet == nil ? "Set to" : "Setting to")
                                if pendingSet != nil {
                                    ProgressView().controlSize(.mini)
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            Text(Temperature.text(pendingSet ?? status.setTemp, celsius: celsius))
                                .font(.system(size: 28, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(pendingSet == nil ? Color.primary : Color.secondary)
                                .contentTransition(.numericText())
                        }
                        .animation(.snappy, value: pendingSet)
                        .accessibilityElement(children: .combine)
                        Button("Change", action: onChange)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        if let cookStarted {
                            Label {
                                Text(cookStarted.asDate, style: .timer).monospacedDigit()
                            } icon: {
                                Image(systemName: "clock")
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Turn the grill on at its dial to start a cook.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

private struct ProbeCard: View {
    let index: Int
    let config: ProbeConfig
    /// What the socket reads, whether or not the probe is switched on.
    let temp: Int?
    /// Its entry in the Live Activity's content; nil for a probe that is off or unplugged.
    let reading: CookContentState.Probe?
    let celsius: Bool

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Theme.probe(index))
                        .frame(width: 8, height: 8)
                    Text(config.name(index: index))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if !config.enabled {
                        Text("Off")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.track, in: Capsule())
                    } else if config.role == .ambient {
                        Image(systemName: "wind")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(Temperature.text(temp, celsius: celsius))
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(temp == nil ? .secondary : .primary)
                footer
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(height: 26, alignment: .top)
            }
        }
        .opacity(config.enabled ? 1 : 0.5)
    }

    @ViewBuilder
    private var footer: some View {
        if !config.enabled {
            Text("Not in use")
        } else if let reading, let target = reading.target, let progress = reading.progress {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: progress)
                    .tint(Theme.probe(index))
                HStack(spacing: 4) {
                    Text("Target \(Temperature.text(target, celsius: celsius))")
                    Spacer(minLength: 0)
                    if let eta = reading.eta {
                        Text("≈ \(eta.asDate.formatted(date: .omitted, time: .shortened))")
                    }
                }
            }
        } else if temp == nil {
            Text("Not plugged in")
        } else if config.role == .ambient {
            Text("Grate temperature")
        } else {
            Text("Tap to set a target")
        }
    }
}

private struct ControlButton: View {
    let title: String
    let symbol: String
    let active: Bool
    var tint: Color = Theme.ember
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.title3)
                Text(title)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .foregroundStyle(active ? Color.black : tint)
            .background(active ? AnyShapeStyle(tint) : AnyShapeStyle(Theme.card),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
    }
}

private struct AlertsCard: View {
    let alerts: [SentAlert]

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Recent alerts")
                    .font(.subheadline.weight(.semibold))
                ForEach(alerts) { alert in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: symbol(alert.event.level))
                            .foregroundStyle(alert.event.level >= .timeSensitive ? Theme.ember : .secondary)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(alert.event.title)
                                .font(.footnote.weight(.medium))
                            Text(alert.event.body)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Text(alert.at.asDate.formatted(date: .omitted, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func symbol(_ level: AlertLevel) -> String {
        switch level {
        case .critical: return "exclamationmark.octagon.fill"
        case .timeSensitive: return "bell.badge.fill"
        case .active: return "bell.fill"
        case .passive: return "bell"
        }
    }
}
