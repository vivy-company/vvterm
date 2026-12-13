import Foundation

// MARK: - Linux CPU Values (used by Linux-like systems)

nonisolated struct LinuxCpuValues: Sendable {
    let user: UInt64
    let nice: UInt64
    let system: UInt64
    let idle: UInt64
    let iowait: UInt64
    let irq: UInt64
    let softirq: UInt64
    let steal: UInt64
}

// MARK: - Platform Collector Factory

extension RemotePlatform {
    /// Get the appropriate stats collector for this platform
    func createCollector() -> PlatformStatsCollector {
        switch self {
        case .linux:
            return LinuxStatsCollector()
        case .darwin:
            return DarwinStatsCollector()
        case .freebsd:
            return FreeBSDStatsCollector()
        case .openbsd:
            return OpenBSDStatsCollector()
        case .netbsd:
            return NetBSDStatsCollector()
        case .windows:
            return WindowsStatsCollector()
        case .unknown:
            return LinuxStatsCollector()
        }
    }
}

// MARK: - Shared Parsing Utilities

nonisolated enum StatsParsingUtils {
    /// Calculate network speed from previous and current values
    static func calculateNetworkSpeed(
        currentRx: UInt64,
        currentTx: UInt64,
        prevRx: UInt64,
        prevTx: UInt64,
        prevTimestamp: Date?,
        now: Date
    ) -> (rxSpeed: UInt64, txSpeed: UInt64) {
        guard let prevTime = prevTimestamp, prevRx > 0 || prevTx > 0 else {
            return (0, 0)
        }

        let elapsed = now.timeIntervalSince(prevTime)
        guard elapsed > 0 else { return (0, 0) }

        let (rxDelta, rxUnderflow) = currentRx.subtractingReportingOverflow(prevRx)
        let (txDelta, txUnderflow) = currentTx.subtractingReportingOverflow(prevTx)

        // Network counters can reset (interface restart, host reboot).
        // Treat underflow as no reliable delta for this interval.
        let safeRxDelta = rxUnderflow ? 0 : rxDelta
        let safeTxDelta = txUnderflow ? 0 : txDelta

        let rxSpeed = UInt64(Double(safeRxDelta) / elapsed)
        let txSpeed = UInt64(Double(safeTxDelta) / elapsed)

        return (rxSpeed, txSpeed)
    }

    /// Parse load average from space-separated string (e.g., "1.23 4.56 7.89")
    static func parseLoadAverage(_ output: String) -> (Double, Double, Double) {
        let cleaned = output.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "{", with: "")
            .replacingOccurrences(of: "}", with: "")
            .trimmingCharacters(in: .whitespaces)

        let parts = cleaned.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        guard parts.count >= 3 else { return (0, 0, 0) }

        return (
            Double(parts[0]) ?? 0,
            Double(parts[1]) ?? 0,
            Double(parts[2]) ?? 0
        )
    }

    /// Parse uptime from boot time (Unix timestamp)
    static func uptimeFromBootTime(_ bootTimeSeconds: TimeInterval) -> TimeInterval {
        Date().timeIntervalSince1970 - bootTimeSeconds
    }

    /// Format bytes to human readable string
    static func formatBytes(_ bytes: UInt64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var unitIndex = 0

        while value >= 1024 && unitIndex < units.count - 1 {
            value /= 1024
            unitIndex += 1
        }

        return String(format: "%.1f %@", value, units[unitIndex])
    }
}
