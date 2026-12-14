import AppIntents
import SwiftUI
import UserNotifications

@main
struct SlowCookerApp: App {
    @State private var model: CookerModel

    init() {
        let model = AppModel.shared
        model.statusObserver = AppStatus.shared
        UNUserNotificationCenter.current().delegate = UNNotificationScheduler.shared
        _model = State(initialValue: model)
        AppDependencyManager.shared.add(dependency: model)
        WatchRelay.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
        }
    }
}

/// The single `CookerModel` shared by the UI and the Siri intents, so Off
/// still supersedes an in-flight heat command no matter who asked.
@MainActor
enum AppModel {
    static let shared = CookerModel()
}
