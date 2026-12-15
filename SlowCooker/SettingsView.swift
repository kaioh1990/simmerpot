import SwiftUI

/// The Settings sheet reached from the gear button.
struct SettingsView: View {
    @Environment(CookerModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let onOpenManual: () -> Void

    @State private var showForgetConfirmation = false
    @State private var showWiFiSetup = false
    @State private var showDirectConnection = false
    @State private var showNotificationDenied = false
    @AppStorage(ReminderPreferences.key) private var remindMe = false

    var body: some View {
        NavigationStack {
            List {
                Section("Cooker") {
                    LabeledContent("Name", value: cookerName)
                    LabeledContent("Address", value: cookerAddress)
                    Button("Forget this cooker", role: .destructive) {
                        showForgetConfirmation = true
                    }
                    .disabled(model.endpoint == nil && !model.hasSavedCooker)
                }

                Section("Connection") {
                    Button("Set up cooker Wi-Fi") { showWiFiSetup = true }
                    if Features.directConnection {
                        Button("Use without Wi-Fi") { showDirectConnection = true }
                    }
                    Toggle("Demo mode", isOn: demoBinding)
                        .disabled(mayBeHeating)
                }

                Section("When the timer ends") {
                    Toggle("Remind me", isOn: remindMeBinding)
                    if showNotificationDenied {
                        Text("Allow notifications for Simmerpot in Settings to get the reminder.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button("Manual") { onOpenManual() }
                    NavigationLink("About") { AboutView() }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog(
                "Forget this cooker?",
                isPresented: $showForgetConfirmation,
                titleVisibility: .visible
            ) {
                Button("Forget", role: .destructive) {
                    model.forgetCooker()
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if mayBeHeating {
                    Text("The cooker may be on, and forgetting it does not turn it off. Turn it off first.")
                } else {
                    Text("This only clears the saved cooker on this device. It does not change the cooker.")
                }
            }
            .sheet(isPresented: $showWiFiSetup) {
                WiFiSetupView { model.rescan() }
            }
            .sheet(isPresented: Binding(
                get: { Features.directConnection && showDirectConnection },
                set: { showDirectConnection = $0 }
            )) {
                DirectConnectionView()
            }
        }
    }

    /// True when the last real reading was a heat mode. Demo mode is blocked
    /// then, because it would hide the real cooker and its Off button.
    private var mayBeHeating: Bool {
        !model.isDemo && model.state?.mode.isHeat == true
    }

    private var cookerName: String {
        if model.isDemo { return "Demo cooker" }
        return model.endpoint?.name ?? "None"
    }

    private var cookerAddress: String {
        if model.isDemo { return "Not a real cooker" }
        guard let endpoint = model.endpoint else { return "None" }
        return "\(endpoint.host):\(endpoint.port)"
    }

    private var demoBinding: Binding<Bool> {
        Binding(
            get: { model.isDemo },
            set: { on in
                if on {
                    model.enterDemo()
                } else {
                    model.exitDemo()
                }
            }
        )
    }

    private var remindMeBinding: Binding<Bool> {
        Binding(
            get: { remindMe },
            set: { on in setRemindMe(on) }
        )
    }

    private func setRemindMe(_ on: Bool) {
        if on {
            Task {
                let granted = await NotificationPermission.request()
                if granted {
                    remindMe = true
                    AppStatus.shared.applyReminderNow()
                    showNotificationDenied = false
                } else {
                    remindMe = false
                    showNotificationDenied = true
                }
            }
        } else {
            remindMe = false
            AppStatus.shared.cancelReminder()
            showNotificationDenied = false
        }
    }
}

struct AboutView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Simmerpot")
                    .font(.title.bold())
                Text(versionText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("An independent app. Not affiliated with or endorsed by Belkin, Wemo, Crock-Pot or their owners. Those names belong to their owners and are used only to say what the app works with.")
                    .font(.body)
                Text("Never leave a slow cooker running in a way that would be unsafe without this app. Phones, Wi-Fi and timers can fail.")
                    .font(.body)
            }
            .padding()
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var versionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "Version \(version) (\(build))"
    }
}
