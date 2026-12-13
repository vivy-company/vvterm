import Foundation
import Darwin
import os.log

extension SSHSession {
    func openRexChannel(path: String) async throws -> RexSSHChannel {
        guard let session = libssh2Session else { throw SSHError.notConnected }
        let id = UUID()
        shellStartupsInFlight.insert(id)
        defer {
            shellStartupsInFlight.remove(id)
            if !isActive { cleanupLibssh2() }
        }
        // Use Rex's own SSH bridge. macOS SSH servers can reject streamlocal
        // forwarding even when the login account can access the Rex socket.
        let command = RexEndpoint.dialCommand(path: path)
        guard let count = UInt32(exactly: command.utf8.count) else { throw RexConnectionError.invalidEndpoint }
        let channel = try await openShellStartupChannel(session: session)
        do {
            let status = try await performShellStartupCall(session: session) {
                libssh2_channel_process_startup(channel, "exec", 4, command, count)
            }
            guard status == 0 else { throw RexConnectionError.bridgeFailed }
            let output = TerminalOutputChannel()
            shellChannels[id] = ShellChannelState(id: id, channel: channel, output: output)
            startIOLoop()
            return RexSSHChannel(session: self, id: id, output: output)
        } catch {
            if isActive, !(await discardShellStartupChannel(channel, session: session)) {
                invalidateTransport()
            }
            throw error
        }
    }

    func openShellStartupChannel(session: OpaquePointer) async throws -> OpaquePointer {
        while true {
            try validateShellStartup(session: session)
            if let channel = libssh2_channel_open_ex(
                session,
                "session",
                UInt32("session".utf8.count),
                2 * 1024 * 1024,
                32768,
                nil,
                0
            ) {
                return channel
            }

            let error = libssh2_session_last_errno(session)
            guard error == LIBSSH2_ERROR_EAGAIN else {
                throw SSHError.channelOpenFailed
            }
            #if DEBUG
            notifyShellStartupTestHook(.channelOpenRetry, session: session)
            #endif
            do {
                try await waitForShellStartupRetry(session: session)
            } catch {
                invalidateTransport()
                await drainAbortedChannelOpen(session: session)
                throw error
            }
        }
    }

    func performShellStartupCall(
        session: OpaquePointer,
        operation: () -> Int32
    ) async throws -> Int32 {
        while true {
            try validateShellStartup(session: session)
            let result = operation()
            if result != LIBSSH2_ERROR_EAGAIN {
                try validateShellStartup(session: session)
                return result
            }
            do {
                try await waitForShellStartupRetry(session: session)
            } catch {
                invalidateTransport()
                await drainAbortedShellStartupCall(operation)
                throw error
            }
        }
    }

    private func drainAbortedChannelOpen(session: OpaquePointer) async {
        for _ in 0..<1_024 {
            if libssh2_channel_open_ex(
                session,
                "session",
                UInt32("session".utf8.count),
                2 * 1024 * 1024,
                32768,
                nil,
                0
            ) != nil || libssh2_session_last_errno(session) != LIBSSH2_ERROR_EAGAIN {
                return
            }
            await Task.yield()
        }
        logger.error("Unable to drain aborted libssh2 channel-open operation")
    }

    private func drainAbortedShellStartupCall(_ operation: () -> Int32) async {
        for _ in 0..<1_024 {
            if operation() != LIBSSH2_ERROR_EAGAIN {
                return
            }
            await Task.yield()
        }
        logger.error("Unable to drain aborted libssh2 shell-startup operation")
    }

    func discardShellStartupChannel(
        _ channel: OpaquePointer,
        session: OpaquePointer
    ) async -> Bool {
        let closeResult = await completeActiveChannelCleanupCall(session: session) {
            libssh2_channel_close(channel)
        }
        guard closeResult == 0 else { return false }

        let freeResult = await completeActiveChannelCleanupCall(session: session) {
            libssh2_channel_free(channel)
        }
        return freeResult == 0
    }

    func completeActiveChannelCleanupCall(
        session: OpaquePointer,
        operation: () -> Int32
    ) async -> Int32 {
        await completeChannelCleanupCall(
            canContinue: {
                isActive
                    && libssh2Session == session
                    && socket >= 0
                    && atomicSocket.isUsable
            },
            operation: operation
        )
    }

