import SwiftUI

@main
struct AsideApp: App {
    @StateObject private var session = CallSession()

    var body: some Scene {
        WindowGroup("Aside") {
            ContentView()
                .environmentObject(session)
                .frame(minWidth: 360, idealWidth: 420, minHeight: 480, idealHeight: 640)
        }
        .windowResizability(.contentMinSize)
    }
}
