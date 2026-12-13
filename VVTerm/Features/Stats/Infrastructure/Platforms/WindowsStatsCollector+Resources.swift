import Foundation

nonisolated extension WindowsStatsCollector {
    func collectProcesses(client: SSHClient, context: StatsCollectionContext) async throws -> [ProcessInfo] {
        if let processOutput = try? await executePowerShell(
            using: client,
            script: powerShellProcessScript(limit: nil),
            timeout: topProcessesTimeout,
            probeName: "top_processes_full"
        ) {
            return parseProcesses(processOutput)
        }

        let memory = (try? await collectMemoryCMD(client: client)) ?? (total: 0, used: 0, free: 0)
        let processOutput = try await executeCMD(
            "wmic path Win32_PerfFormattedData_PerfProc_Process get IDProcess,Name,PercentProcessorTime,WorkingSet /format:csv",
            using: client,
            timeout: topProcessesTimeout
        )
        let logicalProcessors = (try? await getSystemInfo(client: client))?.cpuCores ?? 1
        return parseWMICProcesses(
            processOutput,
            memoryTotal: memory.total,
            logicalProcessorCount: max(logicalProcessors, 1)
        )
    }

    func applyCPU(_ cpuPercent: Double, to stats: inout ServerStats) {
        let clamped = min(max(cpuPercent, 0), 100)
        stats.cpuUsage = clamped
        stats.cpuUser = clamped * 0.7
        stats.cpuSystem = clamped * 0.3
        stats.cpuIdle = 100 - clamped
        stats.cpuIowait = 0
        stats.cpuSteal = 0
    }

    func applyCPU(_ cpuUsage: WindowsCPUUsage, to stats: inout ServerStats) {
        let usage = min(max(cpuUsage.usagePercent, 0), 100)
        let user = min(max(cpuUsage.userPercent, 0), 100)
        let system = min(max(cpuUsage.systemPercent, 0), 100)

        stats.cpuUsage = usage
        if user > 0 || system > 0 {
            stats.cpuUser = user
            stats.cpuSystem = system
        } else {
            stats.cpuUser = usage * 0.7
            stats.cpuSystem = usage * 0.3
        }
        stats.cpuIdle = max(100 - usage, 0)
        stats.cpuIowait = 0
        stats.cpuSteal = 0
        stats.cpuCoreSamples = cpuUsage.coreSamples
        if !cpuUsage.coreSamples.isEmpty {
            stats.cpuCores = cpuUsage.coreSamples.count
        }
    }

    func collectPeriodicStatsPowerShell(client: SSHClient) async throws -> WindowsPeriodicStatsSnapshot {
        let output = try await executePowerShell(
            using: client,
            script: periodicStatsPowerShellScript(),
            timeout: memoryTimeout,
            probeName: "periodic_stats"
        )
        return parsePeriodicStats(output)
    }

    func collectCPUUsagePowerShell(client: SSHClient) async throws -> WindowsCPUUsage {
        let output = try await executePowerShell(
            using: client,
            script: """
            $counters = @(
              '\\Processor(*)\\% Processor Time',
              '\\Processor(*)\\% User Time',
              '\\Processor(*)\\% Privileged Time'
            );
            $sample = Get-Counter -Counter $counters -SampleInterval 1 -MaxSamples 1 -ErrorAction Stop;
            $rows = @{};
            $total = @{ Usage = 0.0; User = 0.0; System = 0.0 };
            foreach ($counterSample in $sample.CounterSamples) {
              $instance = [string]$counterSample.InstanceName;
              if ([string]::IsNullOrWhiteSpace($instance)) { continue };
              $path = ([string]$counterSample.Path).ToLowerInvariant();
              $metric = '';
              if ($path.Contains('% processor time')) { $metric = 'Usage' }
              elseif ($path.Contains('% user time')) { $metric = 'User' }
              elseif ($path.Contains('% privileged time')) { $metric = 'System' }
              else { continue };
              $value = [math]::Round([double]$counterSample.CookedValue, 1);
              if ($instance -eq '_total') {
                $total[$metric] = $value;
                continue;
              }
              if ($instance -notmatch '^\\d+$') { continue };
              if (-not $rows.ContainsKey($instance)) {
                $rows[$instance] = @{ Usage = 0.0; User = 0.0; System = 0.0 };
              }
              $rows[$instance][$metric] = $value;
            }
            Write-Output ('TOTAL|{0}|{1}|{2}' -f $total['Usage'], $total['User'], $total['System']);
            $rows.Keys | Sort-Object {[int]$_} | ForEach-Object {
              $row = $rows[$_];
              Write-Output ('CORE|{0}|{1}|{2}|{3}' -f $_, $row['Usage'], $row['User'], $row['System']);
            }
            """,
            timeout: cpuTimeout,
            probeName: "cpu_usage_per_core"
        )
        return parseWindowsCPUUsage(output)
    }

    func collectNetworkStats(client: SSHClient) async throws -> (rx: UInt64, tx: UInt64) {
        let output = try await executePowerShell(
            using: client,
            script: """
            $stats = Get-NetAdapterStatistics -ErrorAction SilentlyContinue | Where-Object {$_.Name -notlike '*Loopback*'};
            $rx = ($stats | Measure-Object -Property ReceivedBytes -Sum).Sum;
            $tx = ($stats | Measure-Object -Property SentBytes -Sum).Sum;
            Write-Output $rx;
            Write-Output '---SEP---';
            Write-Output $tx
            """,
            timeout: networkTimeout,
            probeName: "network"
        )
        let sections = output.components(separatedBy: "---SEP---")
        let rx = sections.indices.contains(0) ? UInt64(sections[0].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 : 0
        let tx = sections.indices.contains(1) ? UInt64(sections[1].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 : 0
        return (rx, tx)
    }

    func collectCPUUsageCMD(client: SSHClient) async throws -> Double {
        if let output = try? await executeCMD(
            "typeperf \"\\\\Processor(_Total)\\\\% Processor Time\" -sc 1",
            using: client,
            timeout: cpuTimeout
        ), let value = parseTypeperfValue(output) {
            return value
        }

        let output = try await executeCMD(
            "wmic cpu get loadpercentage /value",
            using: client,
            timeout: cpuTimeout
        )
        let values = parseWMICKeyValueOutput(output)["LoadPercentage"]?
            .compactMap { Double($0) } ?? []
        return values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }

    func collectMemoryCMD(client: SSHClient) async throws -> (total: UInt64, used: UInt64, free: UInt64) {
        let output = try await executeCMD(
            "wmic OS get FreePhysicalMemory,TotalVisibleMemorySize /value",
            using: client,
            timeout: memoryTimeout
        )
        let values = parseWMICKeyValueOutput(output)
        let freeKB = UInt64(values["FreePhysicalMemory"]?.first ?? "") ?? 0
        let totalKB = UInt64(values["TotalVisibleMemorySize"]?.first ?? "") ?? 0
        let free = freeKB * 1024
        let total = totalKB * 1024
        return (total, total >= free ? total - free : 0, free)
    }

    func collectUptimeCMD(client: SSHClient) async throws -> TimeInterval {
        let output = try await executeCMD(
            "wmic os get lastbootuptime /value",
            using: client,
            timeout: uptimeTimeout
        )
        let lastBoot = parseWMICKeyValueOutput(output)["LastBootUpTime"]?.first ?? ""
        guard let bootDate = parseWMIDate(lastBoot) else { return 0 }
        return max(Date().timeIntervalSince(bootDate), 0)
    }

    func collectNetworkStatsCMD(client: SSHClient) async throws -> (rx: UInt64, tx: UInt64) {
        let output = try await executeCMD(
            "netstat -e",
            using: client,
            timeout: networkTimeout
        )
        return parseNetstatInterfaceStats(output)
    }

    func collectGPUSamplesIfNeeded(client: SSHClient, context: StatsCollectionContext) async -> [GPUSample] {
        guard context.shouldCollectGPU() else {
            return context.getGPUSamples()
        }

        let now = Date()

        if let output = try? await executePowerShell(
            using: client,
            script: nvidiaSMIQueryScript(fields: "index,name,uuid,utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw,driver_version"),
            timeout: gpuTimeout,
            probeName: "gpu_nvidia_samples"
        ) {
            let samples = parseWindowsNvidiaSamples(output, timestamp: now)
            if !samples.isEmpty {
                context.updateGPUSamples(samples, timestamp: now)
                return samples
            }
        }

        if let output = try? await executePowerShell(
            using: client,
            script: windowsGPUCounterScript(),
            timeout: gpuTimeout,
            probeName: "gpu_perf_samples"
        ) {
            let samples = parseWindowsGPUCounterSamples(output, timestamp: now)
            if !samples.isEmpty {
                context.updateGPUSamples(samples, timestamp: now)
                return samples
            }
        }

        context.markGPUCollected(at: now)
        return context.getGPUSamples()
    }

    func executePowerShell(
        using client: SSHClient,
        script: String,
        timeout: Duration,
        probeName: String
    ) async throws -> String {
        let command = try await powerShellCommand(using: client, script: script)
        return try await execute(command: command, using: client, timeout: timeout)
    }

    func executeCMD(
        _ command: String,
        using client: SSHClient,
        timeout: Duration
    ) async throws -> String {
        try await execute(command: "cmd.exe /d /c \(command)", using: client, timeout: timeout)
    }

    private func execute(
        command: String,
        using client: SSHClient,
        timeout: Duration
    ) async throws -> String {
        try await client.execute(command, timeout: timeout)
    }

    func volumeMetadata(
        client: SSHClient,
        context: StatsCollectionContext
    ) async -> [String: VolumeCollectionMetadata] {
        if context.beginVolumeMetadataRefresh(for: .windows),
           let output = try? await executePowerShell(
               using: client,
               script: """
               Get-Volume | Where-Object {$_.DriveLetter} | ForEach-Object {
                 Write-Output ('{0}|{1}|{2}' -f ([string]$_.DriveLetter), ([string]$_.FileSystem), ([string]$_.UniqueId))
               }
               """,
               timeout: volumesTimeout,
               probeName: "volume_metadata"
           ) {
            context.updateVolumeMetadata(parseWindowsVolumeMetadata(output), for: .windows)
        }
        return context.volumeMetadata(for: .windows)
    }
}
