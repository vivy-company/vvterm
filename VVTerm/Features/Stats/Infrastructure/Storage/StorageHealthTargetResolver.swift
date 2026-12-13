import Foundation

/// The result of mapping a mounted volume to its physical storage topology.
///
/// Resolution deliberately rejects ambiguous leaf mappings. Arrays are
/// represented explicitly so one member is never mistaken for the whole
/// volume.
nonisolated enum StorageHealthTargetResolution: Hashable, Sendable {
    case topology(StorageHealthResolvedTopology)
    case unavailable(StorageHealthUnavailableReason)
}

/// Resolves transient mount metadata into the platform-specific locator used by
/// `StorageHealthProbe`. Raw locators live only for the duration of the request;
/// they are never persisted or copied into user-visible health attributes.
nonisolated enum StorageHealthTargetResolver {
    static let timeout: Duration = .seconds(6)

    static let resolutionBeginMarker = "__VVTERM_STORAGE_RESOLUTION_BEGIN__"
    static let resolutionEndMarker = "__VVTERM_STORAGE_RESOLUTION_END__"
    static let resolutionToolMissingMarker = "__VVTERM_STORAGE_RESOLUTION_TOOL_MISSING__"
    static let btrfsStatsBeginMarker = "__VVTERM_BTRFS_STATS_BEGIN__"
    static let btrfsStatsEndMarker = "__VVTERM_BTRFS_STATS_END__"

    static func resolve(
        client: SSHClient,
        platform: RemotePlatform,
        volume: VolumeInfo
    ) async throws -> StorageHealthTargetResolution {
        if let unavailableReason = unavailableReason(for: volume) {
            return .unavailable(unavailableReason)
        }

        try Task.checkCancellation()
        let deviceID = StorageDeviceIdentity(
            namespace: platform.rawValue,
            opaqueValue: UUID().uuidString
        )

        switch platform {
        case .linux:
            return try await resolveLinux(client: client, volume: volume, deviceID: deviceID)
        case .darwin:
            return try await resolveDarwin(client: client, volume: volume, deviceID: deviceID)
        case .windows:
            return try await resolveWindows(client: client, volume: volume, deviceID: deviceID)
        case .freebsd, .openbsd, .netbsd:
            return try await resolveBSD(
                client: client,
                platform: platform,
                volume: volume,
                deviceID: deviceID
            )
        case .unknown:
            return .unavailable(.unsupported)
        }
    }

    static func unavailableReason(for volume: VolumeInfo) -> StorageHealthUnavailableReason? {
        switch volume.kind {
        case .network:
            return .networkVolume
        case .container, .virtual:
            return .virtualDevice
        case .physical, .unknown:
            return nil
        }
    }

    // MARK: - Linux

    static func linuxResolutionCommand(source: String, mountPoint: String) -> String? {
        guard isSafeLocator(source), isSafeLocator(mountPoint) else { return nil }

        let source = RemoteTerminalBootstrap.shellQuoted(source)
        let mountPoint = RemoteTerminalBootstrap.shellQuoted(mountPoint)
        let script = """
        export LC_ALL=C LANG=C
        vvterm_source=\(source)
        if command -v findmnt >/dev/null 2>&1; then
            vvterm_candidate=$(findmnt -n -o SOURCE -T \(mountPoint) 2>/dev/null | sed -n '1p')
            case "$vvterm_candidate" in
                /dev/*) vvterm_source=${vvterm_candidate%%\\[*} ;;
            esac
        fi
        if command -v lsblk >/dev/null 2>&1; then
            printf '%s\n' '\(resolutionBeginMarker)'
            lsblk -s -J -p -o PATH,TYPE -- "$vvterm_source" 2>/dev/null || true
            printf '%s\n' '\(resolutionEndMarker)'
        else
            printf '%s\n' '\(resolutionToolMissingMarker)'
        fi
        """
        return RemoteTerminalBootstrap.wrapPOSIXShellCommand(script)
    }

    static func parseLinuxResolution(
        _ output: String,
        fallbackSource: String,
        deviceID: StorageDeviceIdentity
    ) -> StorageHealthTargetResolution {
        if output.contains(resolutionToolMissingMarker) {
            if let devicePath = recognizedLinuxWholeDevice(fallbackSource) {
                return linuxTarget(devicePath: devicePath, deviceID: deviceID)
            }
            return .unavailable(.toolMissing)
        }

        guard let json = markedSection(in: output),
              let data = json.data(using: .utf8),
              let response = try? JSONDecoder().decode(LinuxBlockDevices.self, from: data) else {
            return .unavailable(.invalidResponse)
        }

        var diskPaths: Set<String> = []
        var containsCompositeDevice = false
        for node in response.blockdevices {
            collectLinuxResolution(
                node,
                diskPaths: &diskPaths,
                containsCompositeDevice: &containsCompositeDevice
            )
        }

        guard !containsCompositeDevice,
              diskPaths.count == 1,
              let devicePath = diskPaths.first else {
            return .unavailable(.unmapped)
        }
        return linuxTarget(devicePath: devicePath, deviceID: deviceID)
    }

    private static func resolveLinux(
        client: SSHClient,
        volume: VolumeInfo,
        deviceID: StorageDeviceIdentity
    ) async throws -> StorageHealthTargetResolution {
        switch volume.fileSystem.lowercased() {
        case "btrfs":
            return try await resolveLinuxArray(
                client: client,
                command: btrfsDiscoveryCommand(mountPoint: volume.mountPoint),
                parser: { output in
                    guard let filesystem = markedSection(in: output) else { return nil }
                    let stats = section(
                        btrfsStatsBeginMarker,
                        btrfsStatsEndMarker,
                        in: output
                    ) ?? ""
                    return LinuxStorageTopologyParser.parseBTRFS(
                        filesystem: filesystem,
                        deviceStats: stats
                    )
                }
            )
        case "zfs":
            return try await resolveLinuxArray(
                client: client,
                command: zfsDiscoveryCommand(
                    source: volume.source,
                    mountPoint: volume.mountPoint
                ),
                parser: LinuxStorageTopologyParser.parseZFSStatus
            )
        default:
            break
        }

        guard let command = linuxResolutionCommand(
            source: volume.source,
            mountPoint: volume.mountPoint
        ) else {
            return .unavailable(.unmapped)
        }

        let output = try await client.execute(command, timeout: timeout)
        try Task.checkCancellation()
        return parseLinuxResolution(output, fallbackSource: volume.source, deviceID: deviceID)
    }

    static func btrfsDiscoveryCommand(mountPoint: String) -> String? {
        guard isSafeLocator(mountPoint) else { return nil }
        let mountPoint = RemoteTerminalBootstrap.shellQuoted(mountPoint)
        let script = """
        export LC_ALL=C LANG=C
        if command -v btrfs >/dev/null 2>&1; then
            printf '%s\n' '\(resolutionBeginMarker)'
            btrfs filesystem show --raw -- \(mountPoint) 2>&1 || true
            printf '%s\n' '\(resolutionEndMarker)'
            printf '%s\n' '\(btrfsStatsBeginMarker)'
            btrfs device stats -- \(mountPoint) 2>&1 || true
            printf '%s\n' '\(btrfsStatsEndMarker)'
        else
            printf '%s\n' '\(resolutionToolMissingMarker)'
        fi
        """
        return RemoteTerminalBootstrap.wrapPOSIXShellCommand(script)
    }

    static func zfsDiscoveryCommand(source: String, mountPoint: String) -> String? {
        guard isSafeLocator(source), isSafeLocator(mountPoint) else { return nil }
        let source = RemoteTerminalBootstrap.shellQuoted(source)
        let mountPoint = RemoteTerminalBootstrap.shellQuoted(mountPoint)
        let script = """
        export LC_ALL=C LANG=C
        vvterm_dataset=\(source)
        if command -v findmnt >/dev/null 2>&1; then
            vvterm_candidate=$(findmnt -n -o SOURCE -T \(mountPoint) 2>/dev/null | sed -n '1p')
            case "$vvterm_candidate" in
                '') ;;
                *) vvterm_dataset=$vvterm_candidate ;;
            esac
        fi
        vvterm_pool=${vvterm_dataset%%/*}
        if command -v zpool >/dev/null 2>&1; then
            printf '%s\n' '\(resolutionBeginMarker)'
            zpool status -P "$vvterm_pool" 2>&1 || true
            printf '%s\n' '\(resolutionEndMarker)'
        else
            printf '%s\n' '\(resolutionToolMissingMarker)'
        fi
        """
        return RemoteTerminalBootstrap.wrapPOSIXShellCommand(script)
    }

    static func linuxDeviceResolutionCommand(devicePath: String) -> String? {
        guard isDevicePath(devicePath) else { return nil }
        let device = RemoteTerminalBootstrap.shellQuoted(devicePath)
        let script = """
        export LC_ALL=C LANG=C
        if command -v lsblk >/dev/null 2>&1; then
            printf '%s\n' '\(resolutionBeginMarker)'
            lsblk -s -J -p -o PATH,TYPE -- \(device) 2>/dev/null || true
            printf '%s\n' '\(resolutionEndMarker)'
        else
            printf '%s\n' '\(resolutionToolMissingMarker)'
        fi
        """
        return RemoteTerminalBootstrap.wrapPOSIXShellCommand(script)
    }

    private static func resolveLinuxArray(
        client: SSHClient,
        command: String?,
        parser: (String) -> LinuxStorageTopologyDiscovery?
    ) async throws -> StorageHealthTargetResolution {
        guard let command else { return .unavailable(.unmapped) }
        let output = try await client.execute(command, timeout: timeout)
        try Task.checkCancellation()
        if output.contains(resolutionToolMissingMarker) {
            return .unavailable(.toolMissing)
        }
        guard let discovery = parser(output) else {
            let normalized = output.lowercased()
            if normalized.contains("permission denied") || normalized.contains("operation not permitted") {
                return .unavailable(.permissionDenied)
            }
            return .unavailable(.invalidResponse)
        }

        var resolvedByKind: [StorageHealthProbeTarget.Kind: (
            ordinal: Int,
            role: StorageHealthMemberRole,
            id: StorageDeviceIdentity,
            findings: [StorageHealthFinding]
        )] = [:]
        var unresolved: [(ordinal: Int, member: StorageHealthResolvedMember)] = []

        for (candidateOrdinal, candidate) in discovery.members
            .prefix(LinuxStorageTopologyParser.maximumMemberCount)
            .enumerated() {
            try Task.checkCancellation()
            let memberID = StorageDeviceIdentity(namespace: "linux", opaqueValue: UUID().uuidString)
            guard let path = candidate.path else {
                unresolved.append((candidateOrdinal, .unresolved(
                    id: memberID,
                    role: candidate.role,
                    reason: .unmapped
                )))
                continue
            }
            guard let mappingCommand = linuxDeviceResolutionCommand(devicePath: path) else {
                unresolved.append((candidateOrdinal, .unresolved(
                    id: memberID,
                    role: candidate.role,
                    reason: .unmapped
                )))
                continue
            }
            let mappingOutput = try await client.execute(mappingCommand, timeout: timeout)
            try Task.checkCancellation()
            let mapping = parseLinuxResolution(
                mappingOutput,
                fallbackSource: path,
                deviceID: memberID
            )
            guard case .topology(let topology) = mapping,
                  case .target(_, let target, _) = topology.members.first else {
                let reason: StorageHealthUnavailableReason
                if case .unavailable(let mappedReason) = mapping { reason = mappedReason } else { reason = .unmapped }
                unresolved.append((candidateOrdinal, .unresolved(
                    id: memberID,
                    role: candidate.role,
                    reason: reason
                )))
                continue
            }
            if var existing = resolvedByKind[target.kind] {
                existing.findings.append(contentsOf: candidate.findings)
                if existing.role != .data, candidate.role == .data { existing.role = .data }
                resolvedByKind[target.kind] = existing
            } else {
                resolvedByKind[target.kind] = (
                    candidateOrdinal,
                    candidate.role,
                    memberID,
                    candidate.findings
                )
            }
        }

        let resolved = resolvedByKind.map { kind, value in
            (ordinal: value.ordinal, member: StorageHealthResolvedMember.target(
                role: value.role,
                StorageHealthProbeTarget(deviceID: value.id, kind: kind),
                findings: value.findings
            ))
        }
        let members = (resolved + unresolved)
            .sorted { $0.ordinal < $1.ordinal }
            .map(\.member)
        guard !members.isEmpty else { return .unavailable(.unmapped) }
        return .topology(StorageHealthResolvedTopology(
            kind: discovery.kind,
            name: discovery.name,
            findings: discovery.findings,
            members: members
        ))
    }

    private static func linuxTarget(
        devicePath: String,
        deviceID: StorageDeviceIdentity
    ) -> StorageHealthTargetResolution {
        guard isDevicePath(devicePath) else { return .unavailable(.unmapped) }
        let name = URL(fileURLWithPath: devicePath).lastPathComponent.lowercased()
        return singleDeviceTopology(StorageHealthProbeTarget(
            deviceID: deviceID,
            kind: .linux(devicePath: devicePath, isEMMC: name.hasPrefix("mmcblk"))
        ))
    }

    private static func collectLinuxResolution(
        _ node: LinuxBlockDevice,
        diskPaths: inout Set<String>,
        containsCompositeDevice: inout Bool
    ) {
        let type = node.type?.lowercased() ?? ""
        if type == "disk", let path = node.path, isDevicePath(path) {
            diskPaths.insert(path)
        } else if type == "md" || type == "mpath" || type == "multipath" || type.hasPrefix("raid") {
            containsCompositeDevice = true
        }
        for child in node.children ?? [] {
            collectLinuxResolution(
                child,
                diskPaths: &diskPaths,
                containsCompositeDevice: &containsCompositeDevice
            )
        }
    }

    private static func recognizedLinuxWholeDevice(_ source: String) -> String? {
        guard isDevicePath(source) else { return nil }
        let name = URL(fileURLWithPath: source).lastPathComponent.lowercased()
        let patterns = [
            #"^(sd|vd|xvd|hd)[a-z]+$"#,
            #"^nvme[0-9]+n[0-9]+$"#,
            #"^mmcblk[0-9]+$"#
        ]
        guard patterns.contains(where: { name.range(of: $0, options: .regularExpression) != nil }) else {
            return nil
        }
        return source
    }
}
