import Foundation
import Testing
@testable import VVTerm

struct SSHKeyGeneratorTests {
    @Test(arguments: SSHKeyType.allCases)
    func encryptedKeysRequireTheExactPassphrase(_ type: SSHKeyType) throws {
        let passphrase = UUID().uuidString + " 密钥 "
        let key = try SSHKeyGenerator.generate(type: type, comment: "test", passphrase: passphrase)
        let imported = try SSHKeyGenerator.inspect(key.privateKey, passphrase: passphrase)
        #expect(imported.publicKey + " test" == key.publicKey)
        let hint = type == .rsa4096 ? type.algorithmName : type.displayName
        #expect(SSHKeyGenerator.algorithmHint(key.privateKey) == hint)
        #expect(throws: SSHKeyGeneratorError.self) {
            _ = try SSHKeyGenerator.inspect(key.privateKey, passphrase: nil)
        }
        #expect(throws: SSHKeyGeneratorError.self) {
            _ = try SSHKeyGenerator.inspect(key.privateKey, passphrase: passphrase + "!")
        }
    }

    @Test(arguments: SSHKeyType.allCases)
    func unprotectedKeysRoundTrip(_ type: SSHKeyType) throws {
        let key = try SSHKeyGenerator.generate(type: type, passphrase: nil)
        #expect(try SSHKeyGenerator.inspect(key.privateKey, passphrase: nil).publicKey == key.publicKey)
        #expect(throws: SSHKeyGeneratorError.self) {
            _ = try SSHKeyGenerator.inspect(key.privateKey, passphrase: UUID().uuidString)
        }
    }

    @Test
    func acceptsPastedKeyButRejectsMultipleBlocks() throws {
        let key = try SSHKeyGenerator.generate(type: .ed25519, passphrase: nil)
        let pasted = String(decoding: key.privateKey, as: UTF8.self)
            .trimmingCharacters(in: .newlines).replacingOccurrences(of: "\n", with: "\r\n")
        #expect(try SSHKeyGenerator.inspect(Data(pasted.utf8), passphrase: nil).publicKey == key.publicKey)
        #expect(throws: SSHKeyGeneratorError.self) {
            _ = try SSHKeyGenerator.inspect(key.privateKey + key.privateKey, passphrase: nil)
        }
    }

    @Test
    func rejectsCompositeKeyWithCorruptPrivateSeed() throws {
        let key = try SSHKeyGenerator.generate(type: .composite, passphrase: nil)
        let lines = String(decoding: key.privateKey, as: UTF8.self).split(separator: "\n")
        var payload = try #require(Data(base64Encoded: lines.dropFirst().dropLast().joined()))
        // With an empty comment the final seed ends just before the length and padding.
        payload[payload.count - 24] ^= 1
        let file = "\(lines[0])\n\(payload.base64EncodedString())\n\(try #require(lines.last))\n"
        #expect(throws: SSHKeyGeneratorError.self) {
            _ = try SSHKeyGenerator.inspect(Data(file.utf8), passphrase: nil)
        }
    }

    @Test
    func refusesToProtectAKeyUnderADifferentIdentity() throws {
        let key = try SSHKeyGenerator.generate(type: .ed25519, passphrase: nil)
        let other = try SSHKeyGenerator.generate(type: .ed25519, passphrase: nil)
        #expect(throws: SSHKeyGeneratorError.self) {
            _ = try SSHKeyGenerator.protectLegacy(
                key.privateKey, type: .ed25519, publicKey: other.publicKey,
                passphrase: UUID().uuidString
            )
        }
    }

    @Test
    func rejectsTruncatedAndInvalidKeys() throws {
        for data in [Data(), Data("invalid".utf8), Data(repeating: 255, count: 2048)] {
            #expect(throws: SSHKeyGeneratorError.self) {
                _ = try SSHKeyGenerator.inspect(data, passphrase: nil)
            }
        }
        #expect(throws: SSHKeyGeneratorError.self) {
            _ = try SSHKeyGenerator.generate(type: .ed25519, passphrase: "x\0y")
        }
    }
}
