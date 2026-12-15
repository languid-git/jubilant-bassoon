import Foundation
import Citadel
import NIOCore
import NIOSSH

// MARK: - Host key trust (trust on first use)

enum HostKeyError: LocalizedError {
    case changed(String)
    var errorDescription: String? {
        switch self {
        case .changed(let host):
            return "The host key for \(host) has changed since you first connected. "
                 + "This can mean someone is intercepting the connection. If the server was "
                 + "reinstalled, edit the server and tap Forget Saved Host Key."
        }
    }
}

/// Remembers each server's host key the first time it is seen and rejects any later change.
struct TrustOnFirstUseValidator: NIOSSHClientServerAuthenticationDelegate, Sendable {
    let host: String
    let port: Int

    static func account(host: String, port: Int) -> String { "hostkey:\(host):\(port)" }
    static func forget(host: String, port: Int) { Keychain.remove(account(host: host, port: port)) }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let account = Self.account(host: host, port: port)
        let presented = String(openSSHPublicKey: hostKey)
        if let known = Keychain.get(account) {
            if known == presented {
                validationCompletePromise.succeed(())
            } else {
                validationCompletePromise.fail(HostKeyError.changed(host))
            }
        } else {
            Keychain.set(presented, for: account)
            validationCompletePromise.succeed(())
        }
    }
}

// MARK: - Backend

final class SFTPBackend: FileBackend, @unchecked Sendable {
    let displayName: String
    let rootPath: String

    private let host: String
    private let port: Int
    private let username: String
    private let password: String
    private let authKind: SSHAuthKind
    private let privateKey: String?
    private let passphrase: String?

    private let lock = NSLock()
    private var ssh: SSHClient?
    private var sftp: SFTPClient?
    private var pending: Task<SFTPClient, Error>?

    private static let chunk: UInt64 = 32_768
    private static let window = 8

    init(name: String, connection c: Connection, password: String,
         privateKey: String? = nil, passphrase: String? = nil) throws {
        guard !c.host.isEmpty, !c.username.isEmpty else {
            throw FileError.invalid("SFTP needs a host and a username.")
        }
        if c.authKind == .privateKey, (privateKey ?? "").isEmpty {
            throw FileError.invalid("Add a private key to this server, or switch to password sign-in.")
        }
        self.authKind = c.authKind
        self.privateKey = privateKey
        self.passphrase = passphrase
        self.displayName = name
        self.host = c.host
        self.port = c.port ?? 22
        self.username = c.username
        self.password = password
        // "." means the account's home folder; SFTP resolves it server-side.
        self.rootPath = c.basePath.isEmpty ? "." : c.basePath
    }

    deinit {
        if let ssh { Task { try? await ssh.close() } }
    }

    // MARK: Session

    private func client() async throws -> SFTPClient {
        let task: Task<SFTPClient, Error> = lock.withLock {
            if let s = sftp, s.isActive { return Task<SFTPClient, Error> { s } }
            if let p = pending { return p }
            let t = Task<SFTPClient, Error> { try await self.openSession() }
            pending = t
            return t
        }
        do {
            let c = try await task.value
            lock.withLock { sftp = c; pending = nil }
            return c
        } catch {
            lock.withLock { pending = nil }
            throw error
        }
    }

    private func openSession() async throws -> SFTPClient {
        let user = username
        let authenticate: @Sendable () -> SSHAuthenticationMethod
        switch authKind {
        case .password:
            let pass = password
            authenticate = { .passwordBased(username: user, password: pass) }
        case .privateKey:
            // Unlocking an encrypted key runs bcrypt, which is slow by design. We're off the main thread here.
            let parsed = try SSHKeyParser.parse(privateKey ?? "", passphrase: passphrase)
            authenticate = { parsed.method(username: user) }
        }
        let settings = SSHClientSettings(
            host: host,
            port: port,
            authenticationMethod: authenticate,
            hostKeyValidator: .custom(TrustOnFirstUseValidator(host: host, port: port))
        )
        let client: SSHClient
        let sftp: SFTPClient
        do {
            client = try await SSHClient.connect(to: settings)
            sftp = try await client.openSFTP()
        } catch let error as SSHClientError {
            switch error {
            case .allAuthenticationOptionsFailed:
                throw FileError.invalid("The server rejected the credentials. Check the username and "
                                        + (authKind == .password ? "password." : "key. Many servers refuse RSA keys that use SHA-1 signatures; try an ed25519 key."))
            case .unsupportedPasswordAuthentication:
                throw FileError.invalid("This server doesn't allow password sign-in. Switch the server to Private Key.")
            case .unsupportedPrivateKeyAuthentication:
                throw FileError.invalid("This server doesn't allow key sign-in. Switch the server to Password.")
            default:
                throw error
            }
        }
        lock.withLock { self.ssh = client }
        return sftp
    }

    // MARK: Listing

    func list(_ path: String) async throws -> [FileItem] {
        let sftp = try await client()
        let names = try await sftp.listDirectory(atPath: path)
        var items: [FileItem] = []
        for name in names {
            for comp in name.components where comp.filename != "." && comp.filename != ".." {
                let full = PathUtil.join(path, comp.filename)
                var isDir = Self.isDirectory(comp)
                if Self.isSymlink(comp) {
                    // stat follows links, so it tells us what the link points to.
                    if let attrs = try? await sftp.getAttributes(at: full), let mode = attrs.permissions {
                        isDir = (mode & 0o170000) == 0o040000
                    }
                }
                items.append(FileItem(
                    path: full,
                    name: comp.filename,
                    isDirectory: isDir,
                    size: isDir ? nil : comp.attributes.size.map { Int64(clamping: $0) },
                    modified: comp.attributes.accessModificationTime?.modificationTime))
            }
        }
        return items
    }

