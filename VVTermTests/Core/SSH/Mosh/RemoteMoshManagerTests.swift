import Foundation
import Testing
import MoshBootstrap
@testable import VVTerm

struct RemoteMoshManagerTests {
    @Test
    func parseValidMoshConnectOutput() throws {
        let key = "ABCDEFGHIJKLMNOPQRSTUV"
        let output = """
        MOSH CONNECT 60001 \(key)
        [mosh-server detached, pid = 12345]
        """

        let info = try RemoteMoshManager.shared.parseConnectInfo(from: output)
        #expect(info.port == 60001)
        #expect(info.key == key)
        #expect(info.serverPID == 12_345)
    }

    @Test
    func parseIgnoresUnrelatedPIDTextForCleanup() throws {
        let key = "ABCDEFGHIJKLMNOPQRSTUV"
        let output = """
        shell startup pid = 4242
        MOSH CONNECT 60001 \(key)
        """

        let info = try RemoteMoshManager.shared.parseConnectInfo(from: output)

        #expect(info.serverPID == nil)
    }

    @Test
    func malformedBootstrapWithDetachedPIDTerminatesServer() async {
        let key = "ABCDEFGHIJKLMNOPQRSTUV"
        let executor = MoshTerminationExecutor(results: [
            .success("""
            MOSH CONNECT invalid-port \(key)
            [mosh-server detached, pid = 12345]
            """),
            .success("")
        ])

        do {
            _ = try await RemoteMoshManager.shared.bootstrapConnectInfo(
                terminalType: .xterm256Color,
                startCommand: "printf action",
                execute: { command, timeout in
                    try await executor.execute(command: command, timeout: timeout)
                }
            )
            Issue.record("Expected malformed bootstrap failure")
        } catch let error as SSHError {
            guard case .moshBootstrapFailed = error else {
                Issue.record("Unexpected SSHError: \(error.localizedDescription)")
                return
            }
            #expect(MoshSSHFallbackPolicy.decision(
                after: MoshStartupFailure(
                    stage: .beforeUDPClient,
                    underlying: error
                ),
                startupCommand: "printf action",
                mayExecuteUserStartupAction: true
            ) == .allow)
        } catch {
            Issue.record("Unexpected error: \(error.localizedDescription)")
        }

        let invocations = await executor.snapshot()
        #expect(invocations.count == 2)
        #expect(invocations[1].command.contains("kill -TERM 12345"))
        #expect(invocations[1].timeout == .seconds(5))
    }

    @Test
    func parseMissingServerMapsToTypedSSHError() {
        do {
            _ = try RemoteMoshManager.shared.parseConnectInfo(from: "mosh-server: command not found")
            Issue.record("Expected moshServerMissing error")
        } catch let error as SSHError {
            guard case .moshServerMissing = error else {
                Issue.record("Unexpected SSHError: \(error.localizedDescription)")
                return
            }
        } catch {
            Issue.record("Unexpected error: \(error.localizedDescription)")
        }
    }

    @Test
    func parseMalformedOutputMapsToBootstrapError() {
        do {
            _ = try RemoteMoshManager.shared.parseConnectInfo(from: "MOSH CONNECT")
            Issue.record("Expected moshBootstrapFailed error")
        } catch let error as SSHError {
            guard case .moshBootstrapFailed = error else {
                Issue.record("Unexpected SSHError: \(error.localizedDescription)")
                return
            }
        } catch {
            Issue.record("Unexpected error: \(error.localizedDescription)")
        }
    }

    @Test
    func brokenDynamicLibraryMapsToRepairableRuntimeErrorWithoutExposingItInFallbackState() {
        let output = """
        dyld[86054]: Library not loaded: /opt/homebrew/opt/protobuf/lib/libprotobuf.34.0.0.dylib
          Referenced from: /opt/homebrew/Cellar/mosh/1.4.0/bin/mosh-server
        """

        do {
            _ = try RemoteMoshManager.shared.parseConnectInfo(from: output)
            Issue.record("Expected broken mosh-server runtime")
        } catch let error as SSHError {
            guard case .moshServerRuntimeBroken = error else {
                Issue.record("Unexpected SSHError: \(error.localizedDescription)")
                return
            }
        } catch {
            Issue.record("Unexpected error: \(error.localizedDescription)")
        }

        #expect(!MoshFallbackReason.serverRuntimeBroken.bannerMessage.contains("/opt/homebrew"))
    }

    @Test
    func bootstrapDiagnosticsRedactMoshSessionKeys() {
        let output = "MOSH CONNECT invalid-port ABCDEFGHIJKLMNOPQRSTUV\nother detail"

        let sanitized = RemoteMoshManager.shared.sanitizedBootstrapOutput(output)

        #expect(sanitized.contains("MOSH CONNECT <redacted>"))
        #expect(!sanitized.contains("ABCDEFGHIJKLMNOPQRSTUV"))
        #expect(sanitized.contains("other detail"))
    }

    @Test
    func installScriptContainsSupportedPackageManagers() {
        let script = RemoteMoshManager.shared.installScript()
        #expect(script.contains("apt-get"))
        #expect(script.contains("dnf"))
        #expect(script.contains("brew"))
        #expect(script.contains("mosh-server"))
        #expect(script.contains("mosh-server --version"))
        #expect(script.contains("brew reinstall mosh"))
        #expect(script.contains("apt-get install --reinstall"))
    }

    @Test
    func utf8LocaleExportScriptSetsUtf8LocaleVars() {
        let script = RemoteMoshManager.shared.utf8LocaleExportScript()
        #expect(script.contains("locale -a"))
        #expect(script.contains("locale charmap"))
        #expect(script.contains("C.UTF-8"))
        #expect(script.contains("vvterm_validate_utf8_locale"))
        #expect(script.contains("[Uu][Tt][Ff]*8"))
        #expect(script.contains("VVTERM_LOCALE_CANDIDATE"))
        #expect(script.contains("awk") == false)
        #expect(script.contains("IGNORECASE") == false)
        #expect(script.contains("export LANG="))
        #expect(script.contains("export LC_ALL="))
        #expect(script.contains("export LC_CTYPE="))
    }

    @Test
    func moshChildStartupScriptAlsoSetsUtf8Locale() {
        let script = RemoteMoshManager.shared.moshChildStartupScript(
            startCommand: "echo hi",
            terminalType: .xtermGhostty
        )

        #expect(script.contains("VVTERM_UTF8_LOCALE"))
        #expect(script.contains("TERM='xterm-256color'"))
        #expect(!script.contains("TERM_PROGRAM="))
        #expect(script.contains("echo hi"))
    }

    @Test
    func managedTmuxBootstrapKeepsNestedQuotingOutOfLoginShell() throws {
        let startCommand = RemoteTmuxCommandBuilder.attachCommand(
            themeStyle: deterministicRemoteSessionThemeStyle,
            sessionName: "vvterm_dev223",
            workingDirectory: "~",
            lifecycleEnvelope: deterministicRemoteSessionLifecycleEnvelope
        )
        let command = RemoteMoshManager.shared.bootstrapCommand(
            terminalType: .xtermGhostty,
            startCommand: startCommand
        )
        let prefix = "printf %s "
        let suffix = " | base64 -d | /bin/sh"

        #expect(command.hasPrefix(prefix))
        #expect(command.hasSuffix(suffix))
        #expect(!command.contains("'"))
        #expect(!command.contains("\""))
        #expect(!command.contains("\\"))
        #expect(!command.contains("\n"))

        let encodedStart = command.index(command.startIndex, offsetBy: prefix.count)
        let encodedEnd = command.index(command.endIndex, offsetBy: -suffix.count)
        let encodedBody = String(command[encodedStart..<encodedEnd])
        let decodedData = try #require(Data(base64Encoded: encodedBody))
        let decodedBody = try #require(String(data: decodedData, encoding: .utf8))

        #expect(decodedBody.hasPrefix("exec /bin/sh -lc "))
        #expect(decodedBody.contains("mosh-server new"))
        #expect(decodedBody.contains("vvterm_dev223"))
    }

    @Test
    func localeBootstrapErrorMessageIsSpecific() {
        let error = RemoteMoshManager.shared.mapInvalidConnectLine(
            output: "mosh-server needs a UTF-8 native locale to run."
        )

        switch error {
        case .moshBootstrapFailed(let message):
            #expect(message.contains("UTF-8 locale"))
            #expect(message.contains("mosh-server needs a UTF-8 native locale"))
        default:
            Issue.record("Expected moshBootstrapFailed for invalid connect line")
        }
    }

    @Test
    func moshStartupScriptContainsDefaultShell() {
        let script = RemoteTerminalBootstrap.moshStartupScript(startCommand: nil)
        #expect(script.contains("$SHELL"))
        #expect(script.contains("TERM='xterm-256color'"))
    }

    @Test
    func moshStartupScriptUsesConservativeTerminalTypeEvenWhenGhosttyIsInstalled() {
        let script = RemoteTerminalBootstrap.moshStartupScript(
            startCommand: "echo hi",
            terminalType: .xtermGhostty
        )
        #expect(script.contains("TERM='xterm-256color'"))
        #expect(script.contains("echo hi"))
    }

    @Test
    func mapBootstrapPermissionDeniedProducesReadableSSHError() {
        let mapped = RemoteMoshManager.shared.mapBootstrapError(.permissionDenied)
        switch mapped {
        case .moshBootstrapFailed(let message):
            #expect(message.contains("Permission denied"))
        default:
            Issue.record("Expected a bootstrap failure for permissionDenied")
        }
    }

    @Test(arguments: [
        MoshBootstrapError.invalidPort,
        .invalidKey,
        .processExited
    ])
    func mapsBootstrapParsingFailuresToOneError(_ error: MoshBootstrapError) {
        let mapped = RemoteMoshManager.shared.mapBootstrapError(error)

        guard case .moshBootstrapFailed = mapped else {
            Issue.record("Expected a bootstrap failure")
            return
        }
    }

    @Test
    func endpointCandidatesPreferConfiguredHostThenDistinctSSHPeer() {
        #expect(
            MoshEndpointCandidatePolicy.hosts(
                configuredHost: "server.example.com",
                sshPeerHost: "100.64.0.10"
            ) == ["server.example.com", "100.64.0.10"]
        )
        #expect(
            MoshEndpointCandidatePolicy.hosts(
                configuredHost: "100.64.0.10",
                sshPeerHost: "100.64.0.10"
            ) == ["100.64.0.10"]
        )
    }

    @Test
    func fallbackReasonsAreActionable() {
        #expect(MoshFallbackReason.bootstrapFailed.bannerMessage.contains("could not start"))
        #expect(MoshFallbackReason.invalidEndpoint.bannerMessage.contains("address"))
        #expect(MoshFallbackReason.udpTimeout.bannerMessage.contains("UDP"))
        #expect(MoshFallbackReason.clientSessionFailed.bannerMessage.contains("client session"))
    }

    @Test
    func moshPortClassificationDoesNotExposeExactPort() {
        #expect(RemoteMoshManager.portClass(60001) == .standardMoshRange)
        #expect(RemoteMoshManager.portClass(22) == .privileged)
        #expect(RemoteMoshManager.portClass(50_000) == .otherUnprivileged)
    }
}
