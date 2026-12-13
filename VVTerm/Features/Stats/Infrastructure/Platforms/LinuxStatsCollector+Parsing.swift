import Foundation

nonisolated extension LinuxStatsCollector {
    // MARK: - Parsers

    func isProcStatValid(_ output: String) -> Bool {
        let firstLine = output.components(separatedBy: .newlines)
            .first { $0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("cpu ") } ?? output
        let components = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
        return components.count >= 8 && components.first == "cpu"
    }

    func isProcMeminfoValid(_ output: String) -> Bool {
        output.contains("MemTotal:")
    }

    func isProcNetDevValid(_ output: String) -> Bool {
        output.contains(":") && output.contains("bytes")
    }

    func parseProcStat(_ output: String, prevValues: LinuxCpuValues?) -> (result: CpuResult, newValues: LinuxCpuValues) {
        let firstLine = output.components(separatedBy: .newlines)
            .first { $0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("cpu ") } ?? output
        guard let current = parseCpuValues(firstLine) else {
            let zeroValues = LinuxCpuValues(user: 0, nice: 0, system: 0, idle: 0, iowait: 0, irq: 0, softirq: 0, steal: 0)
            return (CpuResult(total: 0, user: 0, system: 0, iowait: 0, steal: 0, idle: 100), zeroValues)
        }

        return (calculateCpuResult(current: current, previous: prevValues), current)
    }

    func parseProcStatCores(
        _ output: String,
        prevValues: [String: LinuxCpuValues]
    ) -> (samples: [CPUCoreSample], newValues: [String: LinuxCpuValues]) {
        var samples: [CPUCoreSample] = []
        var newValues: [String: LinuxCpuValues] = [:]

        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmed.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            guard let identifier = parts.first,
                  identifier.hasPrefix("cpu"),
                  identifier != "cpu",
                  let values = parseCpuValues(trimmed) else {
                continue
            }

            let result = calculateCpuResult(current: values, previous: prevValues[identifier])
            let indexText = String(identifier.dropFirst(3))
            let displayIndex = (Int(indexText) ?? samples.count) + 1
            samples.append(CPUCoreSample(
                identifier: identifier,
                displayName: String(format: String(localized: "CPU %lld"), Int64(displayIndex)),
                usagePercent: result.total,
                userPercent: result.user,
                systemPercent: result.system,
                iowaitPercent: result.iowait,
                stealPercent: result.steal,
                idlePercent: result.idle
            ))
            newValues[identifier] = values
        }

        samples.sort { lhs, rhs in
            numericCPUIndex(lhs.identifier) < numericCPUIndex(rhs.identifier)
        }

        return (samples, newValues)
    }

    private func parseCpuValues(_ line: String) -> LinuxCpuValues? {
        let components = line.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }

        guard components.count >= 8 else {
            return nil
        }

        let user = UInt64(components[1]) ?? 0
        let nice = UInt64(components[2]) ?? 0
        let system = UInt64(components[3]) ?? 0
        let idle = UInt64(components[4]) ?? 0
        let iowait = UInt64(components[5]) ?? 0
        let irq = UInt64(components[6]) ?? 0
        let softirq = UInt64(components[7]) ?? 0
        let steal = components.count > 8 ? (UInt64(components[8]) ?? 0) : 0

        return LinuxCpuValues(
            user: user, nice: nice, system: system, idle: idle,
            iowait: iowait, irq: irq, softirq: softirq, steal: steal
        )
    }

    private func calculateCpuResult(current: LinuxCpuValues, previous: LinuxCpuValues?) -> CpuResult {
        if let prev = previous {
            let dUser = Double(clampedAdd(clampedSubtract(current.user, prev.user), clampedSubtract(current.nice, prev.nice)))
            let dSystem = Double(
                clampedAdd(
                    clampedAdd(clampedSubtract(current.system, prev.system), clampedSubtract(current.irq, prev.irq)),
                    clampedSubtract(current.softirq, prev.softirq)
                )
            )
            let dIdle = Double(clampedSubtract(current.idle, prev.idle))
            let dIowait = Double(clampedSubtract(current.iowait, prev.iowait))
            let dSteal = Double(clampedSubtract(current.steal, prev.steal))

            let total = dUser + dSystem + dIdle + dIowait + dSteal
            if total > 0 {
                return CpuResult(
                    total: (dUser + dSystem + dIowait + dSteal) / total * 100,
                    user: dUser / total * 100,
                    system: dSystem / total * 100,
                    iowait: dIowait / total * 100,
                    steal: dSteal / total * 100,
                    idle: dIdle / total * 100
                )
            }
        }

        return CpuResult(total: 0, user: 0, system: 0, iowait: 0, steal: 0, idle: 100)
    }

    private func numericCPUIndex(_ identifier: String) -> Int {
        Int(identifier.dropFirst(3)) ?? Int.max
    }

    func parseTopCpu(_ output: String) -> CpuResult? {
        let line = output.components(separatedBy: .newlines).first { line in
            line.lowercased().contains("cpu(s)") || line.lowercased().contains("%cpu")
        }
        guard let cpuLine = line else { return nil }

        func extract(_ token: String) -> Double? {
            let pattern = #"([0-9]+(?:\.[0-9]+)?)\s*"# + token
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            let range = NSRange(cpuLine.startIndex..<cpuLine.endIndex, in: cpuLine)
            guard let match = regex.firstMatch(in: cpuLine, options: [], range: range),
                  let valueRange = Range(match.range(at: 1), in: cpuLine) else { return nil }
            return Double(cpuLine[valueRange])
        }

        let user = extract("us") ?? 0
        let system = extract("sy") ?? 0
        let idle = extract("id") ?? max(0, 100 - user - system)
        let iowait = extract("wa") ?? 0
        let steal = extract("st") ?? 0
        let total = max(0, min(100, user + system + iowait + steal))

        return CpuResult(total: total, user: user, system: system, iowait: iowait, steal: steal, idle: idle)
    }

    func parseCPUProfile(_ output: String) -> (model: String, vendor: String, cores: Int, threads: Int) {
        var model = ""
        var vendor = ""
        var cores = 0
        var threads = 0
        var coresPerSocket = 0
        var sockets = 0

        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("Model name:") {
                model = valueAfterColon(trimmed)
            } else if trimmed.hasPrefix("Vendor ID:") {
                vendor = valueAfterColon(trimmed)
            } else if trimmed.hasPrefix("CPU(s):"), threads == 0 {
                threads = Int(valueAfterColon(trimmed)) ?? 0
            } else if trimmed.hasPrefix("Core(s) per socket:") {
                coresPerSocket = Int(valueAfterColon(trimmed)) ?? 0
            } else if trimmed.hasPrefix("Socket(s):") {
                sockets = Int(valueAfterColon(trimmed)) ?? 0
            } else if trimmed.hasPrefix("model name"), model.isEmpty {
                model = valueAfterColon(trimmed)
            } else if trimmed.hasPrefix("vendor_id"), vendor.isEmpty {
                vendor = valueAfterColon(trimmed)
            } else if trimmed.hasPrefix("processor") {
                threads += 1
            }
        }

        if coresPerSocket > 0 && sockets > 0 {
            cores = coresPerSocket * sockets
        } else {
            cores = threads
        }

        return (model, vendor, max(cores, 0), max(threads, cores))
    }

    func parseMemTotal(_ output: String) -> UInt64 {
        let parts = output.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        guard parts.count >= 2,
              let kib = UInt64(parts[1]) else {
            return 0
        }
        return bytesFromKiB(kib) ?? 0
    }

    func parseNvidiaProfile(_ output: String) -> [GPUDevice] {
        output
            .components(separatedBy: .newlines)
            .compactMap { line -> GPUDevice? in
                let parts = line.split(separator: ",", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                guard parts.count >= 4,
                      !parts[0].isEmpty else {
                    return nil
                }

                let memoryMiB = UInt64(parts[3]) ?? 0
                return GPUDevice(
                    id: "nvidia-\(parts[0])",
                    name: parts[1],
                    vendor: "NVIDIA",
                    kind: .nvidia,
                    driverVersion: parts[2],
                    memoryTotal: multiplyBytes(memoryMiB, by: bytesPerMiB) ?? 0,
                    source: .nvidiaSMI
                )
            }
    }

    func parsePCIGPUs(_ output: String, existingIDs: Set<String>) -> [GPUDevice] {
        var devices: [GPUDevice] = []
        for (index, line) in output.components(separatedBy: .newlines).enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            let kind: GPUKind
            let vendor: String
            if lower.contains("nvidia") {
                kind = .nvidia
                vendor = "NVIDIA"
            } else if lower.contains("amd") || lower.contains("advanced micro devices") || lower.contains("ati") {
                kind = .amd
                vendor = "AMD"
            } else if lower.contains("intel") {
                kind = .intel
                vendor = "Intel"
            } else {
                kind = .unknown
                vendor = ""
            }

            if kind == .nvidia, existingIDs.contains(where: { $0.hasPrefix("nvidia-") }) {
                continue
            }

            let id = "pci-\(index)"
            guard !existingIDs.contains(id) else { continue }
            devices.append(GPUDevice(
                id: id,
                name: parsePCIDeviceName(trimmed, vendor: vendor),
                vendor: vendor,
                kind: kind,
                driverVersion: "",
                memoryTotal: 0,
                source: .unknown
            ))
        }
        return devices
    }

    private func parsePCIDeviceName(_ line: String, vendor: String) -> String {
        let quotedParts = line.components(separatedBy: "\"").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if quotedParts.count >= 4 {
            return quotedParts[3].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if quotedParts.count >= 2 {
            return quotedParts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return vendor.isEmpty ? line : line.replacingOccurrences(of: vendor, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func parseNvidiaSamples(_ output: String, timestamp: Date) -> [GPUSample] {
        output
            .components(separatedBy: .newlines)
            .compactMap { line -> GPUSample? in
                let parts = line.split(separator: ",", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                guard parts.count >= 6,
                      !parts[0].isEmpty else {
                    return nil
                }

                let memoryUsedMiB = UInt64(parts[2])
                let memoryTotalMiB = UInt64(parts[3])
                return GPUSample(
                    deviceID: "nvidia-\(parts[0])",
                    utilizationPercent: Double(parts[1]),
                    memoryUsed: memoryUsedMiB.flatMap { multiplyBytes($0, by: bytesPerMiB) },
                    memoryTotal: memoryTotalMiB.flatMap { multiplyBytes($0, by: bytesPerMiB) },
                    temperatureCelsius: Double(parts[4]),
                    powerWatts: parseOptionalDouble(parts[5]),
                    processes: [],
                    source: .nvidiaSMI,
                    timestamp: timestamp
                )
            }
    }

    private func parseOptionalDouble(_ rawValue: String) -> Double? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != "[Not Supported]",
              trimmed != "N/A" else {
            return nil
        }
        return Double(trimmed)
    }

    private func valueAfterColon(_ line: String) -> String {
        line.components(separatedBy: ":").dropFirst().joined(separator: ":")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
