import Foundation
import Darwin
import os.log

extension SSHSession {
    // MARK: - Shell

    func startShell(
        cols: Int,
        rows: Int,
        pixelSize: TerminalPixelSize? = nil,
        startupCommand: String? = nil,
        environment: RemoteEnvironment = .fallbackPOSIX,
        terminalType: RemoteTerminalType = RemoteTerminalBootstrap.defaultTerminalType
    ) async throws -> ShellHandle {
        guard isActive, let session = libssh2Session else {
            throw SSHError.disconnectedBeforeShellRequest
        }
        guard let wireSize = TerminalGeometryConversion.gridSize(cols: cols, rows: rows) else {
            throw SSHError.unknown("Invalid terminal size \(cols)x\(rows)")
        }

        let startupId = UUID()
        shellStartupsInFlight.insert(startupId)
        var pendingChannel: OpaquePointer?
        var shouldInvalidateTransport = false
        var processRequestStarted = false
        defer {
            if shouldInvalidateTransport {
                invalidateTransport()
            }
            shellStartupsInFlight.remove(startupId)
            if !isActive {
                cleanupLibssh2()
            }
        }

        do {
            // Keep the shared session nonblocking. libssh2 1.11.1 returns
            // EAGAIN when another caller owns a partial packet; yielding here
            // lets that owner finish instead of making a blocking caller spin.
            let channelToken = startupTrace?.begin(.shellChannel)
            let channel: OpaquePointer
            do {
                channel = try await openShellStartupChannel(session: session)
                pendingChannel = channel
                try validateShellStartup(session: session)
                if let channelToken { startupTrace?.end(channelToken) }
            } catch {
                if let channelToken {
                    startupTrace?.end(
                        channelToken,
                        outcome: error is CancellationError ? "cancelled" : "failed"
                    )
                }
                throw error
            }

            // Mirror Ghostty's SSH behavior so remote prompts/themes can detect
            // 24-bit color support without changing TERM compatibility.
            for variable in RemoteTerminalBootstrap.terminalEnvironment() {
                let result = try await performShellStartupCall(session: session) {
                    libssh2_channel_setenv_ex(
                        channel,
                        variable.name,
                        UInt32(variable.name.utf8.count),
                        variable.value,
                        UInt32(variable.value.utf8.count)
                    )
                }

                // Many SSH servers gate env forwarding via AcceptEnv; continue when
                // a variable is rejected so interactive sessions still start.
                if result != 0 {
                    logger.debug("Remote SSH server rejected env \(variable.name, privacy: .public): \(result)")
                }
            }

            let ptyToken = startupTrace?.begin(.ptyRequest)
            let ptyResult: Int32
            do {
                #if DEBUG
                notifyShellStartupTestHook(.ptyRequest, session: session)
                #endif
                ptyResult = try await performShellStartupCall(session: session) {
                    libssh2_channel_request_pty_ex(
                        channel,
                        terminalType.rawValue,
                        UInt32(terminalType.rawValue.utf8.count),
                        nil,
                        0,
                        wireSize.cols,
                        wireSize.rows,
                        Int32(pixelSize?.width ?? 0),
                        Int32(pixelSize?.height ?? 0)
                    )
                }
            } catch {
                if let ptyToken {
                    startupTrace?.end(
                        ptyToken,
                        outcome: error is CancellationError ? "cancelled" : "failed"
                    )
                }
                throw error
            }
            guard ptyResult == 0 else {
                if let ptyToken { startupTrace?.end(ptyToken, outcome: "failed") }
                throw SSHError.ptyRequestFailed
            }
            if let ptyToken { startupTrace?.end(ptyToken) }

            let shellToken = startupTrace?.begin(.shellRequest)
            let shellResult: Int32
            do {
                #if DEBUG
                notifyShellStartupTestHook(.shellRequest, session: session)
                #endif
                switch RemoteTerminalBootstrap.launchPlan(
                    startupCommand: startupCommand,
                    environment: environment
                ) {
                case .shell:
                    shellResult = try await performShellStartupCall(session: session) {
                        processRequestStarted = true
                        let result = libssh2_channel_process_startup(
                            channel,
                            "shell",
                            5,
                            nil,
                            0
                        )
                        #if DEBUG
                        notifyShellStartupTestHook(.processRequestStarted, session: session)
                        #endif
                        return result
                    }
                case .exec(let command):
                    guard let commandByteCount = UInt32(exactly: command.utf8.count) else {
                        throw SSHError.unknown("The shell command is too large")
                    }
                    shellResult = try await performShellStartupCall(session: session) {
                        processRequestStarted = true
                        let result = command.withCString { pointer in
                            libssh2_channel_process_startup(
                                channel,
                                "exec",
                                4,
                                pointer,
                                commandByteCount
                            )
                        }
                        #if DEBUG
                        notifyShellStartupTestHook(.processRequestStarted, session: session)
                        #endif
                        return result
                    }
                case .unsupportedStartupCommand:
                    throw SSHError.unsupportedRemoteShellForStartupCommand
                }
            } catch {
                if let shellToken {
                    startupTrace?.end(
                        shellToken,
                        outcome: error is CancellationError ? "cancelled" : "failed"
                    )
                }
                if processRequestStarted {
                    throw SSHError.processRequestOutcomeUnknown
                }
                throw error
            }
            guard shellResult == 0 else {
                if let shellToken { startupTrace?.end(shellToken, outcome: "failed") }
                if shellResult == LIBSSH2_ERROR_CHANNEL_REQUEST_DENIED {
                    throw SSHError.processRequestDenied
                }
                throw SSHError.processRequestOutcomeUnknown
            }
            if let shellToken { startupTrace?.end(shellToken) }

            try validateShellStartup(session: session)
            logger.info("Shell started (\(cols)x\(rows))")

            let shellId = UUID()
            let output = TerminalOutputChannel()
            let stream = TerminalOutputStream(channel: output)
            shellChannels[shellId] = ShellChannelState(
                id: shellId,
                channel: channel,
                output: output
            )

            pendingChannel = nil
            startIOLoop()
            return ShellHandle(id: shellId, stream: stream)
        } catch is CancellationError {
            shouldInvalidateTransport = true
            if processRequestStarted {
                throw SSHError.processRequestOutcomeUnknown
            }
            throw CancellationError()
        } catch SSHError.notConnected {
            shouldInvalidateTransport = true
            if processRequestStarted {
                throw SSHError.processRequestOutcomeUnknown
            }
            throw SSHError.disconnectedBeforeShellRequest
        } catch {
            if let pendingChannel {
                if await discardShellStartupChannel(pendingChannel, session: session) {
                    #if DEBUG
                    discardedShellStartupChannelCount += 1
                    #endif
                    self.logger.debug("Discarded failed shell startup channel")
                } else {
                    shouldInvalidateTransport = true
                }
            }
            throw error
        }
    }

    func validateShellStartup(session: OpaquePointer) throws {
        try Task.checkCancellation()
        guard isActive,
              !hasBeenCleaned,
              let currentSession = libssh2Session,
              currentSession == session,
              socket >= 0,
              atomicSocket.isUsable else {
            throw SSHError.notConnected
        }
    }

    func waitForShellStartupRetry(session: OpaquePointer) async throws {
        try validateShellStartup(session: session)
        await waitForSocket()
        await Task.yield()
        try validateShellStartup(session: session)
    }
}
