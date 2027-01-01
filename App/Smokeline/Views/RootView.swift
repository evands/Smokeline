import SwiftUI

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
    }
}

/// First run: connect to the relay, or straight to the grill.
struct SetupView: View {
    @Environment(AppModel.self) private var model
    @State private var link = ""
    @State private var grillHost = ""
    @State private var linkRejected = false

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
                    Text("Relay")
                } footer: {
                    Text(linkRejected
                         ? "That is not a Smokeline pairing link."
                         : "On the computer, run “smokeline-relay pair” and scan the code it shows with this phone's camera, or paste its link here.")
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
        }
    }
}
