import Combine
import Foundation
import UserNotifications

struct CodeRequest: Identifiable {
    let id = UUID()
    let problem: String?
    let phones: [Phone]
}

struct PlainError: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}

func describe(_ error: Error) -> String {
    if case CoreError.Message(let message) = error { return message }
    return error.localizedDescription
}

/// Carries the engine's messages to the screen.
final class ScreenHost: Host, @unchecked Sendable {
    private let model: Model
    private let interactive: Bool
    private let gate = DispatchSemaphore(value: 0)
    private var answer = CodeAnswer.cancel

    init(_ model: Model, interactive: Bool) {
        self.model = model
        self.interactive = interactive
    }

    private func onMain(_ work: @escaping @MainActor (Model) -> Void) {
        let model = self.model
        Task { @MainActor in work(model) }
    }

    func status(text: String) { onMain { $0.status = text } }
    func progress(fraction: Double) { onMain { $0.progress = fraction } }
    func showPairingCode(code: String) { onMain { $0.showPairingCode(code) } }

    func announce(identifier: String, port: UInt16, txt: [TxtRecord]) {
        onMain { $0.announce(identifier, port, txt) }
    }

    /// Called on the engine's thread, so waiting here doesn't freeze the app.
    func askCode(problem: String?, phones: [Phone]) -> CodeAnswer {
        guard interactive else { return .cancel }
        onMain { model in
            model.answerCode = { [weak self] answer in
                model.codeRequest = nil
                model.answerCode = nil
                self?.answer = answer
                self?.gate.signal()
            }
            model.codeRequest = CodeRequest(problem: problem, phones: phones)
        }
        gate.wait()
        return answer
    }
}

@MainActor
final class Model: ObservableObject {
    static let shared = Model()
    static let defaultServer = "https://ani.iloader.app"

    @Published var apps: [TrackedApp] = []
    @Published var busy = false
    /// Goes up when a job works, for the tap you feel.
    @Published var finished = 0
    @Published var status = ""
    @Published var progress = 0.0
    @Published var alert: String?
    @Published var codeRequest: CodeRequest?
    @Published var pairingCode: String?
    @Published var pairing = false
    @Published var tunnelOn = false
    @Published var paired = false
    @Published var email: String

    var answerCode: ((CodeAnswer) -> Void)?

    let engine: Engine
    private let library = Library()
    private let bonjour = Bonjour()
    private let keepAlive = KeepAlive()
    private var signedInAt: Date?

    private init() {
        engine = Engine(store: Keychain.shared)
        email = Keychain.shared.read(key: "apple_email") ?? ""
        apps = library.load()
        trackSelf()
        paired = engine.isPaired()
        startTunnel()
        showDemo()
    }

    // MARK: Settings

    var server: String {
        get { UserDefaults.standard.string(forKey: "server") ?? Self.defaultServer }
        set { UserDefaults.standard.set(newValue, forKey: "server"); forgetSession() }
    }

    var replaceCertificate: Bool {
        get { UserDefaults.standard.bool(forKey: "replaceCertificate") }
        set { UserDefaults.standard.set(newValue, forKey: "replaceCertificate"); forgetSession() }
    }

    var ready: Bool { tunnelOn && paired && !email.isEmpty }

