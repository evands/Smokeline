import GrillKit
import SwiftUI
import UIKit

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            if model.isConfigured {
                DashboardView()
            } else {
                SetupView()
            }
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .onChange(of: model.errorMessage) { _, problem in
            if problem != nil { Haptics.failure() }
        }
    }
}

/// First run: connect to the relay, or straight to the grill.
struct SetupView: View {
    @Environment(AppModel.self) private var model
    @State private var link = ""
    @State private var grillHost = ""
    @State private var linkRejected = false
    @State private var browser = RelayBrowser()
    @State private var asking: String?
    @State private var pairing: PendingPairing?
    @State private var findProblem: String?

    private struct PendingPairing: Identifiable {
        let relay: FoundRelay
        let ticket: Pairing.Ticket
        var id: String { ticket.id }
    }

    /// Asks the relay to show a code, then opens the sheet that takes it.
    private func begin(_ relay: FoundRelay) async {
        asking = relay.id
        defer { asking = nil }
        do {
            let ticket = try await RelayClient.requestPairing(at: relay.url, deviceName: UIDevice.current.name)
            findProblem = nil
            pairing = PendingPairing(relay: relay, ticket: ticket)
        } catch {
            findProblem = error.localizedDescription
        }
    }

    @ViewBuilder private var found: some View {
        Section {
            if browser.relays.isEmpty {
                HStack(spacing: 12) {
                    if !browser.blocked { ProgressView() }
                    Text(browser.blocked
                         ? "Smokeline is not allowed to look on your network. Turn on Local Network for Smokeline in the Settings app."
                         : "Looking for a relay on this Wi-Fi…")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(browser.relays) { relay in
                Button {
                    Task { await begin(relay) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(relay.grillName).foregroundStyle(Color(.label))
                            Text("Relay on \(relay.computer)").font(.footnote).foregroundStyle(Color(.secondaryLabel))
                        }
                        Spacer()
                        if asking == relay.id {
                            ProgressView()
                        } else {
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                    }
                }
                .disabled(asking != nil)
            }
        } header: {
            Text("On this Wi-Fi")
        } footer: {
            Text(findProblem ?? "Tap your relay. Its computer then shows a code for you to type here.")
                .foregroundStyle(findProblem == nil ? Color.secondary : Color.red)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: "flame.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(Theme.ember)
                        Text("Connect to your grill")
                            .font(.title2.bold())
                        Text("Smokeline gets its readings from a small relay on your home computer. The relay watches the grill around the clock and sends the alerts.")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                    .listRowBackground(Color.clear)
                }

                found

                Section {
                    TextField("smokeline://pair?…", text: $link)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Connect to the relay") {
                        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
                        linkRejected = !(URL(string: trimmed).map { model.pair(with: $0) } ?? false)
                        if !linkRejected { model.start() }
                    }
                    .disabled(link.isEmpty)
                } header: {
                    Text("With a link")
                } footer: {
                    Text(linkRejected
                         ? "That is not a Smokeline pairing link."
                         : "For pairing away from home. On the computer, run “smokeline-relay pair” and scan the code it shows with this phone's camera, or paste its link here.")
                        .foregroundStyle(linkRejected ? Color.red : Color.secondary)
                }

                Section {
                    TextField("Grill address, such as 192.168.1.50", text: $grillHost)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Use the grill directly") {
                        model.update { $0.grillHost = grillHost.trimmingCharacters(in: .whitespaces) }
                        model.start()
                    }
                    .disabled(grillHost.trimmingCharacters(in: .whitespaces).isEmpty)
                } header: {
                    Text("Without a relay")
                } footer: {
                    Text("Works on your home Wi-Fi while the app is open. Alerts, timers and Lock Screen updates need the relay.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Smokeline")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $pairing) { PairCodeSheet(relay: $0.relay, ticket: $0.ticket) }
            .onAppear { browser.start() }
            .onDisappear { browser.stop() }
        }
    }
}
