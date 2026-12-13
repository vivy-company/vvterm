import SwiftUI

private enum StorageHealthLoadState {
    case loading
    case loaded(StorageHealthResult)
    case failed
}

struct StorageHealthDetailsSheet: View {
    let volume: VolumeInfo
    let loadHealth: ((VolumeInfo) async throws -> StorageHealthResult)?

    @State private var loadState: StorageHealthLoadState = .loading
    @State private var reloadTrigger = false

    var body: some View {
        StorageHealthDetailsPlatformShell {
            healthList
        }
        .task(id: reloadTrigger) {
            await reload()
        }
        .adaptiveSoftScrollEdges()
        .accessibilityIdentifier("vvterm.stats.storage.health")
    }

    private var healthList: some View {
        List {
            Section(String(localized: "Volume")) {
                InfoRow(title: String(localized: "Mount Point"), value: volume.mountPoint)
                if !volume.fileSystem.isEmpty {
                    InfoRow(title: String(localized: "File System"), value: volume.fileSystem)
                }
                InfoRow(
                    title: String(localized: "Capacity"),
                    value: formatUsedCapacity(volume.used, total: volume.total)
                )
            }

            switch loadState {
            case .loading:
                Section(String(localized: "Health")) {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text(String(localized: "Checking storage health"))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityIdentifier("vvterm.stats.storage.health.loading")
                }

            case .loaded(.unavailable(let reason)):
                unavailableSection(reason)

            case .loaded(.report(let report)):
                volumeReportSections(report)

            case .failed:
                Section(String(localized: "Health")) {
                    StorageHealthUnavailableRow(
                        systemImage: "exclamationmark.arrow.triangle.2.circlepath",
                        title: String(localized: "Could Not Check Health"),
                        message: String(localized: "The connection was interrupted while checking this drive.")
                    )
                    retryButton
                }
            }
        }
    }

    @ViewBuilder
    private func unavailableSection(_ reason: StorageHealthUnavailableReason) -> some View {
        Section(String(localized: "Health")) {
            StorageHealthUnavailableRow(
                systemImage: reason.systemImage,
                title: reason.title,
                message: reason.message
            )
            retryButton
        }
        .accessibilityIdentifier("vvterm.stats.storage.health.unavailable")
    }

