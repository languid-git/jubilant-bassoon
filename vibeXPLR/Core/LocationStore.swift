import Foundation
import Observation
import UIKit

@Observable @MainActor
final class LocationStore {
    private(set) var locations: [Location] = []

    @ObservationIgnored private var cache: [UUID: FileBackend] = [:]
    @ObservationIgnored private let defaultsKey = "vibexplr.locations.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let saved = try? JSONDecoder().decode([Location].self, from: data) {
            locations = saved
        }
        if !locations.contains(where: { !$0.isRemovable }) {
            let name = UIDevice.current.userInterfaceIdiom == .pad ? "On My iPad" : "On My iPhone"
            locations.insert(Location(name: name, kind: .appStorage), at: 0)
            save()
        }
    }

    // MARK: Backends

    func backend(for location: Location) throws -> FileBackend {
        if let cached = cache[location.id] { return cached }
        let backend = try Self.makeBackend(for: location)
        cache[location.id] = backend
        return backend
    }

    nonisolated static func makeBackend(for location: Location) throws -> FileBackend {
        switch location.kind {
        case .appStorage:
            return LocalBackend.appStorage(name: location.name)
        case .bookmark(let data):
            var stale = false
            let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
            return LocalBackend(name: location.name, rootURL: url, scoped: true)
        case .remote(let connection):
            return try makeRemoteBackend(
                name: location.name,
                connection: connection,
                password: Keychain.get(connection.id.uuidString) ?? "",
                privateKey: Keychain.get(connection.keyAccount),
                passphrase: Keychain.get(connection.passphraseAccount))
        }
    }

    nonisolated static func makeRemoteBackend(name: String, connection: Connection, password: String,
                                              privateKey: String? = nil, passphrase: String? = nil) throws -> FileBackend {
        switch connection.proto {
        case .smb:
            return try SMBBackend(name: name, connection: connection, password: password)
        case .webdav, .ftp:
            return try RemoteProviderBackend(name: name, connection: connection, password: password)
        case .sftp:
            return try SFTPBackend(name: name, connection: connection, password: password,
                                   privateKey: privateKey, passphrase: passphrase)
        }
    }

    // MARK: Editing

    func addFolder(_ url: URL) throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData()
        locations.append(Location(name: url.lastPathComponent, kind: .bookmark(bookmark)))
        save()
    }

    func saveRemote(existing: Location?, name: String, connection: Connection, password: String,
                    privateKey: String? = nil, passphrase: String? = nil) {
        Keychain.set(password, for: connection.id.uuidString)
        if let privateKey, !privateKey.isEmpty {
            Keychain.set(privateKey, for: connection.keyAccount)
            Keychain.set(passphrase ?? "", for: connection.passphraseAccount)
        } else {
            Keychain.remove(connection.keyAccount)
            Keychain.remove(connection.passphraseAccount)
        }
        if var loc = existing, let idx = locations.firstIndex(where: { $0.id == loc.id }) {
            loc.name = name
            loc.kind = .remote(connection)
            locations[idx] = loc
            cache[loc.id] = nil
        } else {
            locations.append(Location(name: name, kind: .remote(connection)))
        }
        save()
    }

    func remove(_ location: Location) {
        guard location.isRemovable else { return }
        if case .remote(let c) = location.kind {
            Keychain.remove(c.id.uuidString)
            Keychain.remove(c.keyAccount)
            Keychain.remove(c.passphraseAccount)
            if c.proto == .sftp { TrustOnFirstUseValidator.forget(host: c.host, port: c.port ?? 22) }
        }
        cache[location.id] = nil
        locations.removeAll { $0.id == location.id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(locations) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}
