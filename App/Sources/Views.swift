import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        TabView {
            AppsView().tabItem { Label("Apps", systemImage: "leaf.fill") }
            SetupView().tabItem { Label("Setup", systemImage: "checklist") }
            SettingsView().tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .alert("Evergreen", isPresented: Binding(
            get: { model.alert != nil },
            set: { if !$0 { model.alert = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alert ?? "")
        }
        .sheet(item: $model.codeRequest) { request in
            CodeView(request: request).interactiveDismissDisabled()
        }
    }
}

// MARK: Apps

struct AppsView: View {
    @EnvironmentObject var model: Model
    @State private var picking = false

    var body: some View {
        NavigationStack {
            List {
                if !model.ready {
                    Section {
                        Label("Finish Setup before installing or refreshing.", systemImage: "exclamationmark.circle")
                    }
                }
                Section {
                    ForEach(model.apps) { app in
                        AppRow(app: app)
                            .swipeActions {
                                if !app.isSelf {
                                    Button("Stop tracking", role: .destructive) { model.forget(app) }
                                }
                            }
                    }
                } footer: {
                    if !model.apps.isEmpty {
                        Text("Free Apple IDs allow 3 sideloaded apps, and Evergreen is one of them. Don't delete an expired app: refresh it and your data stays.")
                    }
                }
            }
            .overlay {
                if model.apps.isEmpty {
                    ContentUnavailableView("No apps yet", systemImage: "leaf",
                                           description: Text("Tap + and pick an IPA from Files."))
                }
            }
            .navigationTitle("Evergreen")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { picking = true } label: { Label("Install IPA", systemImage: "plus") }
                        .disabled(model.busy)
                }
            }
            .safeAreaInset(edge: .bottom) { ActionBar() }
            .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data]) { result in
                if case .success(let url) = result { Task { await model.install(url) } }
            }
        }
    }
}

struct AppRow: View {
    let app: TrackedApp

    private var tint: Color {
        let left = app.freshness()
        return left > 0.4 ? .green : left > 0.15 ? .orange : .red
    }

    var body: some View {
        HStack(spacing: 14) {
            icon
            VStack(alignment: .leading, spacing: 5) {
                Text(app.name).font(.headline)
                ProgressView(value: app.freshness()).tint(tint)
                Text(app.problem ?? app.timeLeft())
                    .font(.subheadline)
                    .foregroundStyle(app.problem == nil ? Color.secondary : Color.red)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var icon: some View {
        if let data = app.icon, let image = UIImage(data: data) {
            Image(uiImage: image).resizable().frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 12))
        } else {
            RoundedRectangle(cornerRadius: 12).fill(Color.green.opacity(0.18))
                .frame(width: 52, height: 52)
                .overlay(Image(systemName: app.isSelf ? "leaf.fill" : "app.fill").foregroundStyle(.green))
        }
    }
}

struct ActionBar: View {
    @EnvironmentObject var model: Model

    var body: some View {
        VStack(spacing: 10) {
            if model.busy {
                ProgressView(value: model.progress)
                Text(model.status.isEmpty ? "Working…" : model.status)
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                Button { Task { await model.refreshFromScreen() } } label: {
                    Label("Refresh All", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.apps.isEmpty)
            }
        }
        .padding()
        .background(.bar)
    }
}

// MARK: Setup

struct SetupView: View {
    @EnvironmentObject var model: Model
    @State private var email = ""
    @State private var password = ""
    @State private var tunnelFile: URL?

    var body: some View {
        NavigationStack {
            Form {
                tunnelSection
                pairSection
                accountSection
                autoSection
            }
            .navigationTitle("Setup")
            .onAppear {
                if tunnelFile == nil { tunnelFile = model.tunnelFile() }
                Task { await model.checkTunnel() }
            }
        }
    }

    private var tunnelSection: some View {
        Section {
            StepTitle("1. Tunnel", done: model.tunnelOn)
            Link("Get WireGuard (free)", destination: URL(string: "https://apps.apple.com/app/id1441195209")!)
            if let tunnelFile {
                ShareLink("Send Evergreen.conf to WireGuard", item: tunnelFile)
            }
            Button("Check again") { Task { await model.checkTunnel() } }
        } footer: {
            Text("Share the file to WireGuard, allow the VPN, then turn on Evergreen there. It only connects your iPhone to itself. No traffic leaves it.")
        }
    }

