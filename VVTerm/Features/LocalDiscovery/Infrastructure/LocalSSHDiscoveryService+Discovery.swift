import Foundation
import Network
import Darwin

// MARK: - NetServiceBrowserDelegate

extension LocalSSHDiscoveryService: NetServiceBrowserDelegate {
    func netServiceBrowserWillSearch(_ browser: NetServiceBrowser) {}

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        guard let runID = browserRunIDs[ObjectIdentifier(browser)],
              runOwnership.owns(runID: runID) else {
            return
        }
        let errorCode = errorDict["NSNetServicesErrorCode"]?.intValue ?? 0
        // Policy denied values seen from local-network restricted states.
        if errorCode == -65570 || errorCode == -72008 {
            emit(.permissionDenied, runID: runID)
        }
    }

    func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didFind service: NetService,
        moreComing: Bool
    ) {
        guard let runID = browserRunIDs[ObjectIdentifier(browser)],
              runOwnership.owns(runID: runID) else {
            return
        }
        let key = "\(service.name)|\(service.type)|\(service.domain)"
        guard seenServices.insert(key).inserted else { return }

        service.delegate = self
        servicesByName[key] = service
        serviceRunIDs[ObjectIdentifier(service)] = runID
        service.resolve(withTimeout: serviceResolveTimeout)
    }
}

// MARK: - NetServiceDelegate

extension LocalSSHDiscoveryService: NetServiceDelegate {
    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let runID = serviceRunIDs[ObjectIdentifier(sender)],
              runOwnership.owns(runID: runID) else {
            sender.delegate = nil
            sender.stop()
            return
        }
        let hostName = sender.hostName?
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let resolvedHost: String
        if let hostName, !hostName.isEmpty {
            resolvedHost = hostName
        } else {
            let fallback = Self.sanitizedLocalHostName(from: sender.name)
            resolvedHost = "\(fallback).local"
        }

        let port = sender.port > 0 ? sender.port : 22
        let discovered = DiscoveredSSHHost(
            displayName: sender.name.isEmpty ? resolvedHost : sender.name,
            host: resolvedHost,
            port: port,
            sources: [.bonjour]
        )
        emit(.hostFound(discovered), runID: runID)

        let key = "\(sender.name)|\(sender.type)|\(sender.domain)"
        servicesByName[key] = nil
        serviceRunIDs[ObjectIdentifier(sender)] = nil
        sender.delegate = nil
        sender.stop()
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        guard let runID = serviceRunIDs[ObjectIdentifier(sender)],
              runOwnership.owns(runID: runID) else {
            sender.delegate = nil
            sender.stop()
            return
        }
        let fallback = Self.sanitizedLocalHostName(from: sender.name)
        let fallbackHost = "\(fallback).local"
        let port = sender.port > 0 ? sender.port : 22
        let discovered = DiscoveredSSHHost(
            displayName: sender.name.isEmpty ? fallbackHost : sender.name,
            host: fallbackHost,
            port: port,
            sources: [.bonjour]
        )
        emit(.hostFound(discovered), runID: runID)

        let key = "\(sender.name)|\(sender.type)|\(sender.domain)"
        servicesByName[key] = nil
        serviceRunIDs[ObjectIdentifier(sender)] = nil
        sender.delegate = nil
        sender.stop()
    }
}
