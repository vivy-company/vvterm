import Foundation

nonisolated extension StorageHealthTargetResolver {
    // MARK: - Darwin

    static func darwinResolutionCommand(identifier: String) -> String? {
        guard isSafeLocator(identifier) else { return nil }
        let identifier = RemoteTerminalBootstrap.shellQuoted(identifier)
        let script = """
        export LC_ALL=C LANG=C
        if command -v diskutil >/dev/null 2>&1; then
            printf '%s\n' '\(resolutionBeginMarker)'
            diskutil info -plist \(identifier) 2>/dev/null || true
            printf '%s\n' '\(resolutionEndMarker)'
        else
            printf '%s\n' '\(resolutionToolMissingMarker)'
        fi
        """
        return RemoteTerminalBootstrap.wrapPOSIXShellCommand(script)
    }

    static func parseDarwinDiskInfo(_ output: String) -> DarwinDiskInfoResolution? {
        guard let plist = markedSection(in: output),
              let data = plist.data(using: .utf8),
              let value = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dictionary = value as? [String: Any] else {
            return nil
        }

        let deviceIdentifier = normalizedDarwinIdentifier(dictionary["DeviceIdentifier"] as? String)
        let parentWholeDisk = normalizedDarwinIdentifier(
            (dictionary["ParentWholeDisk"] as? String)
                ?? (dictionary["PartOfWhole"] as? String)
        )
        let isWholeDisk = dictionary["WholeDisk"] as? Bool ?? false
        let isVirtual = isExplicitlyVirtualDarwinDisk(dictionary)
        var physicalStores: Set<String> = []
        collectDarwinIdentifiers(dictionary["APFSPhysicalStores"], into: &physicalStores)

        return DarwinDiskInfoResolution(
            deviceIdentifier: deviceIdentifier,
            parentWholeDisk: parentWholeDisk,
            isWholeDisk: isWholeDisk,
            isVirtual: isVirtual,
            physicalStores: physicalStores.sorted()
        )
    }

    static func darwinUnavailableReason(
        for info: DarwinDiskInfoResolution
    ) -> StorageHealthUnavailableReason? {
        info.isVirtual ? .virtualDevice : nil
    }

    static func resolveDarwin(
        client: SSHClient,
        volume: VolumeInfo,
        deviceID: StorageDeviceIdentity
    ) async throws -> StorageHealthTargetResolution {
        let initialIdentifier = isSafeLocator(volume.source) && !volume.source.isEmpty
            ? volume.source
            : volume.mountPoint
        guard let command = darwinResolutionCommand(identifier: initialIdentifier) else {
            return .unavailable(.unmapped)
        }

        let output = try await client.execute(command, timeout: timeout)
        try Task.checkCancellation()
        if output.contains(resolutionToolMissingMarker) {
            return .unavailable(.toolMissing)
        }
        guard let info = parseDarwinDiskInfo(output) else {
            return .unavailable(.invalidResponse)
        }
        if let reason = darwinUnavailableReason(for: info) {
            return .unavailable(reason)
        }

        let wholeDisk: String?
        if info.physicalStores.count > 1 {
            return .unavailable(.unmapped)
        } else if let physicalStore = info.physicalStores.first {
            guard let physicalStoreCommand = darwinResolutionCommand(identifier: physicalStore) else {
                return .unavailable(.unmapped)
            }
            let physicalStoreOutput = try await client.execute(physicalStoreCommand, timeout: timeout)
            try Task.checkCancellation()
            guard let physicalStoreInfo = parseDarwinDiskInfo(physicalStoreOutput) else {
                return .unavailable(.invalidResponse)
            }
            if let reason = darwinUnavailableReason(for: physicalStoreInfo) {
                return .unavailable(reason)
            }
            wholeDisk = physicalStoreInfo.wholeDiskIdentifier
        } else {
            wholeDisk = info.wholeDiskIdentifier
        }

        guard let wholeDisk else { return .unavailable(.unmapped) }
        return singleDeviceTopology(StorageHealthProbeTarget(
            deviceID: deviceID,
            kind: .darwin(
                nativeIdentifier: wholeDisk,
                smartctlDevicePath: "/dev/\(wholeDisk)"
            )
        ))
    }

    private static func collectDarwinIdentifiers(_ value: Any?, into identifiers: inout Set<String>) {
        if let identifier = value as? String, let normalized = normalizedDarwinIdentifier(identifier) {
            identifiers.insert(normalized)
        } else if let dictionary = value as? [String: Any] {
            if let identifier = normalizedDarwinIdentifier(dictionary["DeviceIdentifier"] as? String) {
                identifiers.insert(identifier)
            }
            for nested in dictionary.values {
                collectDarwinIdentifiers(nested, into: &identifiers)
            }
        } else if let array = value as? [Any] {
            for nested in array {
                collectDarwinIdentifiers(nested, into: &identifiers)
            }
        }
    }

    private static func normalizedDarwinIdentifier(_ value: String?) -> String? {
        guard var value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        if value.hasPrefix("/dev/") {
            value.removeFirst(5)
        }
        guard value.range(of: #"^disk[0-9]+(?:s[0-9]+)*$"#, options: .regularExpression) != nil else {
            return nil
        }
        return value
    }

    private static func isExplicitlyVirtualDarwinDisk(_ dictionary: [String: Any]) -> Bool {
        if dictionary["Virtual"] as? Bool == true || dictionary["DiskImage"] as? Bool == true {
            return true
        }

        let explicitValues = [
            dictionary["VirtualOrPhysical"] as? String,
            dictionary["DeviceLocation"] as? String,
            dictionary["MediaType"] as? String,
            dictionary["Content"] as? String
        ]
        return explicitValues.compactMap { $0 }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .contains { $0 == "virtual" || $0 == "disk image" || $0 == "diskimage" }
    }

    // MARK: - Windows

    static func windowsResolutionScript(source: String, mountPoint: String) -> String? {
        let driveLetter = windowsDriveLetter(source) ?? windowsDriveLetter(mountPoint)
        let volumeLookup: String
        if let driveLetter {
            volumeLookup = "$volume = @(Get-Volume -DriveLetter '\(driveLetter)' -ErrorAction Stop)"
        } else if isSafeLocator(source), !source.isEmpty {
            let source = powerShellSingleQuoted(source)
            volumeLookup = """
            $vvtermPath = '\(source)'
            $volume = @(Get-Volume -ErrorAction Stop | Where-Object { [string]$_.Path -eq $vvtermPath })
            """
        } else {
            return nil
        }

        return """
        $ErrorActionPreference = 'Stop'
        Write-Output '\(resolutionBeginMarker)'
        try {
            \(volumeLookup)
            $diskNumbers = @(
                $volume |
                    Get-Partition -ErrorAction Stop |
                    Get-Disk -ErrorAction Stop |
                    ForEach-Object { [uint64]$_.Number } |
                    Sort-Object -Unique
            )
            [pscustomobject]@{ DiskNumbers = @($diskNumbers) } | ConvertTo-Json -Depth 3 -Compress
        } catch {
            [pscustomobject]@{ ProbeError = $_.Exception.Message } | ConvertTo-Json -Compress
        }
        Write-Output '\(resolutionEndMarker)'
        """
    }

    static func parseWindowsResolution(
        _ output: String,
        deviceID: StorageDeviceIdentity
    ) -> StorageHealthTargetResolution {
        guard let json = markedSection(in: output),
              let data = json.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .unavailable(.invalidResponse)
        }

        if let error = value["ProbeError"] as? String {
            let normalized = error.lowercased()
            if normalized.contains("access denied") || normalized.contains("permission") {
                return .unavailable(.permissionDenied)
            }
            if normalized.contains("not recognized") || normalized.contains("not found") {
                return .unavailable(.toolMissing)
            }
            return .unavailable(.unmapped)
        }

        let rawNumbers: [Any]
        if let numbers = value["DiskNumbers"] as? [Any] {
            rawNumbers = numbers
        } else if let number = value["DiskNumbers"] {
            rawNumbers = [number]
        } else {
            return .unavailable(.invalidResponse)
        }

        let diskNumbers = Set(rawNumbers.compactMap(uint32))
        guard rawNumbers.count == diskNumbers.count,
              diskNumbers.count == 1,
              let diskNumber = diskNumbers.first else {
            return .unavailable(.unmapped)
        }

        return singleDeviceTopology(StorageHealthProbeTarget(
            deviceID: deviceID,
            kind: .windows(diskNumber: diskNumber)
        ))
    }

    static func resolveWindows(
        client: SSHClient,
        volume: VolumeInfo,
        deviceID: StorageDeviceIdentity
    ) async throws -> StorageHealthTargetResolution {
        guard let script = windowsResolutionScript(
            source: volume.source,
            mountPoint: volume.mountPoint
        ) else {
            return .unavailable(.unmapped)
        }
        guard let command = await windowsCommand(client: client, script: script) else {
            return .unavailable(.toolMissing)
        }

        let output = try await client.execute(command, timeout: timeout)
        try Task.checkCancellation()
        return parseWindowsResolution(output, deviceID: deviceID)
    }

    private static func windowsCommand(client: SSHClient, script: String) async -> String? {
        let environment = await client.remoteEnvironment()
        if environment.shellProfile.family == .powershell {
            return script
        }
        guard let executable = environment.powerShellExecutable else { return nil }
        let command = RemoteTerminalBootstrap.wrapPowerShellCommand(
            script,
            executableName: executable
        )
        return environment.shellProfile.family == .cmd
            ? RemoteTerminalBootstrap.wrapCmdExecCommand(command)
            : command
    }

    private static func windowsDriveLetter(_ value: String) -> Character? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return nil }
        let characters = Array(trimmed)
        guard characters[0].isLetter, characters[1] == ":" else { return nil }
        return Character(String(characters[0]).uppercased())
    }
}
