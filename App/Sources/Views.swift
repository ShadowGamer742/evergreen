import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject var model: Model
    @State private var tab = UserDefaults.standard.string(forKey: "tab") ?? "apps"

    var body: some View {
        TabView(selection: $tab) {
            AppsView { tab = $0 }.tabItem { Label("Apps", systemImage: "square.stack.3d.up.fill") }.tag("apps")
            SetupView().tabItem { Label("Setup", systemImage: "checklist") }.tag("setup")
            SettingsView().tabItem { Label("Settings", systemImage: "gearshape.fill") }.tag("settings")
        }
        .modifier(Chrome(active: true))
    }
}

/// Colors, messages and the sign-in code, shared by every screen.
struct Chrome: ViewModifier {
    let active: Bool
    @ObservedObject private var model = Model.shared

    func body(content: Content) -> some View {
        content
            .environmentObject(model)
            .tint(Theme.ember)
            .preferredColorScheme(.dark)
            .sensoryFeedback(.success, trigger: model.finished)
            .alert("Shadow", isPresented: Binding(
                get: { active && model.alert != nil },
                set: { if !$0 { model.alert = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.alert ?? "")
            }
            .sheet(item: Binding(
                get: { active ? model.codeRequest : nil },
                set: { if active { model.codeRequest = $0 } }
            )) { request in
                CodeView(request: request)
                    .environmentObject(model)
                    .interactiveDismissDisabled()
                    .tint(Theme.ember)
                    .preferredColorScheme(.dark)
            }
    }
}

// MARK: Apps

struct AppsView: View {
    @EnvironmentObject var model: Model
    let openTab: (String) -> Void
    @State private var picking = false
    @State private var choosing = false
    @State private var toLibrary = false

    var body: some View {
        Screen(title: "Shadow") {
            Hero().frame(maxWidth: .infinity)

            if !model.busy {
                if !model.ready {
                    Button { openTab("setup") } label: { Label("Finish setup", systemImage: "arrow.right") }
                        .buttonStyle(BrightButton())
                } else {
                    HStack(spacing: 12) {
                        if !model.apps.isEmpty {
                            Button { Task { await model.refreshFromScreen() } } label: {
                                Label("Refresh all", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(BrightButton())
                        }
                        Button { if Container.embedded { choosing = true } else { picking = true } } label: { Label("Install IPA", systemImage: "plus") }
                            .buttonStyle(DarkButton())
                    }
                }
            }

            if !model.apps.isEmpty {
                VStack(spacing: 12) {
                    ForEach(model.apps) { AppRow(app: $0) }
                }
                Note("Free Apple IDs run 3 sideloaded apps at once, counting Shadow. If one expires, refresh it. Deleting it deletes its data.")
                    .padding(.horizontal, 4)
            }
            if Container.embedded { LibraryCard(openTab: openTab) } else { LiveContainerCard() }
        }
        .confirmationDialog("Where should it go?", isPresented: $choosing, titleVisibility: .visible) {
            Button("Library (unlimited)") { toLibrary = true; picking = true }
            Button("Real app (uses 1 of 3 slots)") { toLibrary = false; picking = true }
            Button("Cancel", role: .cancel) {}
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data]) { result in
            guard case .success(let url) = result else { return }
            if toLibrary {
                do { try Container.add(url) } catch { model.alert = describe(error) }
            } else {
                Task { await model.install(url) }
            }
        }
    }
}

/// The eclipse: how long until the first app expires, or how far along a job is.
struct Hero: View {
    @EnvironmentObject var model: Model

    private var next: TrackedApp? { model.apps.min { $0.expires < $1.expires } }

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                if model.busy {
                    Eclipse(fraction: 0.3, width: 9, spinning: true).id("busy")
                    VStack(spacing: 2) {
                        Text("\(Int(model.progress * 100))%")
                            .font(.system(size: 44, weight: .bold).monospacedDigit())
                            .foregroundStyle(Theme.text)
                            .contentTransition(.numericText())
                    }
                } else if let next {
                    Eclipse(fraction: next.freshness(), tint: Theme.light(next.freshness()), width: 9).id("idle")
                    VStack(spacing: 0) {
                        Text(next.shortTime().value)
                            .font(.system(size: 60, weight: .bold).monospacedDigit())
                            .foregroundStyle(Theme.text)
                        Text(next.shortTime().unit).font(.headline).foregroundStyle(Theme.muted)
                    }
                } else {
                    Eclipse(fraction: 1, width: 9).id("empty")
                }
            }
            .frame(width: 184, height: 184)
            .padding(.top, 14)

            Text(caption)
                .font(.headline)
                .foregroundStyle(Theme.text)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var caption: String {
        if model.busy { return model.status.isEmpty ? "Working…" : model.status }
        guard let next else { return "No apps yet" }
        if next.expires < Date() { return "\(next.name) has expired" }
        return "until \(next.name) expires"
    }
}

struct AppRow: View {
    @EnvironmentObject var model: Model
    let app: TrackedApp

    var body: some View {
        HStack(spacing: 16) {
            icon
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.headline).foregroundStyle(Theme.text).lineLimit(2)
                Text(app.problem ?? app.timeLeft())
                    .font(.subheadline)
                    .foregroundStyle(app.problem == nil && app.freshness() > 0.3 ? Theme.muted : Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if !app.isSelf {
                Menu {
                    Button("Stop tracking", systemImage: "eye.slash", role: .destructive) { model.forget(app) }
                } label: {
                    Image(systemName: "ellipsis").font(.headline).foregroundStyle(Theme.muted)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Options for \(app.name)")
            }
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.line))
    }

    private var icon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.raised, lineWidth: 3)
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .trim(from: 0, to: app.freshness())
                .stroke(Theme.light(app.freshness()), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            picture.frame(width: 50, height: 50)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .frame(width: 62, height: 62)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var picture: some View {
        if app.isSelf {
            ZStack { Color.black; Eclipse(fraction: 1, width: 3).padding(11) }
        } else if let data = app.icon, let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            ZStack {
                Theme.raised
                Text(app.name.prefix(1).uppercased()).font(.title2.bold()).foregroundStyle(Theme.flare)
            }
        }
    }
}

struct LibraryCard: View {
    @EnvironmentObject var model: Model
    let openTab: (String) -> Void

