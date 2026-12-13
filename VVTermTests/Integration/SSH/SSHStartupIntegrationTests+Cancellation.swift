import Foundation
import Testing
@testable import VVTerm

extension SSHStartupIntegrationTests {
    @Test
    func cancellingAtEachStartupBoundaryStopsStartupAndAllowsFreshConnection() async throws {
        guard let configuration = try Configuration.fromEnvironment() else { return }
        let previousKnownHost = KnownHostsManager.shared.entry(
            for: configuration.host,
            port: configuration.port
        )
        defer {
            restoreKnownHost(
                previousKnownHost,
                host: configuration.host,
                port: configuration.port
            )
        }

        for testCase in shellStartupCases {
            let stage = testCase.stage
            let client = makeIntegrationSSHClient()
            let (server, credentials) = makeStandardConnection(configuration: configuration)
            let session = try await client.connect(to: server, credentials: credentials)
            let barrier = ShellStartupBarrier(stage: stage)
            await session.setShellStartupTestHook { event in
                barrier.handle(event)
            }

            let startup = Task {
                try await client.startShell(
                    cols: 80,
                    rows: 24,
                    startupCommand: testCase.startupCommand
                )
            }

            guard barrier.waitUntilEntered() else {
                startup.cancel()
                barrier.resume()
                await client.disconnect()
                Issue.record("Shell startup did not reach the \(stage) boundary")
                continue
            }

            startup.cancel()
            barrier.resume()

            do {
                let shell = try await startup.value
                await client.closeShell(shell.id)
                Issue.record("Cancelled \(stage) startup returned a live shell")
            } catch SSHError.processRequestOutcomeUnknown
                where stage == .processRequestStarted {
                // The process request already reached libssh2.
            } catch is CancellationError where stage != .processRequestStarted {
                // The process request was not sent.
            } catch {
                Issue.record("Cancelled \(stage) startup returned unexpected error: \(error)")
            }

            #expect(barrier.sessionWasBlocking == false)
            #expect(await client.isConnected == false)
            await session.setShellStartupTestHook(nil)
            await client.disconnect()

            _ = try await client.connect(to: server, credentials: credentials)
            let replacement = try await client.startShell(cols: 80, rows: 24)
            await client.closeShell(replacement.id)
            await client.disconnect()
        }
    }

    @Test
    func disconnectingAtEachStartupBoundaryFailsCleanly() async throws {
        guard let configuration = try Configuration.fromEnvironment() else { return }
        let previousKnownHost = KnownHostsManager.shared.entry(
            for: configuration.host,
            port: configuration.port
        )
        defer {
            restoreKnownHost(
                previousKnownHost,
                host: configuration.host,
                port: configuration.port
            )
        }

        for testCase in shellStartupCases {
            let stage = testCase.stage
            let client = makeIntegrationSSHClient()
            let (server, credentials) = makeStandardConnection(configuration: configuration)
            let session = try await client.connect(to: server, credentials: credentials)
            let barrier = ShellStartupBarrier(stage: stage)
            await session.setShellStartupTestHook { event in
                barrier.handle(event)
            }

            let startup = Task {
                try await client.startShell(
                    cols: 80,
                    rows: 24,
                    startupCommand: testCase.startupCommand
                )
            }

            guard barrier.waitUntilEntered() else {
                startup.cancel()
                barrier.resume()
                await client.disconnect()
                Issue.record("Shell startup did not reach the \(stage) boundary")
                continue
            }

            let disconnect = Task {
                await client.disconnect()
            }
            for _ in 0..<1_000 {
                if await client.isAborted { break }
                await Task.yield()
            }
            #expect(await client.isAborted)
            barrier.resume()

            do {
                let shell = try await startup.value
                await client.closeShell(shell.id)
                Issue.record("Disconnected \(stage) startup returned a live shell")
            } catch SSHError.processRequestOutcomeUnknown
                where stage == .processRequestStarted {
                // The process request already reached libssh2.
            } catch SSHError.notConnected where stage != .processRequestStarted {
                // The process request was not sent.
            } catch SSHError.disconnectedBeforeShellRequest
                where stage != .processRequestStarted {
                // The process request was not sent.
            } catch {
                Issue.record("Disconnected \(stage) startup returned unexpected error: \(error)")
            }

            #expect(barrier.sessionWasBlocking == false)
            await session.setShellStartupTestHook(nil)
            await disconnect.value

            _ = try await client.connect(to: server, credentials: credentials)
            let replacement = try await client.startShell(cols: 80, rows: 24)
            await client.closeShell(replacement.id)
            await client.disconnect()
        }
    }