    private var pairSection: some View {
        Section {
            StepTitle("2. Pair", done: model.paired)
            if model.pairing {
                if let code = model.pairingCode {
                    LabeledContent("Code") { Text(code).font(.title2.monospacedDigit().bold()) }
                } else {
                    LabeledContent("Waiting for Settings…") { ProgressView() }
                }
                Button("Cancel", role: .cancel) { model.cancelPairing() }
            } else {
                Button(model.paired ? "Pair again" : "Start pairing") { Task { await model.pair() } }
                    .disabled(model.busy)
            }
        } footer: {
            Text("Tap Start pairing on Wi-Fi, then open Settings > Privacy & Security > Developer Mode and choose Pair with Evergreen. The code arrives as a notification.")
        }
    }

    private var accountSection: some View {
        Section {
            StepTitle("3. Apple ID", done: !model.email.isEmpty)
            if model.email.isEmpty {
                TextField("Email", text: $email)
                    .textContentType(.username).keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Password", text: $password).textContentType(.password)
                Button("Sign in") {
                    let (e, p) = (email.trimmingCharacters(in: .whitespaces), password)
                    password = ""
                    Task { await model.saveAccount(email: e, password: p) }
                }
                .disabled(email.isEmpty || password.isEmpty || model.busy)
                if model.busy { LabeledContent(model.status) { ProgressView() } }
            } else {
                LabeledContent("Signed in", value: model.email)
                Button("Sign out", role: .destructive) { model.forgetAccount() }.disabled(model.busy)
            }
        } footer: {
            Text("Use a spare Apple ID. Your password is kept in this iPhone's Keychain so refreshes can run alone. It's only used to sign in to Apple.")
        }
    }

    private var autoSection: some View {
        Section {
            Text("4. Auto refresh").font(.headline)
            Link("Open Shortcuts", destination: URL(string: "shortcuts://")!)
        } footer: {
            Text("Make a daily Time of Day automation set to Run Immediately. Add Set VPN to connect Evergreen, then Refresh All Apps. Pick a time you're on Wi-Fi.")
        }
    }
}

struct StepTitle: View {
    let title: String
    let done: Bool

    init(_ title: String, done: Bool) {
        self.title = title
        self.done = done
    }

    var body: some View {
        HStack {
            Text(title).font(.headline)
            Spacer()
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? Color.green : Color.secondary)
                .accessibilityLabel(done ? "Done" : "Not done")
        }
    }
}

struct CodeView: View {
    @EnvironmentObject var model: Model
    let request: CodeRequest
    @State private var code = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("6-digit code", text: $code)
                        .keyboardType(.numberPad).textContentType(.oneTimeCode)
                        .font(.title2.monospacedDigit())
                    Button("Continue") { model.answerCode?(.code(code: code)) }.disabled(code.count < 6)
                } footer: {
                    Text(request.problem ?? "Apple sent a code to your devices.")
                }
                Section("Didn't get it?") {
                    Button("Send to my devices") { model.answerCode?(.askDevices) }
                    ForEach(request.phones, id: \.id) { phone in
                        Button("Text \(phone.number)") { model.answerCode?(.textMe(phoneId: phone.id)) }
                    }
                }
            }
            .navigationTitle("Apple ID code")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.answerCode?(.cancel) }
                }
            }
        }
    }
}

// MARK: Settings

struct SettingsView: View {
    @EnvironmentObject var model: Model
    @State private var server = ""
    @State private var replace = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://…", text: $server)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit { if URL(string: server)?.scheme == "https" { model.server = server } }
                    Button("Use default") {
                        server = Model.defaultServer
                        model.server = server
                    }
                } header: {
                    Text("Anisette server")
                } footer: {
                    Text("Supplies the device details Apple expects at sign-in. It never gets your Apple ID or password.")
                }
                Section {
                    Toggle("Replace old certificate", isOn: $replace)
                        .onChange(of: replace) { _, now in
                            if now != model.replaceCertificate { model.replaceCertificate = now }
                        }
                } footer: {
                    Text("Turn on only if signing fails because you have too many certificates. Apps signed by SideStore, SideInstaller or other tools will stop opening until you reinstall them, and that can include Evergreen.")
                }
                Section {
                    Button("Reset sign-in data") { Task { await model.resetSignIn() } }.disabled(model.busy)
                }
            }
            .navigationTitle("Settings")
            .onAppear {
                server = model.server
                replace = model.replaceCertificate
            }
        }
    }
}
