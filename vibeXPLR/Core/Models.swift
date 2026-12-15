import Foundation
import UniformTypeIdentifiers

enum FileError: LocalizedError {
    case unsupported(String)
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let m), .invalid(let m): return m
        }
    }
}

enum PathUtil {
    static func join(_ base: String, _ name: String) -> String {
        base.hasSuffix("/") ? base + name : base + "/" + name
    }
    static func parent(_ path: String) -> String {
        let p = (path as NSString).deletingLastPathComponent
        return p.isEmpty ? "/" : p
    }
}

struct FileItem: Identifiable, Hashable, Sendable {
    let path: String
    let name: String
    let isDirectory: Bool
    let size: Int64?
    let modified: Date?

    var id: String { path }
    var ext: String { (name as NSString).pathExtension.lowercased() }

    enum Kind { case folder, audio, video, image, archive, document, other }

    var kind: Kind {
        if isDirectory { return .folder }
        if ext == "zip" { return .archive }
        guard let t = UTType(filenameExtension: ext) else { return .other }
        if t.conforms(to: .audio) { return .audio }
        if t.conforms(to: .movie) || t.conforms(to: .video) { return .video }
        if t.conforms(to: .image) { return .image }
        if t.conforms(to: .zip) { return .archive }
        return .document
    }

    var symbolName: String {
        switch kind {
        case .folder: return "folder.fill"
        case .audio: return "music.note"
        case .video: return "film"
        case .image: return "photo"
        case .archive: return "doc.zipper"
        case .document: return "doc.text"
        case .other: return "doc"
        }
    }

    var subtitle: String {
        var parts: [String] = []
        if !isDirectory, let size, size >= 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        if let modified {
            parts.append(modified.formatted(date: .abbreviated, time: .shortened))
        }
        return parts.joined(separator: " · ")
    }
}

enum RemoteProtocol: String, Codable, CaseIterable, Identifiable {
    case smb, webdav, ftp, sftp
    var id: String { rawValue }

    var label: String {
        switch self {
        case .smb: return "SMB"
        case .webdav: return "WebDAV"
        case .ftp: return "FTP"
        case .sftp: return "SFTP"
        }
    }
    static var available: [RemoteProtocol] { [.smb, .webdav, .ftp, .sftp] }
}

enum SSHAuthKind: String, Codable, CaseIterable, Identifiable {
    case password, privateKey
    var id: String { rawValue }
    var label: String { self == .password ? "Password" : "Private Key" }
}

struct Connection: Codable, Hashable, Identifiable {
    var id = UUID()
    var proto: RemoteProtocol = .smb
    var host = ""
    var port: Int?
    var share = ""          // SMB only
    var basePath = "/"
    var username = ""
    var useTLS = true       // WebDAV only
    var sshAuth: SSHAuthKind?   // SFTP only; nil means password

    var authKind: SSHAuthKind { sshAuth ?? .password }
    var keyAccount: String { "sshkey:\(id.uuidString)" }
    var passphraseAccount: String { "sshpass:\(id.uuidString)" }
}

struct Location: Identifiable, Codable, Hashable {
    enum Kind: Codable, Hashable {
        case appStorage
        case bookmark(Data)
        case remote(Connection)
    }

    var id = UUID()
    var name: String
    var kind: Kind

    var systemImage: String {
        switch kind {
        case .appStorage: return "iphone"
        case .bookmark: return "folder"
        case .remote(let c):
            return c.proto == .webdav ? "globe" : "externaldrive.connected.to.line.below"
        }
    }

    var isRemovable: Bool {
        if case .appStorage = kind { return false }
        return true
    }
}
