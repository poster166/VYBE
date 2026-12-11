import SwiftUI

@main
struct VYBEApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(.all)
                .preferredColorScheme(.dark)
        }
    }
}
