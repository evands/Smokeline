import ActivityKit
import GrillKit
import SwiftUI
import WidgetKit

struct CookLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CookActivityAttributes.self) { context in
            LockScreenView(attributes: context.attributes, state: context.state, isStale: context.isStale)
                .activityBackgroundTint(Theme.background.opacity(0.92))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let celsius = context.attributes.celsius
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    PitReadout(state: state, celsius: celsius, size: 30)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        PhaseLabel(state: state, isStale: context.isStale)
                        ElapsedTime(startedAt: context.attributes.startedAt)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        if let headline = state.headline {
                            HeadlineRow(text: headline)
                        }
                        ProbeRow(probes: state.probes, celsius: celsius)
                        if let timer = state.timer {
                            TimerRow(timer: timer)
                        }
                    }
                }
            } compactLeading: {
                HStack(spacing: 3) {
                    Image(systemName: state.phase.symbol)
                    Text(Temperature.text(state.pit, celsius: celsius))
                        .monospacedDigit()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(state.phase.color)
            } compactTrailing: {
                if let lead = state.leadProbe {
                    Text(Temperature.text(lead.temp, celsius: celsius))
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.probe(lead.id))
                }
            } minimal: {
                if let lead = state.leadProbe {
                    Text("\(Temperature.display(lead.temp, celsius: celsius))")
                        .font(.caption2.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.probe(lead.id))
                } else {
                    Image(systemName: state.phase.symbol)
                        .foregroundStyle(state.phase.color)
                }
            }
            .keylineTint(state.phase.color)
        }
    }
}

private struct LockScreenView: View {
    let attributes: CookActivityAttributes
    let state: CookContentState
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                PhaseLabel(state: state, isStale: isStale)
                Spacer()
                ElapsedTime(startedAt: attributes.startedAt)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if let headline = state.headline {
                HeadlineRow(text: headline)
            }
            HStack(alignment: .top, spacing: 14) {
                PitReadout(state: state, celsius: attributes.celsius, size: 38)
                ProbeRow(probes: state.probes, celsius: attributes.celsius)
            }
            if let timer = state.timer {
                TimerRow(timer: timer)
            }
        }
        .padding(16)
        .foregroundStyle(.white)
    }
}

private struct PhaseLabel: View {
    let state: CookContentState
    let isStale: Bool

    var body: some View {
        // A stale activity has had no push for a while; say so instead of showing an old phase as current.
        Label(isStale ? "No recent data" : state.phase.label,
              systemImage: isStale ? "clock.badge.exclamationmark" : state.phase.symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(isStale ? Color.gray : state.phase.color)
            .lineLimit(1)
    }
}

private struct ElapsedTime: View {
    let startedAt: Int

    var body: some View {
        // The system ticks this by itself, so it stays right between pushes.
        Text(startedAt.asDate, style: .timer)
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: 64, alignment: .trailing)
    }
}

private struct HeadlineRow: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "bell.badge.fill")
            .font(.footnote.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.ember.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// The next timer to go off, counting down by itself between pushes.
private struct TimerRow: View {
    let timer: CookContentState.TimerChip

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "timer")
            Text(timer.name)
                .lineLimit(1)
            Spacer(minLength: 8)
            // Stops at zero; the relay's push for the timer going off replaces it moments later.
            Text(timerInterval: min(Date.now, timer.due.asDate)...timer.due.asDate, countsDown: true)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 80, alignment: .trailing)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
    }
}

private struct PitReadout: View {
    let state: CookContentState
    let celsius: Bool
    let size: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("PIT")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(Temperature.text(state.pit, celsius: celsius))
                .font(.system(size: size, weight: .bold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.7)
                .lineLimit(1)
            if let set = state.set {
                Text("set \(Temperature.text(set, celsius: celsius))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize()
    }
}

private struct ProbeRow: View {
    let probes: [CookContentState.Probe]
    let celsius: Bool

    var body: some View {
        if probes.isEmpty {
            Text("No probes plugged in")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .top, spacing: 10) {
                // Food first: that is what the cook is waiting on.
                ForEach(probes.filter { !$0.ambient } + probes.filter(\.ambient)) { probe in
                    ProbeColumn(probe: probe, celsius: celsius)
                }
            }
        }
    }
}

private struct ProbeColumn: View {
    let probe: CookContentState.Probe
    let celsius: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(probe.label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(Temperature.text(probe.temp, celsius: celsius))
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Theme.probe(probe.id))
            if let target = probe.target, let progress = probe.progress {
                ProgressView(value: progress)
                    .tint(Theme.probe(probe.id))
                Group {
                    if let eta = probe.eta {
                        Text(eta.asDate, style: .time)
                    } else {
                        Text("→ \(Temperature.text(target, celsius: celsius))")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
