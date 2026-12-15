import SwiftUI

@main
struct VibeXPLRApp: App {
    @State private var store = LocationStore()
    @State private var transfers = TransferManager()
    @State private var player = AudioPlayerService.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(transfers)
                .environment(player)
        }
    }
}
