import GrillKit
import SwiftUI

/// Asks for the code the relay's computer is showing, then finishes pairing.
struct PairCodeSheet: View {
    let relay: FoundRelay
    let ticket: Pairing.Ticket

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var problem: String?
    @State private var working = false
    @State private var refusals = 0
    @FocusState private var focused: Bool

    private var digits: String { String(code.filter(\.isNumber).prefix(6)) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("000000", text: $code)
                        .keyboardType(.numberPad)
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .multilineTextAlignment(.center)
                        .focused($focused)
                        .modifier(Shake(animatableData: CGFloat(refusals)))
                        .onChange(of: code) { _, new in
                            let kept = String(new.filter(\.isNumber).prefix(6))
                            if kept != new { code = kept }
                            if kept.count == 6, !working { Task { await confirm() } }
                        }
                        .accessibilityLabel("Pairing code")
                } header: {
                    Text("Code shown on \(relay.computer)")
                } footer: {
                    Text(problem ?? "\(relay.computer) is showing a six-digit code on its screen. It lasts \(ticket.expiresIn / 60) minutes.")
                        .foregroundStyle(problem == nil ? Color.secondary : Color.red)
                }

                Section {
                    Button {
                        Task { await confirm() }
                    } label: {
                        HStack {
                            Text("Pair with \(relay.grillName)")
                            Spacer()
                            if working { ProgressView() }
                        }
                    }
                    .disabled(digits.count != 6 || working)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Enter the code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .onAppear { focused = true }
        }
    }

    private func confirm() async {
        guard digits.count == 6, !working else { return }
        working = true
        defer { working = false }
        do {
            let grant = try await RelayClient.confirmPairing(at: relay.url, id: ticket.id, code: digits)
            // The address that just worked goes first; the relay's own list follows.
            let urls = [relay.url.absoluteString] + grant.urls.filter { $0 != relay.url.absoluteString }
            if model.pair(urls: urls, token: grant.token) {
                Haptics.success()
                model.start()
                dismiss()
            } else {
                problem = "The relay did not give this phone an address to use."
            }
        } catch {
            problem = error.localizedDescription
            code = ""
            Haptics.failure()
            withAnimation(.linear(duration: 0.45)) { refusals += 1 }
        }
    }
}
