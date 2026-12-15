import Foundation
import Crypto
import Citadel

enum SSHKeyError: LocalizedError {
    case unsupportedFormat
    case unsupportedType(String)
    case passphraseRequired
    case wrongPassphrase

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            return "Only OpenSSH-format private keys are supported (the file starts with "
                 + "-----BEGIN OPENSSH PRIVATE KEY-----). Convert an older PEM key with "
                 + "ssh-keygen -p -o -f <keyfile>. For PuTTY .ppk files, use PuTTYgen > Conversions > "
                 + "Export OpenSSH key (force new file format)."
        case .unsupportedType(let type):
            return "\(type) keys aren't supported yet. Use an ed25519 or RSA key."
        case .passphraseRequired:
            return "This key is passphrase protected. Enter its passphrase."
        case .wrongPassphrase:
            return "Couldn't unlock the key. Check the passphrase."
        }
    }
}

/// A parsed private key, ready to authenticate with. Each call to `method` returns a fresh
/// authentication object because Citadel's objects are single-use.
struct ParsedKey: @unchecked Sendable {
    enum Storage {
        case ed25519(Curve25519.Signing.PrivateKey)
        case rsa(Insecure.RSA.PrivateKey)
    }
    let storage: Storage

    func method(username: String) -> SSHAuthenticationMethod {
        switch storage {
        case .ed25519(let key): return .ed25519(username: username, privateKey: key)
        case .rsa(let key): return .rsa(username: username, privateKey: key)
        }
    }
}

enum SSHKeyParser {
    struct Info {
        let typeName: String
        let isEncrypted: Bool
    }

    private static let header = "-----BEGIN OPENSSH PRIVATE KEY-----"
    private static let footer = "-----END OPENSSH PRIVATE KEY-----"

    static func normalize(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Cheap, non-decrypting inspection used by the editor to show what was pasted or imported.
    static func inspect(_ text: String) throws -> Info {
        let key = normalize(text)
        guard key.hasPrefix(header), key.hasSuffix(footer) else { throw SSHKeyError.unsupportedFormat }
        let type: SSHKeyType
        do { type = try SSHKeyDetection.detectPrivateKeyType(from: key) } catch { throw SSHKeyError.unsupportedFormat }
        let name: String
        switch type {
        case .ed25519: name = "ed25519"
        case .rsa: name = "RSA"
        default: throw SSHKeyError.unsupportedType(type.description)
        }
        return Info(typeName: name, isEncrypted: isEncrypted(key))
    }

    static func parse(_ text: String, passphrase: String?) throws -> ParsedKey {
        let key = normalize(text)
        let info = try inspect(key)
        var decryption: Data?
        if info.isEncrypted {
            guard let passphrase, !passphrase.isEmpty else { throw SSHKeyError.passphraseRequired }
            decryption = Data(passphrase.utf8)
        }
        do {
            if info.typeName == "ed25519" {
                return ParsedKey(storage: .ed25519(try Curve25519.Signing.PrivateKey(sshEd25519: key, decryptionKey: decryption)))
            } else {
                return ParsedKey(storage: .rsa(try Insecure.RSA.PrivateKey(sshRsa: key, decryptionKey: decryption)))
            }
        } catch {
            throw info.isEncrypted ? SSHKeyError.wrongPassphrase : SSHKeyError.unsupportedFormat
        }
    }

    /// OpenSSH keys start with "openssh-key-v1\0" followed by the cipher name ("none" when unencrypted).
    private static func isEncrypted(_ key: String) -> Bool {
        let body = key.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        guard let data = Data(base64Encoded: body) else { return false }
        let magic = Array("openssh-key-v1\0".utf8)
        let bytes = [UInt8](data)
        guard bytes.count > magic.count + 4, Array(bytes.prefix(magic.count)) == magic else { return false }
        var i = magic.count
        let length = bytes[i..<i + 4].reduce(0) { ($0 << 8) | Int($1) }
        i += 4
        guard length >= 0, i + length <= bytes.count else { return false }
        return String(decoding: bytes[i..<i + length], as: UTF8.self) != "none"
    }
}
