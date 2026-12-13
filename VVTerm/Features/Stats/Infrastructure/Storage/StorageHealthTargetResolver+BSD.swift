import Foundation

nonisolated extension StorageHealthTargetResolver {
    // MARK: - BSD

    static func bsdResolutionCommand(platform: RemotePlatform) -> String? {
        let key: String
        switch platform {
        case .freebsd:
            key = "kern.disks"
        case .openbsd, .netbsd:
            key = "hw.disknames"
        case .linux, .darwin, .windows, .unknown:
            return nil
        }

        let script = """
        export LC_ALL=C LANG=C
        if command -v sysctl >/dev/null 2>&1; then
            printf '%s\n' '\(resolutionBeginMarker)'
            sysctl -n \(key) 2>/dev/null || true
            printf '%s\n' '\(resolutionEndMarker)'
        else
            printf '%s\n' '\(resolutionToolMissingMarker)'
        fi
        """
        return RemoteTerminalBootstrap.wrapPOSIXShellCommand(script)
    }

    static func parseBSDResolution(
        _ output: String,
        platform: RemotePlatform,
        source: String,
        deviceID: StorageDeviceIdentity
    ) -> StorageHealthTargetResolution {
        if output.contains(resolutionToolMissingMarker) {
            return .unavailable(.toolMissing)
        }
        guard isDevicePath(source), let diskNames = markedSection(in: output) else {
            return .unavailable(.invalidResponse)
        }

        let candidates = Set(diskNames
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
            .compactMap { token -> String? in
                let name = token.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
                guard name.range(of: #"^[A-Za-z0-9]+$"#, options: .regularExpression) != nil else {
                    return nil
                }
                return name
            })

        let sourceName = URL(fileURLWithPath: source).lastPathComponent.lowercased()
        var sourceNames = [sourceName]
        if sourceName.hasPrefix("r") {
            sourceNames.append(String(sourceName.dropFirst()))
        }
        let matches = candidates.filter { candidate in
            sourceNames.contains { sourceName in
                bsdSource(sourceName, belongsTo: candidate.lowercased(), platform: platform)
            }
        }
        guard matches.count == 1, let diskName = matches.first else {
            return .unavailable(.unmapped)
        }

        let devicePath: String
        let kind: StorageHealthProbeTarget.Kind
        switch platform {
        case .freebsd:
            devicePath = "/dev/\(diskName)"
            kind = .freeBSD(devicePath: devicePath)
        case .openbsd:
            devicePath = "/dev/\(diskName)c"
            kind = .openBSD(devicePath: devicePath)
        case .netbsd:
            devicePath = "/dev/\(diskName)d"
            kind = .netBSD(devicePath: devicePath)
        case .linux, .darwin, .windows, .unknown:
            return .unavailable(.unsupported)
        }

        return singleDeviceTopology(StorageHealthProbeTarget(deviceID: deviceID, kind: kind))
    }

    static func resolveBSD(
        client: SSHClient,
        platform: RemotePlatform,
        volume: VolumeInfo,
        deviceID: StorageDeviceIdentity
    ) async throws -> StorageHealthTargetResolution {
        guard isSafeLocator(volume.source),
              let command = bsdResolutionCommand(platform: platform) else {
            return .unavailable(.unmapped)
        }

        let output = try await client.execute(command, timeout: timeout)
        try Task.checkCancellation()
        return parseBSDResolution(
            output,
            platform: platform,
            source: volume.source,
            deviceID: deviceID
        )
    }

    private static func bsdSource(
        _ sourceName: String,
        belongsTo diskName: String,
        platform: RemotePlatform
    ) -> Bool {
        guard sourceName.hasPrefix(diskName) else { return false }
        let suffix = String(sourceName.dropFirst(diskName.count))
        switch platform {
        case .freebsd:
            if suffix.isEmpty { return true }
            return suffix.range(
                of: #"^(p[0-9]+|s[0-9]+[a-z]?)$"#,
                options: .regularExpression
            ) != nil
        case .openbsd, .netbsd:
            return suffix.count == 1 && suffix.first?.isLetter == true
        case .linux, .darwin, .windows, .unknown:
            return false
        }
    }

    // MARK: - Shared parsing and validation

    static func markedSection(in output: String) -> String? {
        guard let begin = output.range(of: resolutionBeginMarker),
              let end = output.range(
                of: resolutionEndMarker,
                range: begin.upperBound..<output.endIndex
              ) else {
            return nil
        }
        return String(output[begin.upperBound..<end.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func section(_ beginMarker: String, _ endMarker: String, in output: String) -> String? {
        guard let begin = output.range(of: beginMarker),
              let end = output.range(of: endMarker, range: begin.upperBound..<output.endIndex) else {
            return nil
        }
        return String(output[begin.upperBound..<end.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isSafeLocator(_ value: String) -> Bool {
        !value.isEmpty
            && value.utf8.count <= 4_096
            && !value.contains("\0")
            && !value.contains("\n")
            && !value.contains("\r")
    }

    static func isDevicePath(_ value: String) -> Bool {
        value.hasPrefix("/dev/") && isSafeLocator(value)
    }

    static func powerShellSingleQuoted(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "''")
    }

    static func uint32(_ value: Any) -> UInt32? {
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let double = number.doubleValue
            guard double.isFinite,
                  double >= 0,
                  double <= Double(UInt32.max),
                  double.rounded(.towardZero) == double else {
                return nil
            }
            return UInt32(double)
        }
        if let string = value as? String, let value = UInt64(string), value <= UInt64(UInt32.max) {
            return UInt32(value)
        }
        return nil
    }

    static func singleDeviceTopology(
        _ target: StorageHealthProbeTarget
    ) -> StorageHealthTargetResolution {
        .topology(StorageHealthResolvedTopology(
            kind: .physicalDevice,
            name: nil,
            findings: [],
            members: [.target(role: .data, target, findings: [])]
        ))
    }
}

nonisolated struct DarwinDiskInfoResolution: Equatable, Sendable {
    let deviceIdentifier: String?
    let parentWholeDisk: String?
    let isWholeDisk: Bool
    let isVirtual: Bool
    let physicalStores: [String]

    var wholeDiskIdentifier: String? {
        if let parentWholeDisk { return parentWholeDisk }
        guard isWholeDisk,
              let deviceIdentifier,
              deviceIdentifier.range(of: #"^disk[0-9]+$"#, options: .regularExpression) != nil else {
            return nil
        }
        return deviceIdentifier
    }
}

nonisolated struct LinuxBlockDevices: Decodable {
    let blockdevices: [LinuxBlockDevice]
}

nonisolated struct LinuxBlockDevice: Decodable {
    let path: String?
    let type: String?
    let children: [LinuxBlockDevice]?
}
