import Foundation

nonisolated extension WindowsStatsCollector {
    // MARK: - Parsers

    func parsePeriodicStats(_ output: String) -> WindowsPeriodicStatsSnapshot {
        var memory: (total: UInt64, used: UInt64, free: UInt64)?
        var uptime: TimeInterval?
        var processCount: Int?
        var network: (rx: UInt64, tx: UInt64)?

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            let fields = line.components(separatedBy: "|")
            switch fields.first {
            case "MEMORY" where fields.count == 4:
                guard
                    let total = UInt64(fields[1]),
                    let used = UInt64(fields[2]),
                    let free = UInt64(fields[3]),
                    used <= total,
                    free <= total
                else {
                    continue
                }
                memory = (total, used, free)
            case "UPTIME" where fields.count == 2:
                if let seconds = UInt64(fields[1]) {
                    uptime = TimeInterval(seconds)
                }
            case "PROCESS_COUNT" where fields.count == 2:
                if let count = Int(fields[1]), count >= 0 {
                    processCount = count
                }
            case "NETWORK" where fields.count == 3:
                if let rx = UInt64(fields[1]), let tx = UInt64(fields[2]) {
                    network = (rx, tx)
                }
            default:
                continue
            }
        }

        return WindowsPeriodicStatsSnapshot(
            memory: memory,
            uptime: uptime,
            processCount: processCount,
            network: network
        )
    }

    func parseProcesses(_ output: String) -> [ProcessInfo] {
        var processes: [ProcessInfo] = []

        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let parts = trimmed.components(separatedBy: "|")
            guard parts.count >= 4 else { continue }

            let pid = Int(parts[0]) ?? 0
            let name = parts[1]
            let cpu = parseWindowsDouble(parts[2]) ?? 0
            let mem = parseWindowsDouble(parts[3]) ?? 0
            let memoryBytes = parts.count > 4 ? UInt64(parts[4]) : nil

            processes.append(ProcessInfo(
                pid: pid,
                name: name,
                cpuPercent: min(max(cpu.isFinite ? cpu : 0, 0), 100),
                memoryPercent: min(max(mem.isFinite ? mem : 0, 0), 100),
                memoryBytes: memoryBytes
            ))
        }

        return processes
    }

    func parseVolumes(
        _ output: String,
        metadataByMountPoint: [String: VolumeCollectionMetadata] = [:]
    ) -> [VolumeInfo] {
        var volumes: [VolumeInfo] = []

        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let parts = trimmed.components(separatedBy: "|")
            guard parts.count >= 3 else { continue }

            let mountPoint = normalizedWindowsMountPoint(parts[0])
            let used = UInt64(parts[1]) ?? 0
            let total = UInt64(parts[2]) ?? 0
            let metadata = metadataByMountPoint[mountPoint]

            if total < 100 * 1024 * 1024 { continue } // Skip volumes < 100MB

            volumes.append(VolumeInfo(
                platform: .windows,
                mountPoint: mountPoint,
                source: mountPoint,
                fileSystem: metadata?.fileSystem ?? "",
                stableIdentifier: metadata?.stableIdentifier,
                used: used,
                total: total
            ))
        }

        return volumes
    }

    func parseWMICVolumes(
        _ output: String,
        metadataByMountPoint: [String: VolumeCollectionMetadata] = [:]
    ) -> [VolumeInfo] {
        let entries = parseWMICEntries(output)
        return entries.compactMap { entry in
            guard
                let caption = entry["Caption"],
                let free = UInt64(entry["FreeSpace"] ?? ""),
                let total = UInt64(entry["Size"] ?? "")
            else {
                return nil
            }

            if total < 100 * 1024 * 1024 {
                return nil
            }

            let mountPoint = normalizedWindowsMountPoint(caption)
            let metadata = metadataByMountPoint[mountPoint]
            let fileSystem = metadata?.fileSystem ?? entry["FileSystem"] ?? ""
            let stableIdentifier = metadata?.stableIdentifier ?? entry["VolumeSerialNumber"]
            return VolumeInfo(
                platform: .windows,
                mountPoint: mountPoint,
                source: mountPoint,
                fileSystem: fileSystem,
                stableIdentifier: stableIdentifier,
                used: total >= free ? total - free : 0,
                total: total
            )
        }
    }

    func parseWindowsVolumeMetadata(_ output: String) -> [String: VolumeCollectionMetadata] {
        var metadata: [String: VolumeCollectionMetadata] = [:]
        for line in output.components(separatedBy: .newlines) {
            let fields = line.trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: "|")
            guard fields.count >= 3 else { continue }

            let mountPoint = normalizedWindowsMountPoint(fields[0])
            guard mountPoint.count >= 3 else { continue }
            let fileSystem = fields[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let identifier = fields[2...]
                .joined(separator: "|")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            metadata[mountPoint] = VolumeCollectionMetadata(
                stableIdentifier: identifier.isEmpty ? nil : identifier,
                fileSystem: fileSystem
            )
        }
        return metadata
    }

    private func normalizedWindowsMountPoint(_ rawValue: String) -> String {
        var drive = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "\\")
            .uppercased()
        while drive.hasSuffix("\\") {
            drive.removeLast()
        }
        if !drive.hasSuffix(":") {
            drive += ":"
        }
        return "\(drive)\\"
    }

    func parseWMICProcesses(
        _ output: String,
        memoryTotal: UInt64,
        logicalProcessorCount: Int = 1
    ) -> [ProcessInfo] {
        let lines = output
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard lines.count > 1 else { return [] }

        var processes: [ProcessInfo] = []
        for line in lines.dropFirst() {
            let fields = parseCSVLine(line)
            guard fields.count >= 5 else { continue }

            let pid = Int(fields[1]) ?? 0
            let name = fields[2]
            if pid <= 0 || name.isEmpty || name == "_Total" || name == "Idle" {
                continue
            }

            let rawCPU = parseWindowsDouble(fields[3]) ?? 0
            let workingSet = UInt64(fields[4]) ?? 0
            let cpuPercent = min(max(rawCPU / Double(max(logicalProcessorCount, 1)), 0), 100)
            let memoryPercent = memoryTotal > 0 ? (Double(workingSet) / Double(memoryTotal) * 100) : 0

            processes.append(ProcessInfo(
                pid: pid,
                name: name,
                cpuPercent: cpuPercent,
                memoryPercent: memoryPercent,
                memoryBytes: workingSet
            ))
        }

        return processes
            .sorted { lhs, rhs in
                if lhs.cpuPercent == rhs.cpuPercent {
                    return lhs.memoryPercent > rhs.memoryPercent
                }
                return lhs.cpuPercent > rhs.cpuPercent
            }
            .map { $0 }
    }
}
