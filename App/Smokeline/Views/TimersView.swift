import GrillKit
import SwiftUI

/// The running timers, on the dashboard.
struct TimersCard: View {
    let timers: [RunningTimer]
    /// False when the relay, which runs the timers, is out of reach.
    let available: Bool
    let onManage: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Timers")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button(action: onManage) {
                        Label("Add", systemImage: "plus")
                            .font(.subheadline.weight(.medium))
                    }
                    .disabled(!available)
                }
                if timers.isEmpty {
                    Text(available ? "None running. Add one, such as “Mop” every 45 minutes."
                                   : "Timers run on the relay, which is out of reach.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(timers) { timer in
                        RunningTimerRow(timer: timer)
                    }
                }
            }
        }
    }
}

private struct RunningTimerRow: View {
    let timer: RunningTimer
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: timer.repeats ? "repeat" : "timer")
                .foregroundStyle(Theme.ember)
                .frame(width: 22)
                // A nudge each time a repeating timer goes off.
                .symbolEffect(.bounce, value: timer.fired)
            VStack(alignment: .leading, spacing: 1) {
                Text(timer.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(timer.repeats
                     ? "Every \(TimerEngine.durationText(minutes: timer.minutes))"
                     : TimerEngine.durationText(minutes: timer.minutes))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            // The last minute shows in the accent color. The schedule redraws this at that moment.
            TimelineView(.explicit([timer.due.asDate.addingTimeInterval(-60), timer.due.asDate])) { _ in
                Text(timerInterval: min(Date.now, timer.due.asDate)...timer.due.asDate, countsDown: true)
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(timer.due.asDate.timeIntervalSinceNow <= 60 ? Theme.ember : Color.primary)
            }
            Menu {
                Button {
                    Task { await model.resetTimer(timer) }
                } label: {
                    Label("Start over from now", systemImage: "arrow.counterclockwise")
                }
                Button(role: .destructive) {
                    Task { await model.stopTimer(timer) }
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
            }
            .accessibilityLabel("Options for \(timer.name)")
        }
    }
}

/// Start a saved timer, or make a new one.
struct TimersSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var editing: TimerPreset?

    private var presets: [TimerPreset] { model.state?.presets ?? [] }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if presets.isEmpty {
                        Text("No saved timers yet.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(presets) { preset in
                        HStack(spacing: 12) {
                            Button {
                                Task {
                                    await model.startTimer(TimerStart(presetID: preset.id))
                                    dismiss()
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "play.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(Theme.ember)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(preset.name)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Text(summary(preset))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Button { editing = preset } label: {
                                Image(systemName: "pencil")
                                    .frame(width: 36, height: 36)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Edit \(preset.name)")
                        }
                    }
                    .onDelete { offsets in
                        var copy = presets
                        copy.remove(atOffsets: offsets)
                        Task { await model.savePresets(copy) }
                    }
                } header: {
                    Text("Saved timers")
                } footer: {
                    Text("Tap a timer to start it. Timers run on the relay, so they go off with the app closed.")
                }

                Section {
                    Button {
                        editing = TimerPreset(name: "", minutes: 45, repeats: true)
                    } label: {
                        Label("New timer", systemImage: "plus")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Timers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .sheet(item: $editing) { preset in
                TimerEditor(preset: preset, isNew: !presets.contains { $0.id == preset.id }) { dismiss() }
            }
        }
    }

    private func summary(_ preset: TimerPreset) -> String {
        var parts = [preset.repeats
            ? "Every \(TimerEngine.durationText(minutes: preset.minutes))"
            : TimerEngine.durationText(minutes: preset.minutes)]
        if preset.startsWithCook { parts.append("starts with each cook") }
        return parts.joined(separator: " · ")
    }
}

/// Edits one saved timer.
private struct TimerEditor: View {
    @State var preset: TimerPreset
    let isNew: Bool
    /// Called after "Save and start", to close the list behind this sheet too.
    let onStarted: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var save = true

    private let lengths = [15, 30, 45, 60, 90, 120]

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Mop", text: $preset.name)
                }
                Section {
                    Stepper(value: $preset.minutes, in: TimerPreset.minutesRange, step: 5) {
                        Text(TimerEngine.durationText(minutes: preset.minutes))
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                    }
                    ChipRow(items: lengths, title: { TimerEngine.durationText(minutes: $0) },
                            isSelected: { $0 == preset.minutes }) { preset.minutes = $0 }
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 12, trailing: 0))
                } header: {
                    Text("Length")
                }
                Section {
                    Toggle("Repeat", isOn: $preset.repeats)
                    if isNew {
                        Toggle("Save for next time", isOn: $save.animation())
                    }
                    if save || !isNew {
                        Toggle("Start with each cook", isOn: $preset.startsWithCook)
                    }
                } footer: {
                    Text(preset.repeats
                         ? "Goes off every \(TimerEngine.durationText(minutes: preset.minutes)) until you stop it or the grill is turned off."
                         : "Goes off once, after \(TimerEngine.durationText(minutes: preset.minutes)).")
                }
                Section {
                    Button(isNew && !save ? "Start" : "Save and start") { finish(start: true) }
                        .font(.body.weight(.semibold))
                    if !isNew || save {
                        Button("Save") { finish(start: false) }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(isNew ? "New timer" : "Edit timer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.large])
    }

    private func finish(start: Bool) {
        let final = preset.normalized()
        let keep = save || !isNew
        Task {
            if keep {
                var all = model.state?.presets ?? []
                if let i = all.firstIndex(where: { $0.id == final.id }) {
                    all[i] = final
                } else {
                    all.append(final)
                }
                await model.savePresets(all)
            }
            if start {
                await model.startTimer(keep
                    ? TimerStart(presetID: final.id)
                    : TimerStart(name: final.name, minutes: final.minutes, repeats: final.repeats))
            }
            dismiss()
            if start { onStarted() }
        }
    }
}
