import Foundation

nonisolated extension DarwinStatsCollector {
    func parseDiskutilVolumeMetadata(_ output: String) -> [String: VolumeCollectionMetadata] {
        guard let data = output.data(using: .utf8),
              let propertyList = try? PropertyListSerialization.propertyList(from: data, format: nil) else {
            return [:]
        }

        var metadata: [String: VolumeCollectionMetadata] = [:]
        func visit(_ value: Any) {
            if let dictionary = value as? [String: Any] {
                if let deviceIdentifier = dictionary["DeviceIdentifier"] as? String {
                    let stableIdentifier = ["VolumeUUID", "APFSVolumeUUID", "APFSVolumeGroupID", "DiskUUID"]
                        .compactMap { dictionary[$0] as? String }
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .first { !$0.isEmpty }
                    let fileSystem = (dictionary["FilesystemType"] as? String)
                        ?? (dictionary["Content"] as? String)
                        ?? ""
                    metadata["/dev/\(deviceIdentifier)"] = VolumeCollectionMetadata(
                        stableIdentifier: stableIdentifier,
                        fileSystem: fileSystem
                    )
                }

                for nested in dictionary.values {
                    visit(nested)
                }
            } else if let array = value as? [Any] {
                for nested in array {
                    visit(nested)
                }
            }
        }

        visit(propertyList)
        return metadata
    }

    func dfSources(_ output: String) -> [String] {
        var seen = Set<String>()
        return output.components(separatedBy: .newlines).compactMap { line in
            guard let source = line.components(separatedBy: .whitespaces)
                .first(where: { !$0.isEmpty }),
                  seen.insert(source).inserted else { return nil }
            return source
        }
    }

    func isSafeDarwinDevicePath(_ source: String) -> Bool {
        source.range(of: #"^/dev/[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil
    }

    func bytesFromMiB(_ value: UInt64) -> UInt64? {
        let result = value.multipliedReportingOverflow(by: 1_048_576)
        return result.overflow ? nil : result.partialValue
    }

    func isDarwinSystemVolume(_ mountPoint: String) -> Bool {
        mountPoint.hasPrefix("/System/Volumes/")
    }

    func section(_ sections: [String], _ index: Int) -> String {
        guard sections.indices.contains(index) else { return "" }
        return sections[index].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func parseDisplayProfile(_ output: String) -> [GPUDevice] {
        var devices: [GPUDevice] = []
        var currentName: String?
        var currentVendor = ""
        var currentVRAM: UInt64 = 0
        var inDisplaySection = false

        func flush() {
            guard let currentName, !currentName.isEmpty else { return }
            let lowerName = currentName.lowercased()
            let lowerVendor = currentVendor.lowercased()
            let kind: GPUKind
            if lowerName.contains("apple") || lowerVendor.contains("apple") {
                kind = .apple
            } else if lowerName.contains("amd") || lowerVendor.contains("amd") {
                kind = .amd
            } else if lowerName.contains("intel") || lowerVendor.contains("intel") {
                kind = .intel
            } else if lowerName.contains("nvidia") || lowerVendor.contains("nvidia") {
                kind = .nvidia
            } else {
                kind = .unknown
            }

            devices.append(GPUDevice(
                id: "display-\(devices.count)",
                name: currentName,
                vendor: currentVendor,
                kind: kind,
                driverVersion: "",
                memoryTotal: currentVRAM,
                source: .systemProfiler
            ))
        }

        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let leadingSpaces = line.prefix { $0 == " " }.count

            if trimmed == "Displays:" {
                inDisplaySection = true
                continue
            }

            if trimmed.hasSuffix(":"),
               !trimmed.contains("Graphics/Displays:"),
               !trimmed.contains("Displays:"),
               !trimmed.contains("Display:"),
               !trimmed.contains("Resolution:") {
                if inDisplaySection, leadingSpaces > 4 {
                    continue
                }
                inDisplaySection = false
                flush()
                currentName = String(trimmed.dropLast())
                currentVendor = ""
                currentVRAM = 0
            } else if trimmed.hasPrefix("Chipset Model:") {
                if currentName == nil {
                    currentName = valueAfterColon(trimmed)
                }
            } else if trimmed.hasPrefix("Vendor:") {
                currentVendor = valueAfterColon(trimmed)
            } else if trimmed.hasPrefix("VRAM") {
                currentVRAM = parseDarwinMemory(valueAfterColon(trimmed))
            }
        }

        flush()
        return devices
    }

    func parseDisplayProfileJSON(_ output: String) -> [GPUDevice] {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["SPDisplaysDataType"] as? [[String: Any]] else {
            return []
        }

        return entries.enumerated().compactMap { index, entry in
            let model = stringValue(entry["sppci_model"])
                ?? stringValue(entry["_name"])
                ?? stringValue(entry["spdisplays_device-id"])
                ?? ""
            guard !model.isEmpty else { return nil }
            let vendor = normalizeDarwinVendor(stringValue(entry["spdisplays_vendor"]) ?? "")
            let lowerModel = model.lowercased()
            let lowerVendor = vendor.lowercased()
            let kind: GPUKind
            if lowerModel.contains("apple") || lowerVendor.contains("apple") {
                kind = .apple
            } else if lowerModel.contains("amd") || lowerVendor.contains("amd") {
                kind = .amd
            } else if lowerModel.contains("intel") || lowerVendor.contains("intel") {
                kind = .intel
            } else if lowerModel.contains("nvidia") || lowerVendor.contains("nvidia") {
                kind = .nvidia
            } else {
                kind = .unknown
            }

            let memory = parseDarwinMemory(stringValue(entry["spdisplays_vram"]) ?? "")
            return GPUDevice(
                id: "display-\(index)",
                name: model,
                vendor: vendor,
                kind: kind,
                driverVersion: "",
                memoryTotal: memory,
                source: .systemProfiler
            )
        }
    }

    private func valueAfterColon(_ line: String) -> String {
        line.components(separatedBy: ":").dropFirst().joined(separator: ":")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func parseDarwinMemory(_ rawValue: String) -> UInt64 {
        let lower = rawValue.lowercased()
        let numberString = lower.prefix { $0.isNumber || $0 == "." }
        guard let value = Double(numberString) else { return 0 }
        if lower.contains("tb") {
            return UInt64(value * 1_099_511_627_776)
        }
        if lower.contains("gb") {
            return UInt64(value * 1_073_741_824)
        }
        if lower.contains("mb") {
            return UInt64(value * 1_048_576)
        }
        return 0
    }

    private func stringValue(_ value: Any?) -> String? {
        switch value {
        case let string as String:
            return string.trimmingCharacters(in: .whitespacesAndNewlines)
        case let number as NSNumber:
            return number.stringValue
        default:
            return nil
        }
    }

    private func normalizeDarwinVendor(_ vendor: String) -> String {
        vendor
            .replacingOccurrences(of: "sppci_vendor_", with: "")
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