    var body: some View {
        Card {
            Heading("Library")
            Note(model.email.isEmpty
                 ? "Install as many apps as you want inside Shadow. Sign in under Setup first, so it can sign them."
                 : "Install as many apps as you want inside Shadow. They don't use a slot and don't expire on their own.")
            Button("Open Library") { openTab("apps") }.buttonStyle(DarkButton())
        }
    }
}

/// Runs any number of apps inside one of the 3 free slots.
struct LiveContainerCard: View {
    @EnvironmentObject var model: Model
    @Environment(\.openURL) private var openURL
    @AppStorage("liveContainerReady") private var sent = false

    var body: some View {
        Card {
            Heading("Unlimited apps")
            if model.liveContainer == nil {
                Note("LiveContainer runs apps inside itself, so they don't count toward the 3-app limit. It takes one slot.")
                if model.ready && !model.busy {
                    Button("Install LiveContainer") { Task { await model.installLiveContainer() } }
                        .buttonStyle(DarkButton())
                }
            } else if sent {
                Note("LiveContainer is ready. Add your IPAs there, and only refresh it here.")
                Button("Open LiveContainer") { openURL(URL(string: "livecontainer://")!) }
                    .buttonStyle(DarkButton())
                if !model.busy {
                    Button("Send certificate again") { Task { await send() } }
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ember)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            } else {
                Note("Open LiveContainer once, come back, then send it your certificate so it can sign the apps inside it.")
                if !model.busy {
                    Button("Send certificate") { Task { await send() } }.buttonStyle(DarkButton())
                }
            }
        }
    }

    private func send() async {
        guard let link = await model.liveContainerCertificateLink() else { return }
        openURL(link) { opened in
            if opened { sent = true } else {
                model.alert = "Couldn't open LiveContainer. Open it once from your Home Screen, then try again."
            }
        }
    }
}

// MARK: Setup

struct SetupView: View {
    @EnvironmentObject var model: Model
    @State private var email = ""
    @State private var password = ""
    @State private var tunnelFile: URL?

