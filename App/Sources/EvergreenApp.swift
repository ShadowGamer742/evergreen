import AppIntents
import BackgroundTasks
import SwiftUI

@main
struct EvergreenApp: App {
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

/// iOS decides when these run. The Shortcuts automation is the dependable one.
enum AutoRefresh {
    static let short = "evergreen.refresh"
    static let long = "evergreen.refresh.long"

    static func register() {
        for id in [short, long] {
            BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { task in
                schedule()
                let job = Task { @MainActor in
                    let worked = (try? await Model.shared.refreshQuietly()) != nil
                    task.setTaskCompleted(success: worked)
                }
                task.expirationHandler = { job.cancel() }
            }
        }
    }

    static func schedule() {
        let later = Date(timeIntervalSinceNow: 12 * 3600)
        let quick = BGAppRefreshTaskRequest(identifier: short)
        quick.earliestBeginDate = later
        try? BGTaskScheduler.shared.submit(quick)
        let slow = BGProcessingTaskRequest(identifier: long)
        slow.requiresNetworkConnectivity = true
        slow.earliestBeginDate = later
        try? BGTaskScheduler.shared.submit(slow)
    }
}

struct RefreshAllIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh All Apps"
    static var description = IntentDescription("Gives your sideloaded apps another 7 days.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await Model.shared.refreshQuietly()
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

struct EvergreenShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RefreshAllIntent(),
                    phrases: ["Refresh my apps with \(.applicationName)"],
                    shortTitle: "Refresh All Apps",
                    systemImageName: "leaf.fill")
    }
}