    private func completeChannelCleanupCall(
        canContinue: () -> Bool,
        operation: () -> Int32
    ) async -> Int32 {
        for _ in 0..<1_024 {
            guard canContinue() else {
                return -1
            }

            let result = operation()
            if result != LIBSSH2_ERROR_EAGAIN {
                return result
            }
            await waitForSocket()
            await Task.yield()
        }
        return LIBSSH2_ERROR_EAGAIN
    }

    #if DEBUG
    func completeChannelCleanupCallForTesting(
        results: [Int32]
    ) async -> (result: Int32, callCount: Int) {
        var pendingResults = results
        var callCount = 0
        let result = await completeChannelCleanupCall(
            canContinue: { true },
            operation: {
                callCount += 1
                guard !pendingResults.isEmpty else { return 0 }
                return pendingResults.removeFirst()
            }
        )
        return (result, callCount)
    }
    #endif

    func closeShell(_ shellId: UUID) async {
        await closeShellInternal(shellId)
    }

    func flushShellOutput(_ state: ShellChannelState) async -> Bool {
        guard !state.batchBuffer.isEmpty else { return true }
        let data = state.batchBuffer
        state.batchBuffer = Data()
        return await state.output.send(data)
    }

    func closeShellInternal(
        _ shellId: UUID,
        preservesOutput: Bool = false
    ) async {
        guard let state = shellChannels.removeValue(forKey: shellId) else { return }
        if preservesOutput {
            await state.output.finish()
        } else {
            await state.output.cancel()
        }
        libssh2_channel_close(state.channel)
        libssh2_channel_free(state.channel)
    }

    func closeAllShellChannels() async {
        let states = shellChannels
        shellChannels.removeAll()
        for state in states.values {
            await state.output.cancel()
            libssh2_channel_close(state.channel)
            libssh2_channel_free(state.channel)
        }
    }

    func abandonAllShellChannels() {
        let states = shellChannels
        shellChannels.removeAll()
        for state in states.values {
            let output = state.output
            Task {
                await output.cancel()
            }
        }
    }

    // MARK: - Write

    func write(_ data: Data, to shellId: UUID) async throws {
        guard let state = shellChannels[shellId] else {
            throw SSHError.notConnected
        }

        // Copy data to array for async-safe access (withUnsafeBytes doesn't support async)
        var bytes = [UInt8](data)
        var remaining = bytes.count
        var offset = 0

        while remaining > 0 {
            guard shellChannels[shellId] === state else { throw SSHError.notConnected }
            // Use _ex variant since macros not available in Swift (stream_id 0 = stdin)
            let written = bytes.withUnsafeMutableBufferPointer { buffer -> Int in
                guard let ptr = buffer.baseAddress else { return -1 }
                return Int(libssh2_channel_write_ex(
                    state.channel, 0,
                    UnsafeRawPointer(ptr.advanced(by: offset)).assumingMemoryBound(to: CChar.self),
                    remaining
                ))
            }

            if written > 0 {
                offset += written
                remaining -= written
            } else if written == Int(LIBSSH2_ERROR_EAGAIN) {
                // Would block - actually wait for socket to be ready
                await waitForSocket()
            } else {
                throw SSHError.socketError("Write failed: \(written)")
            }
        }
    }

    // MARK: - Resize

    func resize(
        cols: Int,
        rows: Int,
        pixelSize: TerminalPixelSize? = nil,
        for shellId: UUID
    ) async throws {
        guard let wireSize = TerminalGeometryConversion.gridSize(cols: cols, rows: rows) else {
            throw SSHError.unknown("Invalid terminal size \(cols)x\(rows)")
        }

        // Use _ex variant since macros not available in Swift. The SSH session
        // is nonblocking, so an EAGAIN result has not transmitted the resize.
        while true {
            try Task.checkCancellation()
            // The channel can close while waitForSocket suspends this actor.
            guard let state = shellChannels[shellId] else { throw SSHError.notConnected }
            let result = libssh2_channel_request_pty_size_ex(
                state.channel,
                wireSize.cols,
                wireSize.rows,
                Int32(pixelSize?.width ?? 0),
                Int32(pixelSize?.height ?? 0)
            )
            if result == 0 {
                return
            }
            if result == Int32(LIBSSH2_ERROR_EAGAIN) {
                await waitForSocket()
                continue
            }
            throw SSHError.socketError("PTY resize failed: \(result)")
        }
    }
}
