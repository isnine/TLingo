import SwiftUI

@main
struct TLingoWatchApp: App {
    @State private var session = WatchRealtimeSession()

    var body: some Scene {
        WindowGroup {
            RealtimeWatchView(session: session)
        }
    }
}
