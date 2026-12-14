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
                        let command = LinuxStatsCollector.widgetCommand(network: metrics.contains(.network))
                        let output = try await client.execute(command, timeout: .seconds(4))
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
                        var stats = try await collector.collectStats(client: client, context: StatsCollectionContext())
                        if metrics.contains(.network) {
                            let command = RemoteTerminalBootstrap.wrapPOSIXShellCommand(
                                "netstat -ibn | head -20; echo '---NET---'; sleep 1; netstat -ibn | head -20"
                            )
                            let output = try? await client.execute(command, timeout: .seconds(3), timeoutScope: .command)
                            let parts = output?.components(separatedBy: "---NET---") ?? []
                            stats.networkRxTotal = 0
                            stats.networkTxTotal = 0
                            if parts.count == 2 {
                                let parse = switch platform {
                                case .openbsd: OpenBSDStatsCollector().parseNetstat
                                case .netbsd: NetBSDStatsCollector().parseNetstat
                                default: FreeBSDStatsCollector().parseNetstat
                                }
                                stats.applyWidgetNetwork(from: parse(parts[0]), to: parse(parts[1]))
                            }
                        }
                        return stats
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

nonisolated extension ServerStats {
    mutating func applyWidgetNetwork(
        from first: (rx: UInt64, tx: UInt64), to last: (rx: UInt64, tx: UInt64), seconds: Double = 1
    ) {
        guard seconds.isFinite, seconds > 0, first.rx > 0 || first.tx > 0,
              last.rx >= first.rx, last.tx >= first.tx,
              let download = UInt64(exactly: (Double(last.rx - first.rx) / seconds).rounded(.down)),
              let upload = UInt64(exactly: (Double(last.tx - first.tx) / seconds).rounded(.down)) else { return }
        networkRxTotal = last.rx
        networkTxTotal = last.tx
        networkRxSpeed = download
        networkTxSpeed = upload
    }
}

nonisolated extension LinuxStatsCollector {
    // Both counters use the same one-second interval and SSH command.
    static func widgetCommand(network: Bool) -> String {
        let command = "grep '^cpu ' /proc/stat && sleep 1 && grep '^cpu ' /proc/stat && cat /proc/uptime /proc/meminfo"
        return RemoteTerminalBootstrap.wrapPOSIXShellCommand(network
            ? "cat /proc/net/dev; echo '---NET---'; \(command); echo '---NET---'; cat /proc/net/dev"
            : command)
    }

    func widgetSample(_ output: String) -> ServerStats? {
        let parts = output.components(separatedBy: "---NET---")
        let body = parts.count == 3 ? parts[1] : output
        let lines = body.split(separator: "\n", maxSplits: 3)
        guard lines.count == 4, isProcStatValid(String(lines[0])), isProcStatValid(String(lines[1])),
              isProcMeminfoValid(String(lines[3])) else { return nil }
        let first = parseProcStat(String(lines[0]), prevValues: nil)
        let second = parseProcStat(String(lines[1]), prevValues: first.newValues)
        let memory = parseProcMeminfo(String(lines[3]))
        guard memory.total > 0 else { return nil }
        var stats = ServerStats()
        if parts.count == 3 {
            stats.applyWidgetNetwork(from: parseProcNetDev(parts[0]), to: parseProcNetDev(parts[2]))
        }
        stats.cpuUsage = second.result.total
        stats.memoryUsed = memory.used
        stats.memoryTotal = memory.total
        stats.uptime = lines[2].split(separator: " ").first.flatMap { Double($0) } ?? 0
        return stats
    }
}

nonisolated extension DarwinStatsCollector {
    func widgetSample(_ client: SSHClient, metrics: Set<WidgetMetric>) async throws -> ServerStats? {
        let network = metrics.contains(.network)
        let command = RemoteTerminalBootstrap.wrapPOSIXShellCommand("""
            export LC_ALL=C LANG=C
            sysctl -n kern.boottime; echo '---SEP---'
            sysctl -n hw.memsize; echo '---SEP---'
            vm_stat; echo '---SEP---'
            \(network ? "netstat -ibn; echo '---SEP---'" : "")
            top -l 2 -s 1 -n 0 | grep 'CPU usage' | tail -1
            \(network ? "echo '---SEP---'; netstat -ibn" : "")
            """)
        let output = try await client.execute(command, timeout: .seconds(5))
        let parts = output.components(separatedBy: "---SEP---")
        let cpuIndex = network ? 4 : 3
        guard parts.count == (network ? 6 : 4), parts[cpuIndex].contains("CPU usage"), parts[2].contains("Pages free"),
              let total = UInt64(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        let cpu = parseTopCpu(parts[cpuIndex])
        let memory = parseVmStat(parts[2], totalMemory: total)
        var stats = ServerStats()
        if network {
            stats.applyWidgetNetwork(from: parseNetstat(parts[3]), to: parseNetstat(parts[5]))
        }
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
        let start = Date()
        let cpu = try await collectCPUUsagePowerShell(client: client)
        var stats = ServerStats()
        applyCPU(cpu, to: &stats)
        stats.memoryTotal = memory.total
        stats.memoryUsed = memory.used
        stats.uptime = snapshot.uptime ?? 0
        if metrics.contains(.network), let first = snapshot.network,
           let last = try? await collectNetworkStats(client: client) {
            stats.applyWidgetNetwork(from: first, to: last, seconds: Date().timeIntervalSince(start))
        }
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
