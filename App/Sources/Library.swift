import Foundation

struct TrackedApp: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var version: String
    var extensionIDs: [String]
    var certHashes: [String]
    var expires: Date
    var icon: Data?
    var ipaFile: String?
    var problem: String?
    var isSelf = false

    init(_ app: InstalledApp, ipaFile: String?, isSelf: Bool = false) {
        id = app.bundleId
        name = app.name
        version = app.version
        extensionIDs = app.extensionIds
        certHashes = app.certHashes
        expires = Date(timeIntervalSince1970: TimeInterval(app.expires))
        icon = app.icon
        self.ipaFile = ipaFile
        self.isSelf = isSelf
    }

    var refreshItem: RefreshItem {
        RefreshItem(bundleId: id, extensionIds: extensionIDs, certHashes: certHashes)
    }

    func timeLeft(now: Date = Date()) -> String {
        let seconds = expires.timeIntervalSince(now)
        if seconds <= 0 { return "Expired" }
        let hours = Int(seconds / 3600)
        if hours < 1 { return "Under 1 hour left" }
        if hours < 48 { return "\(hours) hour\(hours == 1 ? "" : "s") left" }
        return "\(hours / 24) days left"
    }

    /// The same, split up for the big ring.
    func shortTime(now: Date = Date()) -> (value: String, unit: String) {
        let hours = Int(max(0, expires.timeIntervalSince(now)) / 3600)
        if hours < 48 { return ("\(hours)", hours == 1 ? "hour" : "hours") }
        return ("\(hours / 24)", "days")
    }

    /// 1 = just refreshed, 0 = expired.
    func freshness(now: Date = Date()) -> Double {
        min(1, max(0, expires.timeIntervalSince(now) / (7 * 86400)))
    }
}

/// The list of apps and saved IPAs on disk.
struct Library {
    let folder: URL

    init(folder: URL? = nil) {
        self.folder = folder ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Evergreen" /* old name, kept for updates */, isDirectory: true)
        try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
    }

    private var index: URL { folder.appendingPathComponent("apps.json") }

    func load() -> [TrackedApp] {
        guard let data = try? Data(contentsOf: index) else { return [] }
        return (try? JSONDecoder().decode([TrackedApp].self, from: data)) ?? []
    }

    func save(_ apps: [TrackedApp]) {
        guard let data = try? JSONEncoder().encode(apps) else { return }
        try? data.write(to: index, options: .atomic)
    }

    func path(_ file: String) -> URL { folder.appendingPathComponent(file) }

    func keepIPA(from source: URL) throws -> String {
        let file = UUID().uuidString + ".ipa"
        try FileManager.default.copyItem(at: source, to: path(file))
        return file
    }

    func deleteIPA(_ file: String?) {
        guard let file else { return }
        try? FileManager.default.removeItem(at: path(file))
    }
}
