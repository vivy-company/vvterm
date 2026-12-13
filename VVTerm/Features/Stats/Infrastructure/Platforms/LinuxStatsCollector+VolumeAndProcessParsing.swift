import Foundation

nonisolated extension LinuxStatsCollector {
    func parseDfVolumes(
        _ output: String,
        metadataBySource: [String: VolumeCollectionMetadata] = [:]
    ) -> [VolumeInfo] {
        var volumes: [VolumeInfo] = []
        let lines = output.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let defaultUnit = lines.first.flatMap(dfUnitMultiplier)
        let volumeLines = defaultUnit == nil ? lines : Array(lines.dropFirst())
        let headerFields = lines.first?
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty } ?? []
        let includesFileSystem = headerFields.contains { $0.caseInsensitiveCompare("Type") == .orderedSame }

        for line in volumeLines {
            let parts = line.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            let totalIndex = includesFileSystem ? 2 : 1
            let usedIndex = includesFileSystem ? 3 : 2
            let mountIndex = includesFileSystem ? 6 : 5
            guard parts.indices.contains(totalIndex),
                  parts.indices.contains(usedIndex),
                  parts.indices.contains(mountIndex) else { continue }

            let source = parts[0]
            let metadata = metadataBySource[source]
            let fileSystem = includesFileSystem ? parts[1] : (metadata?.fileSystem ?? "")
            let mountPoint = parts[mountIndex...].joined(separator: " ")
            guard
                let totalBytes = parseDfByteCount(parts[totalIndex], defaultUnit: defaultUnit),
                let usedBytes = parseDfByteCount(parts[usedIndex], defaultUnit: defaultUnit)
            else { continue }
            if totalBytes < 100 * bytesPerMiB { continue }

            volumes.append(VolumeInfo(
                platform: .linux,
                mountPoint: mountPoint,
                source: source,
                fileSystem: fileSystem,
                stableIdentifier: metadata?.stableIdentifier,
                used: usedBytes,
                total: totalBytes
            ))
        }

        return volumes
    }

    func parseLSBLKVolumeMetadata(_ output: String) -> [String: VolumeCollectionMetadata] {
        guard let data = output.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let devices = root["blockdevices"] as? [[String: Any]] else {
            return [:]
        }

        var metadata: [String: VolumeCollectionMetadata] = [:]
        func visit(_ device: [String: Any]) {
            if let source = device["name"] as? String {
                let stableIdentifier = (device["uuid"] as? String).flatMap { value in
                    let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    return value.isEmpty ? nil : value
                }
                let fileSystem = (device["fstype"] as? String) ?? ""
                metadata[source] = VolumeCollectionMetadata(
                    stableIdentifier: stableIdentifier,
                    fileSystem: fileSystem
                )
            }

            for child in device["children"] as? [[String: Any]] ?? [] {
                visit(child)
            }
        }

        for device in devices {
            visit(device)
        }
        return metadata
    }

    func parsePs(_ output: String) -> [ProcessInfo] {
        let lines = output.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let firstLine = lines.first else { return [] }

        if firstLine.lowercased().hasPrefix("user ") {
            return parseAuxProcesses(lines)
        }

        return parseProcessTable(lines)
    }

    private func parseProcessTable(_ lines: [String]) -> [ProcessInfo] {
        var processes: [ProcessInfo] = []

        for line in lines {
            let parts = line.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            guard parts.count >= 5 else { continue }

            guard let pid = Int(parts[0]) else { continue }
            let user = parts[1]
            let cpu = Double(parts[2]) ?? 0
            let mem = Double(parts[3]) ?? 0
            let name = parts[4]
            let command = parts.count > 5 ? parts.dropFirst(5).joined(separator: " ") : name

            processes.append(ProcessInfo(
                pid: pid,
                name: name,
                cpuPercent: cpu,
                memoryPercent: mem,
                user: user,
                command: command
            ))
        }

        return processes
    }

    private func parseAuxProcesses(_ lines: [String]) -> [ProcessInfo] {
        var processes: [ProcessInfo] = []

        for line in lines.dropFirst() {
            let parts = line.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            guard parts.count >= 11 else { continue }

            let pid = Int(parts[1]) ?? 0
            let cpu = Double(parts[2]) ?? 0
            let mem = Double(parts[3]) ?? 0
            let user = parts[0]
            let name = parts[10]
            let command = parts.dropFirst(10).joined(separator: " ")

            processes.append(ProcessInfo(
                pid: pid,
                name: name,
                cpuPercent: cpu,
                memoryPercent: mem,
                user: user,
                command: command
            ))
        }

        return processes
    }

    func clampedAdd(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        let result = lhs.addingReportingOverflow(rhs)
        return result.overflow ? UInt64.max : result.partialValue
    }

    func clampedSubtract(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        lhs >= rhs ? lhs - rhs : 0
    }

    func bytesFromKiB(_ value: UInt64) -> UInt64? {
        let result = value.multipliedReportingOverflow(by: bytesPerKiB)
        return result.overflow ? nil : result.partialValue
    }

    private func bytesFromMiB(_ value: UInt64) -> UInt64? {
        let result = value.multipliedReportingOverflow(by: bytesPerMiB)
        return result.overflow ? nil : result.partialValue
    }

    private func bytesFromGiB(_ value: UInt64) -> UInt64? {
        let result = value.multipliedReportingOverflow(by: bytesPerGiB)
        return result.overflow ? nil : result.partialValue
    }

    private func bytesFromTiB(_ value: UInt64) -> UInt64? {
        let result = value.multipliedReportingOverflow(by: bytesPerTiB)
        return result.overflow ? nil : result.partialValue
    }

    private func bytesFromPiB(_ value: UInt64) -> UInt64? {
        let result = value.multipliedReportingOverflow(by: bytesPerPiB)
        return result.overflow ? nil : result.partialValue
    }

    private func dfUnitMultiplier(_ header: String) -> UInt64? {
        let normalized = header.lowercased()
        if normalized.contains("1k-blocks") || normalized.contains("1024-blocks") {
            return bytesPerKiB
        }
        if normalized.contains("512-blocks") {
            return 512
        }
        if normalized.contains("1m-blocks") {
            return bytesPerMiB
        }
        if normalized.contains("1g-blocks") {
            return bytesPerGiB
        }
        return nil
    }

    private func parseDfByteCount(_ rawValue: String, defaultUnit: UInt64?) -> UInt64? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let numeric = UInt64(trimmed) {
            guard let defaultUnit else { return numeric }
            return multiplyBytes(numeric, by: defaultUnit)
        }

        let numberPart = trimmed.prefix { $0.isNumber || $0 == "." }
        let suffixPart = trimmed.dropFirst(numberPart.count)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()

        guard !numberPart.isEmpty, let value = Double(numberPart), value.isFinite, value >= 0 else {
            return nil
        }

        let multiplier: Double
        switch suffixPart {
        case "K", "KB", "KI", "KIB":
            multiplier = Double(bytesPerKiB)
        case "M", "MB", "MI", "MIB":
            multiplier = Double(bytesPerMiB)
        case "G", "GB", "GI", "GIB":
            multiplier = Double(bytesPerGiB)
        case "T", "TB", "TI", "TIB":
            multiplier = Double(bytesPerTiB)
        case "P", "PB", "PI", "PIB":
            multiplier = Double(bytesPerPiB)
        case "B":
            multiplier = 1
        case "":
            guard let defaultUnit else { return nil }
            multiplier = Double(defaultUnit)
        default:
            return nil
        }

        let bytes = value * multiplier
        guard bytes.isFinite,
              let result = UInt64(exactly: bytes.rounded()) else { return nil }
        return result
    }

    func multiplyBytes(_ value: UInt64, by multiplier: UInt64) -> UInt64? {
        let result = value.multipliedReportingOverflow(by: multiplier)
        return result.overflow ? nil : result.partialValue
    }
}

// MARK: - CPU Result Helper

nonisolated struct CpuResult: Sendable {
    let total: Double
    let user: Double
    let system: Double
    let iowait: Double
    let steal: Double
    let idle: Double
}
