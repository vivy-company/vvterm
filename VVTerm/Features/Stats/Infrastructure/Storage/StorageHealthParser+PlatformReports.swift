import CoreFoundation
import Foundation

nonisolated extension StorageHealthParser {
    static func parseDarwinPlist(
        _ data: Data,
        deviceID: StorageDeviceIdentity
    ) -> StorageDeviceHealthResult {
        guard
            let propertyList = try? PropertyListSerialization.propertyList(from: data, format: nil),
            let object = propertyList as? [String: Any]
        else {
            return .unavailable(.invalidResponse)
        }

        let smartStatus = string(object["SMARTStatus"])
        let state = darwinSMARTState(smartStatus)
        var metrics = StorageHealthMetrics()
        var findings = sourceHealthFindings(state: state, status: smartStatus, source: .darwinDiskUtility)
        var attributes: [StorageHealthAttribute] = []

        appendTextAttribute(key: "device.model", label: "Model", value: string(object["MediaName"]), to: &attributes)
        appendTextAttribute(key: "device.transport", label: "Connection", value: string(object["BusProtocol"]), to: &attributes)
        if let solidState = bool(object["SolidState"]) {
            attributes.append(StorageHealthAttribute(
                key: "device.solid_state",
                label: "Solid State",
                value: .boolean(solidState)
            ))
        }
        if let internalDevice = bool(object["Internal"]) {
            attributes.append(StorageHealthAttribute(
                key: "device.internal",
                label: "Internal",
                value: .boolean(internalDevice)
            ))
        }
        appendTextAttribute(
            key: "device.virtual_or_physical",
            label: "Device Type",
            value: string(object["VirtualOrPhysical"]),
            to: &attributes
        )

        if let native = object["SMARTDeviceSpecificKeysMayVaryNotGuaranteed"] as? [String: Any] {
            if let temperature = finiteDouble(native["TEMPERATURE"]) {
                metrics.temperatureCelsius = temperature > 200 ? temperature - 273.15 : temperature
            }
            metrics.percentageUsed = finiteDouble(native["PERCENTAGE_USED"])
            metrics.availableSparePercent = finiteDouble(native["AVAILABLE_SPARE"])
            metrics.availableSpareThresholdPercent = finiteDouble(native["AVAILABLE_SPARE_THRESHOLD"])
            metrics.powerOnHours = splitCounter("POWER_ON_HOURS", in: native, attributes: &attributes)
            metrics.powerCycleCount = splitCounter("POWER_CYCLES", in: native, attributes: &attributes)
            metrics.unsafeShutdownCount = splitCounter("UNSAFE_SHUTDOWNS", in: native, attributes: &attributes)
            metrics.mediaErrorCount = splitCounter("MEDIA_ERRORS", in: native, attributes: &attributes)
            metrics.errorLogEntryCount = splitCounter(
                "NUM_ERROR_INFO_LOG_ENTRIES",
                in: native,
                attributes: &attributes
            )

            if (metrics.mediaErrorCount ?? 0) > 0 || (metrics.errorLogEntryCount ?? 0) > 0 {
                findings.append(StorageHealthFinding(
                    kind: .smartErrorLog,
                    severity: .information,
                    timing: .historical,
                    source: .darwinDiskUtility
                ))
            }
        }

        guard hasHealthData(state: state, metrics: metrics, attributes: attributes) else {
            return .unavailable(.unsupported)
        }
        return .report(StorageHealthReport(
            deviceID: deviceID,
            state: state,
            metrics: metrics,
            sources: [.darwinDiskUtility],
            findings: normalizedFindings(findings),
            attributes: normalizedAttributes(attributes)
        ))
    }

    static func parseWindowsNativeJSON(
        _ output: String,
        deviceID: StorageDeviceIdentity
    ) -> StorageDeviceHealthResult {
        guard let object = jsonDictionary(in: output) else {
            return .unavailable(unavailableReason(for: output))
        }
        if let probeError = string(object["ProbeError"]), !probeError.isEmpty {
            return .unavailable(unavailableReason(for: probeError))
        }

        let diskStatus = string(object["HealthStatus"])
        let physicalStatus = string(object["PhysicalHealthStatus"])
        var state = windowsHealthState(diskStatus)
        state = maxState(state, windowsHealthState(physicalStatus))
        var findings = sourceHealthFindings(
            state: windowsHealthState(diskStatus),
            status: diskStatus,
            source: .windowsStorage
        )
        findings += sourceHealthFindings(
            state: windowsHealthState(physicalStatus),
            status: physicalStatus,
            source: .windowsStorage
        )

        var metrics = StorageHealthMetrics()
        metrics.temperatureCelsius = positiveDouble(object["Temperature"])
        metrics.maximumTemperatureCelsius = positiveDouble(object["TemperatureMax"])
        if let wear = finiteDouble(object["Wear"]), (0...100).contains(wear) {
            metrics.percentageUsed = wear
        }
        metrics.powerOnHours = uint64(object["PowerOnHours"])
        metrics.readErrorsCorrected = uint64(object["ReadErrorsCorrected"])
        metrics.readErrorsUncorrected = uint64(object["ReadErrorsUncorrected"])
        metrics.writeErrorsCorrected = uint64(object["WriteErrorsCorrected"])
        metrics.writeErrorsUncorrected = uint64(object["WriteErrorsUncorrected"])
        metrics.startStopCycleCount = uint64(object["StartStopCycleCount"])
        metrics.loadUnloadCycleCount = uint64(object["LoadUnloadCycleCount"])

        if (metrics.readErrorsUncorrected ?? 0) > 0 || (metrics.writeErrorsUncorrected ?? 0) > 0 {
            findings.append(StorageHealthFinding(
                kind: .sourceReportedHealth("Uncorrected I/O errors"),
                severity: .warning,
                source: .windowsStorage
            ))
        }

        var attributes: [StorageHealthAttribute] = []
        appendTextAttribute(key: "device.model", label: "Model", value: string(object["FriendlyName"]), to: &attributes)
        appendTextAttribute(key: "device.transport", label: "Connection", value: string(object["BusType"]), to: &attributes)
        appendTextAttribute(
            key: "windows.operational_status",
            label: "Operational Status",
            value: joinedString(object["OperationalStatus"]),
            to: &attributes
        )
        appendTextAttribute(
            key: "windows.physical_operational_status",
            label: "Physical Disk Status",
            value: joinedString(object["PhysicalOperationalStatus"]),
            to: &attributes
        )

        guard hasHealthData(state: state, metrics: metrics, attributes: attributes) else {
            let reliabilityError = string(object["ReliabilityError"]) ?? ""
            return .unavailable(
                reliabilityError.isEmpty ? .unsupported : unavailableReason(for: reliabilityError)
            )
        }

        return .report(StorageHealthReport(
            deviceID: deviceID,
            state: state,
            metrics: metrics,
            sources: [.windowsStorage],
            findings: normalizedFindings(findings),
            attributes: normalizedAttributes(attributes)
        ))
    }

    static func parseBSDMetadata(
        _ output: String,
        deviceID: StorageDeviceIdentity
    ) -> StorageDeviceHealthResult {
        let allowedKeys: [String: (key: String, label: String, unit: String?)] = [
            "descr": ("device.model", "Model", nil),
            "description": ("device.model", "Model", nil),
            "model": ("device.model", "Model", nil),
            "label": ("device.label", "Label", nil),
            "type": ("device.type", "Type", nil),
            "mediasize": ("device.media_size", "Media Size", nil),
            "sectorsize": ("device.sector_size", "Sector Size", "bytes"),
            "rotationrate": ("device.rotation_rate", "Rotation Rate", "RPM")
        ]
        var attributes: [StorageHealthAttribute] = []

        for line in output.components(separatedBy: .newlines) {
            guard let separator = line.firstIndex(of: ":") else { continue }
            let rawKey = line[..<separator].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let allowed = allowedKeys[rawKey] else { continue }
            var value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if allowed.key == "device.media_size", let openParen = value.firstIndex(of: "(") {
                value = String(value[..<openParen]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard let safe = safeDisplayText(value), !safe.isEmpty else { continue }
            let attributeValue: StorageHealthAttributeValue
            if let integer = UInt64(safe.components(separatedBy: .whitespaces).first ?? "") {
                attributeValue = .integer(integer)
            } else {
                attributeValue = .text(safe)
            }
            attributes.append(StorageHealthAttribute(
                key: allowed.key,
                label: allowed.label,
                value: attributeValue,
                unit: allowed.unit
            ))
        }

        guard !attributes.isEmpty else {
            return .unavailable(unavailableReason(for: output))
        }
        return .report(StorageHealthReport(
            deviceID: deviceID,
            state: .unknown,
            sources: [.bsdNative],
            attributes: normalizedAttributes(attributes)
        ))
    }

    static func merged(_ results: [StorageDeviceHealthResult]) -> StorageDeviceHealthResult {
        let reports = results.compactMap { result -> StorageHealthReport? in
            guard case .report(let report) = result else { return nil }
            return report
        }
        guard var merged = reports.first else {
            return .unavailable(preferredUnavailableReason(in: results))
        }

        for report in reports.dropFirst() where report.deviceID == merged.deviceID {
            merged.sourceState = maxState(merged.sourceState, report.sourceState)
            merged.metrics = mergedMetrics(merged.metrics, report.metrics)
            merged.sources.formUnion(report.sources)
            merged.findings = normalizedFindings(merged.findings + report.findings)
            merged.attributes = normalizedAttributes(merged.attributes + report.attributes)
        }
        return .report(merged)
    }

    static func parseSCSIMetrics(
        from object: [String: Any],
        into metrics: inout StorageHealthMetrics
    ) {
        metrics.startStopCycleCount = metrics.startStopCycleCount
            ?? uint64(at: ["scsi_start_stop_cycle_counter", "accumulated_start_stop_cycles"], in: object)
        metrics.loadUnloadCycleCount = metrics.loadUnloadCycleCount
            ?? uint64(at: ["scsi_start_stop_cycle_counter", "accumulated_load_unload_cycles"], in: object)
        metrics.mediaErrorCount = metrics.mediaErrorCount
            ?? uint64(at: ["scsi_grown_defect_list"], in: object)
        metrics.readErrorsCorrected = uint64(
            at: ["scsi_error_counter_log", "read", "total_errors_corrected"],
            in: object
        )
        metrics.readErrorsUncorrected = uint64(
            at: ["scsi_error_counter_log", "read", "total_uncorrected_errors"],
            in: object
        )
        metrics.writeErrorsCorrected = uint64(
            at: ["scsi_error_counter_log", "write", "total_errors_corrected"],
            in: object
        )
        metrics.writeErrorsUncorrected = uint64(
            at: ["scsi_error_counter_log", "write", "total_uncorrected_errors"],
            in: object
        )
    }

    static func parseATAAttributes(
        from object: [String: Any],
        findings: inout [StorageHealthFinding],
        attributes: inout [StorageHealthAttribute]
    ) {
        guard
            let ata = object["ata_smart_attributes"] as? [String: Any],
            let table = ata["table"] as? [[String: Any]]
        else { return }

        for row in table.prefix(256) {
            guard let id = uint64(row["id"]), id <= 255 else { continue }
            let name = safeDisplayText(string(row["name"]) ?? "SMART Attribute \(id)") ?? "SMART Attribute \(id)"
            let whenFailed = (string(row["when_failed"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !whenFailed.isEmpty && whenFailed != "-" {
                let historical = whenFailed.lowercased().contains("past")
                findings.append(StorageHealthFinding(
                    kind: .ataAttribute(name: humanizedATAName(name)),
                    severity: historical ? .information : .warning,
                    timing: historical ? .historical : .current,
                    source: .smartctl
                ))
            }
            guard
                let raw = row["raw"] as? [String: Any],
                let rawValue = uint64(raw["value"])
            else { continue }
            guard !isRedundantOrMisleadingATAAttribute(id: id, name: name) else { continue }
            attributes.append(StorageHealthAttribute(
                key: "smart.ata.\(id)",
                label: humanizedATAName(name),
                value: .integer(rawValue)
            ))
        }
    }
}
