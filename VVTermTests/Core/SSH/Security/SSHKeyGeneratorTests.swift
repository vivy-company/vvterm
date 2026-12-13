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
