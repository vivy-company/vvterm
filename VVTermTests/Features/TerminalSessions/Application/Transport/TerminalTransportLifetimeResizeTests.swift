import Foundation
import Testing
@testable import VVTerm

private actor ResizeDispatchRecorder {
    private var dispatched: [(cols: Int, rows: Int)] = []

    func record(cols: Int, rows: Int) {
        dispatched.append((cols, rows))
    }

    func values() -> [[Int]] {
        dispatched.map { [$0.cols, $0.rows] }
    }
}

private final class DummyClientToken {}

@MainActor
struct TerminalTransportLifetimeResizeTests {
    @Test
    func rapidResizeBurstCoalescesIntoSingleFinalDispatch() async {
        let lifetime = TerminalTransportLifetime()
        let paneId = UUID()
        let shellId = UUID()
        let token = DummyClientToken()
        let clientIdentity = ObjectIdentifier(token)
        let recorder = ResizeDispatchRecorder()

        var last: Task<Void, Never>?
        for step in 1...10 {
            let cols = 80 + step * 8
            let rows = 40
            last = lifetime.scheduleCoalescedResize(
                for: paneId,
                state: .init(
                    clientIdentity: clientIdentity,
                    shellId: shellId,
                    cols: cols,
                    rows: rows,
                    pixelSize: nil
                ),
                debounce: .milliseconds(30)
            ) {
                await recorder.record(cols: cols, rows: rows)
                return true
            }
        }

        await last?.value
        #expect(await recorder.values() == [[160, 40]])
    }

    @Test
    func duplicateResizePreservesPendingSend() async {
        let lifetime = TerminalTransportLifetime()
        let paneId = UUID()
        let shellId = UUID()
        let token = DummyClientToken()
        let clientIdentity = ObjectIdentifier(token)
        let recorder = ResizeDispatchRecorder()
        let state = TerminalTransportLifetime.SSHResizeState(
            clientIdentity: clientIdentity,
            shellId: shellId,
            cols: 120,
            rows: 40,
            pixelSize: nil
        )

        let pending = lifetime.scheduleCoalescedResize(for: paneId, state: state, debounce: .zero) {
            guard !Task.isCancelled else { return false }
            await recorder.record(cols: 120, rows: 40)
            return true
        }
        let duplicate = lifetime.scheduleCoalescedResize(for: paneId, state: state, debounce: .zero) {
            guard !Task.isCancelled else { return false }
            await recorder.record(cols: 120, rows: 40)
            return true
        }

        await pending?.value
        await duplicate?.value
        #expect(await recorder.values() == [[120, 40]])
    }

    @Test
    func duplicateDuringDispatchKeepsTheCurrentSend() async {
        let lifetime = TerminalTransportLifetime()
        let pane = UUID()
        let size = TerminalTransportLifetime.SSHResizeState(
            clientIdentity: ObjectIdentifier(lifetime), shellId: UUID(), cols: 80, rows: 24, pixelSize: nil
        )
        var duplicate: Task<Void, Never>?
        let first = lifetime.scheduleCoalescedResize(for: pane, state: size, debounce: .zero) {
            duplicate = lifetime.scheduleCoalescedResize(for: pane, state: size, debounce: .zero) {
                Issue.record("A duplicate interrupted an active resize")
                return false
            }
            return !Task.isCancelled
        }
        await first?.value
        await duplicate?.value
        #expect(first != nil)
        #expect(first == duplicate)
        #expect(first?.isCancelled == false)
    }

    @Test
    func immediateAttachExpeditesTheSameDelayedSize() async {
        let lifetime = TerminalTransportLifetime()
        let pane = UUID()
        let size = TerminalTransportLifetime.SSHResizeState(
            clientIdentity: ObjectIdentifier(lifetime), shellId: UUID(), cols: 80, rows: 24, pixelSize: nil
        )
        var sent = false
        let delayed = lifetime.scheduleCoalescedResize(for: pane, state: size, debounce: .seconds(5)) {
            Issue.record("The delayed resize was replaced")
            return false
        }
        let immediate = lifetime.scheduleCoalescedResize(for: pane, state: size, debounce: .zero) {
            sent = true
            return true
        }
        #expect(delayed?.isCancelled == true)
        await immediate?.value
        #expect(sent)
    }

    @Test
    func failedResizeCanRetryAndSuccessfulSizeIsSuppressed() async {
        let lifetime = TerminalTransportLifetime()
        let pane = UUID()
        let size = TerminalTransportLifetime.SSHResizeState(
            clientIdentity: ObjectIdentifier(lifetime), shellId: UUID(), cols: 80, rows: 24, pixelSize: nil
        )
        var attempts = 0
        for _ in 0..<3 {
            let task = lifetime.scheduleCoalescedResize(for: pane, state: size, debounce: .zero) {
                attempts += 1
                return attempts > 1
            }
            await task?.value
        }
        #expect(attempts == 2)
    }

    @Test
    func cancelQueuedIOPreventsPendingResizeFromDispatching() async {
        let lifetime = TerminalTransportLifetime()
        let paneId = UUID()
        let shellId = UUID()
        let token = DummyClientToken()
        let clientIdentity = ObjectIdentifier(token)
        let recorder = ResizeDispatchRecorder()

        let pending = lifetime.scheduleCoalescedResize(
            for: paneId,
            state: .init(
                clientIdentity: clientIdentity,
                shellId: shellId,
                cols: 140,
                rows: 44,
                pixelSize: nil
            ),
            debounce: .milliseconds(40)
        ) {
            await recorder.record(cols: 140, rows: 44)
            return true
        }
        lifetime.cancelQueuedIO(for: paneId)

        await pending?.value
        #expect(await recorder.values().isEmpty)
    }
}
