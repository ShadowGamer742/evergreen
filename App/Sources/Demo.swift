import Foundation

/// Sample data for screenshots. Only exists in Simulator builds.
extension Model {
    var demo: Bool {
        #if targetEnvironment(simulator)
        return UserDefaults.standard.string(forKey: "demo") != nil
        #else
        return false
        #endif
    }

    func showDemo() {
        #if targetEnvironment(simulator)
        guard let kind = UserDefaults.standard.string(forKey: "demo"), kind != "empty" else { return }
        func app(_ name: String, _ id: String, _ days: Double, isSelf: Bool = false) -> TrackedApp {
            TrackedApp(InstalledApp(name: name, version: "1.0", bundleId: id, extensionIds: [], certHashes: [],
                                    expires: Int64(Date().timeIntervalSince1970 + days * 86400), icon: nil),
                       ipaFile: nil, isSelf: isSelf)
        }
        apps = [app("Shadow", "demo.shadow", kind == "low" ? 1.4 : 6.2, isSelf: true),
                app("LiveContainer", "com.kdt.livecontainer.demo", 5.1)]
        if kind == "low" { apps[1].problem = "Its signing certificate was replaced." }
        tunnelOn = true
        paired = true
        email = "spare@example.com"
        if kind == "busy" { busy = true; status = "Refreshing 1 of 2…"; progress = 0.46 }
        #endif
    }
}