    private static func isDirectory(_ c: SFTPPathComponent) -> Bool {
        if let mode = c.attributes.permissions { return (mode & 0o170000) == 0o040000 }
        return c.longname.hasPrefix("d")
    }

    private static func isSymlink(_ c: SFTPPathComponent) -> Bool {
        if let mode = c.attributes.permissions { return (mode & 0o170000) == 0o120000 }
        return c.longname.hasPrefix("l")
    }

    // MARK: Mutations

    func makeDirectory(named name: String, in directory: String) async throws {
        let sftp = try await client()
        try await sftp.createDirectory(atPath: PathUtil.join(directory, name))
    }

    func delete(_ item: FileItem) async throws {
        let sftp = try await client()
        try await deleteRecursive(item.path, isDirectory: item.isDirectory, using: sftp)
    }

    private func deleteRecursive(_ path: String, isDirectory: Bool, using sftp: SFTPClient) async throws {
        guard isDirectory else { try await sftp.remove(at: path); return }
        for child in try await list(path) {
            try await deleteRecursive(child.path, isDirectory: child.isDirectory, using: sftp)
        }
        try await sftp.rmdir(at: path)
    }

    func rename(_ item: FileItem, to newName: String) async throws {
        let sftp = try await client()
        try await sftp.rename(at: item.path, to: PathUtil.join(PathUtil.parent(item.path), newName))
    }

    func move(_ item: FileItem, toDirectory directory: String) async throws {
        let sftp = try await client()
        try await sftp.rename(at: item.path, to: PathUtil.join(directory, item.name))
    }

    // MARK: Transfers (pipelined: several 32 KB requests in flight to hide latency)

    func download(_ item: FileItem, to localURL: URL,
                  progress: @escaping @Sendable (Double) -> Void) async throws {
        let sftp = try await client()
        let fm = FileManager.default
        try? fm.removeItem(at: localURL)
        guard fm.createFile(atPath: localURL.path, contents: nil) else {
            throw FileError.invalid("Couldn't create the local file.")
        }
        let out = try FileHandle(forWritingTo: localURL)
        defer { try? out.close() }

        // Prefer the size from the listing; fall back to asking the server.
        var size = item.size.map { UInt64(max($0, 0)) }
        if size == nil { size = try await sftp.getAttributes(at: item.path).size }
        let total = size ?? 0
        let chunk = Self.chunk, window = Self.window
        if total == 0 { progress(1); return }

        try await sftp.withFile(filePath: item.path, flags: .read) { file in
            try await withThrowingTaskGroup(of: (UInt64, [UInt8]).self) { group in
                var nextOffset: UInt64 = 0
                var inflight = 0
                var written: UInt64 = 0

                func enqueue() {
                    let start = nextOffset
                    let end = min(start + chunk, total)
                    nextOffset = end
                    inflight += 1
                    group.addTask {
                        var bytes: [UInt8] = []
                        var off = start
                        while off < end {
                            var buf = try await file.read(from: off, length: UInt32(end - off))
                            let n = buf.readableBytes
                            if n == 0 { break }                       // EOF earlier than expected
                            bytes += buf.readBytes(length: n) ?? []
                            off += UInt64(n)
                        }
                        return (start, bytes)
                    }
                }

                while nextOffset < total && inflight < window { enqueue() }
                while let (offset, bytes) = try await group.next() {
                    inflight -= 1
                    try out.seek(toOffset: offset)
                    try out.write(contentsOf: Data(bytes))
                    written += UInt64(bytes.count)
                    progress(min(Double(written) / Double(total), 1))
                    if nextOffset < total { enqueue() }
                }
            }
        }
    }

    func upload(from localURL: URL, named name: String, toDirectory directory: String,
                progress: @escaping @Sendable (Double) -> Void) async throws {
        let sftp = try await client()
        let input = try FileHandle(forReadingFrom: localURL)
        defer { try? input.close() }
        let total = Double((try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let window = Self.window
        let slice = 32_000

        try await sftp.withFile(filePath: PathUtil.join(directory, name),
                                flags: [.write, .create, .truncate]) { file in
            try await withThrowingTaskGroup(of: Int.self) { group in
                var offset: UInt64 = 0
                var inflight = 0
                var sent = 0

                while let data = try input.read(upToCount: slice), !data.isEmpty {
                    var buffer = ByteBuffer()
                    buffer.writeBytes(data)
                    let payload = buffer
                    let at = offset
                    offset += UInt64(data.count)
                    group.addTask {
                        try await file.write(payload, at: at)
                        return payload.readableBytes
                    }
                    inflight += 1
                    if inflight >= window, let n = try await group.next() {
                        inflight -= 1
                        sent += n
                        progress(total > 0 ? min(Double(sent) / total, 1) : 0)
                    }
                }
                while let n = try await group.next() {
                    sent += n
                    progress(total > 0 ? min(Double(sent) / total, 1) : 1)
                }
            }
        }
        progress(1)
    }
}
