import CoreFoundation
import Foundation

nonisolated extension StorageHealthParser {
    static func appendSafeSmartctlMetadata(
        from object: [String: Any],
        to attributes: inout [StorageHealthAttribute]
    ) {
        appendTextAttribute(key: "device.model", label: "Model", value: string(object["model_name"]), to: &attributes)
        appendTextAttribute(key: "device.firmware", label: "Firmware", value: string(object["firmware_version"]), to: &attributes)
        appendTextAttribute(key: "device.protocol", label: "Protocol", value: string(object["interface_protocol"]), to: &attributes)
        if let device = object["device"] as? [String: Any] {
            appendTextAttribute(key: "device.type", label: "Device Type", value: string(device["protocol"]), to: &attributes)
        }
    }

    static func splitCounter(
        _ key: String,
        in object: [String: Any],
        attributes: inout [StorageHealthAttribute]
    ) -> UInt64? {
        let low = uint64(object["\(key)_0"])
        let high = uint64(object["\(key)_1"])
        guard let low else { return nil }
        guard let high, high > 0 else { return low }

        let value = String(format: "0x%016llX%016llX", high, low)
        attributes.append(StorageHealthAttribute(
            key: "darwin.\(key.lowercased())",
            label: key.replacingOccurrences(of: "_", with: " ").capitalized,
            value: .text(value)
        ))
        return nil
    }

    static func mergedMetrics(
        _ first: StorageHealthMetrics,
        _ second: StorageHealthMetrics
    ) -> StorageHealthMetrics {
        var result = first
        result.temperatureCelsius = result.temperatureCelsius ?? second.temperatureCelsius
        result.maximumTemperatureCelsius = result.maximumTemperatureCelsius ?? second.maximumTemperatureCelsius
        result.percentageUsed = result.percentageUsed ?? second.percentageUsed
        result.availableSparePercent = result.availableSparePercent ?? second.availableSparePercent
        result.availableSpareThresholdPercent = result.availableSpareThresholdPercent ?? second.availableSpareThresholdPercent
        result.powerOnHours = result.powerOnHours ?? second.powerOnHours
        result.powerCycleCount = result.powerCycleCount ?? second.powerCycleCount
        result.unsafeShutdownCount = result.unsafeShutdownCount ?? second.unsafeShutdownCount
        result.mediaErrorCount = result.mediaErrorCount ?? second.mediaErrorCount
        result.errorLogEntryCount = result.errorLogEntryCount ?? second.errorLogEntryCount
        result.readErrorsCorrected = result.readErrorsCorrected ?? second.readErrorsCorrected
        result.readErrorsUncorrected = result.readErrorsUncorrected ?? second.readErrorsUncorrected
        result.writeErrorsCorrected = result.writeErrorsCorrected ?? second.writeErrorsCorrected
        result.writeErrorsUncorrected = result.writeErrorsUncorrected ?? second.writeErrorsUncorrected
        result.startStopCycleCount = result.startStopCycleCount ?? second.startStopCycleCount
        result.loadUnloadCycleCount = result.loadUnloadCycleCount ?? second.loadUnloadCycleCount
        result.emmc = result.emmc ?? second.emmc
        return result
    }

    static func hasHealthData(
        state: StorageHealthState,
        metrics: StorageHealthMetrics,
        findings: [StorageHealthFinding] = [],
        attributes: [StorageHealthAttribute]
    ) -> Bool {
        state != .unknown
            || metrics.temperatureCelsius != nil
            || metrics.maximumTemperatureCelsius != nil
            || metrics.percentageUsed != nil
            || metrics.availableSparePercent != nil
            || metrics.availableSpareThresholdPercent != nil
            || metrics.powerOnHours != nil
            || metrics.powerCycleCount != nil
            || metrics.unsafeShutdownCount != nil
            || metrics.mediaErrorCount != nil
            || metrics.errorLogEntryCount != nil
            || metrics.readErrorsCorrected != nil
            || metrics.readErrorsUncorrected != nil
            || metrics.writeErrorsCorrected != nil
            || metrics.writeErrorsUncorrected != nil
            || metrics.startStopCycleCount != nil
            || metrics.loadUnloadCycleCount != nil
            || metrics.emmc != nil
            || !findings.isEmpty
            || !attributes.isEmpty
    }

    static func preferredUnavailableReason(in results: [StorageDeviceHealthResult]) -> StorageHealthUnavailableReason {
        let reasons = results.compactMap { result -> StorageHealthUnavailableReason? in
            guard case .unavailable(let reason) = result else { return nil }
            return reason
        }
        let preference: [StorageHealthUnavailableReason] = [
            .permissionDenied, .toolMissing, .virtualDevice, .networkVolume,
            .unmapped, .unsupported, .invalidResponse
        ]
        return preference.first(where: reasons.contains) ?? .invalidResponse
    }

    static func maxState(_ first: StorageHealthState, _ second: StorageHealthState) -> StorageHealthState {
        first.rawValue >= second.rawValue ? first : second
    }

    static func unavailableReason(for output: String) -> StorageHealthUnavailableReason {
        let lowercased = output.lowercased()
        if lowercased.contains("permission denied")
            || lowercased.contains("operation not permitted")
            || lowercased.contains("access is denied")
            || lowercased.contains("administrator privilege")
            || lowercased.contains("must be root") {
            return .permissionDenied
        }
        if lowercased.contains("command not found")
            || lowercased.contains("not recognized as the name")
            || lowercased.contains("tool_missing")
            || lowercased.contains("no such file or directory") {
            return .toolMissing
        }
        if lowercased.contains("not supported")
            || lowercased.contains("unsupported")
            || lowercased.contains("unknown device")
            || lowercased.contains("unable to detect device") {
            return .unsupported
        }
        return .invalidResponse
    }

    static func windowsHealthState(_ value: String?) -> StorageHealthState {
        switch value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "healthy", "ok":
            return .healthy
        case "warning", "degraded", "predictive failure", "stressed":
            return .warning
        case "unhealthy", "failed", "error", "lost communication":
            return .failing
        default:
            return .unknown
        }
    }

    static func darwinSMARTState(_ value: String?) -> StorageHealthState {
        switch value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "verified", "passing":
            return .healthy
        case "failing", "failed":
            return .failing
        case "warning":
            return .warning
        default:
            return .unknown
        }
    }

    static func smartctlMessages(in object: [String: Any]) -> [String] {
        guard
            let smartctl = object["smartctl"] as? [String: Any],
            let messages = smartctl["messages"] as? [[String: Any]]
        else { return [] }
        return messages.compactMap { string($0["string"]) }
    }

    static func jsonDictionary(in output: String) -> [String: Any]? {
        guard let data = jsonData(in: output),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }
        if let dictionary = object as? [String: Any] {
            return dictionary
        }
        if let array = object as? [[String: Any]] {
            return array.first
        }
        return nil
    }

    private static func jsonData(in output: String) -> Data? {
        guard let start = output.firstIndex(where: { $0 == "{" || $0 == "[" }) else { return nil }
        let opening = output[start]
        let closing: Character = opening == "{" ? "}" : "]"
        guard let end = output.lastIndex(of: closing), end >= start else { return nil }
        return String(output[start...end]).data(using: .utf8)
    }

    static func plistData(in output: String) -> Data? {
        if let start = output.range(of: "<?xml")?.lowerBound,
           let endRange = output.range(of: "</plist>", options: .backwards) {
            return String(output[start..<endRange.upperBound]).data(using: .utf8)
        }
        if let start = output.range(of: "bplist")?.lowerBound {
            return String(output[start...]).data(using: .isoLatin1)
        }
        return output.data(using: .utf8)
    }

    static func value(at path: [String], in object: [String: Any]) -> Any? {
        var value: Any = object
        for component in path {
            guard let dictionary = value as? [String: Any], let next = dictionary[component] else {
                return nil
            }
            value = next
        }
        return value
    }

    static func uint64(at path: [String], in object: [String: Any]) -> UInt64? {
        uint64(value(at: path, in: object))
    }

    static func finiteDouble(at path: [String], in object: [String: Any]) -> Double? {
        finiteDouble(value(at: path, in: object))
    }

    static func bool(at path: [String], in object: [String: Any]) -> Bool? {
        bool(value(at: path, in: object))
    }

    static func uint64(_ value: Any?) -> UInt64? {
        guard let value, !isBoolean(value) else { return nil }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return UInt64(trimmed)
        }
        if let number = value as? NSNumber {
            let decimal = number.stringValue
            guard !decimal.hasPrefix("-") else { return nil }
            return UInt64(decimal)
        }
        return nil
    }

    static func finiteDouble(_ value: Any?) -> Double? {
        guard let value, !isBoolean(value) else { return nil }
        let parsed: Double?
        if let number = value as? NSNumber {
            parsed = number.doubleValue
        } else if let string = value as? String {
            parsed = Double(string.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            parsed = nil
        }
        guard let parsed, parsed.isFinite else { return nil }
        return parsed
    }

    static func positiveDouble(_ value: Any?) -> Double? {
        guard let parsed = finiteDouble(value), parsed > 0 else { return nil }
        return parsed
    }

    static func bool(_ value: Any?) -> Bool? {
        if let value, isBoolean(value), let number = value as? NSNumber {
            return number.boolValue
        }
        if let number = value as? NSNumber {
            switch number.intValue {
            case 0 where number.doubleValue == 0: return false
            case 1 where number.doubleValue == 1: return true
            default: return nil
            }
        }
        if let string = value as? String {
            switch string.lowercased() {
            case "true", "yes", "1": return true
            case "false", "no", "0": return false
            default: return nil
            }
        }
        return nil
    }

    static func string(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let value, !isBoolean(value), let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private static func isBoolean(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return value is Bool }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    static func joinedString(_ value: Any?) -> String? {
        if let string = string(value) { return string }
        if let values = value as? [Any] {
            let strings = values.compactMap(string)
            return strings.isEmpty ? nil : strings.joined(separator: ", ")
        }
        return nil
    }

    static func appendTextAttribute(
        key: String,
        label: String,
        value: String?,
        to attributes: inout [StorageHealthAttribute]
    ) {
        guard let value, let safe = safeDisplayText(value), !safe.isEmpty else { return }
        attributes.append(StorageHealthAttribute(key: key, label: label, value: .text(safe)))
    }

    static func sourceHealthFindings(
        state: StorageHealthState,
        status: String?,
        source: StorageHealthSource
    ) -> [StorageHealthFinding] {
        guard state == .warning || state == .failing else { return [] }
        return [StorageHealthFinding(
            kind: .sourceReportedHealth(safeDisplayText(status ?? "") ?? "Reported unhealthy"),
            severity: state == .failing ? .critical : .warning,
            source: source
        )]
    }

    static func appendUnique(
        _ finding: StorageHealthFinding,
        to findings: inout [StorageHealthFinding]
    ) {
        guard !findings.contains(where: { $0.id == finding.id }) else { return }
        findings.append(finding)
    }

    static func normalizedFindings(
        _ findings: [StorageHealthFinding]
    ) -> [StorageHealthFinding] {
        var byID: [String: StorageHealthFinding] = [:]
        for finding in findings where byID[finding.id] == nil {
            byID[finding.id] = finding
        }
        return byID.values.sorted { $0.id < $1.id }
    }

    static func isRedundantOrMisleadingATAAttribute(id: UInt64, name: String) -> Bool {
        let normalized = name.lowercased().replacingOccurrences(of: "_", with: "")
        // These vendor-specific raw fields are commonly packed values. Their
        // normalized counterparts already live in `StorageHealthMetrics`.
        return id == 190 || id == 194 || normalized.contains("temperature")
    }

    static func humanizedATAName(_ name: String) -> String {
        name.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func safeDisplayText(_ value: String) -> String? {
        let scalars = value.unicodeScalars.filter { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F
        }
        let sanitized = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sanitized.isEmpty else { return nil }
        return String(sanitized.prefix(160))
    }

    static func normalizedAttributes(_ attributes: [StorageHealthAttribute]) -> [StorageHealthAttribute] {
        var byKey: [String: StorageHealthAttribute] = [:]
        for attribute in attributes where byKey[attribute.key] == nil {
            byKey[attribute.key] = attribute
        }
        return byKey.values.sorted { $0.key < $1.key }
    }

    static func trailingByte(in line: String) -> UInt8? {
        if let range = line.range(of: "0x", options: [.caseInsensitive, .backwards]) {
            let suffix = line[range.upperBound...].prefix { $0.isHexDigit }
            if !suffix.isEmpty, let value = UInt8(suffix, radix: 16) {
                return value
            }
        }
        let lastToken = line.components(separatedBy: .whitespacesAndNewlines).last ?? ""
        return UInt8(lastToken.trimmingCharacters(in: .punctuationCharacters))
    }
}
