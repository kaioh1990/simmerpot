import SwiftUI

/// The watch's one screen: the last confirmed reading, big and uncluttered,
/// with Off always one tap away and heat behind an explicit timer sheet.
struct WatchHomeView: View {
    @Environment(WatchCookerLink.self) private var link
    @Environment(\.scenePhase) private var scenePhase
    @State private var sheetMode: CookMode?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    status
                    controls
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
            }
            .navigationTitle("Simmerpot")
        }
        .task {
            link.activate()
            await link.refresh()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await link.refresh() }
            }
        }
        .sheet(isPresented: sheetBinding) {
            if let mode = sheetMode {
                TimerPickerSheet(mode: mode)
            }
        }
    }

    private var sheetBinding: Binding<Bool> {
        Binding(
            get: { sheetMode != nil },
            set: { if !$0 { sheetMode = nil } }
        )
    }

    // MARK: - Status

    @ViewBuilder
    private var status: some View {
        if link.isSending {
            Label("Sending…", systemImage: "arrow.triangle.2.circlepath")
                .font(.headline)
                .frame(maxWidth: .infinity)
        } else if let reading = link.reading {
            if link.timerHasEnded {
                Text("Timer should have ended. Check your cooker.")
                    .font(.headline)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
            } else {
                Text(statusLine(reading))
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)
            }

            if let date = link.lastReadDate {
                HStack(spacing: 2) {
                    Text("Updated")
                    Text(date, style: .relative)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            if let error = link.commandError, !error.isEmpty {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
        } else if link.isRefreshing {
            ProgressView()
        } else {
            VStack(spacing: 4) {
                Text("Can't reach your slow cooker")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                if !link.hasEndpoint {
                    Text("Open Simmerpot on your iPhone")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if let error = link.commandError, !error.isEmpty, error != String(localized: "Can't reach your slow cooker") {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }
            }
        }
    }

    private func statusLine(_ reading: CookerState) -> String {
        if let minutes = reading.minutesLeft {
            return String(localized: "\(reading.mode.displayName) · \(TimeLeftText.minutes(minutes)) left")
        }
        return reading.mode.displayName
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 8) {
            Button {
                Task { await link.set(mode: .off, minutes: nil) }
            } label: {
                Label("Off", systemImage: "power")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)

            HStack(spacing: 8) {
                modeButton(.warm, color: .orange)
                modeButton(.low, color: .teal)
                modeButton(.high, color: .red)
            }
        }
    }

    private func modeButton(_ mode: CookMode, color: Color) -> some View {
        Button {
            sheetMode = mode
        } label: {
            Text(modeTitle(mode))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(color)
    }

    private func modeTitle(_ mode: CookMode) -> String {
        switch mode {
        case .warm: return String(localized: "Warm")
        case .low: return String(localized: "Low")
        case .high: return String(localized: "High")
        default: return mode.displayName
        }
    }
}

/// The sheet a Warm/Low/High tap opens: pick a timer with the Digital Crown,
/// then confirm. Heat never starts without this step.
struct TimerPickerSheet: View {
    @Environment(WatchCookerLink.self) private var link
    @Environment(\.dismiss) private var dismiss
    let mode: CookMode

    @State private var selection = 0

    private var options: [Int] { [0] + WatchMessages.timerOptions }

    var body: some View {
        VStack(spacing: 8) {
            Picker("Cook timer", selection: $selection) {
                ForEach(options, id: \.self) { minutes in
                    Text(label(for: minutes)).tag(minutes)
                }
            }
            .pickerStyle(.wheel)

            Button {
                let minutes = selection == 0 ? nil : selection
                dismiss()
                Task { await link.set(mode: mode, minutes: minutes) }
            } label: {
                Text("Start \(mode.displayName)")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
        .navigationTitle("Cook timer")
    }

    private func label(for minutes: Int) -> String {
        minutes == 0 ? String(localized: "No timer") : TimeLeftText.minutes(minutes)
    }
}
