import Foundation

/// User-entered Rex address. Only the existing server endpoint fields are persisted.
nonisolated enum RexAddress: Equatable, Sendable {
    case https(host: String, port: Int)
    case ssh(user: String, host: String, port: Int)
    case socket(String)

    init?(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        if text.hasPrefix("/") || text.prefix(5).lowercased() == "unix:" {
            guard let path = text.hasPrefix("/") ? text : RexEndpoint.socketPath(fromURL: text),
                  !path.hasPrefix("//"), path.count > 1, path.utf8.count < 104 else { return nil }
            self = .socket(path)
            return
        }
        let url = text.contains("://") ? text : "https://" + text
        guard !url.contains(where: \.isWhitespace), !url.contains("%"),
              let parts = URLComponents(string: url), let host = parts.host, !host.isEmpty,
              !url.hasSuffix(":"), !url.hasSuffix(":/"),
              parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/",
              parts.rangeOfPort == nil || parts.port != nil,
              (1...65535).contains(parts.port ?? 443) else { return nil }
        switch parts.scheme?.lowercased() {
        case "https":
            guard parts.user == nil, host.utf8.count <= 253,
                  host.utf8.allSatisfy({
                      (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46
                  }) else { return nil }
            self = .https(host: host, port: parts.port ?? 443)
        case "ssh":
            guard let user = parts.user, !user.isEmpty, !user.contains("@") else { return nil }
            self = .ssh(user: user, host: host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
                        port: parts.port ?? 22)
        default: return nil
        }
    }

    init?(server: Server) {
        switch server.connectionMode {
        case .rexSSH: self = .ssh(user: server.username, host: server.host, port: server.port)
        case .rex: self = server.host.hasPrefix("/") ? .socket(server.host) : .https(host: server.host, port: server.port)
        default: return nil
        }
    }

    var host: String {
        switch self {
        case .https(let host, _), .ssh(_, let host, _), .socket(let host): host
        }
    }

    var port: Int {
        switch self {
        case .https(_, let port), .ssh(_, _, let port): port
        case .socket: 443 // Unused. The shared server record requires a valid port.
        }
    }

    var text: String {
        switch self {
        case .socket(let path): path
        case .https(let host, let port): "https://" + host + (port == 443 ? "" : ":\(port)")
        case .ssh(let user, let host, let port):
            "ssh://" + user + "@" + (host.contains(":") ? "[\(host)]" : host) + (port == 22 ? "" : ":\(port)")
        }
    }
}