    @ViewBuilder
    private func volumeReportSections(_ volumeReport: StorageHealthVolumeReport) -> some View {
        let findings = displayedFindings(for: volumeReport)
        Section(String(localized: "Health")) {
            StorageHealthStatusRow(state: volumeReport.state, findings: findings)

            if let firstFinding = findings.first(where: { $0.severity != .information }) ?? findings.first {
                Text(firstFinding.title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("vvterm.stats.storage.health.reasonSummary")
            }

            if volumeReport.topology != .physicalDevice {
                InfoRow(title: String(localized: "Storage Type"), value: volumeReport.topology.title)
            }
            if let name = volumeReport.name, !name.isEmpty {
                InfoRow(title: String(localized: "Pool or File System"), value: name)
            }
            if volumeReport.coverage == .partial {
                Label(String(localized: "Some storage members could not be checked."), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("vvterm.stats.storage.health.partialCoverage")
            }
        }
        .accessibilityIdentifier("vvterm.stats.storage.health.report")

        if volumeReport.members.count == 1, let member = volumeReport.members.first {
            singleMemberSections(member)
        } else if !volumeReport.members.isEmpty {
            Section(String(localized: "Storage Members")) {
                ForEach(volumeReport.members) { member in
                    NavigationLink {
                        StorageHealthMemberDetailView(member: member)
                    } label: {
                        StorageHealthMemberRow(member: member)
                    }
                    .accessibilityIdentifier("vvterm.stats.storage.health.member.\(member.ordinal)")
                }
            }
        }

        Section {
            retryButton
        }
    }

    private func displayedFindings(for volumeReport: StorageHealthVolumeReport) -> [StorageHealthFinding] {
        var seenIDs: Set<String> = []
        let findings = volumeReport.findings + volumeReport.members.flatMap { member in
            let deviceFindings: [StorageHealthFinding]
            if case .report(let report) = member.result {
                deviceFindings = report.findings
            } else {
                deviceFindings = []
            }
            return member.findings + deviceFindings
        }
        return findings.filter { seenIDs.insert($0.id).inserted }
    }

    @ViewBuilder
    private func singleMemberSections(_ member: StorageHealthMemberReport) -> some View {
        switch member.result {
        case .unavailable(let reason):
            Section(String(localized: "Drive")) {
                StorageHealthUnavailableRow(
                    systemImage: reason.systemImage,
                    title: reason.title,
                    message: reason.message
                )
            }
        case .report(let report):
            StorageDeviceHealthSections(report: report, includesStatus: false)
        }
    }

    private var retryButton: some View {
        Button {
            reloadTrigger.toggle()
        } label: {
            Label(String(localized: "Check Again"), systemImage: "arrow.clockwise")
        }
        .accessibilityIdentifier("vvterm.stats.storage.health.retry")
    }

    private func reload() async {
        loadState = .loading
        guard let loadHealth else {
            loadState = .loaded(.unavailable(.unsupported))
            return
        }

        do {
            loadState = .loaded(try await loadHealth(volume))
        } catch is CancellationError {
            return
        } catch {
            loadState = .failed
        }
    }

}

struct StorageDeviceHealthSections: View {
    let report: StorageHealthReport
    let includesStatus: Bool

    var body: some View {
        if includesStatus {
            Section(String(localized: "Health")) {
                StorageHealthStatusRow(state: report.state, findings: report.findings)
            }
        }

        Section(String(localized: "Drive")) {
            if let value = report.metrics.temperatureCelsius {
                InfoRow(title: String(localized: "Temperature"), value: temperatureLabel(value))
            }
            if let value = report.metrics.maximumTemperatureCelsius {
                InfoRow(title: String(localized: "Maximum Temperature"), value: temperatureLabel(value))
            }
            if let value = report.metrics.percentageUsed {
                InfoRow(title: String(localized: "Endurance Used"), value: percentLabel(value))
            }
            if let value = report.metrics.availableSparePercent {
                InfoRow(title: String(localized: "Available Spare"), value: percentLabel(value))
            }
            if let value = report.metrics.availableSpareThresholdPercent {
                InfoRow(title: String(localized: "Spare Threshold"), value: percentLabel(value))
            }
            InfoRow(title: String(localized: "Method"), value: sourceLabel)
        }

        if hasUsageMetrics {
            Section(String(localized: "Drive History")) {
                counter(String(localized: "Power-On Hours"), report.metrics.powerOnHours)
                counter(String(localized: "Power Cycles"), report.metrics.powerCycleCount)
                counter(String(localized: "Unsafe Shutdowns"), report.metrics.unsafeShutdownCount)
                counter(String(localized: "Media Errors"), report.metrics.mediaErrorCount)
                counter(String(localized: "Error Log Entries"), report.metrics.errorLogEntryCount)
                counter(String(localized: "Corrected Read Errors"), report.metrics.readErrorsCorrected)
                counter(String(localized: "Uncorrected Read Errors"), report.metrics.readErrorsUncorrected)
                counter(String(localized: "Corrected Write Errors"), report.metrics.writeErrorsCorrected)
                counter(String(localized: "Uncorrected Write Errors"), report.metrics.writeErrorsUncorrected)
                counter(String(localized: "Start/Stop Cycles"), report.metrics.startStopCycleCount)
                counter(String(localized: "Load/Unload Cycles"), report.metrics.loadUnloadCycleCount)
            }
        }

        if let emmc = report.metrics.emmc {
            Section {
                InfoRow(title: String(localized: "Pre-EOL Status"), value: emmc.preEOL.title)
                if let value = emmc.lifetimeTypeA {
                    InfoRow(title: String(localized: "Lifetime Estimate A"), value: value.title)
                }
                if let value = emmc.lifetimeTypeB {
                    InfoRow(title: String(localized: "Lifetime Estimate B"), value: value.title)
                }
            } header: {
                Text(String(localized: "eMMC Lifetime"))
            } footer: {
                Text(String(localized: "Lifetime values are coarse JEDEC usage estimates, not exact remaining-life percentages."))
            }
        }

        if !report.attributes.isEmpty {
            Section {
                DisclosureGroup(String(localized: "Advanced Diagnostics")) {
                    ForEach(report.attributes, id: \.key) { attribute in
                        InfoRow(title: attribute.localizedLabel, value: attribute.formattedValue)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func counter(_ title: String, _ value: UInt64?) -> some View {
        if let value { InfoRow(title: title, value: value.formatted()) }
    }

    private var hasUsageMetrics: Bool {
        let metrics = report.metrics
        return metrics.powerOnHours != nil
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
    }

    private var sourceLabel: String {
        report.sources.sorted { $0.rawValue < $1.rawValue }.map(\.title).joined(separator: " + ")
    }

    private func temperatureLabel(_ value: Double) -> String { String(format: "%.0f °C", value) }
    private func percentLabel(_ value: Double) -> String { String(format: "%.0f%%", value) }
}

struct StorageHealthStatusRow: View {
    let state: StorageHealthState
    let findings: [StorageHealthFinding]

    var body: some View {
        if findings.isEmpty {
            statusLabel
                .accessibilityIdentifier("vvterm.stats.storage.health.status")
        } else {
            NavigationLink {
                StorageHealthFindingsView(findings: findings)
            } label: {
                statusLabel
            }
            .accessibilityIdentifier("vvterm.stats.storage.health.status")
        }
    }

    private var statusLabel: some View {
        Label {
            Text(state.title)
                .font(.headline)
        } icon: {
            Image(systemName: state.systemImage)
                .foregroundStyle(state.tint)
        }
    }
}

private struct StorageHealthFindingsView: View {
    let findings: [StorageHealthFinding]

    var body: some View {
        List(findings) { finding in
            VStack(alignment: .leading, spacing: 4) {
                Label(finding.title, systemImage: finding.systemImage)
                    .font(.headline)
                Text(finding.explanation)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if finding.timing == .historical {
                    Text(String(localized: "Historical"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 3)
        }
        .navigationTitle(Text("Health Findings"))
        .accessibilityIdentifier("vvterm.stats.storage.health.findings")
    }
}

private struct StorageHealthMemberRow: View {
    let member: StorageHealthMemberReport

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(format: String(localized: "Drive %lld"), Int64(member.ordinal)))
                Text(member.role.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if member.state == .unknown, case .unavailable = member.result {
                Image(systemName: "questionmark.circle")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text("Unavailable"))
            } else {
                Image(systemName: member.state.systemImage)
                    .foregroundStyle(member.state.tint)
                    .accessibilityLabel(member.state.title)
            }
        }
    }
}
