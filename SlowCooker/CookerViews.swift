import SwiftUI
import UIKit

/// The connected/unreachable/demo screen. Wide: status dial on the left,
/// controls on the right, each pane independently scrollable. Narrow: one
/// scrolling column.
struct MainScreen: View {
    @Environment(CookerModel.self) private var model
    let isDemo: Bool
    let isWide: Bool
    var onSetUpWiFi: () -> Void = {}
    var onLearnMoreTimer: () -> Void = {}

    var body: some View {
        VStack(spacing: 16) {
            if isDemo {
                HStack(alignment: .center, spacing: 12) {
                    DemoBanner()
                    Button("Exit demo") {
                        model.exitDemo()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if model.isDirectConnection {
                Label("Direct connection", systemImage: "wifi")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            if model.isDirectConnection || (!isDemo && model.phase == .unreachable) {
                Button("Set up cooker Wi-Fi", action: onSetUpWiFi)
                    .buttonStyle(.bordered)
            }

            if isWide {
                HStack(alignment: .top, spacing: 40) {
                    ScrollView {
                        StatusDialView()
                            .frame(maxWidth: .infinity)
                    }
                    .defaultScrollAnchor(.center, for: .alignment)
                    ScrollView {
                        ControlsView(onLearnMoreTimer: onLearnMoreTimer)
                            .frame(maxWidth: .infinity)
                    }
                    .defaultScrollAnchor(.center, for: .alignment)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 20) {
                        StatusDialView()
                            .frame(maxWidth: 240)
                        ControlsView(onLearnMoreTimer: onLearnMoreTimer)
                    }
                    .padding(.vertical, 8)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Status dial

struct StatusDialView: View {
    @Environment(CookerModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            if let state = model.state {
                Dial(state: state, lastReadDate: model.lastReadDate, stale: model.isStale)
            } else {
                DialPlaceholder()
            }

            if model.isStale {
                VStack(spacing: 4) {
                    Text("Last known")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let date = model.lastReadDate {
                        Text(date.formatted(date: .omitted, time: .shortened))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Last confirmed at \(date.formatted(date: .omitted, time: .standard))")
                    }
                    Text("The cooker may still be on.")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.orange)
                }
            }

            if let commandError = model.commandErrorText, !commandError.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Text(commandError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    Button {
                        model.dismissCommandError()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss error")
                }
            } else if let error = model.errorText, !error.isEmpty {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct DialPlaceholder: View {
    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.2), lineWidth: 14)
            VStack(spacing: 8) {
                ProgressView()
                Text("Reading…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(7)
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 380)
    }
}

private struct Dial: View {
    let state: CookerState
    let lastReadDate: Date?
    let stale: Bool

    @ScaledMetric(relativeTo: .body) private var ringWidth: CGFloat = 14

    private var progress: Double {
        guard let minutes = state.minutesLeft else { return 0 }
        return min(1.0, Double(minutes) / Double(CookerProtocol.maxTimerMinutes))
    }

    private var modeColor: Color {
        switch state.mode {
        case .off: return .gray
        case .idle: return .gray
        case .warm: return .orange
        case .low: return .teal
        case .high: return .red
        }
    }

    private var finishTime: String? {
        guard let minutes = state.minutesLeft, let lastReadDate else { return nil }
        let finish = lastReadDate.addingTimeInterval(Double(minutes) * 60)
        return finish.formatted(date: .omitted, time: .shortened)
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.18), lineWidth: ringWidth)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(modeColor, style: StrokeStyle(lineWidth: ringWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))

            VStack(spacing: 6) {
                Text(state.mode.displayName)
                    .font(.system(.title2, design: .rounded, weight: .semibold))
                    .foregroundStyle(modeColor)

                if let minutes = state.minutesLeft {
                    Text(Self.formatMinutes(minutes))
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    Text("Time left")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("No timer")
                        .font(.system(.title2, design: .rounded, weight: .semibold))
                        .foregroundStyle(.secondary)
                }

                if let finishTime {
                    Text("Timer ends around \(finishTime)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(ringWidth * 2)
            .multilineTextAlignment(.center)
        }
        .padding(ringWidth / 2)
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 380)
        .opacity(stale ? 0.45 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts: [String] = [String(localized: "Mode \(state.mode.displayName)")]
        if let minutes = state.minutesLeft {
            parts.append(String(localized: "\(Self.formatMinutes(minutes)) left"))
            if let finishTime {
                parts.append(String(localized: "finishes around \(finishTime)"))
            }
        } else {
            parts.append(String(localized: "no timer"))
        }
        if stale {
            parts.append(String(localized: "last known, the cooker may still be on"))
        }
        return parts.joined(separator: ", ")
    }

    static func formatMinutes(_ minutes: Int) -> String {
        if minutes < 60 {
            return "\(minutes) min"
        }
        let hours = minutes / 60
        let remainder = minutes % 60
        if remainder == 0 {
            return "\(hours) h"
        }
        return "\(hours) h \(remainder) min"
    }
}

// MARK: - Controls

struct ControlsView: View {
    @Environment(CookerModel.self) private var model
    var onLearnMoreTimer: () -> Void = {}
    @State private var selectedTimerMinutes = 0
    @State private var pendingConfirmation: ConfirmationRequest?
    @State private var showConfirmation = false

    struct ConfirmationRequest: Identifiable {
        let id = UUID()
        let mode: CookMode
        let timerMinutes: Int?
    }

    private let timerOptions = Array(stride(from: 30, through: 1410, by: 30))

    private var canChangeMode: Bool {
        model.hasKnownCooker && model.pendingCommand == nil
    }

    private var canSetTimer: Bool {
        guard model.hasKnownCooker, model.pendingCommand == nil else { return false }
        guard let mode = model.state?.mode, mode.isHeat else { return false }
        return selectedTimerMinutes > 0
    }

    private var noTimerLabel: String {
        model.state?.minutesLeft != nil ? String(localized: "Keep current timer") : String(localized: "No timer")
    }

    var body: some View {
        VStack(spacing: 16) {
            offButton
            heatGrid

            if model.pendingCommand != nil {
                Label("Sending…", systemImage: "arrow.triangle.2.circlepath")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Sending command")
            }

            timerSection

            if model.phase == .unreachable || model.isSearchingAgain {
                searchSection
            }
        }
        .alert(confirmationTitle, isPresented: $showConfirmation) {
            if let request = pendingConfirmation {
                Button("Start \(request.mode.displayName)") {
                    let captured = request
                    pendingConfirmation = nil
                    Task {
                        await model.applyMode(captured.mode, timerMinutes: captured.timerMinutes)
                        if model.state?.mode == captured.mode, model.commandErrorText == nil {
                            selectedTimerMinutes = 0
                        }
                    }
                }
                Button("Cancel", role: .cancel) {
                    pendingConfirmation = nil
                }
            }
        } message: {
            if let request = pendingConfirmation {
                Text(confirmationMessage(for: request))
            }
        }
    }

    private var offButton: some View {
        Button {
            model.setOff()
        } label: {
            Label("Off", systemImage: "power")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .disabled(!model.hasKnownCooker)
        .accessibilityLabel("Off")
        .accessibilityHint("Turns the cooker off immediately")
    }

    private var heatGrid: some View {
        HStack(spacing: 12) {
            ModeButton(title: String(localized: "Warm"), systemImage: "thermometer.medium", color: .orange, isEnabled: canChangeMode) {
                requestMode(.warm)
            }
            ModeButton(title: String(localized: "Low"), systemImage: "thermometer.low", color: .teal, isEnabled: canChangeMode) {
                requestMode(.low)
            }
            ModeButton(title: String(localized: "High"), systemImage: "thermometer.high", color: .red, isEnabled: canChangeMode) {
                requestMode(.high)
            }
        }
    }

    private var timerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cook timer")
                .font(.headline)

            Picker("Cook timer", selection: $selectedTimerMinutes) {
                Text(noTimerLabel).tag(0)
                ForEach(timerOptions, id: \.self) { minutes in
                    Text(Dial.formatMinutes(minutes)).tag(minutes)
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(!model.hasKnownCooker)

            Button {
                applyTimer()
            } label: {
                Text("Set timer")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.brown)
            .disabled(!canSetTimer)

            Text("Set timer applies to the current heat mode. What happens when the timer ends is up to the cooker.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            Button("Learn more") {
                onLearnMoreTimer()
            }
            .buttonStyle(.plain)
            .font(.footnote)
            .foregroundStyle(.tint)
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var searchSection: some View {
        VStack(spacing: 8) {
            if model.isSearchingAgain {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Searching…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if let message = model.searchAgainMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button("Search again") {
                model.searchAgain()
            }
            .buttonStyle(.bordered)
        }
    }

    private func requestMode(_ mode: CookMode) {
        let timer = selectedTimerMinutes > 0 ? selectedTimerMinutes : nil
        if CookerModel.needsConfirmationBeforeHeat(state: model.state, isStale: model.isStale) {
            pendingConfirmation = ConfirmationRequest(mode: mode, timerMinutes: timer)
            showConfirmation = true
        } else {
            Task {
                await model.applyMode(mode, timerMinutes: timer)
                if model.state?.mode == mode, model.commandErrorText == nil {
                    selectedTimerMinutes = 0
                }
            }
        }
    }

    private func applyTimer() {
        guard let mode = model.state?.mode, mode.isHeat else { return }
        guard selectedTimerMinutes > 0 else { return }
        let timer = selectedTimerMinutes
        Task {
            await model.applyMode(mode, timerMinutes: timer)
            if model.state?.mode == mode, model.commandErrorText == nil {
                selectedTimerMinutes = 0
            }
        }
    }

    private var confirmationTitle: String {
        guard let request = pendingConfirmation else { return String(localized: "Start cooking?") }
        return String(localized: "Start \(request.mode.displayName)?")
    }

    private func confirmationMessage(for request: ConfirmationRequest) -> String {
        if let minutes = request.timerMinutes {
            return String(localized: "The cooker will start on \(request.mode.displayName) for \(Dial.formatMinutes(minutes)).")
        }
        return String(localized: "The cooker will start on \(request.mode.displayName) with no timer.")
    }
}

private struct ModeButton: View {
    let title: String
    let systemImage: String
    let color: Color
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(.title2, design: .rounded, weight: .semibold))
                Text(title)
                    .font(.system(.headline, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .background(color.opacity(isEnabled ? 0.16 : 0.06), in: RoundedRectangle(cornerRadius: 16))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(color.opacity(isEnabled ? 0.5 : 0.12), lineWidth: 1.5)
            )
            .foregroundStyle(isEnabled ? color : Color.secondary)
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(String(localized: "\(title) mode"))
        .accessibilityHint(String(localized: "Sets the cooker to \(title)"))
    }
}
