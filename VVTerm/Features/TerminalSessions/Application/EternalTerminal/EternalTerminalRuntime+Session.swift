import Foundation
import os.log

extension EternalTerminalRuntime {
    func persistCheckpoint() async {
        guard let session else { return }
        do {
            try await session.persistCheckpoint { [weak self] in
                self?.isCurrentOwner == true
            }
        } catch EternalTerminalSessionFailure.connectionClosed {
            return
        } catch is CancellationError {
            return
        } catch {
            logger.warning("Failed to save ET recovery checkpoint: \(error.localizedDescription, privacy: .public)")
        }
    }

    func prepareForApplicationBackground() async {
        guard let session else { return }
        do {
            try await session.prepareForApplicationBackground { [weak self] in
                self?.isCurrentOwner == true
            }
        } catch EternalTerminalSessionFailure.connectionClosed {
            return
        } catch is CancellationError {
            return
        } catch {
            logger.warning("Failed to save ET background checkpoint: \(error.localizedDescription, privacy: .public)")
        }
    }

    func resumeFromApplicationBackground() async {
        guard let session, isCurrentOwner else { return }
        await session.resumeFromApplicationBackground()
        guard isCurrentOwner else { return }
        // Resume writes before checking a socket that may have become stale
        // during suspension. ET restores the existing reliable byte stream.
        await session.notifyNetworkPathChanged()
    }

    func prepareForReconnect() async throws {
        guard let session else { return }
        do {
            // The last background snapshot can predate input, heartbeats, and
            // output on this live session. Freeze writes and save before detach.
            try await session.prepareForApplicationBackground { [weak self] in
                self?.isCurrentOwner == true
            }
            try Task.checkCancellation()
        } catch EternalTerminalSessionFailure.connectionClosed {
            // An ended client no longer has protocol state to save.
            return
        } catch is CancellationError {
            if isCurrentOwner {
                await session.resumeFromApplicationBackground()
            }
            throw CancellationError()
        } catch {
            if isCurrentOwner {
                await session.resumeFromApplicationBackground()
            }
            publishFailure(error, host: server.host, port: server.eternalTerminalPort)
            throw error
        }
    }

    func close() async {
        let session = detachActiveSession()
        outputSink = nil
        await session?.close()
    }

    func detachActiveSession() -> (any EternalTerminalSession)? {
        connectTask?.cancel()
        outputTask?.cancel()
        stateTask?.cancel()
        connectTask = nil
        connectAttemptID = nil
        outputTask = nil
        stateTask = nil
        networkRecoveryProbe.reset()
        let activeSession = session
        session = nil
        return activeSession
    }

    func acceptPreparedSession(
        _ prepared: PreparedEternalTerminalSession,
        attemptID: UUID,
        host: String,
        port: Int
    ) -> Bool {
        guard connectAttemptID == attemptID, isCurrentOwner else { return false }
        session = prepared.session
        configureLifecycle(for: prepared.origin)
        observe(prepared.session, host: host, port: port)
        return true
    }

    func ownsConnectAttempt(
        _ attemptID: UUID
    ) -> Bool {
        connectAttemptID == attemptID
            && session != nil
            && isCurrentOwner
    }

    func finishConnectAttempt(_ attemptID: UUID) {
        guard connectAttemptID == attemptID else { return }
        connectAttemptID = nil
        connectTask = nil
    }

    func publishFailure(
        _ error: Error,
        forConnectAttempt attemptID: UUID,
        host: String,
        port: Int
    ) {
        guard connectAttemptID == attemptID else { return }
        publishFailure(error, host: host, port: port)
    }

    private func observe(
        _ session: any EternalTerminalSession,
        host: String,
        port: Int
    ) {
        outputTask = Task { [weak self] in
            for await data in session.output {
                guard !Task.isCancelled else { return }
                await self?.consumeOutput(data)
            }
        }

        stateTask = Task { [weak self] in
            for await state in session.stateChanges {
                if state == .sessionEnded {
                    await self?.outputTask?.value
                }
                guard !Task.isCancelled else { return }
                guard let work = self?.beginHandling(
                    state,
                    host: host,
                    port: port
                ) else { continue }
                do {
                    try await session.resize(
                        rows: work.rows,
                        cols: work.cols,
                        pixelWidth: work.pixelSize?.width,
                        pixelHeight: work.pixelSize?.height
                    )
                    self?.finishConnectedState(work)
                } catch EternalTerminalSessionFailure.applicationSuspended {
                    // Background preparation can pause writes after the
                    // connected event. Foreground verification reapplies size.
                } catch {
                    self?.publishFailure(error, host: host, port: port)
                }
            }
        }
    }

    private func configureLifecycle(for origin: EternalTerminalSessionOrigin) {
        guard origin == .resumed else { return }
        startupApplied = true
        let context = ownerAccess.resumeContext(paneId)
        standaloneStartupActionAwaitingExit = context == nil
            && ownerAccess.startupActionReplayPending(paneId)
        remoteSessionLifecycle = context
        remoteSessionLifecycleParser = context.map {
            RemoteSessionLifecycleStreamParser(observation: $0.observation)
        }
    }

    private func beginHandling(
        _ state: EternalTerminalSessionState,
        host: String,
        port: Int
    ) -> ConnectedStateWork? {
        guard isCurrentOwner else {
            return nil
        }
        if state == .sessionEnded {
            do {
                try dependencies.sessionPreparer.discardResumeState(for: paneId)
            } catch {
                publishFailure(error, host: host, port: port)
                return nil
            }
            let reason: TerminalShellEndReason = standaloneStartupActionAwaitingExit
                ? .standaloneStartupActionCompleted : .sessionEnded
            standaloneStartupActionAwaitingExit = false
            ownerAccess.handleShellEnd(paneId, identityToken, reason)
            return nil
        }
        if state == .closed, standaloneStartupActionAwaitingExit {
            standaloneStartupActionAwaitingExit = false
            ownerAccess.handleShellEnd(
                paneId,
                identityToken,
                .standaloneStartupActionCompleted
            )
            return nil
        }
        let recoveryProbeIDAtEvent = networkRecoveryProbe.pendingID
        if state == .connected {
            guard lastTerminalSize.cols > 0, lastTerminalSize.rows > 0 else {
                logger.error("ET connected without a valid terminal grid")
                return nil
            }
            return ConnectedStateWork(
                recoveryProbeID: recoveryProbeIDAtEvent,
                cols: lastTerminalSize.cols,
                rows: lastTerminalSize.rows,
                pixelSize: lastTerminalSize.pixels
            )
        }

        if case .failed(let error) = state {
            publishFailure(error, host: host, port: port)
            return nil
        }

        guard let connectionState = EternalTerminalStatePolicy.connectionState(
            for: state,
            host: host,
            port: port
        ) else { return nil }
        guard isCurrentOwner else {
            return nil
        }
        ownerAccess.updateConnectionState(paneId, connectionState)
        ownerAccess.markEternalTerminalTransport(paneId)
        return nil
    }

    private func finishConnectedState(_ work: ConnectedStateWork) {
        guard isCurrentOwner else { return }
        applyStartupPlanIfNeeded()
        networkRecoveryProbe.recordConnected(eventProbeID: work.recoveryProbeID)
        ownerAccess.updateConnectionState(paneId, .connected)
        ownerAccess.markEternalTerminalTransport(paneId)
    }
}
