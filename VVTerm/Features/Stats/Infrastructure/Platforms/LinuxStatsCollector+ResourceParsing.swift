import Foundation

nonisolated extension LinuxStatsCollector {
    func parseProcMeminfo(_ output: String) -> (total: UInt64, used: UInt64, free: UInt64, cached: UInt64, buffers: UInt64) {
        var total: UInt64 = 0
        var free: UInt64 = 0
        var available: UInt64 = 0
        var buffers: UInt64 = 0
        var cached: UInt64 = 0
        var sReclaimable: UInt64 = 0
        var shmem: UInt64 = 0

        for line in output.components(separatedBy: .newlines) {
            let parts = line.components(separatedBy: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }

            let valueStr = parts[1].components(separatedBy: .whitespaces).first ?? "0"
            let value = UInt64(valueStr) ?? 0

            switch parts[0] {
            case "MemTotal": total = bytesFromKiB(value) ?? 0
            case "MemFree": free = bytesFromKiB(value) ?? 0
            case "MemAvailable": available = bytesFromKiB(value) ?? 0
            case "Buffers": buffers = bytesFromKiB(value) ?? 0
            case "Cached": cached = bytesFromKiB(value) ?? 0
            case "SReclaimable": sReclaimable = bytesFromKiB(value) ?? 0
            case "Shmem": shmem = bytesFromKiB(value) ?? 0
            default: break
            }
        }

        let actualCached = clampedAdd(cached, sReclaimable)
        let used: UInt64
        if available > 0 {
            used = clampedSubtract(total, available)
        } else {
            // MemAvailable was added after the original /proc/meminfo fields and
            // can also be hidden by restricted proc mounts. Match free(1)'s
            // fallback instead of treating the whole machine as used.
            let reclaimable = clampedAdd(clampedAdd(free, buffers), actualCached)
            used = min(clampedAdd(clampedSubtract(total, reclaimable), shmem), total)
        }
        return (total, used, free, actualCached, buffers)
    }

    func parseFreeMemory(_ output: String) -> (total: UInt64, used: UInt64, free: UInt64, cached: UInt64, buffers: UInt64)? {
        let lines = output.components(separatedBy: .newlines)
        guard let memLine = lines.first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("Mem:") }) else { return nil }
        let parts = memLine.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        guard parts.count >= 4 else { return nil }

        let total = UInt64(parts[1]) ?? 0
        let used = UInt64(parts[2]) ?? 0
        let free = UInt64(parts[3]) ?? 0
        let cached = parts.count > 5 ? (UInt64(parts[5]) ?? 0) : 0

        return (total, used, free, cached, 0)
    }

    func parseTopMemory(_ output: String) -> (total: UInt64, used: UInt64, free: UInt64, cached: UInt64, buffers: UInt64)? {
        let line = output.components(separatedBy: .newlines).first { line in
            line.lowercased().contains("mem") && line.contains("total")
        }
        guard let memLine = line else { return nil }

        func extract(_ token: String) -> Double? {
            let pattern = #"([0-9]+(?:\.[0-9]+)?)\s*"# + token
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            let range = NSRange(memLine.startIndex..<memLine.endIndex, in: memLine)
            guard let match = regex.firstMatch(in: memLine, options: [], range: range),
                  let valueRange = Range(match.range(at: 1), in: memLine) else { return nil }
            return Double(memLine[valueRange])
        }

        let totalValue = extract("total") ?? 0
        let freeValue = extract("free") ?? 0
        let usedValue = extract("used") ?? 0
        let cachedValue = extract("buff/cache") ?? 0

        let unit: Double
        if memLine.lowercased().contains("gib") {
            unit = 1_073_741_824
        } else if memLine.lowercased().contains("mib") {
            unit = 1_048_576
        } else if memLine.lowercased().contains("kib") {
            unit = 1024
        } else {
            unit = 1_048_576
        }

        let total = UInt64(totalValue * unit)
        let free = UInt64(freeValue * unit)
        let used = UInt64(usedValue * unit)
        let cached = UInt64(cachedValue * unit)

        return (total, used, free, cached, 0)
    }

    func parseUptimeLoadAverage(_ output: String) -> (Double, Double, Double) {
        let lower = output.lowercased()
        if let range = lower.range(of: "load average:") {
            let suffix = output[range.upperBound...]
            let cleaned = String(suffix).replacingOccurrences(of: ",", with: " ")
            return StatsParsingUtils.parseLoadAverage(cleaned)
        }
        if let range = lower.range(of: "load averages:") {
            let suffix = output[range.upperBound...]
            let cleaned = String(suffix).replacingOccurrences(of: ",", with: " ")
            return StatsParsingUtils.parseLoadAverage(cleaned)
        }
        return (0, 0, 0)
    }

    func parseUptimeSeconds(_ output: String) -> TimeInterval {
        guard let range = output.lowercased().range(of: " up ") else { return 0 }
        let suffix = output[range.upperBound...]
        let parts = suffix.components(separatedBy: ",")

        var totalSeconds: TimeInterval = 0
        for part in parts {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.contains("day") {
                let dayValue = trimmed.components(separatedBy: .whitespaces).first ?? "0"
                totalSeconds += (Double(dayValue) ?? 0) * 86400
            } else if trimmed.contains("min") {
                let minValue = trimmed.components(separatedBy: .whitespaces).first ?? "0"
                totalSeconds += (Double(minValue) ?? 0) * 60
            } else if trimmed.contains(":") {
                let timeParts = trimmed.components(separatedBy: ":")
                if timeParts.count == 2 {
                    let hours = Double(timeParts[0].trimmingCharacters(in: .whitespaces)) ?? 0
                    let minutes = Double(timeParts[1].trimmingCharacters(in: .whitespaces)) ?? 0
                    totalSeconds += hours * 3600 + minutes * 60
                }
            }
        }

        return totalSeconds
    }

    func parseProcNetDev(_ output: String) -> (rx: UInt64, tx: UInt64) {
        var totalRx: UInt64 = 0
        var totalTx: UInt64 = 0

        for line in output.components(separatedBy: .newlines) {
            guard line.contains(":") && !line.contains("lo:") else { continue }

            let parts = line.components(separatedBy: ":").last?
                .components(separatedBy: .whitespaces)
                .filter { !$0.isEmpty } ?? []

            guard parts.count >= 9 else { continue }

            totalRx = clampedAdd(totalRx, UInt64(parts[0]) ?? 0)
            totalTx = clampedAdd(totalTx, UInt64(parts[8]) ?? 0)
        }

        return (totalRx, totalTx)
    }

    func parseSysClassNet(_ output: String) -> (rx: UInt64, tx: UInt64)? {
        var totalRx: UInt64 = 0
        var totalTx: UInt64 = 0
        var found = false

        for line in output.components(separatedBy: .newlines) {
            let parts = line.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            guard parts.count >= 3 else { continue }
            let rx = UInt64(parts[1]) ?? 0
            let tx = UInt64(parts[2]) ?? 0
            totalRx = clampedAdd(totalRx, rx)
            totalTx = clampedAdd(totalTx, tx)
            found = true
        }

        return found ? (totalRx, totalTx) : nil
    }

    func parseIpLinkOrIfconfig(_ output: String) -> (rx: UInt64, tx: UInt64)? {
        let lines = output.components(separatedBy: .newlines)

        var totalRx: UInt64 = 0
        var totalTx: UInt64 = 0
        var currentIface: String?
        var expectRx = false
        var expectTx = false
        var found = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let ifaceMatch = trimmed.range(of: #"^\d+:\s*([^:]+):"#, options: .regularExpression) {
                let start = trimmed[ifaceMatch].split(separator: " ").dropFirst().first ?? ""
                currentIface = String(start).replacingOccurrences(of: ":", with: "")
                continue
            }

            if trimmed.hasPrefix("RX:") {
                expectRx = true
                continue
            }
            if trimmed.hasPrefix("TX:") {
                expectTx = true
                continue
            }

            if expectRx {
                let parts = trimmed.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
                if let iface = currentIface, iface != "lo", parts.count > 0, let rx = UInt64(parts[0]) {
                    totalRx = clampedAdd(totalRx, rx)
                    found = true
                }
                expectRx = false
                continue
            }

            if expectTx {
                let parts = trimmed.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
                if let iface = currentIface, iface != "lo", parts.count > 0, let tx = UInt64(parts[0]) {
                    totalTx = clampedAdd(totalTx, tx)
                    found = true
                }
                expectTx = false
                continue
            }
        }

        if found {
            return (totalRx, totalTx)
        }

        let rxRegex = try? NSRegularExpression(pattern: #"RX.*bytes\s+([0-9]+)"#, options: [.caseInsensitive])
        let txRegex = try? NSRegularExpression(pattern: #"TX.*bytes\s+([0-9]+)"#, options: [.caseInsensitive])

        for line in lines {
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            if let match = rxRegex?.firstMatch(in: line, options: [], range: range),
               let valueRange = Range(match.range(at: 1), in: line),
               let rx = UInt64(line[valueRange]) {
                totalRx = clampedAdd(totalRx, rx)
                found = true
            }
            if let match = txRegex?.firstMatch(in: line, options: [], range: range),
               let valueRange = Range(match.range(at: 1), in: line),
               let tx = UInt64(line[valueRange]) {
                totalTx = clampedAdd(totalTx, tx)
                found = true
            }
        }

        return found ? (totalRx, totalTx) : nil
    }
}
