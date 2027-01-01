import GrillKit
import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var grillHost = ""
    @State private var pairingLink = ""
    @State private var testResult: String?
    @State private var confirmingUnpair = false
    @State private var grillName = ""

    var body: some View {
        NavigationStack {
            Form {
                grill
                connection
                notifications
                if let config = model.state?.config, model.usingRelay {
                    AlertRules(config: config)
                }
                display
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear {
                grillHost = model.settings.grillHost
                grillName = model.state?.grillName ?? ""
            }
            .task { await model.refreshNotificationSettings() }
        }
    }

    // MARK: Grill

    private var nameChanged: Bool {
        let typed = cleanedName(grillName)
        return !typed.isEmpty && typed != model.state?.grillName
    }

    private func saveName() {
        guard nameChanged else { return }
        Haptics.tap()
        Task {
            await model.renameGrill(grillName)
            grillName = model.state?.grillName ?? grillName
        }
    }

    private var grill: some View {
        Section {
            HStack {
                TextField("Name", text: $grillName)
                    .submitLabel(.done)
                    .onSubmit(saveName)
                if nameChanged {
                    Button("Save", action: saveName).buttonStyle(.borderless)
                }
            }
        } header: {
            Text("Grill")
        } footer: {
            Text(model.hasToken
                 ? "Shown at the top of the app. The name is kept on the relay, so every paired phone sees it."
                 : "Shown at the top of the app.")
        }
    }

    // MARK: Connection

    private var connection: some View {
        Section {
            LabeledContent("Status", value: linkText)
            if model.hasToken {
                LabeledContent("Grill address", value: model.settings.grillHost.isEmpty ? "Not known yet" : model.settings.grillHost)
                NavigationLink("Relay") { relayDetails }
            } else {
                TextField("smokeline://pair?…", text: $pairingLink)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Connect to the relay") {
                    if let url = URL(string: pairingLink.trimmingCharacters(in: .whitespacesAndNewlines)),
                       model.pair(with: url) {
                        pairingLink = ""
                        model.start()
                    } else {
                        model.errorMessage = "That is not a Smokeline pairing link."
                    }
                }
                .disabled(pairingLink.isEmpty)
            }
            if !model.hasToken {
                TextField("Grill address", text: $grillHost)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { model.update { $0.grillHost = grillHost.trimmingCharacters(in: .whitespaces) } }
                    .onDisappear { model.update { $0.grillHost = grillHost.trimmingCharacters(in: .whitespaces) } }
            }
        } header: {
            Text("Connection")
        } footer: {
            Text(model.hasToken
                 ? "The grill address comes from the relay. The app reads the grill directly at that address when the relay is out of reach on your home Wi-Fi."
                 : "With no relay, the app reads the grill at this address while it is open on your home Wi-Fi.")
        }
    }

    /// The relay's addresses, and the way out. Kept a level down so it is not tapped by accident.
    private var relayDetails: some View {
        Form {
            Section {
                ForEach(model.settings.relayURLs, id: \.self) { url in
                    Text(URL(string: url)?.host ?? url)
                }
            } header: {
                Text("Addresses")
            } footer: {
                Text("The app uses whichever answers first.")
            }
            Section {
                Button("Disconnect from the relay", role: .destructive) { confirmingUnpair = true }
                    .confirmationDialog("Disconnect from the relay?", isPresented: $confirmingUnpair,
                                        titleVisibility: .visible) {
                        Button("Disconnect", role: .destructive) {
                            model.unpair()
                            dismiss()
                        }
                    } message: {
                        Text("This phone stops receiving alerts until it is paired again.")
                    }
            } footer: {
                Text("Only needed to move this phone to a different relay.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Relay")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var linkText: String {
        switch model.link {
        case .relay(let host): return "Relay at \(host)"
        case .direct: return "Straight to the grill"
        case .connecting: return "Connecting…"
        case .unconfigured: return "Not set up"
        case .failed: return "Out of reach"
        }
    }

    // MARK: Notifications

    private var notifications: some View {
        Section {
            LabeledContent("Notifications", value: permissionText)
            if model.notificationStatus == .notDetermined {
                Button("Allow notifications") { Task { await model.requestNotifications() } }
            } else if model.notificationStatus == .denied {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            }
            LabeledContent("Time Sensitive", value: model.timeSensitiveAllowed ? "Allowed" : "Off")
            LabeledContent("Critical Alerts", value: model.criticalAllowed ? "Allowed" : "Not available")
            if model.notificationStatus == .authorized {
                LabeledContent("Banners", value: bannerText)
                if model.bannerStyle != .alert {
                    VStack(alignment: .leading, spacing: 6) {
                        Button("Make banners stay on screen") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        Text("Set Banner Style to Persistent, in Settings, Notifications, Smokeline. An alert then stays at the top of the screen until you dismiss it. iOS leaves this choice to you; an app cannot make it.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if let problem = model.pushProblem {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            if model.usingRelay, model.criticalAllowed {
                Button("Send a Critical test") { test(.critical) }
            }
            if let testResult {
                Text(testResult)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Alerts on this phone")
        } footer: {
            Text("Time Sensitive alerts come through Focus and notification summaries. Critical Alerts also sound when the phone is muted; they need an entitlement that Apple grants per app.")
        }
    }

    private var bannerText: String {
        switch model.bannerStyle {
        case .alert: return "Stay until dismissed"
        case .banner: return "Disappear after a few seconds"
        default: return "Off"
        }
    }

    private var permissionText: String {
        switch model.notificationStatus {
        case .authorized, .provisional, .ephemeral: return "Allowed"
        case .denied: return "Off"
        case .notDetermined: return "Not asked yet"
        @unknown default: return "Unknown"
        }
    }

    private func test(_ level: AlertLevel) {
        testResult = "Sending…"
        Task { testResult = await model.sendTestAlert(level) }
    }

    // MARK: Display

    private var display: some View {
        Section("Display") {
            Picker("Units", selection: Binding(
                get: { model.settings.celsius }, set: { value in model.update { $0.celsius = value } }
            )) {
                Text("°F").tag(false)
                Text("°C").tag(true)
            }
            Toggle("Show on the Lock Screen when a cook starts", isOn: Binding(
                get: { model.settings.autoStartActivity }, set: { value in model.update { $0.autoStartActivity = value } }
            ))
        }
    }
}

/// The thresholds the relay alerts on. Saved to the relay as they change.
private struct AlertRules: View {
    @State var config: CookConfig
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            Stepper(value: $config.alerts.headsUpMargin, in: 0...30) {
                LabeledContent("Heads-up before a target",
                               value: config.alerts.headsUpMargin == 0 ? "Off" : "\(config.alerts.headsUpMargin)° early")
            }
            Toggle("Tell me when the pit is up to temperature", isOn: $config.alerts.notifyPreheated)
        } header: {
            Text("Probe and pit alerts")
        }

        Section {
            Stepper(value: $config.alerts.pitLowMargin, in: 10...100, step: 5) {
                LabeledContent("Pit too cool", value: "\(config.alerts.pitLowMargin)° under")
            }
            Stepper(value: $config.alerts.pitHighMargin, in: 15...150, step: 5) {
                LabeledContent("Pit too hot", value: "\(config.alerts.pitHighMargin)° over")
            }
            Stepper(value: $config.alerts.pitGraceMinutes, in: 2...30) {
                LabeledContent("For at least", value: "\(config.alerts.pitGraceMinutes) min")
            }
            Stepper(value: $config.alerts.offlineMinutes, in: 2...30) {
                LabeledContent("Grill not answering", value: "\(config.alerts.offlineMinutes) min")
            }
        } header: {
            Text("Trouble alerts")
        } footer: {
            Text("Degrees are °F. A pit that runs hot alerts in half the time of one that runs cool, and opening the lid briefly does not count.")
        }

        Section {
            Toggle("Grill faults and pit trouble", isOn: $config.alerts.criticalForFaults)
            Toggle("A probe reaching its target", isOn: $config.alerts.criticalForTargets)
        } header: {
            Text("Send as Critical Alerts")
        } footer: {
            Text(model.criticalAllowed
                 ? "These sound even when the phone is muted or in a Focus."
                 : "Critical Alerts are not available on this phone yet, so these arrive as Time Sensitive.")
        }
        .onChange(of: config) { _, new in
            Task { await model.setConfig(new) }
        }
    }
}
