import GrillKit
import SwiftUI

/// Changes the grill's set temperature.
struct SetpointSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var value = 225
    @State private var sending = false

    private let presets = [180, 200, 225, 250, 275, 300, 350, 400, 450, 500]

    /// What the grill is set to, or is being set to.
    private var current: Int? { model.pendingSetpoint?.value ?? model.state?.status?.setTemp }

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                Spacer()
                BigStepper(value: $value, range: GrillCommand.temperatureRange, step: GrillCommand.temperatureStep,
                           celsius: model.celsius)
                ChipRow(items: presets, title: { Temperature.text($0, celsius: model.celsius) },
                        isSelected: { $0 == value }) { picked in
                    withAnimation(.snappy) { value = picked }
                }
                Spacer()
                Button {
                    sending = true
                    Task {
                        await model.send(.setTemperature(value))
                        sending = false
                        dismiss()
                    }
                } label: {
                    Group {
                        if sending {
                            ProgressView()
                        } else {
                            Text("Set grill to \(Temperature.text(value, celsius: model.celsius))")
                        }
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(sending || value == current)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Grill temperature")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .onAppear { value = current ?? 225 }
        }
        .presentationDetents([.medium])
    }
}
