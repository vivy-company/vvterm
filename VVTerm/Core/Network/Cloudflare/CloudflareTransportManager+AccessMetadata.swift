import Foundation
import Cloudflared
import os.log

extension CloudflareTransportManager {
    func resolveAccessMetadata(
        for hostname: String,
        server: Server,
        mode: CloudflareAccessMode,
        operationID: UUID
    ) async throws -> AccessMetadata {
        let cacheKey = metadataCacheKey(for: hostname)
        let teamOverride = server.cloudflareTeamDomainOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalizedHost = normalizedHostName(from: hostname)
        switch mode {
        case .oauth:
            // OAuth flow can resolve metadata during browser auth.
            // Keep this path host-driven so users only need to provide the SSH host.
            if !teamOverride.isEmpty {
                let metadata = AccessMetadata(teamDomain: teamOverride, appDomain: normalizedHost)
                metadataCache[cacheKey] = metadata
                persistMetadata(metadata, for: cacheKey)
                return metadata
            }
            clearCachedMetadata(for: cacheKey)

            // Last-resort hint for OAuth only (do not persist; may not be a real team domain).
            return AccessMetadata(teamDomain: normalizedHost, appDomain: normalizedHost)

        case .serviceToken:
            if !teamOverride.isEmpty {
                let metadata = AccessMetadata(
                    teamDomain: teamOverride,
                    appDomain: normalizedHost
                )
                metadataCache[cacheKey] = metadata
                persistMetadata(metadata, for: cacheKey)
                return metadata
            }

            if let cached = metadataCache[cacheKey] {
                return cached
            }
            if let persisted = loadPersistedMetadata(for: cacheKey) {
                metadataCache[cacheKey] = persisted
                return persisted
            }

            do {
                let discovered = try await discoverAccessMetadata(hostname: hostname)
                guard sessionState.operationID == operationID else {
                    throw CancellationError()
                }
                metadataCache[cacheKey] = discovered
                persistMetadata(discovered, for: cacheKey)
                return discovered
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw SSHError.cloudflareConfigurationRequired(
                    String(
                        localized: "Could not auto-discover Cloudflare Team Domain (\(describeFailure(error))). Add Team Domain override (for example: team.cloudflareaccess.com)."
                    )
                )
            }
        }
    }