    @Test
    func commandScopedTimeoutLeavesConnectionUsable() async throws {
        guard let configuration = try Configuration.fromEnvironment() else { return }
        let previousKnownHost = KnownHostsManager.shared.entry(for: configuration.host, port: configuration.port)
        defer { restoreKnownHost(previousKnownHost, host: configuration.host, port: configuration.port) }
        let client = makeIntegrationSSHClient()
        let (server, credentials) = makeStandardConnection(configuration: configuration)
        do {
            _ = try await client.connect(to: server, credentials: credentials)
            do {
                _ = try await client.execute("sleep 5", timeout: .milliseconds(100), timeoutScope: .command)
                Issue.record("The slow command must time out")
            } catch SSHError.timeout {
                // Only this exec channel is cancelled; the authenticated connection stays usable.
            }
            let output = try await client.execute("printf 'still-connected'", timeout: .seconds(3))
            #expect(output == "still-connected")
            await client.disconnect()
        } catch {
            await client.disconnect()
            throw error
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VVTERM_SSH_INTEGRATION"] == "1"))
    func checkedCommandReceivesExitStatusAfterOutputEnds() async throws {
        let configuration = try #require(try Configuration.fromEnvironment())
        let previousKnownHost = KnownHostsManager.shared.entry(for: configuration.host, port: configuration.port)
        defer { restoreKnownHost(previousKnownHost, host: configuration.host, port: configuration.port) }
        let client = makeIntegrationSSHClient()
        let (server, credentials) = makeStandardConnection(configuration: configuration)
        do {
            _ = try await client.connect(to: server, credentials: credentials)
            let command = "printf result; exec 1>&- 2>&-; sleep 0.1; exit 23"
            let output = try await client.execute(command, timeout: .seconds(3))
            #expect(output == "result")
            do {
                try await client.executeChecked(command, timeout: .seconds(3))
                Issue.record("A nonzero exit must fail even when stdout ends first")
            } catch let error as SSHCommandExitError {
                #expect(error.exitStatus == 23)
            }
            #expect(try await client.executeChecked("printf ready", timeout: .seconds(3)) == "ready")
            await client.disconnect()
        } catch {
            await client.disconnect()
            throw error
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VVTERM_SSH_INTEGRATION"] == "1"))
    func uploadedFileIsClosedBeforeTheShellReadsAndRemovesIt() async throws {
        let configuration = try #require(try Configuration.fromEnvironment())
        let previousKnownHost = KnownHostsManager.shared.entry(for: configuration.host, port: configuration.port)
        defer { restoreKnownHost(previousKnownHost, host: configuration.host, port: configuration.port) }
        let client = makeIntegrationSSHClient()
        let (server, credentials) = makeStandardConnection(configuration: configuration)
        do {
            let session = try await client.connect(to: server, credentials: credentials)
            let directory = try await session.resolveHomeDirectory()
            let path = directory + "/.vvterm-write-test-" + UUID().uuidString
            let data = Data(String(repeating: "test data\n", count: 1_000).utf8)
            do {
                try await session.writeFile(data, to: path, permissions: 0o600)
                let quoted = RemoteTerminalBootstrap.shellQuoted(path)
                let output = try await client.executeChecked("cat \(quoted) && rm -f \(quoted)", timeout: .seconds(3))
                #expect(Data(output.utf8) == data)
            } catch {
                try? await session.deleteFile(at: path)
                throw error
            }
            await client.disconnect()
        } catch {
            await client.disconnect()
            throw error
        }
    }

    @Test
    func rejectedPTYCleansChannelAndLeavesSessionUsable() async throws {
        guard let configuration = try Configuration.fromEnvironment(),
              let rejectedPTYPort = integrationPort(named: "VVTERM_SSH_REJECT_PTY_PORT") else { return }

        let rejectedConfiguration = configuration.withPort(rejectedPTYPort)
        let previousKnownHost = KnownHostsManager.shared.entry(
            for: rejectedConfiguration.host,
            port: rejectedConfiguration.port
        )
        defer {
            restoreKnownHost(
                previousKnownHost,
                host: rejectedConfiguration.host,
                port: rejectedConfiguration.port
            )
        }

        let client = makeIntegrationSSHClient()
        let (server, credentials) = makeStandardConnection(configuration: rejectedConfiguration)
        do {
            let session = try await client.connect(to: server, credentials: credentials)
            do {
                let shell = try await client.startShell(cols: 80, rows: 24)
                await client.closeShell(shell.id)
                Issue.record("PTY-rejecting server returned a live shell")
            } catch SSHError.ptyRequestFailed {
                // Expected server rejection.
            } catch {
                Issue.record("PTY-rejecting server returned unexpected error: \(error)")
            }

            #expect(await session.discardedShellStartupChannelsForTesting() == 1)
            let output = try await client.execute("printf '__VVTERM_DEV201_CHANNEL_OK__'")
            #expect(output == "__VVTERM_DEV201_CHANNEL_OK__")
            await client.disconnect()
        } catch {
            await client.disconnect()
            throw error
        }
    }

    @Test
    func disconnectedTmuxProbeIsIndeterminateAndFreshConnectionRecovers() async throws {
        guard let configuration = try Configuration.fromEnvironment() else { return }
        let previousKnownHost = KnownHostsManager.shared.entry(
            for: configuration.host,
            port: configuration.port
        )
        defer {
            restoreKnownHost(
                previousKnownHost,
                host: configuration.host,
                port: configuration.port
            )
        }

        let staleClient = makeIntegrationSSHClient()
        let replacementClient = makeIntegrationSSHClient()
        let tmux = RemoteTmuxManager()
        let (server, credentials) = makeStandardConnection(configuration: configuration)

        do {
            _ = try await staleClient.connect(to: server, credentials: credentials)
            let initialAvailability = await tmux.tmuxAvailability(
                using: staleClient
            )
            guard case .available(let initialBackend) = initialAvailability else {
                Issue.record("Expected tmux to be available")
                return
            }
            #expect(initialBackend.variant == .unixTmux)
            #expect(initialBackend.executablePath.hasPrefix("/"))

            await staleClient.disconnect()
            let staleAvailability = await tmux.tmuxAvailability(
                using: staleClient
            )
            #expect(staleAvailability == .indeterminate(.disconnected))

            _ = try await replacementClient.connect(to: server, credentials: credentials)
            let recoveredAvailability = await tmux.tmuxAvailability(
                using: replacementClient
            )
            guard case .available(let recoveredBackend) = recoveredAvailability else {
                Issue.record("Expected tmux to recover")
                return
            }
            #expect(recoveredBackend.variant == .unixTmux)
            #expect(recoveredBackend.executablePath.hasPrefix("/"))
            await replacementClient.disconnect()
        } catch {
            await staleClient.disconnect()
            await replacementClient.disconnect()
            throw error
        }
    }
}
