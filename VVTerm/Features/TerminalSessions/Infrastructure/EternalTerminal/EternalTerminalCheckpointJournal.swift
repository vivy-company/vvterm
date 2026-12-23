import ETSession
import Foundation
import os.log

/// A complete checkpoint followed by length-prefixed changes to the same stream.
/// The writer appends a change before ET transmits its packet.
nonisolated enum EternalTerminalCheckpointJournal {
    static func frame(_ value: some Encodable) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let payload = try encoder.encode(value)
        guard var length = UInt32(exactly: payload.count)?.bigEndian else {
            throw EternalTerminalResumeCredentialError.checkpointStorageUnavailable
        }
        var data = withUnsafeBytes(of: &length) { Data($0) }
        data.append(payload)
        return data
    }

    static func decode(_ data: Data) throws -> ETSessionCheckpoint {
        let decoder = PropertyListDecoder()
        // Existing installs stored a single binary property list.
        if data.starts(with: "bplist00".utf8) {
            return try decoder.decode(ETSessionCheckpoint.self, from: data)
        }
        var remaining = data[...]
        func nextFrame() -> Data? {
            let headerSize = MemoryLayout<UInt32>.size
            guard remaining.count >= headerSize else { return nil }
            let length = remaining.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
            remaining = remaining.dropFirst(headerSize)
            guard let size = Int(exactly: length), size <= remaining.count else { return nil }
            defer { remaining = remaining.dropFirst(size) }
            return remaining.prefix(size)
        }

        guard let snapshot = nextFrame() else {
            throw EternalTerminalResumeCredentialError.corruptStoredCheckpoint
        }
        var checkpoint = try decoder.decode(ETSessionCheckpoint.self, from: snapshot)
        // An interrupted final append never reached the transport. A complete
        // but invalid record must fail recovery, including a gap in the sequence.
        while let frame = nextFrame() {
            try checkpoint.apply(decoder.decode(ETSessionCheckpoint.Update.self, from: frame))
        }
        return checkpoint
    }
}

/// The open descriptor belongs to one session. An atomic replacement or removal
/// disconnects that descriptor from the pane's current checkpoint.
actor EternalTerminalCheckpointWriter: ETSessionCheckpointSink {
    private let store: any EternalTerminalResumeStoring
    private let paneID: UUID
    private let isCurrentOwner: @MainActor @Sendable () -> Bool
    private var journal: (file: FileHandle, remaining: UInt64)?
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "VVTerm", category: "EternalTerminal")

    init(
        store: any EternalTerminalResumeStoring,
        paneID: UUID,
        isCurrentOwner: @MainActor @Sendable @escaping () -> Bool
    ) {
        self.store = store
        self.paneID = paneID
        self.isCurrentOwner = isCurrentOwner
    }

    func save(_ checkpoint: ETSessionCheckpoint) async {
        do {
            try await replace(with: checkpoint)
        } catch is CancellationError {
            return
        } catch {
            // Keep the live shell usable. The next write requests a new snapshot.
            logger.warning("Could not save the ET recovery checkpoint")
        }
    }

    func replace(with checkpoint: ETSessionCheckpoint) async throws {
        journal = nil
        // Encoding a long session can take several frames. Only publish the
        // prepared bytes while checking ownership on the main actor.
        let data = try EternalTerminalCheckpointJournal.frame(checkpoint)
        let file = try await MainActor.run { [store, paneID, isCurrentOwner] in
            guard isCurrentOwner() else { throw CancellationError() }
            return try store.replaceCheckpoint(with: data, for: paneID)
        }
        if let file {
            let size = try file.seekToEnd()
            // Allow at least 1 MiB of small writes, then grow with the snapshot.
            journal = (file, max(1 << 20, size))
        }
    }

    func append(_ update: ETSessionCheckpoint.Update) async -> Bool {
        guard let journal else { return false }
        do {
            let record = try EternalTerminalCheckpointJournal.frame(update)
            guard let size = UInt64(exactly: record.count), size <= journal.remaining else { return false }
            try journal.file.write(contentsOf: record)
            self.journal = (journal.file, journal.remaining - size)
            return true
        } catch {
            self.journal = nil
            return false
        }
    }
}
