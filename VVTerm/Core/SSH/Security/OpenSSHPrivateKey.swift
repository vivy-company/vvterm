import Foundation

/// The single-key openssh-key-v1 format used by ssh-keygen.
nonisolated struct OpenSSHPrivateKey {
    static let header = "-----BEGIN OPENSSH PRIVATE KEY-----"
    private static let footer = "-----END OPENSSH PRIVATE KEY-----"
    private static let magic = Data("openssh-key-v1\0".utf8)

    let publicBlob: Data
    private let cipher: String
    private let options: Data
    private let payload: Data

    var isEncrypted: Bool { cipher != "none" }

    init(_ pem: Data) throws {
        var bytes = try Self.decodePEM(pem, header: Self.header, footer: Self.footer)
        guard bytes.starts(with: Self.magic) else { throw SSHKeyGeneratorError.invalidKeyData }
        bytes.removeFirst(Self.magic.count)
        cipher = String(decoding: try bytes.readField(), as: UTF8.self)
        let kdf = try bytes.readField()
        options = try bytes.readField()
        guard try bytes.readNumber() == 1 else { throw SSHKeyGeneratorError.invalidKeyData }
        publicBlob = try bytes.readField()
        payload = try bytes.readField()
        guard !publicBlob.isEmpty, !payload.isEmpty else { throw SSHKeyGeneratorError.invalidKeyData }
        if cipher == "none" {
            guard kdf == Data("none".utf8), options.isEmpty, bytes.isEmpty else {
                throw SSHKeyGeneratorError.invalidKeyData
            }
        } else {
            var fields = options
            let salt = try fields.readField()
            let rounds = try fields.readNumber()
            // Reject excessive work before handing an imported file to either decoder.
            guard kdf == Data("bcrypt".utf8), !salt.isEmpty, salt.count <= 1024,
                  (1...1024).contains(rounds), fields.isEmpty,
                  cipher != "aes256-ctr" || bytes.isEmpty else {
                throw SSHKeyGeneratorError.invalidKeyData
            }
        }
    }

    static func decodePEM(_ pem: Data, header: String, footer: String) throws -> Data {
        let lines = String(decoding: pem, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard lines.first == Substring(header), lines.last == Substring(footer),
              let decoded = Data(base64Encoded: lines.dropFirst().dropLast().joined()) else {
            throw SSHKeyGeneratorError.invalidKeyData
        }
        return decoded
    }

    static func encode(publicBlob: Data, fields: Data, passphrase: String?) throws -> Data {
        let check = Data.sshNumber(UInt32.random(in: .min ... .max))
        var payload = check + check + fields
        defer { payload.resetBytes(in: payload.startIndex..<payload.endIndex) }
        var bytes = magic
        let encrypted = passphrase?.isEmpty == false
        let blockSize = encrypted ? 16 : 8
        let padding = (blockSize - payload.count % blockSize) % blockSize
        for i in 0..<padding { payload.append(UInt8(i + 1)) }

        if let passphrase, !passphrase.isEmpty {
            let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
            let options = salt.sshField + Data.sshNumber(24)
            bytes += Data("aes256-ctr".utf8).sshField + Data("bcrypt".utf8).sshField + options.sshField
            try crypt(&payload, options: options, passphrase: passphrase)
        } else {
            bytes += Data("none".utf8).sshField + Data("none".utf8).sshField + Data().sshField
        }
        bytes += Data.sshNumber(1) + publicBlob.sshField + payload.sshField
        let body = bytes.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return Data("\(header)\n\(body)\n\(footer)\n".utf8)
    }

    /// Ed25519 and the composite algorithm share the same private field layout.
    func secret(for algorithm: String, passphrase: String?) throws -> (secret: Data, comment: Data) {
        var fields = payload
        defer { fields.resetBytes(in: fields.startIndex..<fields.endIndex) }
        if isEncrypted {
            guard cipher == "aes256-ctr", let passphrase, !passphrase.isEmpty else {
                throw SSHKeyGeneratorError.invalidKeyData
            }
            try Self.crypt(&fields, options: options, passphrase: passphrase)
        }
        guard fields.count.isMultiple(of: isEncrypted ? 16 : 8),
              try fields.readNumber() == fields.readNumber(),
              try fields.readField() == Data(algorithm.utf8),
              try Data(algorithm.utf8).sshField + fields.readField().sshField == publicBlob else {
            throw SSHKeyGeneratorError.invalidKeyData
        }
        let secret = try fields.readField()
        let comment = try fields.readField()
        guard secret.count == 64, fields.count < (isEncrypted ? 16 : 8),
              fields.enumerated().allSatisfy({ $0.offset + 1 == Int($0.element) }) else {
            throw SSHKeyGeneratorError.invalidKeyData
        }
        return (secret, comment)
    }

    private static func crypt(_ bytes: inout Data, options: Data, passphrase: String) throws {
        var params = options
        let salt = try params.readField()
        let rounds = try params.readNumber()
        let ok = bytes.withUnsafeMutableBytes { buffer in
            salt.withUnsafeBytes { saltBuffer in
                vvssh_crypt(buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count, passphrase,
                            saltBuffer.bindMemory(to: UInt8.self).baseAddress, saltBuffer.count, rounds)
            }
        }
        guard ok == 1 else { throw SSHKeyGeneratorError.invalidKeyData }
    }
}

nonisolated extension Data {
    static func sshNumber(_ value: UInt32) -> Data {
        Swift.withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }

    // Callers cap key and comment sizes before encoding.
    var sshField: Data { Self.sshNumber(UInt32(count)) + self }

    mutating func readNumber() throws -> UInt32 {
        guard count >= 4 else { throw SSHKeyGeneratorError.invalidKeyData }
        defer { removeFirst(4) }
        return withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
    }

    mutating func readField() throws -> Data {
        let length = Int(try readNumber())
        guard length <= count else { throw SSHKeyGeneratorError.invalidKeyData }
        defer { removeFirst(length) }
        return Data(prefix(length))
    }
}
