import Foundation
import CryptoKit
import Security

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

        let algorithm = Data(type.algorithmName.utf8).sshField
        let publicBlob: Data
        let fields: Data
        switch type {
        case .composite:
            let seeds = Data((0..<64).map { _ in UInt8.random(in: .min ... .max) })
            publicBlob = try compositePublic(seeds)
            fields = publicBlob + seeds.sshField
        case .ed25519:
            let key = Curve25519.Signing.PrivateKey()
            let pub = key.publicKey.rawRepresentation
            publicBlob = algorithm + pub.sshField
            fields = publicBlob + (key.rawRepresentation + pub).sshField
        case .rsa4096:
            let attributes: [String: Any] = [
                kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                kSecAttrKeySizeInBits as String: 4096
            ]
            guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil),
                  let der = SecKeyCopyExternalRepresentation(key, nil) as Data? else {
                throw SSHKeyGeneratorError.rsaExportFailed
            }
            (publicBlob, fields) = try rsaFields(der)
        }
        let pem = try OpenSSHPrivateKey.encode(
            publicBlob: publicBlob, fields: fields + Data(comment.utf8).sshField, passphrase: passphrase
        )
        let suffix = comment.isEmpty ? "" : " " + comment
        return GeneratedSSHKey(privateKey: pem, publicKey: try publicLine(publicBlob) + suffix)
    }

    static func inspect(_ pem: Data, passphrase: String?) throws -> GeneratedSSHKey {
        try validate(passphrase)
        guard !pem.isEmpty, pem.count <= maximumKeyBytes, !pem.contains(0) else {
            throw SSHKeyGeneratorError.invalidKeyData
        }
        let file = try openSSHFile(pem)
        let encrypted: Bool
        if let file {
            encrypted = file.isEncrypted
        } else {
            // PEM decoders will also accept an unnecessary passphrase. Do not
            // describe a plaintext key as protected in the saved key list.
            let lines = String(decoding: pem, as: UTF8.self).split(whereSeparator: \.isNewline)
            guard let header = lines.first,
                  ["-----BEGIN RSA PRIVATE KEY-----", "-----BEGIN EC PRIVATE KEY-----",
                   "-----BEGIN PRIVATE KEY-----", "-----BEGIN ENCRYPTED PRIVATE KEY-----"].contains(String(header)),
                  lines.last == Substring(header.replacingOccurrences(of: "BEGIN", with: "END")),
                  !lines.dropFirst().contains(where: { $0.hasPrefix("-----BEGIN ") }) else {
                throw SSHKeyGeneratorError.invalidKeyData
            }
            encrypted = header == "-----BEGIN ENCRYPTED PRIVATE KEY-----" ||
                lines.dropFirst().first == "Proc-Type: 4,ENCRYPTED"
        }
        guard encrypted == (passphrase?.isEmpty == false) else { throw SSHKeyGeneratorError.invalidKeyData }
        if let file, try compositeSeeds(file, passphrase: passphrase) != nil {
            return GeneratedSSHKey(privateKey: pem, publicKey: try publicLine(file.publicBlob))
        }
        // Use the same decoder as the SSH transport for classical OpenSSH and PEM keys.
        try LibSSH2Runtime.ensureInitialized()
        var blob = Data(count: 16 * 1024)
        let count = blob.withUnsafeMutableBytes { output in
            pem.withUnsafeBytes { input in
                vvssh_public(input.baseAddress, input.count, passphrase ?? "",
                             output.bindMemory(to: UInt8.self).baseAddress, output.count)
            }
        }
        guard count > 0 else { throw SSHKeyGeneratorError.invalidKeyData }
        blob.count = count
        guard file == nil || file?.publicBlob == blob else { throw SSHKeyGeneratorError.invalidKeyData }
        return GeneratedSSHKey(privateKey: pem, publicKey: try publicLine(blob))
    }

    /// Only the two unencrypted formats written by earlier releases are eligible.
    static func protectLegacy(_ pem: Data, type: SSHKeyType, publicKey: String, passphrase: String) throws -> Data? {
        guard !passphrase.isEmpty else { return nil }
        try validate(passphrase)
        let fields: Data
        let blob: Data
        if let file = try openSSHFile(pem) {
            guard !file.isEncrypted, type == .ed25519 else { return nil }
            let (secret, comment) = try file.secret(for: type.algorithmName, passphrase: nil)
            let signingKey = try Curve25519.Signing.PrivateKey(rawRepresentation: secret.prefix(32))
            let pub = signingKey.publicKey.rawRepresentation
            blob = Data(type.algorithmName.utf8).sshField + pub.sshField
            guard secret.suffix(32) == pub, file.publicBlob == blob else {
                throw SSHKeyGeneratorError.invalidKeyData
            }
            fields = blob + secret.sshField + comment.sshField
        } else if type == .rsa4096, pem.starts(with: "-----BEGIN RSA PRIVATE KEY-----".utf8) {
            let der = try OpenSSHPrivateKey.decodePEM(
                pem, header: "-----BEGIN RSA PRIVATE KEY-----", footer: "-----END RSA PRIVATE KEY-----"
            )
            let (pub, rsa) = try rsaFields(der)
            blob = pub
            fields = rsa + Data().sshField
        } else {
            return nil
        }
        let identity = try publicLine(blob)
        guard publicKey == identity || publicKey.hasPrefix(identity + " ") else {
            throw SSHKeyGeneratorError.invalidKeyData
        }
        let encrypted = try OpenSSHPrivateKey.encode(publicBlob: blob, fields: fields, passphrase: passphrase)
        guard try inspect(encrypted, passphrase: passphrase).publicKey == identity else {
            throw SSHKeyGeneratorError.invalidKeyData
        }
        return encrypted
    }

    static func algorithmHint(_ pem: Data) -> String? {
        if let file = try? openSSHFile(pem), let line = try? publicLine(file.publicBlob) {
            let name = line.prefix { $0 != " " }
            if name == SSHKeyType.composite.algorithmName { return SSHKeyType.composite.displayName }
            if name == SSHKeyType.ed25519.algorithmName { return SSHKeyType.ed25519.displayName }
            return String(name)
        }
        if pem.starts(with: "-----BEGIN RSA PRIVATE KEY-----".utf8) { return "RSA" }
        if pem.starts(with: "-----BEGIN EC PRIVATE KEY-----".utf8) { return "ECDSA" }
        return nil
    }

    static func openSSHFile(_ pem: Data) throws -> OpenSSHPrivateKey? {
        guard pem.count <= maximumKeyBytes else { throw SSHKeyGeneratorError.invalidKeyData }
        guard pem.starts(with: OpenSSHPrivateKey.header.utf8) else { return nil }
        return try OpenSSHPrivateKey(pem)
    }

    static func compositeSeeds(_ file: OpenSSHPrivateKey, passphrase: String?) throws -> Data? {
        let algorithm = SSHKeyType.composite.algorithmName
        guard file.publicBlob.starts(with: Data(algorithm.utf8).sshField) else { return nil }
        try validate(passphrase)
        let seeds = try file.secret(for: algorithm, passphrase: passphrase).secret
        guard try compositePublic(seeds) == file.publicBlob else { throw SSHKeyGeneratorError.invalidKeyData }
        return seeds
    }

    private static func compositePublic(_ seeds: Data) throws -> Data {
        guard seeds.count == 64 else { throw SSHKeyGeneratorError.invalidKeyData }
        var pub = Data(count: 1344)
        let ok = pub.withUnsafeMutableBytes { output in
            seeds.withUnsafeBytes { input in
                vvssh_composite_public(input.bindMemory(to: UInt8.self).baseAddress,
                                       output.bindMemory(to: UInt8.self).baseAddress)
            }
        }
        guard ok == 1 else { throw SSHKeyGeneratorError.keyGenerationFailed }
        return Data(SSHKeyType.composite.algorithmName.utf8).sshField + pub.sshField
    }

    private static func publicLine(_ blob: Data) throws -> String {
        var fields = blob
        let algorithm = String(decoding: try fields.readField(), as: UTF8.self)
        guard ["ssh-ed25519", "ssh-rsa", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384",
               "ecdsa-sha2-nistp521", SSHKeyType.composite.algorithmName].contains(algorithm) else {
            throw SSHKeyGeneratorError.invalidKeyData
        }
        return algorithm + " " + blob.base64EncodedString()
    }

    private static func validate(_ passphrase: String?) throws {
        guard let passphrase else { return }
        guard !passphrase.utf8.contains(0), passphrase.utf8.count <= 1023 else {
            throw SSHKeyGeneratorError.invalidKeyData
        }
    }

    // Convert the PKCS#1 integers exported by Security to OpenSSH's order.
    private static func rsaFields(_ der: Data) throws -> (Data, Data) {
        var bytes = der
        func length(tag: UInt8) throws -> Int {
            guard bytes.count >= 2, bytes.removeFirst() == tag else { throw SSHKeyGeneratorError.invalidKeyData }
            let first = Int(bytes.removeFirst())
            if first < 128 { return first }
            let size = first - 128
            guard (1...3).contains(size), size <= bytes.count else { throw SSHKeyGeneratorError.invalidKeyData }
            defer { bytes.removeFirst(size) }
            return bytes.prefix(size).reduce(0) { ($0 << 8) | Int($1) }
        }
        let size = try length(tag: 0x30)
        guard size == bytes.count else { throw SSHKeyGeneratorError.invalidKeyData }
        let values = try (0..<9).map { _ -> Data in
            let n = try length(tag: 2)
            guard n > 0, n <= bytes.count else { throw SSHKeyGeneratorError.invalidKeyData }
            defer { bytes.removeFirst(n) }
            return Data(bytes.prefix(n))
        }
        guard values[0] == Data([0]), bytes.isEmpty else { throw SSHKeyGeneratorError.invalidKeyData }
        let algorithm = Data("ssh-rsa".utf8).sshField
        let pub = algorithm + values[2].sshField + values[1].sshField
        let fields = [1, 2, 3, 8, 4, 5].reduce(into: algorithm) { $0 += values[$1].sshField }
        return (pub, fields)
    }
}
