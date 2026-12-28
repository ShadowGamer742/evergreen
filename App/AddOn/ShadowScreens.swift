import SwiftUI
import UIKit

@objc public final class ShadowScreens: NSObject {
    /// Runs before the app finishes launching, which background refresh needs.
    @objc public static func launch() {
        AutoRefresh.register()
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await Model.shared.cameBack() }
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            AutoRefresh.schedule()
        }
    }

    @MainActor @objc public static func apps() -> UIViewController {
        host(AppsView { Container.openTab($0) })
    }

    @MainActor @objc public static func setup() -> UIViewController {
        host(SetupView())
    }

    @MainActor private static func host<V: View>(_ view: V) -> UIViewController {
        let controller = UIHostingController(rootView: EmbeddedScreen(content: view))
        controller.overrideUserInterfaceStyle = .dark
        controller.view.backgroundColor = UIColor(Theme.sky)
        return controller
    }
}

/// Two screens share one model, so only the one you're looking at shows messages.
private struct EmbeddedScreen<V: View>: View {
    let content: V
    @State private var visible = false

    var body: some View {
        content
            .modifier(Chrome(active: visible))
            .onAppear { visible = true }
            .onDisappear { visible = false }
    }
}
