import CoreGraphics
import Foundation
import Testing
@testable import VVTerm

@Suite(.serialized)
@MainActor
struct GhosttyTerminalOutputRuntimeTests {
    #if os(iOS)
    @Test
    func pausedTerminalStillAcceptsOutputAndResumesDrawing() async throws {
        let app = GhosttyRuntime()
        defer { app.cleanup() }
        let terminal = makeTerminal(app: app, appHandle: try #require(app.app))
        defer { terminal.cleanup() }
        terminal.pauseRendering()

        #expect(await terminal.receiveTerminalOutput(Data("output while Photos is open\r\n".utf8)))
        #expect(terminal.isRenderingPaused)
        terminal.resumeRendering()
        #expect(!terminal.isRenderingPaused)
    }
    #endif

    @Test
    func remoteStatusQueryReturnsThroughTheHostWriteCallback() async throws {
        let app = GhosttyRuntime()
        defer { app.cleanup() }
        let terminal = makeTerminal(app: app, appHandle: try #require(app.app))
        defer { terminal.cleanup() }

        var response = Data()
        terminal.writeCallback = { response.append($0) }
        terminal.setupWriteCallback()
        try #require(await terminal.receiveTerminalOutput(Data("\u{1B}[5n".utf8)))

        // Ghostty queues the reply on its I/O thread after parsing the request.
        let expected = Data("\u{1B}[0n".utf8)
        let deadline = ContinuousClock.now + .seconds(2)
        while response.count < expected.count && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(response == expected)
    }

    @Test
    func largeTerminalResponseBurstCompletesWithoutBlockingMainActor() async throws {
        let app = GhosttyRuntime()
        defer { app.cleanup() }
        let appHandle = try #require(app.app)
        let terminal = makeTerminal(app: app, appHandle: appHandle)
        defer { terminal.cleanup() }

        let output = String(repeating: "\u{1B}[c", count: 96)

        #expect(await terminal.receiveTerminalOutput(Data(output.utf8)))
    }

    @Test
    func cleanupReleasesIdleSurfaceBeforeRuntimeShutdown() throws {
        let app = GhosttyRuntime()
        defer { app.cleanup() }
        let appHandle = try #require(app.app)
        let terminal = makeTerminal(app: app, appHandle: appHandle)
        let surface = try #require(terminal.surface)

        terminal.cleanup()

        #expect(surface.unsafeCValue == nil)
    }

    private func makeTerminal(
        app: GhosttyRuntime,
        appHandle: ghostty_app_t
    ) -> GhosttyTerminalView {
        #if os(iOS)
        GhosttyTerminalView(
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            worktreePath: FileManager.default.currentDirectoryPath,
            ghosttyApp: appHandle,
            appWrapper: app,
            paneId: "large-terminal-response-burst",
            terminalAccessoryInputSnapshot: TerminalAccessoryInputSnapshot(
                profile: .defaultValue(lastWriterDeviceId: "large-terminal-response-burst-test"),
                showsDismissKeyboardButton: true
            ),
            useCustomIO: true
        )
        #else
        GhosttyTerminalView(
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            worktreePath: FileManager.default.currentDirectoryPath,
            ghosttyApp: appHandle,
            appWrapper: app,
            paneId: "large-terminal-response-burst",
            useCustomIO: true
        )
        #endif
    }
}
