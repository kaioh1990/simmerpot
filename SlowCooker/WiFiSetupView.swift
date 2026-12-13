import SwiftUI

/// The "Connect the cooker to Wi-Fi" sheet.
///
/// The password lives only in `password` here: it is sent straight to
/// `WiFiSetupModel.join` and nowhere else. It is cleared when the sheet goes
/// away and as soon as the cooker has joined, but kept after a failed attempt
/// so the user can correct it. It is never printed, stored, or logged.
struct WiFiSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var setup = WiFiSetupModel()
    @State private var selectedNetwork: AccessPoint?
    @State private var password = ""
    @State private var isPasswordVisible = false

    var onFinished: () -> Void

    private var isJoining: Bool {
        if case .joining = setup.stage { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Connect to Wi-Fi")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") {
                            setup.cancel()
                            dismiss()
                        }
                    }
                    if case .choosing = setup.stage {
                        ToolbarItem(placement: .primaryAction) {
                            Button("Refresh") {
                                selectedNetwork = nil
                                isPasswordVisible = false
                                setup.look()
                            }
                        }
                    }
                }
        }
        .interactiveDismissDisabled(isJoining)
        .onChange(of: setup.stage) { _, newStage in
            switch newStage {
            case .joined, .instructions:
                password = ""
                selectedNetwork = nil
                isPasswordVisible = false
            case .choosing(let networks):
                if let selected = selectedNetwork, !networks.contains(selected) {
                    selectedNetwork = nil
                    password = ""
                    isPasswordVisible = false
                }
            default:
                break
            }
        }
        .onDisappear {
            password = ""
            isPasswordVisible = false
        }
    }

    @ViewBuilder
    private var content: some View {
        switch setup.stage {
        case .instructions:
            instructionsView
        case .looking:
            progressView("Looking for the cooker…")
        case .choosing(let networks):
            choosingView(networks)
        case .joining(let network):
            joiningView(network)
        case .joined(let name):
            joinedView(name)
        }
    }

    // MARK: - Instructions

    private var instructionsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(index + 1).")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                        Text(step)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityElement(children: .combine)
                }

                Label("Resetting erases the cooker's old Wi-Fi details.", systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                if let error = setup.errorText, !error.isEmpty {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Button {
                    setup.look()
                } label: {
                    Text("Find cooker")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding()
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Choosing a network

    private func choosingView(_ networks: [AccessPoint]) -> some View {
        List {
            if let error = setup.errorText, !error.isEmpty {
                Section {
                    Text(error)
                        .foregroundStyle(.red)
                }
            }

            Section {
                ForEach(networks) { network in
                    networkRow(network)
                    if selectedNetwork == network {
                        connectionForm(for: network)
                    }
                }
            } footer: {
                Text("Use a 2.4 GHz network. A guest or smart-home network is safest, because this old cooker protects the password only weakly while it's being set up.")
            }

        }
        .listStyle(.insetGrouped)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
    }

    private func networkRow(_ network: AccessPoint) -> some View {
        Button {
            if selectedNetwork != network {
                password = ""
                isPasswordVisible = false
            }
            selectedNetwork = network
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "wifi", variableValue: signalValue(network))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(network.ssid)
                    if !network.isSupported {
                        Text("Not supported by the cooker")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if !network.isOpen {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Password required")
                }
            }
        }
        .disabled(!network.isSupported)
    }

    private func connectionForm(for network: AccessPoint) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !network.isOpen {
                HStack(spacing: 8) {
                    Group {
                        if isPasswordVisible {
                            TextField("Wi-Fi password", text: $password)
                        } else {
                            SecureField("Wi-Fi password", text: $password)
                        }
                    }
                    .textContentType(nil)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit { connect(network) }

                    Button {
                        isPasswordVisible.toggle()
                    } label: {
                        Image(systemName: isPasswordVisible ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(isPasswordVisible ? "Hide password" : "Show password")
                }
            }

            Button {
                connect(network)
            } label: {
                Text("Connect cooker")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!network.isOpen && password.isEmpty)
        }
        .padding(.vertical, 4)
    }

    // MARK: - Joining & done

    private func joiningView(_ network: AccessPoint) -> some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
            Text("Connecting the cooker to \(network.ssid)…")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("This can take up to a minute.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func joinedView(_ name: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text("The cooker joined \(name).")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("In this iPhone's Settings, switch Wi-Fi to \(name), then come back and tap Find my cooker.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                onFinished()
                dismiss()
            } label: {
                Text("Find my cooker")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding()
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func progressView(_ message: LocalizedStringKey) -> some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
            Text(message)
                .font(.headline)
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Helpers

    private func connect(_ network: AccessPoint) {
        isPasswordVisible = false
        setup.join(network, password: password)
    }

    private func signalValue(_ network: AccessPoint) -> Double {
        Double(network.signal ?? 0) / 100
    }
}

extension WiFiSetupView {
    private static let steps = [
        String(localized: "Make sure the pot isn't heating, then unplug the cooker."),
        String(localized: "Hold its reset button while you plug it back in, and keep holding for 15 seconds."),
        String(localized: "In this iPhone's Settings, open Wi-Fi and join the network that starts with WeMo.SlowCooker. It has no password. If the iPhone says there's no internet, stay connected."),
        String(localized: "Come back here and tap Find cooker."),
    ]
}
