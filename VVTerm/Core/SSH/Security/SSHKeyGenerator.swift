import Foundation

// MARK: - SSH Key Type

nonisolated enum SSHKeyType: String, CaseIterable, Identifiable, Codable {
    case composite
    case ed25519
    case rsa4096

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .composite: return "ML-DSA-44 + Ed25519"
        case .ed25519: return String(localized: "Ed25519")
        case .rsa4096: return String(localized: "RSA 4096")
        }
    }

    var description: String {
        switch self {
        case .composite: return String(localized: "Requires OpenSSH 10.6 or a compatible server.")
        case .ed25519: return String(localized: "Modern, fast, and secure. Recommended for most uses.")
        case .rsa4096: return String(localized: "Wide compatibility with older systems.")
        }
    }

    var algorithmName: String {
        switch self {
        case .composite: return "ssh-mldsa44-ed25519"
        case .ed25519: return "ssh-ed25519"
        case .rsa4096: return "ssh-rsa"
        }
    }
}

// MARK: - Generated Key Result

nonisolated struct GeneratedSSHKey {
    let privateKey: Data
    let publicKey: String
}

// MARK: - SSH Key Generator

nonisolated enum SSHKeyGeneratorError: LocalizedError {
    case keyGenerationFailed
    case encodingFailed
    case rsaExportFailed
    case invalidKeyData

    var errorDescription: String? {
        switch self {
        case .keyGenerationFailed: return String(localized: "Failed to generate SSH key")
        case .encodingFailed: return String(localized: "Failed to encode key data")
        case .rsaExportFailed: return String(localized: "Failed to export RSA key")
        case .invalidKeyData: return String(localized: "Invalid key data")
        }
    }
}

