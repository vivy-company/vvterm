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
    private var pendingResizeTasksByPane: [UUID: Task<Void, Never>] = [:]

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
    func scheduleCoalescedResize(
        for paneId: UUID,
        state: SSHResizeState,
        debounce: Duration,
        dispatch: @MainActor @escaping @Sendable () async -> Void
    ) {
        pendingResizeTasksByPane.removeValue(forKey: paneId)?.cancel()

        if lastSSHResizeByPane[paneId] == state {
            return
        }

        if debounce <= .zero {
            lastSSHResizeByPane[paneId] = state
            let task = Task(priority: .userInitiated) {
                await dispatch()
            }
            pendingResizeTasksByPane[paneId] = task
            return
        }

        let task = Task(priority: .userInitiated) { [weak self] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled, let self else { return }
            guard self.lastSSHResizeByPane[paneId] != state else {
                self.pendingResizeTasksByPane.removeValue(forKey: paneId)
                return
            }
            self.lastSSHResizeByPane[paneId] = state
            await dispatch()
        }
        pendingResizeTasksByPane[paneId] = task
    }

    func cancelQueuedIO(for paneId: UUID) {
        writeQueuesByPane.removeValue(forKey: paneId)?.cancel()
        pendingResizeTasksByPane.removeValue(forKey: paneId)?.cancel()
        lastSSHResizeByPane.removeValue(forKey: paneId)
    }

    func drain() -> TerminalTransportRegistry<EternalTerminalRuntime>.DrainResult {
        let drainedTransports = registry.drain()
        let queues = Array(writeQueuesByPane.values)
        let resizeTasks = Array(pendingResizeTasksByPane.values)
        writeQueuesByPane.removeAll()
        pendingResizeTasksByPane.removeAll()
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
