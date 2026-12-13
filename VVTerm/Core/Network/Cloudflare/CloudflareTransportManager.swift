import Foundation
import Cloudflared
import os.log

nonisolated struct CloudflareMetadataBodyBudget: Sendable {
    private(set) var receivedBytes = 0
    let maximumBytes: Int

    func validateExpectedContentLength(_ expectedContentLength: Int64) throws {
        guard expectedContentLength < 0 || expectedContentLength <= Int64(maximumBytes) else {
            throw CloudflareMetadataRequestError.responseTooLarge
        }
    }

    mutating func record(byteCount: Int) throws {
        guard byteCount >= 0,
              byteCount <= maximumBytes - min(receivedBytes, maximumBytes) else {
            throw CloudflareMetadataRequestError.responseTooLarge
        }
        receivedBytes += byteCount
    }
}

nonisolated enum CloudflareMetadataRequestError: LocalizedError {
    case nonHTTPResponse
    case responseTooLarge

    var errorDescription: String? {
        switch self {
        case .nonHTTPResponse:
            return "Cloudflare metadata returned a non-HTTP response."
        case .responseTooLarge:
            return "Cloudflare metadata response exceeded the allowed size."
        }
    }
}

nonisolated struct CloudflareTransportSession: Sendable {
    let connect: @Sendable (String, Cloudflared.AuthMethod) async throws -> UInt16
    let disconnect: @Sendable () async -> Void
}

typealias CloudflareTransportSessionFactory = @Sendable (
    any AuthProviding
) -> CloudflareTransportSession