    var body: some View {
        Screen(title: "Setup") {
            Note(model.ready ? "Everything is connected. Shadow can install and refresh."
                             : "Do these once, top to bottom.")
            tunnel
            pair
            account
            auto
            if Container.embedded { SettingsCards() }
        }
        .onAppear {
            if tunnelFile == nil { tunnelFile = model.tunnelFile() }
            Task { await model.checkTunnel() }
        }
    }

    private var tunnel: some View {
        StepCard(number: 1, title: "Tunnel", done: model.tunnelOn, summary: "Your iPhone can reach itself.") {
            Note("Send the file to WireGuard, allow the VPN, then switch the tunnel on there. It only connects your iPhone to itself. No traffic leaves it.")
            Link(destination: URL(string: "https://apps.apple.com/app/id1441195209")!) { Text("Get WireGuard (free)") }
                .buttonStyle(DarkButton())
            if let tunnelFile {
                ShareLink(item: tunnelFile) { Text("Send tunnel to WireGuard") }.buttonStyle(DarkButton())
            }
            Button("Check again") { Task { await model.checkTunnel() } }.buttonStyle(DarkButton())
        }
    }

    private var pair: some View {
        StepCard(number: 2, title: "Pair", done: model.paired && !model.pairing, summary: "Shadow can talk to this iPhone.") {
            if model.pairing {
                if let code = model.pairingCode {
                    Note("Type this code into Settings:")
                    Text(code)
                        .font(.system(size: 44, weight: .bold).monospacedDigit())
                        .foregroundStyle(Theme.flare)
                        .frame(maxWidth: .infinity)
                } else {
                    HStack(spacing: 12) {
                        ProgressView().tint(Theme.ember)
                        Note("Waiting for you in Settings…")
                    }
                }
                Note("Settings > Privacy & Security > Developer Mode > Pair with Shadow")
                Button("Cancel") { model.cancelPairing() }.buttonStyle(DarkButton())
            } else {
                Note("On Wi-Fi, tap Start pairing. Then open Settings > Privacy & Security > Developer Mode and choose Pair with Shadow. The code arrives as a notification.")
                Button(model.paired ? "Pair again" : "Start pairing") { Task { await model.pair() } }
                    .buttonStyle(DarkButton())
            }
        }
    }

    private var account: some View {
        StepCard(number: 3, title: "Apple ID", done: !model.email.isEmpty, summary: model.email) {
            if model.email.isEmpty {
                Note("Use a spare Apple ID. Your password stays in this iPhone's Keychain and is only used to sign in to Apple.")
                TextField("", text: $email, prompt: Text("Email").foregroundStyle(Theme.muted))
                    .textContentType(.username).keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .darkField().accessibilityLabel("Email")
                SecureField("", text: $password, prompt: Text("Password").foregroundStyle(Theme.muted))
                    .textContentType(.password)
                    .darkField().accessibilityLabel("Password")
                if model.busy {
                    HStack(spacing: 12) {
                        ProgressView().tint(Theme.ember)
                        Note(model.status.isEmpty ? "Working…" : model.status)
                    }
                } else {
                    Button("Sign in", action: signIn).buttonStyle(BrightButton())
                }
            } else {
                Note("Signed in as \(model.email)")
                Button("Sign out") { if !model.busy { model.forgetAccount() } }
                    .buttonStyle(DarkButton(tint: Theme.danger))
            }
        }
    }

    private func signIn() {
        guard !email.isEmpty, !password.isEmpty else {
            model.alert = "Enter your Apple ID email and password first."
            return
        }
        let (e, p) = (email.trimmingCharacters(in: .whitespaces), password)
        password = ""
        Task { await model.saveAccount(email: e, password: p) }
    }

    private var auto: some View {
        Card {
            Heading("Refresh by itself")
            Note("In Shortcuts, make a daily Time of Day automation set to Run Immediately. Add Set VPN to connect your tunnel, then Refresh All Apps. Pick a time you're on Wi-Fi.")
            Link(destination: URL(string: "shortcuts://")!) { Text("Open Shortcuts") }.buttonStyle(DarkButton())
        }
    }
}

/// Folds itself away once it's done. Tap to open it again.
struct StepCard<Content: View>: View {
    let number: Int
    let title: String
    let done: Bool
    let summary: String
    @ViewBuilder let content: Content
    @State private var opened = false

