import AppIntents
import BackgroundTasks

/// iOS decides when these run. The Shortcuts automation is the dependable one.
enum AutoRefresh {
    #if SHADOW_EMBEDDED
    static let short = "com.kdt.livecontainer.bgtask.shadow"
    static let long = "com.kdt.livecontainer.bgtask.shadow.long"
    #else
    static let short = "evergreen.refresh"
    static let long = "evergreen.refresh.long"
    #endif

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

public struct RefreshAllIntent: AppIntent {
    public static var title: LocalizedStringResource = "Refresh All Apps"
    public static var description = IntentDescription("Gives your sideloaded apps another 7 days.")
    public static var openAppWhenRun = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await Model.shared.refreshQuietly()
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}