actor CloudflareTransportManager {
    enum SessionState {
        case idle
        case preparing(UUID)
        case connecting(UUID, CloudflareTransportSession)
        case connected(UUID, CloudflareTransportSession)

        var operationID: UUID? {
            switch self {
            case .idle:
                return nil
            case .preparing(let operationID),
                 .connecting(let operationID, _),
                 .connected(let operationID, _):
                return operationID
            }
        }

        var session: CloudflareTransportSession? {
            switch self {
            case .connecting(_, let session), .connected(_, let session):
                return session
            case .idle, .preparing:
                return nil
            }
        }
    }

    struct AccessMetadata: Sendable {
        let teamDomain: String
        let appDomain: String
    }
    struct PersistedAccessMetadata: Codable {
        let teamDomain: String
        let appDomain: String
    }
    enum RedirectPolicy: Sendable {
        case follow(maximumRedirects: Int)
        case block
    }

    private final class RedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let policy: RedirectPolicy
        private let lock = NSLock()
        private var redirectCount = 0

        init(policy: RedirectPolicy) {
            self.policy = policy
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            switch policy {
            case .block:
                completionHandler(nil)
            case .follow(let maximumRedirects):
                let shouldFollow = lock.withLock {
                    redirectCount += 1
                    return redirectCount <= maximumRedirects
                }
                completionHandler(shouldFollow ? request : nil)
            }
        }
    }

    struct BoundedMetadataHTTPClient: HTTPClient {
        let maximumBodyBytes: Int
        let timeout: TimeInterval
        let redirectPolicy: RedirectPolicy

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            var request = request
            request.timeoutInterval = timeout
            let delegate = RedirectDelegate(policy: redirectPolicy)
            let (bytes, rawResponse) = try await URLSession.shared.bytes(
                for: request,
                delegate: delegate
            )
            guard let response = rawResponse as? HTTPURLResponse else {
                throw CloudflareMetadataRequestError.nonHTTPResponse
            }

            var budget = CloudflareMetadataBodyBudget(maximumBytes: maximumBodyBytes)
            try budget.validateExpectedContentLength(response.expectedContentLength)
            var data = Data()
            data.reserveCapacity(min(maximumBodyBytes, max(0, Int(response.expectedContentLength))))
            for try await byte in bytes {
                try budget.record(byteCount: 1)
                data.append(byte)
            }
            return (data, response)
        }
    }

    private let callbackScheme = "vvterm-cfaccess"
    let userAgent = "VVTerm"
    let discoveryTimeout: TimeInterval = 12
    let metadataBodyLimit = 32 * 1_024
    let metadataRedirectLimit = 5
    private let disconnectTimeout: Duration = .seconds(4)
    let metadataKeychain = KeychainStore(service: "app.vivy.vvterm.cloudflare.metadata")
    let metadataStorageKey = "cache.v1"
    private let makeSession: CloudflareTransportSessionFactory
    var sessionState: SessionState = .idle
    var metadataCache: [String: AccessMetadata] = [:]
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "VVTerm", category: "CloudflareTransport")

    init(
        makeSession: @escaping CloudflareTransportSessionFactory = { authProvider in
            let session = SessionActor(
                authProvider: authProvider,
                tunnelProvider: CloudflareTunnelProvider(),
                retryPolicy: RetryPolicy(maxReconnectAttempts: 1, baseDelayNanoseconds: 500_000_000),
                oauthFallback: nil,
                sleep: { delay in
                    try? await Task.sleep(nanoseconds: delay)
                }
            )
            return CloudflareTransportSession(
                connect: { hostname, method in
                    try await session.connect(hostname: hostname, method: method)
                },
                disconnect: {
                    await session.disconnect()
                }
            )
        }
    ) {
        self.makeSession = makeSession
    }

    func connect(server: Server, credentials: ServerCredentials) async throws -> UInt16 {
        let operationID = UUID()
        let previousSession = sessionState.session
        sessionState = .preparing(operationID)
        if let previousSession {
            await disconnect(previousSession)
        }
        guard sessionState.operationID == operationID else {
            throw CancellationError()
        }

        let hostname = server.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hostname.isEmpty else {
            sessionState = .idle
            throw SSHError.cloudflareConfigurationRequired(
                String(localized: "Cloudflare transport requires a valid hostname.")
            )
        }

        let accessMode = server.cloudflareAccessMode ?? .oauth
        let metadata: AccessMetadata
        do {
            metadata = try await resolveAccessMetadata(
                for: hostname,
                server: server,
                mode: accessMode,
                operationID: operationID
            )
        } catch {
            if sessionState.operationID == operationID {
                sessionState = .idle
                throw error
            }
            throw CancellationError()
        }
        guard sessionState.operationID == operationID else {
            throw CancellationError()
        }

        let authProvider: any AuthProviding
        let authMethod: Cloudflared.AuthMethod

        switch accessMode {
        case .oauth:
            authProvider = OAuthProvider(
                flow: CloudflareOAuthFlow(userAgent: userAgent),
                tokenStore: CloudflareTokenStoreAdapter()
            )
            authMethod = .oauth(
                teamDomain: metadata.teamDomain,
                appDomain: metadata.appDomain,
                callbackScheme: callbackScheme
            )

        case .serviceToken:
            let clientID = credentials.cloudflareClientID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let clientSecret = credentials.cloudflareClientSecret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            guard !clientID.isEmpty else {
                sessionState = .idle
                throw SSHError.cloudflareConfigurationRequired(
                    String(localized: "Cloudflare service token client ID is required.")
                )
            }
            guard !clientSecret.isEmpty else {
                sessionState = .idle
                throw SSHError.cloudflareConfigurationRequired(
                    String(localized: "Cloudflare service token client secret is required.")
                )
            }

            authProvider = ServiceTokenProvider()
            authMethod = .serviceToken(
                teamDomain: metadata.teamDomain,
                clientID: clientID,
                clientSecret: clientSecret
            )
        }

        let session = makeSession(authProvider)
        sessionState = .connecting(operationID, session)

        do {
            let localPort = try await session.connect(hostname, authMethod)
            guard sessionState.operationID == operationID else {
                throw CancellationError()
            }
            sessionState = .connected(operationID, session)
            return localPort
        } catch is CancellationError {
            if sessionState.operationID == operationID {
                sessionState = .idle
                await disconnect(session)
            }
            throw CancellationError()
        } catch let failure as Failure {
            guard sessionState.operationID == operationID else {
                throw CancellationError()
            }
            sessionState = .idle
            await disconnect(session)
            throw mapFailure(failure)
        } catch {
            guard sessionState.operationID == operationID else {
                throw CancellationError()
            }
            sessionState = .idle
            await disconnect(session)
            throw SSHError.cloudflareTunnelFailed(error.localizedDescription)
        }
    }

    func disconnect() async {
        let session = sessionState.session
        sessionState = .idle
        guard let session else { return }
        await disconnect(session)
    }

    private func disconnect(_ session: CloudflareTransportSession) async {
        do {
            try await HardOperationDeadline.run(timeout: disconnectTimeout) {
                await session.disconnect()
            }
        } catch {
            logger.warning("Timed out while disconnecting Cloudflare transport session")
        }
    }
}