    var body: some View {
        Card {
            Button { if done { withAnimation(.snappy) { opened.toggle() } } } label: {
                HStack(spacing: 14) {
                    ZStack {
                        Circle().fill(done ? Theme.ember : Theme.raised)
                        if done {
                            Image(systemName: "checkmark").font(.subheadline.bold()).foregroundStyle(Theme.sky)
                        } else {
                            Text("\(number)").font(.subheadline.bold()).foregroundStyle(Theme.text)
                        }
                    }
                    .frame(width: 32, height: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Heading(title)
                        if done { Note(summary) }
                    }
                    Spacer(minLength: 0)
                    if done {
                        Image(systemName: "chevron.down").font(.subheadline.bold()).foregroundStyle(Theme.muted)
                            .rotationEffect(.degrees(opened ? 180 : 0))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(done ? "Done" : "Not done")
            if !done || opened { content }
        }
    }
}

struct CodeView: View {
    @EnvironmentObject var model: Model
    let request: CodeRequest
    @State private var code = ""
    @FocusState private var typing: Bool

    var body: some View {
        Screen(title: "Enter code") {
            Note(request.problem ?? "Apple sent a 6-digit code to your devices.")
            TextField("", text: $code, prompt: Text("000000").foregroundStyle(Theme.raised))
                .keyboardType(.numberPad).textContentType(.oneTimeCode)
                .font(.system(size: 40, weight: .bold).monospacedDigit())
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.text)
                .padding(.vertical, 14)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .focused($typing)
                .accessibilityLabel("6-digit code")
            Button("Continue") {
                if code.count >= 6 { model.answerCode?(.code(code: code)) }
            }
            .buttonStyle(BrightButton())
            Button("Send it to my devices again") { model.answerCode?(.askDevices) }.buttonStyle(DarkButton())
            ForEach(request.phones, id: \.id) { phone in
                Button("Text \(phone.number)") { model.answerCode?(.textMe(phoneId: phone.id)) }
                    .buttonStyle(DarkButton())
            }
            Button("Cancel") { model.answerCode?(.cancel) }.buttonStyle(DarkButton(tint: Theme.danger))
        }
        .onAppear { typing = true }
    }
}

// MARK: Settings

struct SettingsView: View {
    var body: some View {
        Screen(title: "Settings") { SettingsCards() }
    }
}

struct SettingsCards: View {
    @EnvironmentObject var model: Model
    @State private var server = ""
    @State private var replace = false

    private var version: String {
        Bundle(for: Model.self).infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    var body: some View {
        Group {
            Card {
                Heading("Sign-in")
                Note("If Apple refuses your sign-in, reset this and try once more.")
                Button("Reset sign-in data") { if !model.busy { Task { await model.resetSignIn() } } }
                    .buttonStyle(DarkButton())
            }
            Card {
                Heading("Anisette server")
                Note("Supplies the device details Apple expects at sign-in. It never gets your Apple ID or password.")
                TextField("", text: $server, prompt: Text("https://…").foregroundStyle(Theme.muted))
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .darkField().accessibilityLabel("Anisette server address")
                    .onSubmit { if URL(string: server)?.scheme == "https" { model.server = server } }
                if server != Model.defaultServer {
                    Button("Use default") {
                        server = Model.defaultServer
                        model.server = server
                    }
                    .buttonStyle(DarkButton())
                }
            }
            Card {
                Toggle(isOn: $replace) { Heading("Replace old certificate") }
                    .tint(Theme.ember)
                    .onChange(of: replace) { _, now in
                        if now != model.replaceCertificate { model.replaceCertificate = now }
                    }
                Note("Leave this off unless signing fails because you have too many certificates. Your other sideloaded apps, and maybe Shadow, will stop opening until you reinstall them.")
            }
            Note("Shadow \(version)").frame(maxWidth: .infinity)
        }
        .onAppear {
            server = model.server
            replace = model.replaceCertificate
        }
    }
}
