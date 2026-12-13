// Run with ssh_keys.sh against an isolated OpenSSH server on a socket pair.
import Foundation

enum SSHError: Error { case unknown(String), connectionFailed(String) }

@main
struct SSHKeysCheck {
    static func main() throws {
        let args = CommandLine.arguments
        let passphrase = ProcessInfo.processInfo.environment["VVTEST_PASS"]!
        if args[1] == "create" {
            let legacy = try Data(contentsOf: URL(fileURLWithPath: "legacy"))
            let identity = try SSHKeyGenerator.inspect(legacy, passphrase: nil).publicKey
            guard let repaired = try SSHKeyGenerator.protectLegacy(
                legacy, type: .rsa4096, publicKey: identity, passphrase: passphrase
            ) else { fatalError("RSA repair skipped") }
            try repaired.write(to: URL(fileURLWithPath: "repaired"))
            try (identity + "\n").write(toFile: "repaired.pub", atomically: true, encoding: .utf8)
            for type in SSHKeyType.allCases {
                let key = try SSHKeyGenerator.generate(type: type, passphrase: passphrase)
                try key.privateKey.write(to: URL(fileURLWithPath: type.rawValue))
                try (key.publicKey + "\n").write(toFile: type.rawValue + ".pub", atomically: true, encoding: .utf8)
            }
            return
        }

        try LibSSH2Runtime.ensureInitialized()
        let key = try Data(contentsOf: URL(fileURLWithPath: args[1]))
        let policy = SSHKeyExchangePolicy(rawValue: args[2])!
        let session = libssh2_session_init_ex(nil, nil, nil, nil)!
        defer { libssh2_session_free(session) }
        libssh2_session_set_timeout(session, 8000)
        precondition(libssh2_session_method_pref(session, LIBSSH2_METHOD_KEX, policy.preferences) == 0)
        let handshake = libssh2_session_handshake(session, Int32(args[4])!)
        if args[3] == "reject" {
            precondition(handshake == LIBSSH2_ERROR_KEX_FAILURE, "Unexpected handshake result \(handshake)")
            return
        }
        precondition(handshake == 0, "SSH handshake failed \(handshake)")
        let kex = String(cString: libssh2_session_methods(session, LIBSSH2_METHOD_KEX))
        precondition(kex == args[3])
        _ = try policy.isHybrid(kex)
        let result: Int32
        if let file = try SSHKeyGenerator.openSSHFile(key),
           let seeds = try SSHKeyGenerator.compositeSeeds(file, passphrase: passphrase) {
            result = file.publicBlob.withUnsafeBytes { pub in
                seeds.withUnsafeBytes { secret in
                    vvssh_composite_auth(session, NSUserName(), pub.bindMemory(to: UInt8.self).baseAddress,
                                         pub.count, secret.bindMemory(to: UInt8.self).baseAddress)
                }
            }
        } else {
            let publicLine = try SSHKeyGenerator.inspect(key, passphrase: passphrase).publicKey
            result = key.withUnsafeBytes { pem in
                libssh2_userauth_publickey_frommemory(session, NSUserName(), NSUserName().utf8.count,
                    publicLine, publicLine.utf8.count, pem.bindMemory(to: CChar.self).baseAddress, pem.count, passphrase)
            }
        }
        precondition(result == 0, "SSH login failed \(result)")
        guard let sftp = libssh2_sftp_init(session) else { fatalError("SFTP failed") }
        libssh2_sftp_shutdown(sftp)
        libssh2_session_disconnect_ex(session, 11, "test complete", "")
    }
}
