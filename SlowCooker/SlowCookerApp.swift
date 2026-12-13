import SwiftUI

@main
struct SlowCookerApp: App {
    @State private var model = CookerModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
        }
    }
}
