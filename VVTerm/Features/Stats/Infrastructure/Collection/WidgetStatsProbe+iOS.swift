#if os(iOS)
import Foundation

/// A single short-lived connection. Never take ownership of a terminal's transport.
@MainActor
struct WidgetStatsProbe {
    let keychain: KeychainManager
    let hosts: KnownHostsManager
    let factory: SSHClientFactory
    let connections: SSHConnectionOperationService

    func read(_ server: Server, metrics: Set<WidgetMetric>, deadline: ContinuousClock.Instant) async throws -> ServerStats? {
        guard !Task.isCancelled,
              hosts.entry(for: server.host, port: server.port) != nil,
              try keychain.credentialStorageResolution(for: server)?.bindingMatches == true else { return nil }
        let credentials = try keychain.getCredentials(for: server)
        if server.connectionMode == .cloudflare {
            guard credentials.cloudflareClientID?.isEmpty == false,
                  credentials.cloudflareClientSecret?.isEmpty == false else { return nil }
        }
        switch server.authMethod {
        case .password: guard credentials.password?.isEmpty == false else { return nil }
        case .sshKey: guard credentials.privateKey?.isEmpty == false else { return nil }
        case .sshKeyWithPassphrase:
            guard credentials.privateKey?.isEmpty == false, credentials.passphrase != nil else { return nil }
        }
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .seconds(1) else { return nil }
        let client = factory.makeClient(connectTimeout: .seconds(5))
        do {
            return try await HardOperationDeadline.run(timeout: min(.seconds(9), remaining)) { [connections] in
                try await connections.runWithConnection(
                    using: client, server: server, credentials: credentials, disconnectWhenDone: true
                ) { client in
                    let platform = await client.remotePlatform()
                    try Task.checkCancellation()
                    switch platform {
                    case .linux:
                        let output = try await client.execute(LinuxStatsCollector.widgetCommand, timeout: .seconds(4))
                        let collector = LinuxStatsCollector()
                        guard var stats = collector.widgetSample(output) else { return nil }
                        if metrics.contains(.storage), let volumes = try? await client.execute(
                            LinuxStatsCollector.volumesCommand, timeout: .seconds(3), timeoutScope: .command
                        ) {
                            stats.volumes = collector.parseDfVolumes(volumes)
                        }
                        if metrics.contains(.gpu) {
                            stats.gpuSamples = await collector.collectGPUSamplesIfNeeded(client: client, context: StatsCollectionContext())
                        }
                        return stats
                    case .darwin:
                        return try await DarwinStatsCollector().widgetSample(client, metrics: metrics)
                    case .windows:
                        return try await WindowsStatsCollector().widgetSample(client, metrics: metrics)
                    case .freebsd, .openbsd, .netbsd:
                        let collector = await platform.createCollector()
                        return try await collector.collectStats(client: client, context: StatsCollectionContext())
                    case .unknown: return nil
                    }
                }
            }
        } catch {
            await client.abortConnection()
            await client.disconnect()
            throw error
        }
    }
}

nonisolated extension LinuxStatsCollector {
    // One round trip, two CPU counters. Skip hardware, volumes, GPU and process enumeration.
    static var widgetCommand: String {
        RemoteTerminalBootstrap.wrapPOSIXShellCommand(
            "grep '^cpu ' /proc/stat && sleep 1 && grep '^cpu ' /proc/stat && cat /proc/uptime /proc/meminfo"
        )
    }

    func widgetSample(_ output: String) -> ServerStats? {
        let lines = output.split(separator: "\n", maxSplits: 3)
        guard lines.count == 4, isProcStatValid(String(lines[0])), isProcStatValid(String(lines[1])),
              isProcMeminfoValid(String(lines[3])) else { return nil }
        let first = parseProcStat(String(lines[0]), prevValues: nil)
        let second = parseProcStat(String(lines[1]), prevValues: first.newValues)
        let memory = parseProcMeminfo(String(lines[3]))
        guard memory.total > 0 else { return nil }
        var stats = ServerStats()
        stats.cpuUsage = second.result.total
        stats.memoryUsed = memory.used
        stats.memoryTotal = memory.total
        stats.uptime = lines[2].split(separator: " ").first.flatMap { Double($0) } ?? 0
        return stats
    }
}

nonisolated extension DarwinStatsCollector {
    func widgetSample(_ client: SSHClient, metrics: Set<WidgetMetric>) async throws -> ServerStats? {
        let command = RemoteTerminalBootstrap.wrapPOSIXShellCommand("""
            export LC_ALL=C LANG=C
            sysctl -n kern.boottime; echo '---SEP---'
            sysctl -n hw.memsize; echo '---SEP---'
            vm_stat; echo '---SEP---'
            top -l 2 -s 1 -n 0 | grep 'CPU usage' | tail -1
            """)
        let output = try await client.execute(command, timeout: .seconds(5))
        let parts = output.components(separatedBy: "---SEP---")
        guard parts.count == 4, parts[3].contains("CPU usage"), parts[2].contains("Pages free"),
              let total = UInt64(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        let cpu = parseTopCpu(parts[3])
        let memory = parseVmStat(parts[2], totalMemory: total)
        var stats = ServerStats()
        stats.cpuUsage = cpu.user + cpu.system
        stats.memoryTotal = memory.total
        stats.memoryUsed = memory.used
        stats.uptime = parseBootTime(parts[0])
        if metrics.contains(.storage), let volumes = try? await client.execute(
            Self.dfCommand, timeout: .seconds(3), timeoutScope: .command
        ) {
            stats.volumes = parseDf(volumes)
        }
        return stats
    }
}

nonisolated extension WindowsStatsCollector {
    func widgetSample(_ client: SSHClient, metrics: Set<WidgetMetric>) async throws -> ServerStats? {
        let snapshot = try await collectPeriodicStatsPowerShell(client: client)
        guard let memory = snapshot.memory else { return nil }
        let cpu = try await collectCPUUsagePowerShell(client: client)
        var stats = ServerStats()
        applyCPU(cpu, to: &stats)
        stats.memoryTotal = memory.total
        stats.memoryUsed = memory.used
        stats.uptime = snapshot.uptime ?? 0
        if metrics.contains(.storage), let volumes = try? await executePowerShell(
            using: client, script: Self.volumesScript, timeout: volumesTimeout, probeName: "volumes"
        ) {
            stats.volumes = parseVolumes(volumes)
        }
        if metrics.contains(.gpu) {
            stats.gpuSamples = await collectGPUSamplesIfNeeded(client: client, context: StatsCollectionContext())
        }
        return stats
    }
}
#endif
