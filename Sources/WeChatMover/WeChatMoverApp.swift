import SwiftUI

@main
struct WeChatMoverApp: App {
    @StateObject private var viewModel = AppViewModel()

    var body: some Scene {
        WindowGroup("WeChatMover") {
            ContentView()
                .environmentObject(viewModel)
                .frame(minWidth: 780, minHeight: 620)
                .onAppear { viewModel.refresh() }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 900, height: 740)
    }
}
