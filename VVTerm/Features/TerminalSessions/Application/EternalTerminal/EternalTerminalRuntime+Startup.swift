import Foundation
import os.log

extension EternalTerminalRuntime {
    func applyStartupPlanIfNeeded() {
        guard !startupApplied else { return }
        startupApplied = true
        guard let session else { return }
        let host = server.host
        let port = server.eternalTerminalPort
        Task { [weak self] in
            let plan = await session.preparedStartupPlan()
            guard let data = self?.acceptStartupPlan(plan) else { return }
            do {
                try await session.send(data)
            } catch {
                self?.handleStartupSendRejection(for: plan)
                self?.publishFailure(error, host: host, port: port)
            }
        }
    }

    private func acceptStartupPlan(_ plan: TerminalShellStartupPlan) -> Data? {
        guard isCurrentOwner else { return nil }
        standaloneStartupActionAwaitingExit = plan.mayExecuteStandaloneUserStartupAction
        ownerAccess.setStartupActionReplayPending(
            paneId,
            plan.mayExecuteUserStartupAction
        )
        let resumeContext = plan.remoteSessionLifecycle
        remoteSessionLifecycle = resumeContext
        remoteSessionLifecycleParser = resumeContext.map {
            RemoteSessionLifecycleStreamParser(observation: $0.observation)
        }
        ownerAccess.setResumeContext(paneId, resumeContext)
        guard let command = plan.command else { return nil }
        return Data("\(command)\r".utf8)
    }

    private func handleStartupSendRejection(for plan: TerminalShellStartupPlan) {
        guard isCurrentOwner else { return }
        standaloneStartupActionAwaitingExit = false
        if plan.mayExecuteUserStartupAction {
            ownerAccess.setStartupActionReplayPending(paneId, false)
        }
        remoteSessionLifecycle = nil
        remoteSessionLifecycleParser = nil
        ownerAccess.setResumeContext(paneId, nil)
    }

    func consumeOutput(_ data: Data) async {
        guard isCurrentOwner else {
            return
        }
        guard var parser = remoteSessionLifecycleParser else {
            _ = await outputSink?.receiveTerminalOutput(data)
            return
        }
        let result = parser.consume(data)
        remoteSessionLifecycleParser = parser
        if !result.output.isEmpty {
            _ = await outputSink?.receiveTerminalOutput(result.output)
        }
        guard isCurrentOwner else { return }
        if result.events.contains(.attached) {
            ownerAccess.remoteSessionAttached(paneId)
        }
        guard let event = result.events.last,
              event != .attached,
              let remoteSessionLifecycle else { return }
        let reason = TerminalShellEndReason.resolve(
            lifecycle: remoteSessionLifecycle,
            event: event,
            sessionExists: nil
        )
        ownerAccess.handleShellEnd(paneId, identityToken, reason)
        let runtimeToken = identityToken
        let ownerAccess = ownerAccess
        Task {
            await ownerAccess.unregister(paneId, runtimeToken)
        }
    }

    func publishFailure(_ error: Error, host: String, port: Int) {
        guard isCurrentOwner else {
            logger.info(
                "Ignoring failure from stale ET runtime for pane \(self.paneId.uuidString, privacy: .public)"
            )
            return
        }
        let failure = error as? EternalTerminalSessionFailure ?? .unknown
        if EternalTerminalResumePolicy.shouldDiscardCredentials(after: failure) {
            do {
                try dependencies.sessionPreparer.discardResumeState(for: paneId)
            } catch {
                logger.error("Failed to invalidate ET resume credentials: \(error.localizedDescription, privacy: .public)")
            }
        }
        ownerAccess.updateConnectionState(
            paneId,
            .failed(.eternalTerminal(
                failure: failure,
                host: host,
                port: port
            ))
        )
        ownerAccess.markEternalTerminalTransport(paneId)
    }
}
