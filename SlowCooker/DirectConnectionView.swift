import SwiftUI

/// The "Use without Wi-Fi" sheet: explains how to put the cooker on its own
/// open network, then connects straight to it. The saved home cooker is never
/// touched by this flow.
struct DirectConnectionView: View {
    @Environment(CookerModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var isConnecting = false

    private let steps = [
        String(localized: "Make sure the pot isn't heating, then unplug the cooker."),
        String(localized: "Hold the reset button while you plug it back in, and keep holding for 15 seconds, until the light flashes green and amber."),
        String(localized: "On your iPhone, join the Wi-Fi network that starts with WeMo.SlowCooker. If the iPhone says there is no internet, stay connected."),
        String(localized: "Come back here and tap Connect."),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(index + 1).")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                            Text(step)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityElement(children: .combine)
                    }

                    WarningBox(text: String(localized: "This clears the cooker's saved Wi-Fi. At home, use Set up cooker Wi-Fi to add it back."))
                    WarningBox(text: String(localized: "The cooker's own network has no password, so anyone nearby could control it while you use it this way."))

                    if let error = model.errorText, !error.isEmpty {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Button {
                        Task { await connect() }
                    } label: {
                        Group {
                            if isConnecting {
                                ProgressView()
                            } else {
                                Text("Connect")
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(isConnecting)
                }
                .padding()
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Use without Wi-Fi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private func connect() async {
        isConnecting = true
        defer { isConnecting = false }
        if await model.connectDirect() {
            dismiss()
        }
    }
}

struct WarningBox: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(text)
                .font(.footnote)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}
