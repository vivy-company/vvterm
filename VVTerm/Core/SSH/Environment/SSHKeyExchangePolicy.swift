import Foundation

nonisolated enum SSHKeyExchangePolicy: String, Sendable {
    case automatic
    case requirePostQuantum

    private static let hybrid = [
        "mlkem768x25519-sha256", "mlkem768nistp256-sha256", "mlkem1024nistp384-sha384"
    ]
    private static let classical = [
        "curve25519-sha256", "curve25519-sha256@libssh.org",
        "ecdh-sha2-nistp256", "ecdh-sha2-nistp384", "ecdh-sha2-nistp521",
        "diffie-hellman-group18-sha512", "diffie-hellman-group16-sha512",
        "diffie-hellman-group14-sha256", "diffie-hellman-group-exchange-sha256",
        // Last resort for legacy servers. The OpenSSL backend requires at least 2048 bits for group exchange.
        "diffie-hellman-group14-sha1", "diffie-hellman-group-exchange-sha1"
    ]

    var preferences: String {
        (Self.hybrid + (self == .automatic ? Self.classical : [])).joined(separator: ",")
    }

    func isHybrid(_ negotiated: String) throws -> Bool {
        if Self.hybrid.contains(negotiated) { return true }
        guard self == .automatic, Self.classical.contains(negotiated) else {
            throw SSHError.connectionFailed(String(localized: "SSH key exchange failed the security policy."))
        }
        return false
    }
}
