import SwiftUI

@main
struct SimmerpotWatchApp: App {
    @State private var link = WatchCookerLink()

    var body: some Scene {
        WindowGroup {
            WatchHomeView()
                .environment(link)
        }
    }
}
