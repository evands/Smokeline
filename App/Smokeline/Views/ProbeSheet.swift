import GrillKit
import SwiftUI

/// Names a probe and sets what it should alert at.
struct ProbeSheet: View {
    let index: Int

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var label = ""
    @State private var role = ProbeRole.food
    @State private var hasTarget = false
    @State private var target = 203
    @State private var enabled = true

    private struct Doneness: Hashable {
        let name: String
        let temp: Int
    }

    private let presets = [
        Doneness(name: "Brisket", temp: 203), Doneness(name: "Pork butt", temp: 203),
        Doneness(name: "Ribs", temp: 198), Doneness(name: "Poultry", temp: 165),
        Doneness(name: "Pork loin", temp: 145), Doneness(name: "Salmon", temp: 140),
        Doneness(name: "Beef, medium-rare", temp: 130),
    ]

    private var reading: Int? { model.state?.status?.probes[index] }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Use this probe", isOn: $enabled.animation())
                } footer: {
                    Text(enabled
                         ? "Turn off for a probe that is plugged in but not in the food."
                         : "Off: left out of the Lock Screen and the chart, and it will not alert. Its reading still shows here in the app.")
                }

                Section {
                    TextField("Probe \(index + 1)", text: $label)
                    Picker("Measures", selection: $role) {
                        Text("Food").tag(ProbeRole.food)
                        Text("Grate air").tag(ProbeRole.ambient)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Name")
                } footer: {
                    Text(role == .ambient
                         ? "Shown beside the pit temperature. It never alerts."
                         : "Now reading \(Temperature.text(reading, celsius: model.celsius)).")
                }

                if role == .food, enabled {
                    Section {
                        Toggle("Alert at a target", isOn: $hasTarget.animation())
                        if hasTarget {
                            BigStepper(value: $target, range: 32...450, step: model.celsius ? 2 : 1,
                                       celsius: model.celsius)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                            ChipRow(items: presets,
                                    title: { "\($0.name) \(Temperature.text($0.temp, celsius: model.celsius))" },
                                    isSelected: { $0.temp == target && ($0.name == label || label.isEmpty) }) { picked in
                                target = picked.temp
                                if label.isEmpty || presets.contains(where: { $0.name == label }) {
                                    label = picked.name
                                }
                            }
                            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 12, trailing: 0))
                        }
                    } header: {
                        Text("Target")
                    } footer: {
                        if hasTarget {
                            Text("You get a heads-up a few degrees early and an alert at the target. The target clears when the grill is turned off.")
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(label.isEmpty ? "Probe \(index + 1)" : label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                        dismiss()
                    }
                }
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard let config = model.state?.config.probes[index] else { return }
        label = config.label
        role = config.role
        enabled = config.enabled
        hasTarget = config.target != nil
        // A new target starts a sensible distance above the current reading.
        target = config.target ?? max(203, (reading ?? 0) + 5)
    }

    private func save() {
        guard var config = model.state?.config else { return }
        config.probes[index] = ProbeConfig(
            label: label.trimmingCharacters(in: .whitespacesAndNewlines), role: role,
            target: role == .food && hasTarget ? target : nil, enabled: enabled)
        Haptics.tap()
        Task { await model.setConfig(config) }
    }
}
