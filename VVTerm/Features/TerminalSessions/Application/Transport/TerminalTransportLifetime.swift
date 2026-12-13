import Foundation

/// Owns transport identities, queued I/O, and cleanup for one terminal manager.
@MainActor
final class TerminalTransportLifetime {
    struct SSHResizeState: Equatable {
        let clientIdentity: ObjectIdentifier
        let shellId: UUID
        let cols: Int
        let rows: Int
        let pixelSize: TerminalPixelSize?
    }

    static let defaultResizeCoalesceDelay: Duration = .milliseconds(80)

    let registry: TerminalTransportRegistry<EternalTerminalRuntime>

    private var writeQueuesByPane: [UUID: TerminalTransportWriteQueue] = [:]
    private var lastSSHResizeByPane: [UUID: SSHResizeState] = [:]
    private struct PendingResize {
        let state: SSHResizeState
        var waitingForDebounce: Bool
        let task: Task<Void, Never>
    }
    private var pendingResizes: [UUID: PendingResize] = [:]

    init(staleShellStartThreshold: TimeInterval = 120) {
        registry = TerminalTransportRegistry(
            staleShellStartThreshold: staleShellStartThreshold
        )
    }

    isolated deinit {
        let drainedTransports = drain()
        for client in drainedTransports.clients {
            Task { await client.disconnect() }
        }
        for runtime in drainedTransports.runtimes {
            Task { @MainActor in await runtime.close() }
        }
    }

    func writeQueue(for paneId: UUID) -> TerminalTransportWriteQueue {
        if let queue = writeQueuesByPane[paneId] {
            return queue
        }
        let queue = TerminalTransportWriteQueue()
        writeQueuesByPane[paneId] = queue
        return queue
    }

    /// Coalesces rapid resize bursts (such as split-pane animations or divider
    /// drags) so only the final settled geometry is sent over SSH, while
    /// immediate resizes (such as initial shell attach) dispatch right away.
    @discardableResult
    func scheduleCoalescedResize(
        for paneId: UUID,
        state: SSHResizeState,
        debounce: Duration,
        dispatch: @MainActor @escaping @Sendable () async -> Bool
    ) -> Task<Void, Never>? {
        // Initial attachment can expedite a delayed resize, but never interrupt a send.
        if let pending = pendingResizes[paneId], pending.state == state,
           debounce > .zero || !pending.waitingForDebounce {
            return pending.task
        }
        pendingResizes.removeValue(forKey: paneId)?.task.cancel()
        guard lastSSHResizeByPane[paneId] != state else { return nil }

        let task = Task(priority: .userInitiated) { [weak self] in
            if debounce > .zero { try? await Task.sleep(for: debounce) }
            guard !Task.isCancelled else { return }
            // A replacement can arrive while the transport is suspended.
            // Until it returns, the previous size is no longer certain.
            self?.pendingResizes[paneId]?.waitingForDebounce = false
            self?.lastSSHResizeByPane[paneId] = nil
            let sent = await dispatch()
            guard !Task.isCancelled else { return }
            self?.pendingResizes[paneId] = nil
            if sent { self?.lastSSHResizeByPane[paneId] = state }
        }
        pendingResizes[paneId] = PendingResize(state: state, waitingForDebounce: debounce > .zero, task: task)
        return task
    }

    func cancelQueuedIO(for paneId: UUID) {
        writeQueuesByPane.removeValue(forKey: paneId)?.cancel()
        pendingResizes.removeValue(forKey: paneId)?.task.cancel()
        lastSSHResizeByPane.removeValue(forKey: paneId)
    }

    func drain() -> TerminalTransportRegistry<EternalTerminalRuntime>.DrainResult {
        let drainedTransports = registry.drain()
        let queues = Array(writeQueuesByPane.values)
        let resizeTasks = pendingResizes.values.map(\.task)
        writeQueuesByPane.removeAll()
        pendingResizes.removeAll()
        lastSSHResizeByPane.removeAll()
        for queue in queues {
            queue.cancel()
        }
        for task in resizeTasks {
            task.cancel()
        }
        return drainedTransports
    }
}
