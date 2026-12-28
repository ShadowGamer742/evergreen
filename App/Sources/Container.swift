import Foundation

/// The Library: LiveContainer's engine, built into this app.
/// The plain Shadow target (used for quick screenshots) doesn't have it.
enum Container {
    #if SHADOW_EMBEDDED
    static let embedded = true

    static func openTab(_ tag: String) { ShadowSelectTab(tag) }

    /// Hands an IPA to the Library, which installs it and shows its progress.
    static func add(_ ipa: URL) throws {
        let open = ipa.startAccessingSecurityScopedResource()
        defer { if open { ipa.stopAccessingSecurityScopedResource() } }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent("app.ipa")
        try FileManager.default.copyItem(at: ipa, to: copy)
        NotificationCenter.default.post(name: Notification.Name("InstallAppNotification"), object: ["url": copy])
    }

    /// The certificate the Library signs apps with.
    static var certificate: (p12: Data, password: String)? {
        guard let defaults = ShadowLibraryDefaults(),
              let p12 = defaults.data(forKey: "LCCertificateData"),
              let password = defaults.string(forKey: "LCCertificatePassword") else { return nil }
        return (p12, password)
    }

    static func setCertificate(_ p12: Data, password: String) {
        guard let defaults = ShadowLibraryDefaults() else { return }
        defaults.set(p12, forKey: "LCCertificateData")
        defaults.set(password, forKey: "LCCertificatePassword")
        defaults.set(Date(), forKey: "LCCertificateUpdateDate")
        if let group = ShadowLibraryGroup() { UserDefaults.standard.set(group, forKey: "LCAppGroupID") }
    }
    #else
    static let embedded = false
    static func openTab(_ tag: String) {}
    static func add(_ ipa: URL) throws {}
    static var certificate: (p12: Data, password: String)? { nil }
    static func setCertificate(_ p12: Data, password: String) {}
    #endif
}
