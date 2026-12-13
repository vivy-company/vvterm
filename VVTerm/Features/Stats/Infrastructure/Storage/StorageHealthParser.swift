import CoreFoundation
import Foundation

nonisolated enum StorageHealthParser {
    static func parseSmartctlJSON(
        _ output: String,
        deviceID: StorageDeviceIdentity
    ) -> StorageDeviceHealthResult {
        guard let object = jsonDictionary(in: output) else {
            return .unavailable(unavailableReason(for: output))
        }

        var state: StorageHealthState = .unknown
        var metrics = StorageHealthMetrics()
        var findings: [StorageHealthFinding] = []
        var attributes: [StorageHealthAttribute] = []

        if let passed = bool(at: ["smart_status", "passed"], in: object) {
            state = passed ? .healthy : .failing
            if !passed {
                findings.append(StorageHealthFinding(
                    kind: .smartOverallFailure,
                    severity: .critical,
                    source: .smartctl
                ))
            }
        }

        let exitStatus = uint64(at: ["smartctl", "exit_status"], in: object) ?? 0
        if exitStatus & 0x08 != 0 {
            state = maxState(state, .failing)
            appendUnique(StorageHealthFinding(
                kind: .smartOverallFailure,
                severity: .critical,
                source: .smartctl
            ), to: &findings)
        }
        if exitStatus & 0x10 != 0 {
            findings.append(StorageHealthFinding(
                kind: .smartCurrentPrefailThreshold,
                severity: .warning,
                source: .smartctl
            ))
        }
        if exitStatus & 0x20 != 0 {
            findings.append(StorageHealthFinding(
                kind: .smartPastThreshold,
                severity: .information,
                timing: .historical,
                source: .smartctl
            ))
        }
        if exitStatus & 0x40 != 0 {
            findings.append(StorageHealthFinding(
                kind: .smartErrorLog,
                severity: .information,
                timing: .historical,
                source: .smartctl
            ))
        }
        if exitStatus & 0x80 != 0 {
            findings.append(StorageHealthFinding(
                kind: .smartSelfTestLog,
                severity: .information,
                timing: .historical,
                source: .smartctl
            ))
        }

        metrics.temperatureCelsius = finiteDouble(at: ["temperature", "current"], in: object)
            ?? finiteDouble(at: ["nvme_smart_health_information_log", "temperature"], in: object)
            ?? finiteDouble(at: ["scsi_temperature", "current"], in: object)
        metrics.maximumTemperatureCelsius = finiteDouble(at: ["temperature", "drive_trip"], in: object)
            ?? finiteDouble(at: ["scsi_temperature", "drive_trip"], in: object)
        metrics.powerOnHours = uint64(at: ["power_on_time", "hours"], in: object)
            ?? uint64(at: ["nvme_smart_health_information_log", "power_on_hours"], in: object)
        metrics.powerCycleCount = uint64(at: ["power_cycle_count"], in: object)
            ?? uint64(at: ["nvme_smart_health_information_log", "power_cycles"], in: object)
        metrics.percentageUsed = finiteDouble(
            at: ["nvme_smart_health_information_log", "percentage_used"],
            in: object
        )
        metrics.availableSparePercent = finiteDouble(
            at: ["nvme_smart_health_information_log", "available_spare"],
            in: object
        )
        metrics.availableSpareThresholdPercent = finiteDouble(
            at: ["nvme_smart_health_information_log", "available_spare_threshold"],
            in: object
        )
        metrics.unsafeShutdownCount = uint64(
            at: ["nvme_smart_health_information_log", "unsafe_shutdowns"],
            in: object
        )
        metrics.mediaErrorCount = uint64(
            at: ["nvme_smart_health_information_log", "media_errors"],
            in: object
        )
        metrics.errorLogEntryCount = uint64(
            at: ["nvme_smart_health_information_log", "num_err_log_entries"],
            in: object
        )

        if let criticalWarning = uint64(
            at: ["nvme_smart_health_information_log", "critical_warning"],
            in: object
        ), criticalWarning > 0 {
            for bit in UInt8(0)..<UInt8(8) where criticalWarning & (1 << bit) != 0 {
                findings.append(StorageHealthFinding(
                    kind: .nvmeCriticalWarning(bit: bit),
                    severity: .warning,
                    source: .smartctl
                ))
            }
        }

        parseSCSIMetrics(from: object, into: &metrics)
        let scsiReadErrors = uint64(
            at: ["scsi_error_counter_log", "read", "total_uncorrected_errors"],
            in: object
        ) ?? 0
        let scsiWriteErrors = uint64(
            at: ["scsi_error_counter_log", "write", "total_uncorrected_errors"],
            in: object
        ) ?? 0
        let scsiMediaErrors = uint64(at: ["scsi_grown_defect_list"], in: object) ?? 0
        if scsiReadErrors > 0 || scsiWriteErrors > 0 || scsiMediaErrors > 0 {
            findings.append(StorageHealthFinding(
                kind: .scsiErrorHistory(
                    read: scsiReadErrors,
                    write: scsiWriteErrors,
                    media: scsiMediaErrors
                ),
                severity: .information,
                timing: .historical,
                source: .smartctl
            ))
        }
        parseATAAttributes(
            from: object,
            findings: &findings,
            attributes: &attributes
        )
        appendSafeSmartctlMetadata(from: object, to: &attributes)

        let messages = smartctlMessages(in: object)
        if !hasHealthData(
            state: state,
            metrics: metrics,
            findings: findings,
            attributes: attributes
        ) {
            if exitStatus & 0x06 != 0 || !messages.isEmpty {
                return .unavailable(unavailableReason(for: messages.joined(separator: "\n")))
            }
            return .unavailable(.invalidResponse)
        }

        return .report(StorageHealthReport(
            deviceID: deviceID,
            state: state,
            metrics: metrics,
            sources: [.smartctl],
            findings: normalizedFindings(findings),
            attributes: normalizedAttributes(attributes)
        ))
    }

    static func parseEMMCExtCSD(
        _ output: String,
        deviceID: StorageDeviceIdentity
    ) -> StorageDeviceHealthResult {
        var preEOLRaw: UInt8?
        var lifetimeARaw: UInt8?
        var lifetimeBRaw: UInt8?

        for line in output.components(separatedBy: .newlines) {
            let uppercased = line.uppercased()
            guard let value = trailingByte(in: line) else { continue }
            if uppercased.contains("PRE_EOL_INFO") {
                preEOLRaw = value
            } else if uppercased.contains("DEVICE_LIFE_TIME_EST_TYP_A") {
                lifetimeARaw = value
            } else if uppercased.contains("DEVICE_LIFE_TIME_EST_TYP_B") {
                lifetimeBRaw = value
            }
        }

        guard preEOLRaw != nil || lifetimeARaw != nil || lifetimeBRaw != nil else {
            return .unavailable(unavailableReason(for: output))
        }

        let preEOL = EMMCPreEOLStatus(rawValue: preEOLRaw ?? 0) ?? .unknown
        let lifetimeA = lifetimeARaw.map(EMMCLifetimeEstimate.init(rawValue:))
        let lifetimeB = lifetimeBRaw.map(EMMCLifetimeEstimate.init(rawValue:))
        let emmc = EMMCHealth(preEOL: preEOL, lifetimeTypeA: lifetimeA, lifetimeTypeB: lifetimeB)

        var state: StorageHealthState
        switch preEOL {
        case .normal:
            state = .healthy
        case .warning, .urgent:
            state = .warning
        case .unknown:
            state = .unknown
        }
        if lifetimeA?.bucket == .exceededMaximumEstimate
            || lifetimeB?.bucket == .exceededMaximumEstimate {
            state = maxState(state, .warning)
        }

        var metrics = StorageHealthMetrics()
        metrics.emmc = emmc
        var findings: [StorageHealthFinding] = []
        if preEOL == .warning || preEOL == .urgent {
            findings.append(StorageHealthFinding(
                kind: .emmcPreEOL(preEOL),
                severity: preEOL == .urgent ? .critical : .warning,
                source: .emmc
            ))
        }
        if lifetimeA?.bucket == .exceededMaximumEstimate
            || lifetimeB?.bucket == .exceededMaximumEstimate {
            findings.append(StorageHealthFinding(
                kind: .emmcLifetimeExceeded,
                severity: .warning,
                source: .emmc
            ))
        }
        return .report(StorageHealthReport(
            deviceID: deviceID,
            state: state,
            metrics: metrics,
            sources: [.emmc],
            findings: findings
        ))
    }

    static func parseDarwinPlist(
        _ output: String,
        deviceID: StorageDeviceIdentity
    ) -> StorageDeviceHealthResult {
        guard let data = plistData(in: output) else {
            return .unavailable(unavailableReason(for: output))
        }
        return parseDarwinPlist(data, deviceID: deviceID)
    }
}
