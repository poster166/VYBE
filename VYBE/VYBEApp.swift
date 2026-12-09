import SwiftUI
import SwiftData

@main
struct VYBEApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
        }
        .modelContainer(for: [Playlist.self, Track.self])
    }
}