    /// The engine blocks, so it always runs away from the main thread.
    private func work<T: Sendable>(_ body: @escaping @Sendable (Engine) throws -> T) async throws -> T {
        let engine = self.engine
        return try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(with: Result { try body(engine) })
            }
        }
    }

    // MARK: Tunnel

    private func startTunnel() {
        if demo { return }
        do { try engine.startLoopback() } catch { alert = describe(error) }
    }

    /// iOS takes the app's sockets while it's in the background.
    func cameBack() async {
        if !busy && !pairing { try? engine.restartLoopback() }
        await checkTunnel()
    }

    func checkTunnel() async {
        if demo { return }
        tunnelOn = (try? await work { $0.loopbackWorks() }) ?? false
    }

    func tunnelFile() -> URL? {
        do {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Shadow.conf")
            try engine.wireguardConfig().write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            alert = describe(error)
            return nil
        }
    }

    // MARK: Pairing

    func pair() async {
        guard !pairing, !busy else { return }
        pairing = true
        pairingCode = nil
        keepAlive.start()
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        let host = ScreenHost(self, interactive: true)
        do {
            try await work { try $0.pair(host: host) }
            paired = true
            notify("Paired", "Your iPhone is paired. Go back to Shadow.")
        } catch {
            alert = describe(error)
        }
        bonjour.stop()
        keepAlive.stop()
        pairingCode = nil
        pairing = false
    }

    func cancelPairing() { engine.stopPairing() }

    func announce(_ identifier: String, _ port: UInt16, _ txt: [TxtRecord]) {
        if let problem = bonjour.start(name: identifier, port: port, txt: txt) {
            alert = problem
            engine.stopPairing()
        }
    }

    func showPairingCode(_ code: String) {
        pairingCode = code
        notify("Pairing code: \(code)", "Type it into Settings.")
    }

    // MARK: Apple ID

    func saveAccount(email: String, password: String) async {
        await run {
            Keychain.shared.write(key: "apple_password", value: password)
            Keychain.shared.write(key: "apple_email", value: email)
            self.forgetSession()
            do {
                try await self.signIn(interactive: true)
                self.email = email
            } catch {
                self.forgetAccount()
                throw error
            }
        }
    }

    func forgetAccount() {
        Keychain.shared.remove(key: "apple_password")
        Keychain.shared.remove(key: "apple_email")
        email = ""
        forgetSession()
    }

    func resetSignIn() async {
        signedInAt = nil
        _ = try? await work { $0.resetSignIn() }
        alert = "Sign-in data reset. Apple will ask for a code next time."
    }

    private func forgetSession() { signedInAt = nil }

    private func signIn(interactive: Bool) async throws {
        guard let email = Keychain.shared.read(key: "apple_email"),
              let password = Keychain.shared.read(key: "apple_password") else {
            throw PlainError(text: "Add your Apple ID in Setup first.")
        }
        // Apple's tokens don't last, so start over after a while.
        if signedInAt.map({ Date().timeIntervalSince($0) > 1800 }) ?? true {
            try await work { $0.signOut() }
            signedInAt = nil
        }
        let host = ScreenHost(self, interactive: interactive)
        let (server, replace) = (self.server, replaceCertificate)
        // Moving in from LiveContainer: keep using the certificate it already has.
        if let old = Container.certificate {
            _ = try? await work { try $0.importCertificate(email: email, p12: old.p12, password: old.password) }
        }
        try await work {
            try $0.signIn(email: email, password: password, anisetteUrl: server, replaceCert: replace, host: host)
        }
        signedInAt = signedInAt ?? Date()
        try await shareCertificate()
    }

    /// Lets the Library sign the apps inside it.
    private func shareCertificate() async throws {
        guard Container.embedded else { return }
        let done = UserDefaults.standard.bool(forKey: "libraryCertificateSent")
        guard Container.certificate == nil || !done || replaceCertificate else { return }
        let file = try await work { try $0.exportCertificate() }
        Container.setCertificate(file.p12, password: file.password)
        UserDefaults.standard.set(true, forKey: "libraryCertificateSent")
    }

    // MARK: Apps

    /// Shows one job at a time, with its errors.
    private func run(_ job: @escaping @MainActor () async throws -> Void) async {
        guard !busy, !pairing else {
            alert = "Shadow is already working on something."
            return
        }
        busy = true
        progress = 0
        do {
            try await job()
            finished += 1
        } catch {
            alert = describe(error)
        }
        busy = false
        status = ""
    }

    func install(_ url: URL) async {
        await run {
            let open = url.startAccessingSecurityScopedResource()
            defer { if open { url.stopAccessingSecurityScopedResource() } }
            self.status = "Copying…"
            let file = try self.library.keepIPA(from: url)
            do {
                try await self.signIn(interactive: true)
                try await self.installSaved(file)
            } catch {
                self.library.deleteIPA(file)
                throw error
            }
        }
        scheduleReminder()
    }

    // MARK: LiveContainer

    static let liveContainerIPA = URL(string: "https://github.com/LiveContainer/LiveContainer/releases/latest/download/LiveContainer.ipa")!

    var liveContainer: TrackedApp? { apps.first { $0.id.hasPrefix("com.kdt.livecontainer") } }

    func installLiveContainer() async {
        await run {
            self.status = "Downloading LiveContainer…"
            let (temp, response) = try await URLSession.shared.download(from: Self.liveContainerIPA)
            defer { try? FileManager.default.removeItem(at: temp) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw PlainError(text: "Couldn't download LiveContainer from GitHub. Try again in a bit.")
            }
            let file = try self.library.keepIPA(from: temp)
            do {
                try await self.signIn(interactive: true)
                try await self.installSaved(file)
            } catch {
                self.library.deleteIPA(file)
                throw error
            }
        }
        scheduleReminder()
    }

    /// The link LiveContainer accepts a signing certificate through.
    func liveContainerCertificateLink() async -> URL? {
        var link: URL?
        await run {
            try await self.signIn(interactive: true)
            self.status = "Getting your certificate…"
            let file = try await self.work { try $0.exportCertificate() }
            link = Self.certificateLink(p12: file.p12, password: file.password)
        }
        return link
    }

    nonisolated static func certificateLink(p12: Data, password: String) -> URL? {
        // Base64 has + / and =, which all need escaping inside a link.
        guard let cert = p12.base64EncodedString().addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: "livecontainer://certificate?cert=\(cert)&password=\(password)")
    }

    private func installSaved(_ file: String) async throws {
        let host = ScreenHost(self, interactive: true)
        let path = library.path(file).path
        let installed = try await work { try $0.install(ipaPath: path, host: host) }
        let app = TrackedApp(installed, ipaFile: file)
        if let i = apps.firstIndex(where: { $0.id == app.id }) {
            if apps[i].ipaFile != file { library.deleteIPA(apps[i].ipaFile) }
            apps[i] = app
        } else {
            apps.append(app)
        }
        library.save(apps)
    }

    func refreshFromScreen() async {
        await run { try await self.refreshAll(interactive: true) }
    }

    /// Used by Shortcuts and by iOS in the background.
    func refreshQuietly() async throws -> String {
        guard !busy, !pairing else { throw PlainError(text: "Shadow is already working on something.") }
        busy = true
        defer { busy = false; status = "" }
        do {
            try engine.restartLoopback()
            try await refreshAll(interactive: false)
        } catch {
            if soonest.map({ $0.timeIntervalSinceNow < 2 * 86400 }) ?? false {
                notify("Couldn't refresh your apps", describe(error))
            }
            throw error
        }
        return "Refreshed \(apps.count) app\(apps.count == 1 ? "" : "s")."
    }

    private func refreshAll(interactive: Bool) async throws {
        guard !apps.isEmpty else { throw PlainError(text: "No apps to refresh yet.") }
        try await signIn(interactive: interactive)
        let host = ScreenHost(self, interactive: interactive)
        let items = apps.map(\.refreshItem)
        let outcomes = try await work { try $0.refresh(items: items, host: host) }

        var reinstall: [String] = []
        for outcome in outcomes {
            guard let i = apps.firstIndex(where: { $0.id == outcome.bundleId }) else { continue }
            if let expires = outcome.expires {
                apps[i].expires = Date(timeIntervalSince1970: TimeInterval(expires))
                apps[i].certHashes = outcome.certHashes
            }
            apps[i].problem = outcome.error
            if outcome.needsReinstall { reinstall.append(outcome.bundleId) }
        }
        library.save(apps)

        // Some apps need more than a new profile. Install those again; data is kept.
        for id in reinstall {
            guard let app = apps.first(where: { $0.id == id }), let file = app.ipaFile else { continue }
            status = "Reinstalling \(app.name)…"
            do {
                try await installSaved(file)
            } catch {
                if let i = apps.firstIndex(where: { $0.id == id }) { apps[i].problem = describe(error) }
                library.save(apps)
            }
        }
        scheduleReminder()
        let failed = apps.filter { $0.problem != nil }
        if !failed.isEmpty {
            throw PlainError(text: failed.map { "\($0.name): \($0.problem ?? "")" }.joined(separator: "\n"))
        }
    }

    /// Stops refreshing an app. It stays installed until it expires.
    func forget(_ app: TrackedApp) {
        guard !busy, !app.isSelf else { return }
        library.deleteIPA(app.ipaFile)
        apps.removeAll { $0.id == app.id }
        library.save(apps)
        scheduleReminder()
    }

    /// Shadow expires like everything else, so it keeps itself in the list.
    private func trackSelf() {
        guard let id = Bundle.main.bundleIdentifier,
              let path = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision") else { return }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        guard let own = readOwnProfile(path: path, bundleId: id, name: "Shadow", version: version) else { return }
        var app = TrackedApp(own, ipaFile: nil, isSelf: true)
        // After a refresh the newer date is only in our own list.
        if let saved = apps.first(where: { $0.isSelf && $0.id == id }), saved.expires > app.expires {
            app.expires = saved.expires
            app.certHashes = saved.certHashes
        }
        apps.removeAll { $0.isSelf }
        apps.insert(app, at: 0)
        library.save(apps)
    }

    // MARK: Notifications

    var soonest: Date? { apps.map(\.expires).min() }

    private func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Warns a day ahead if refreshing stops working.
    private func scheduleReminder() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["expiry"])
        guard let soonest else { return }
        let wait = soonest.timeIntervalSinceNow - 86400
        guard wait > 60 else { return }
        let content = UNMutableNotificationContent()
        content.title = "Your apps expire tomorrow"
        content.body = "Turn on your tunnel in WireGuard, then tap Refresh all in Shadow."
        content.sound = .default
        center.add(UNNotificationRequest(
            identifier: "expiry", content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)))
    }
}
