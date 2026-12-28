import AppIntents
import SwiftUI

@main
struct ShadowApp: App {
    @StateObject private var model = Model.shared
    @Environment(\.scenePhase) private var phase

    init() { AutoRefresh.register() }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .onOpenURL { url in Task { await model.install(url) } }
        }
        .onChange(of: phase) { _, now in
            if now == .active { Task { await model.cameBack() } }
            if now == .background { AutoRefresh.schedule() }
        }
    }
}

struct EvergreenShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RefreshAllIntent(),
                    phrases: ["Refresh my apps with \(.applicationName)"],
                    shortTitle: "Refresh All Apps",
                    systemImageName: "moon.fill")
    }
}
