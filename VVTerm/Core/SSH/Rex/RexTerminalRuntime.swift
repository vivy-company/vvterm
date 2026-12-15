import Foundation
import RexClient
import RexCore
import RexTerminal
import RexTransport

/// One pane owns one control connection and one terminal data connection.
actor RexTerminalRuntime {
    nonisolated let id = UUID()
    nonisolated let attachment: RemoteSessionAttachment
    private let client: RexClient
    private let block: Block
    private let output = TerminalOutputChannel()
    private var reader: Task<Void, Never>?
    private var controlMonitor: Task<Void, Never>?
    private var stream: TerminalStream?
    private(set) var ownsTerminalSize = false
    private(set) var exited = false

    init(client: RexClient, block: Block, ownership: RemoteSessionOwnership) throws {
        self.client = client
        self.block = block
        attachment = RemoteSessionAttachment(
            identifier: try Self.identifier(for: block), ownership: ownership
        )
    }

    static func identifier(for block: Block) throws -> RemoteSessionIdentifier {
        try RemoteSessionIdentifier(backendIdentifier: .rex, validating: block.sessionID + "/" + block.blockID)
    }

    static func block(for identifier: RemoteSessionIdentifier) throws -> Block {
        let parts = identifier.rawValue.split(separator: "/", omittingEmptySubsequences: false)
        guard identifier.backendIdentifier == .rex, parts.count == 2,
              parts[0].hasPrefix("session:"), parts[1].hasPrefix("block:") else {
            throw RexConnectionError.missingBlock
        }
        return Block(sessionID: String(parts[0]), blockID: String(parts[1]))
    }

    func start(columns: Int, rows: Int, pixelSize: TerminalPixelSize?) async throws -> ShellHandle {
        do {
            try Task.checkCancellation()
            do {
                try await client.attach(block.sessionID)
                guard try await client.blocks(in: block.sessionID).contains(where: { $0.id == block.blockID }) else {
                    throw RexConnectionError.missingBlock
                }
            } catch RexError.server(_, 404, _) {
                throw RexConnectionError.missingBlock
            }
            // Subscribe before claiming so another client's takeover cannot be
            // missed while this pane loads its initial screen.
            let events = try await client.events()
            try await resize(columns: columns, rows: rows, pixelSize: pixelSize)
            try await takeControl()
            ownsTerminalSize = true
            let source = try await client.terminal(block)
            stream = source
            var complete = false
            while !complete {
                guard let updates = try await SSHClient.runWithDeadline(.seconds(15), operation: { try await source.next() }) else {
                    throw RexConnectionError.missingBlock
                }
                for update in updates {
                    switch update {
                    case .snapshotComplete: complete = true
                    case .childExited: exited = true
                    default: break
                    }
                }
            }
            // GhosttyKit exposes VT input, but no binary snapshot restore API.
            // Use Rex's VT formatter once and keep reading the same live stream.
            let initial = try await screen()
            try Task.checkCancellation()
            guard stream === source else { throw CancellationError() }
            // A data socket can outlive its control connection. End the pane's
            // stream so it reconnects instead of accepting input it cannot send.
            controlMonitor = Task { [weak self, output] in
                do {
                    for try await event in events {
                        await self?.updateSizeOwner(event)
                    }
                } catch { /* A control stream failure also requires reattachment. */ }
                if !Task.isCancelled { await output.finish() }
            }
            reader = Task { [weak self, output] in
                defer { Task { await output.finish() } }
                guard await output.send(initial), await self?.exited == false else { return }
                do {
                    while !Task.isCancelled, let updates = try await source.next() {
                        for update in updates {
                            switch update {
                            case .output(let data):
                                guard await output.send(data) else { return }
                            case .childExited:
                                await self?.markExitedIfOpen()
                                return
                            default: break
                            }
                        }
                    }
                    if !Task.isCancelled { await self?.markExitedIfOpen() }
                } catch {
                    // A dropped stream is a transport interruption. The pane reattaches by ID.
                }
            }
            return ShellHandle(id: id, stream: TerminalOutputStream(channel: output), transportState: .rex)
        } catch {
            await close()
            throw error
        }
    }

    private func markExitedIfOpen() {
        if stream != nil { exited = true }
    }

    private func screen() async throws -> Data {
        let result = try await client.call(.terminalFormat, on: block, [
            "format": "vt", "trim": true, "extra_cursor": true, "extra_modes": true,
            "extra_style": true, "extra_keyboard": true, "extra_kitty_keyboard": true,
            "extra_scrolling_region": true, "extra_charsets": true, "extra_palette": true,
            "extra_tabstops": true, "extra_pwd": true, "max_bytes": 49152,
        ]).payload
        guard let first = result["content"]?.string else { throw RexError.invalidMessage }
        var screen = Data("\u{1b}c".utf8)
        screen.append(contentsOf: first.utf8)
        if let blob = result["id"] {
            guard let total = result["total"]?.uint, total <= 64 << 20 else { throw RexError.limitExceeded }
            guard first.utf8.count <= total else { throw RexError.invalidMessage }
            var offset = first.utf8.count
            while offset < total {
                let piece = try await client.call(.terminalBlobRead, on: block, [
                    "id": blob, "offset": .integer(Int64(offset)), "max_bytes": 49152,
                ]).payload
                guard piece["id"] == blob, piece["total"]?.uint == total,
                      let text = piece["data"]?.string, !text.isEmpty,
                      text.utf8.count <= Int(total) - offset else { throw RexError.invalidMessage }
                screen.append(contentsOf: text.utf8)
                offset += text.utf8.count
            }
        }
        return screen
    }

    private func updateSizeOwner(_ event: RexCore.Event) {
        if event.kind == .eventDropped {
            ownsTerminalSize = false
            return
        }
        guard event.name == "session_event", event.payload["session_id"]?.string == block.sessionID,
              let change = event.payload["event"], change["type"]?.string == EventKind.blockOwnerChanged.rawValue,
              let payload = change["payload"], payload["block_id"]?.string == block.blockID else { return }
        ownsTerminalSize = payload["owner"]?.string == client.welcome.clientID
    }

    // Rex applies our last requested size on takeover. Only explicit focus or
    // input should reclaim it, never an incidental layout change.
    func takeControl() async throws {
        guard !ownsTerminalSize else { return }
        // After startup, only ordered events update ownership. A newer takeover
        // can arrive before this call resumes.
        let owner = try await client.claim(block, mode: .take)
        guard let owner, owner == client.welcome.clientID else { throw RexError.invalidMessage }
    }

    func write(_ data: Data) async throws {
        // Even escaped control characters must fit in a minimum-size control message.
        var rest = data
        while !rest.isEmpty {
            var length = min(rest.count, 10_000)
            while length < rest.count, length > 0, rest[rest.startIndex + length] & 0xc0 == 0x80 {
                length -= 1
            }
            guard length > 0, let text = String(data: rest.prefix(length), encoding: .utf8) else {
                throw RexConnectionError.invalidInput
            }
            try await takeControl()
            try await client.write(text, to: block)
            rest.removeFirst(length)
        }
    }

    func resize(columns: Int, rows: Int, pixelSize: TerminalPixelSize?) async throws {
        guard (1...65535).contains(columns), (1...65535).contains(rows) else { throw RexError.invalidArgument }
        let width = (pixelSize?.width ?? 0) / columns
        let height = (pixelSize?.height ?? 0) / rows
        let valid = (1...65535).contains(width) && (1...65535).contains(height)
        try await client.resize(block, columns: columns, rows: rows,
                                cellWidth: valid ? width : 0, cellHeight: valid ? height : 0)
    }

    func probe() async -> Bool {
        guard stream != nil, !exited else { return false }
        return (try? await client.call(.terminalSize, on: block, timeout: .seconds(3))) != nil
    }

    func terminateManagedBlock() async throws {
        guard attachment.ownership != .external else { return }
        try await client.closeBlock(block)
        // Rex keeps empty sessions. Count detached blocks as well as visible windows.
        guard attachment.ownership == .managed,
              try await client.blocks(in: block.sessionID).isEmpty else { return }
        try await client.destroy(block.sessionID)
    }

    func close() async {
        controlMonitor?.cancel()
        controlMonitor = nil
        let task = reader
        reader = nil
        let source = stream
        stream = nil
        await output.cancel()
        await source?.close()
        task?.cancel()
        await client.close()
    }
}