nonisolated enum SSHKeyGenerator {
    static let maximumKeyBytes = 256 * 1024

    static func generate(type: SSHKeyType, comment: String = "", passphrase: String?) throws -> GeneratedSSHKey {
        try validate(passphrase)
        guard comment.utf8.count <= 1024, !comment.contains(where: \.isNewline), !comment.utf8.contains(0) else {
            throw SSHKeyGeneratorError.encodingFailed
        }

        guard let key = vvssh_generate(type.algorithmName, comment) else {
            throw SSHKeyGeneratorError.keyGenerationFailed
        }
        defer { vvssh_free(key) }
        let suffix = comment.isEmpty ? "" : " " + comment
        return try GeneratedSSHKey(privateKey: export(key, passphrase: passphrase),
                                   publicKey: publicLine(key) + suffix)
    }

    static func inspect(_ pem: Data, passphrase: String?) throws -> GeneratedSSHKey {
        let key = try read(pem, passphrase: passphrase, importing: true)
        defer { vvssh_free(key) }
        return try GeneratedSSHKey(privateKey: pem, publicKey: publicLine(key))
    }

    /// Only the two unencrypted formats written by earlier releases are eligible.
    static func protectLegacy(_ pem: Data, type: SSHKeyType, publicKey: String, passphrase: String) throws -> Data? {
        guard !passphrase.isEmpty,
              (type == .ed25519 && pem.starts(with: "-----BEGIN OPENSSH PRIVATE KEY-----".utf8)) ||
              (type == .rsa4096 && pem.starts(with: "-----BEGIN RSA PRIVATE KEY-----".utf8)) else { return nil }
        try validate(passphrase)
        let file = try normalized(pem)
        var locked = false
        let key = file.withUnsafeBytes { vvssh_read($0.baseAddress, $0.count, "", false, &locked) }
        if locked { return nil }
        guard let key else { throw SSHKeyGeneratorError.invalidKeyData }
        defer { vvssh_free(key) }
        let identity = try publicLine(key)
        guard identity.hasPrefix(type.algorithmName + " "),
              publicKey == identity || publicKey.hasPrefix(identity + " ") else {
            throw SSHKeyGeneratorError.invalidKeyData
        }
        let encrypted = try export(key, passphrase: passphrase)
        guard try inspect(encrypted, passphrase: passphrase).publicKey == identity else {
            throw SSHKeyGeneratorError.invalidKeyData
        }
        return encrypted
    }

    static func authenticate(session: OpaquePointer, username: String, privateKey: Data,
                             publicKey: Data?, passphrase: String?) throws -> Int32 {
        let key = try read(privateKey, passphrase: passphrase, importing: false)
        defer { vvssh_free(key) }
        guard let publicKey, !publicKey.isEmpty else {
            return vvssh_authenticate(key, session, username, nil)
        }
        guard publicKey.count <= maximumKeyBytes, !publicKey.contains(0),
              let line = String(data: publicKey, encoding: .utf8) else {
            throw SSHKeyGeneratorError.invalidKeyData
        }
        return vvssh_authenticate(key, session, username, line.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func algorithmHint(_ pem: Data) -> String? {
        if pem.starts(with: "-----BEGIN RSA PRIVATE KEY-----".utf8) { return "RSA" }
        if pem.starts(with: "-----BEGIN EC PRIVATE KEY-----".utf8) { return "ECDSA" }
        guard let file = try? normalized(pem),
              let name = file.withUnsafeBytes({ vvssh_algorithm($0.baseAddress, $0.count) }) else { return nil }
        let algorithm = String(cString: name)
        if algorithm == SSHKeyType.composite.algorithmName { return SSHKeyType.composite.displayName }
        if algorithm == SSHKeyType.ed25519.algorithmName { return SSHKeyType.ed25519.displayName }
        return algorithm
    }

    private static func read(_ pem: Data, passphrase: String?, importing: Bool) throws -> OpaquePointer {
        try validate(passphrase)
        let file = try normalized(pem)
        guard let key = file.withUnsafeBytes({
            vvssh_read($0.baseAddress, $0.count, passphrase ?? "", importing, nil)
        }) else { throw SSHKeyGeneratorError.invalidKeyData }
        return key
    }

    // Accept pasted keys without a final newline. Reject extra blocks because
    // OpenSSH stops at the first end marker and would ignore the rest.
    private static func normalized(_ pem: Data) throws -> Data {
        guard !pem.isEmpty, pem.count <= maximumKeyBytes, !pem.contains(0),
              let text = String(data: pem, encoding: .utf8) else {
            throw SSHKeyGeneratorError.invalidKeyData
        }
        let lines = text.split(whereSeparator: \.isNewline)
        guard let header = lines.first,
              ["-----BEGIN OPENSSH PRIVATE KEY-----", "-----BEGIN RSA PRIVATE KEY-----",
               "-----BEGIN EC PRIVATE KEY-----", "-----BEGIN PRIVATE KEY-----",
               "-----BEGIN ENCRYPTED PRIVATE KEY-----"].contains(String(header)),
              lines.last == Substring(header.replacingOccurrences(of: "BEGIN", with: "END")),
              !lines.dropFirst().dropLast().contains(where: { $0.hasPrefix("-----") }) else {
            throw SSHKeyGeneratorError.invalidKeyData
        }
        if pem.last == 10 && !pem.contains(13) { return pem }
        return Data((text.replacingOccurrences(of: "\r\n", with: "\n") + "\n").utf8)
    }

    private static func export(_ key: OpaquePointer, passphrase: String?) throws -> Data {
        var count = 0
        guard let bytes = vvssh_export(key, passphrase ?? "", &count),
              (1...maximumKeyBytes).contains(count) else { throw SSHKeyGeneratorError.encodingFailed }
        return Data(bytes: bytes, count: count)
    }

    private static func publicLine(_ key: OpaquePointer) throws -> String {
        guard let line = vvssh_public(key) else { throw SSHKeyGeneratorError.encodingFailed }
        defer { free(line) }
        return String(cString: line)
    }

    private static func validate(_ passphrase: String?) throws {
        guard let passphrase else { return }
        guard !passphrase.utf8.contains(0), passphrase.utf8.count <= 1023 else {
            throw SSHKeyGeneratorError.invalidKeyData
        }
    }
}
