import AppIntents
import Foundation

/// The testable logic behind the Siri intents. Separated from the `AppIntent`
/// conformances so it can be exercised with a scripted `CookerModel` and no
/// network.
@MainActor
enum CookerIntentActions {
    private static func connectionProblem(_ connection: CookerModel.SiriConnection) -> String? {
        switch connection {
        case .ready:
            return nil
        case .noSavedCooker:
            return String(localized: "Open Simmerpot to connect your slow cooker first.")
        case .unreachable:
            return String(localized: "I couldn't reach the slow cooker. It may still be on. Check the cooker itself.")
        }
    }

    static func check(model: CookerModel) async -> String {
        let started = Date()
        if let problem = connectionProblem(await model.prepareForSiri()) { return problem }
        await model.refresh()
        guard let state = model.stateRead(since: started) else {
            return String(localized: "I couldn't read the slow cooker. Check the cooker itself.")
        }
        switch state.mode {
        case .off:
            return String(localized: "The slow cooker is off.")
        case .idle:
            return String(localized: "The slow cooker is idle.")
        case .warm, .low, .high:
            if let minutes = state.minutesLeft {
                return String(localized: "The slow cooker is on \(state.mode.displayName), \(TimeLeftText.minutes(minutes)) left.")
            }
            return String(localized: "The slow cooker is on \(state.mode.displayName) with no timer.")
        }
    }

    static func turnOff(model: CookerModel) async -> String {
        if let problem = connectionProblem(await model.prepareForSiri()) { return problem }
        let started = Date()
        await model.applyMode(.off, timerMinutes: nil)
        if model.stateRead(since: started)?.mode == .off, model.commandErrorText == nil {
            return String(localized: "The slow cooker is off.")
        }
        return String(localized: "I couldn't confirm it's off. Check the cooker itself.")
    }
}

struct CheckSlowCookerIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Slow Cooker"
    static let description = IntentDescription("Reads the slow cooker and says its mode and time left.")
    static let openAppWhenRun: Bool = false

    @Dependency private var model: CookerModel

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let text = await CookerIntentActions.check(model: model)
        return .result(value: text, dialog: IntentDialog(stringLiteral: text))
    }
}

struct TurnOffSlowCookerIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn Off Slow Cooker"
    static let description = IntentDescription("Turns the slow cooker off and confirms that a reading shows it off.")
    static let openAppWhenRun: Bool = false

    @Dependency private var model: CookerModel

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let text = await CookerIntentActions.turnOff(model: model)
        return .result(value: text, dialog: IntentDialog(stringLiteral: text))
    }
}

struct SimmerpotShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CheckSlowCookerIntent(),
            phrases: [
                "Check \(.applicationName)",
                "Check the slow cooker with \(.applicationName)",
            ],
            shortTitle: "Check Slow Cooker",
            systemImageName: "frying.pan"
        )
        AppShortcut(
            intent: TurnOffSlowCookerIntent(),
            phrases: [
                "Turn off the \(.applicationName) slow cooker",
                "Turn off the slow cooker with \(.applicationName)",
            ],
            shortTitle: "Turn Off Slow Cooker",
            systemImageName: "power"
        )
    }
}
