import SwiftUI

struct ConnectionEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LocationStore.self) private var store

    private let existing: Location?
    @State private var name: String
    @State private var conn: Connection
    @State private var password: String
    @State private var privateKey: String
    @State private var passphrase: String
    @State private var portText: String
    @State private var testing = false
    @State private var testResult: String?
    @State private var showKeyImporter = false

    init(existing: Location? = nil) {
        self.existing = existing
        if let existing, case .remote(let c) = existing.kind {
            _name = State(initialValue: existing.name)
            _conn = State(initialValue: c)
            _password = State(initialValue: Keychain.get(c.id.uuidString) ?? "")
            _privateKey = State(initialValue: Keychain.get(c.keyAccount) ?? "")
            _passphrase = State(initialValue: Keychain.get(c.passphraseAccount) ?? "")
            _portText = State(initialValue: c.port.map(String.init) ?? "")
        } else {
            _name = State(initialValue: "")
            _conn = State(initialValue: Connection())
            _password = State(initialValue: "")
            _privateKey = State(initialValue: "")
            _passphrase = State(initialValue: "")
            _portText = State(initialValue: "")
        }
    }

    private var usesKey: Bool { conn.proto == .sftp && conn.authKind == .privateKey }

    private struct KeyStatus {
        let text: String
        let ok: Bool
        let encrypted: Bool
    }

    private var keyStatus: KeyStatus? {
        guard !privateKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        do {
            let info = try SSHKeyParser.inspect(privateKey)
            return KeyStatus(text: "\(info.typeName) key" + (info.isEncrypted ? ", passphrase protected" : ""),
                             ok: true, encrypted: info.isEncrypted)
        } catch {
            return KeyStatus(text: error.localizedDescription, ok: false, encrypted: false)
        }
    }

    private var canSave: Bool {
        guard !conn.host.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        return usesKey ? (keyStatus?.ok ?? false) : true
    }

    var body: some View {
        NavigationStack {
            Form {
                serverSection
                signInSection
                if conn.proto == .sftp {
                    Section {
                        Button("Forget Saved Host Key", role: .destructive) {
                            TrustOnFirstUseValidator.forget(host: conn.host.trimmingCharacters(in: .whitespaces),
                                                            port: Int(portText) ?? 22)
                            testResult = "Saved host key removed. It will be re-learned on the next connection."
                        }
                        .disabled(conn.host.isEmpty)
                    }
                }
                Section {
                    Button {
                        Task { await test() }
                    } label: {
                        HStack {
                            Text("Test Connection")
                            if testing { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(!canSave || testing)
                    if let testResult { Text(testResult).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .onChange(of: conn.proto) { _, newValue in
                if conn.basePath == "/" || conn.basePath == "." || conn.basePath.isEmpty {
                    conn.basePath = newValue == .sftp ? "." : "/"
                }
            }
            .fileImporter(isPresented: $showKeyImporter, allowedContentTypes: [.item]) { result in
                importKey(result)
            }
            .navigationTitle(existing == nil ? "Add Server" : "Edit Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let c = draft()
                        let title = name.trimmingCharacters(in: .whitespaces)
                        store.saveRemote(existing: existing, name: title.isEmpty ? c.host : title,
                                         connection: c, password: password,
                                         privateKey: usesKey ? privateKey : nil,
                                         passphrase: usesKey ? passphrase : nil)
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
        }
    }

    // MARK: Sections

    private var serverSection: some View {
        Section("Server") {
            TextField("Display name", text: $name)
            Picker("Protocol", selection: $conn.proto) {
                ForEach(RemoteProtocol.available) { Text($0.label).tag($0) }
            }
            TextField("Host or IP address", text: $conn.host)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .keyboardType(.URL)
            TextField("Port (optional)", text: $portText).keyboardType(.numberPad)
            if conn.proto == .smb {
                TextField("Share name", text: $conn.share)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            TextField(pathLabel, text: $conn.basePath)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            if conn.proto == .webdav { Toggle("Use HTTPS", isOn: $conn.useTLS) }
        }
    }

    private var signInSection: some View {
        Section {
            TextField("Username", text: $conn.username)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            if conn.proto == .sftp {
                Picker("Method", selection: Binding(get: { conn.authKind }, set: { conn.sshAuth = $0 })) {
                    ForEach(SSHAuthKind.allCases) { Text($0.label).tag($0) }
                }
            }
            if usesKey {
                keyFields
            } else {
                SecureField("Password", text: $password)
            }
        } header: {
            Text("Sign In")
        } footer: {
            if conn.proto == .sftp {
                Text("Use \".\" as the start folder for the account's home folder. vibeXPLR saves the server's host key the first time you connect and warns you if it ever changes. Keys must be in OpenSSH format. ed25519 is recommended: many servers reject RSA keys that use SHA-1 signatures.")
            }
        }
    }

    @ViewBuilder
    private var keyFields: some View {
        if privateKey.isEmpty {
            Button("Import Key File…", systemImage: "key") { showKeyImporter = true }
            ZStack(alignment: .topLeading) {
                if privateKey.isEmpty {
                    Text("…or paste your private key here")
                        .foregroundStyle(.tertiary)
                        .padding(.top, 8).padding(.leading, 5)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $privateKey)
                    .font(.system(.footnote, design: .monospaced))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .frame(minHeight: 100)
            }
        }
        if let status = keyStatus {
            Label(status.text, systemImage: status.ok ? "checkmark.seal" : "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(status.ok ? Color.secondary : Color.red)
            if status.encrypted { SecureField("Key passphrase", text: $passphrase) }
            Button("Remove Key", role: .destructive) { privateKey = ""; passphrase = "" }
        }
    }

    // MARK: Helpers

    private var pathLabel: String {
        switch conn.proto {
        case .smb: return "Folder inside share"
        case .sftp: return "Start folder (. = home)"
        default: return "Path"
        }
    }

    private func draft() -> Connection {
        var c = conn
        c.host = c.host.trimmingCharacters(in: .whitespaces)
        c.port = Int(portText)
        if c.basePath.isEmpty { c.basePath = "/" }
        if c.proto != .sftp { c.sshAuth = nil }
        return c
    }

    private func importKey(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            guard data.count < 64_000, let text = String(data: data, encoding: .utf8) else {
                testResult = "That doesn't look like a private key file."
                return
            }
            privateKey = text
            testResult = nil
        } catch {
            testResult = error.localizedDescription
        }
    }

    private func test() async {
        testing = true
        testResult = nil
        defer { testing = false }
        let c = draft()
        do {
            let backend = try LocationStore.makeRemoteBackend(
                name: name, connection: c, password: password,
                privateKey: usesKey ? privateKey : nil, passphrase: usesKey ? passphrase : nil)
            let items = try await backend.list(backend.rootPath)
            testResult = "Connected. Found \(items.count) item(s)."
        } catch {
            testResult = "Failed: \(error.localizedDescription)"
        }
    }
}