    private func normalizedHostName(from hostname: String) -> String {
        if let normalizedURL = try? URLTools.normalizeOriginURL(from: hostname),
           let host = normalizedURL.host?.trimmingCharacters(in: .whitespacesAndNewlines),
           !host.isEmpty {
            return host
        }
        return hostname.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func metadataCacheKey(for hostname: String) -> String {
        hostname.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func loadPersistedMetadata(for cacheKey: String) -> AccessMetadata? {
        guard
            let data = try? metadataKeychain.get(metadataStorageKey, scope: .deviceOnly),
            let persistedMap = try? JSONDecoder().decode([String: PersistedAccessMetadata].self, from: data),
            let persisted = persistedMap[cacheKey]
        else {
            return nil
        }
        return AccessMetadata(teamDomain: persisted.teamDomain, appDomain: persisted.appDomain)
    }

    private func persistMetadata(_ metadata: AccessMetadata, for cacheKey: String) {
        var persistedMap: [String: PersistedAccessMetadata] = [:]
        if let existingData = try? metadataKeychain.get(metadataStorageKey, scope: .deviceOnly),
           let decoded = try? JSONDecoder().decode([String: PersistedAccessMetadata].self, from: existingData) {
            persistedMap = decoded
        }

        persistedMap[cacheKey] = PersistedAccessMetadata(
            teamDomain: metadata.teamDomain,
            appDomain: metadata.appDomain
        )
        if let encoded = try? JSONEncoder().encode(persistedMap) {
            try? metadataKeychain.set(encoded, forKey: metadataStorageKey, scope: .deviceOnly)
        }
    }

    private func clearCachedMetadata(for cacheKey: String) {
        metadataCache.removeValue(forKey: cacheKey)
        guard
            let existingData = try? metadataKeychain.get(metadataStorageKey, scope: .deviceOnly),
            var persistedMap = try? JSONDecoder().decode([String: PersistedAccessMetadata].self, from: existingData),
            persistedMap.removeValue(forKey: cacheKey) != nil
        else {
            return
        }

        if persistedMap.isEmpty {
            try? metadataKeychain.delete(metadataStorageKey, scope: .deviceOnly)
            return
        }

        if let encoded = try? JSONEncoder().encode(persistedMap) {
            try? metadataKeychain.set(encoded, forKey: metadataStorageKey, scope: .deviceOnly)
        }
    }

    private func discoverMetadata(hostname: String) async throws -> AccessMetadata {
        let appURL = try URLTools.normalizeOriginURL(from: hostname)
        let appInfo = try await AppInfoResolver(
            client: BoundedMetadataHTTPClient(
                maximumBodyBytes: metadataBodyLimit,
                timeout: discoveryTimeout,
                redirectPolicy: .follow(maximumRedirects: metadataRedirectLimit)
            ),
            userAgent: userAgent
        ).resolve(appURL: appURL)
        return AccessMetadata(teamDomain: appInfo.authDomain, appDomain: appInfo.appDomain)
    }

    private func discoverAccessMetadata(hostname: String) async throws -> AccessMetadata {
        let appURL = try URLTools.normalizeOriginURL(from: hostname)
        if let strict = try? await discoverMetadata(hostname: hostname) {
            return strict
        }

        let appHost = appURL.host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? hostname
        let normalizedAppDomain = appHost.isEmpty ? hostname : appHost
        var discoveryErrors: [String] = []
        let methods = ["HEAD", "GET"]

        for method in methods {
            do {
                if let followed = try await discoverByFollowingRedirect(appURL: appURL, method: method, appDomainFallback: normalizedAppDomain) {
                    return followed
                }
            } catch {
                discoveryErrors.append("\(method)-follow: \(describeFailure(error))")
            }
        }

        for method in methods {
            do {
                if let fromLocation = try await discoverByLocationHeader(appURL: appURL, method: method, appDomainFallback: normalizedAppDomain) {
                    return fromLocation
                }
            } catch {
                discoveryErrors.append("\(method)-location: \(describeFailure(error))")
            }
        }

        let details = discoveryErrors.isEmpty
            ? "no redirect host or Location header present"
            : discoveryErrors.joined(separator: "; ")
        throw Failure.protocolViolation("unable to derive Cloudflare team domain from Access redirect (\(details))")
    }

    private func discoverByFollowingRedirect(
        appURL: URL,
        method: String,
        appDomainFallback: String
    ) async throws -> AccessMetadata? {
        var request = URLRequest(url: appURL)
        request.httpMethod = method
        request.timeoutInterval = discoveryTimeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (_, response) = try await BoundedMetadataHTTPClient(
            maximumBodyBytes: metadataBodyLimit,
            timeout: discoveryTimeout,
            redirectPolicy: .follow(maximumRedirects: metadataRedirectLimit)
        ).send(request)

        guard let finalHost = response.url?.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !finalHost.isEmpty,
              finalHost != appDomainFallback else {
            return nil
        }

        let discoveredAppDomain = response.value(forHTTPHeaderField: AccessHeader.appDomain)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let appDomain = (discoveredAppDomain?.isEmpty == false) ? discoveredAppDomain! : appDomainFallback
        return AccessMetadata(teamDomain: finalHost, appDomain: appDomain)
    }

    private func discoverByLocationHeader(
        appURL: URL,
        method: String,
        appDomainFallback: String
    ) async throws -> AccessMetadata? {
        var request = URLRequest(url: appURL)
        request.httpMethod = method
        request.timeoutInterval = discoveryTimeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (_, response) = try await BoundedMetadataHTTPClient(
            maximumBodyBytes: metadataBodyLimit,
            timeout: discoveryTimeout,
            redirectPolicy: .block
        ).send(request)

        guard let location = response.value(forHTTPHeaderField: "Location"),
              let locationURL = URL(string: location, relativeTo: appURL),
              let teamHost = locationURL.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !teamHost.isEmpty else {
            return nil
        }

        let discoveredAppDomain = response.value(forHTTPHeaderField: AccessHeader.appDomain)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let appDomain = (discoveredAppDomain?.isEmpty == false) ? discoveredAppDomain! : appDomainFallback
        return AccessMetadata(teamDomain: teamHost, appDomain: appDomain)
    }

    private func describeFailure(_ error: Error) -> String {
        if let failure = error as? Failure {
            switch failure {
            case .invalidState(let message),
                 .auth(let message),
                 .configuration(let message),
                 .protocolViolation(let message),
                 .internalError(let message):
                return message
            case .transport(let message, _):
                return message
            }
        }
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? String(describing: error) : message
    }

    func mapFailure(_ failure: Failure) -> SSHError {
        switch failure {
        case .auth(let message):
            return .cloudflareAuthenticationFailed(message)
        case .configuration(let message), .protocolViolation(let message):
            return .cloudflareConfigurationRequired(message)
        case .transport(let message, _):
            return .cloudflareTunnelFailed(message)
        case .invalidState(let message), .internalError(let message):
            return .cloudflareTunnelFailed(message)
        }
    }
}
