import SwiftUI

// MARK: - Detail Cards

struct StorageCard: View {
    let volumes: [VolumeInfo]
    let visibleVolumes: [VolumeInfo]
    let hiddenVolumeIDs: Set<VolumeIdentity>
    let style: StatsVisualStyle
    let loadStorageHealth: ((VolumeInfo) async throws -> StorageHealthResult)?
    let setVolumeVisibility: (VolumeInfo, Bool) -> Void
    let setVolumesVisibility: ([VolumeInfo], Bool) -> Void
    @State private var showingDetails = false

    var body: some View {
        Button {
            showingDetails = true
        } label: {
            AppleCard(style: style) {
                VStack(alignment: .leading, spacing: 18) {
                    CardHeader(
                        icon: "internaldrive",
                        title: String(localized: "Storage"),
                        titleColor: .orange,
                        trailing: volumeCountTitle,
                        showsChevron: true,
                        style: style
                    )

                    if visibleVolumes.isEmpty {
                        EmptyCardState(
                            icon: volumes.isEmpty ? "internaldrive" : "eye.slash",
                            title: volumes.isEmpty ? String(localized: "No Data") : String(localized: "All Hidden"),
                            message: volumes.isEmpty ? String(localized: "No volumes reported") : String(localized: "Open Storage to restore volumes"),
                            color: .orange,
                            style: style
                        )
                    } else {
                        VStack(spacing: 14) {
                            ForEach(StorageVolumePresentationPolicy.cardVolumes(
                                from: visibleVolumes,
                                limit: style.volumeLimit
                            )) { volume in
                                VolumeCardRow(volume: volume, style: style)
                            }
                        }
                    }
                }
                .padding(style.cardPadding)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("vvterm.stats.storage.card")
        .statsDetailPresentation(isPresented: $showingDetails, size: StatsPresentationSize.large) {
            StorageDetailsSheet(
                volumes: volumes,
                hiddenVolumeIDs: hiddenVolumeIDs,
                loadStorageHealth: loadStorageHealth,
                setVolumeVisibility: setVolumeVisibility,
                setVolumesVisibility: setVolumesVisibility
            )
        }
    }

    private var volumeCountTitle: String {
        if volumes.isEmpty { return "" }
        if visibleVolumes.count == 1 { return String(localized: "1 volume") }
        return LocalizedFormat.string("%lld volumes", Int64(visibleVolumes.count))
    }
}

struct ProcessesCard: View {
    let processes: [ProcessInfo]
    let processCount: Int
    let style: StatsVisualStyle
    let terminateProcess: ((ProcessInfo) async throws -> Void)?
    let loadProcesses: (() async throws -> [ProcessInfo])?
    @State private var showingProcesses = false

    var body: some View {
        Button {
            if !processes.isEmpty {
                showingProcesses = true
            }
        } label: {
            AppleCard(style: style) {
                VStack(alignment: .leading, spacing: 18) {
                    ProcessCardHeader(
                        processCount: processCount,
                        style: style,
                        showsChevron: !processes.isEmpty
                    )

                    if processes.isEmpty {
                        EmptyCardState(
                            icon: "list.bullet.rectangle",
                            title: String(localized: "No Data"),
                            message: String(localized: "No processes reported"),
                            color: .purple,
                            style: style
                        )
                    } else {
                        VStack(spacing: 16) {
                            ForEach(processes.prefix(style.processLimit)) { process in
                                ProcessCardRow(process: process, style: style)
                            }
                        }
                    }
                }
                .padding(style.cardPadding)
            }
        }
        .buttonStyle(.plain)
        .statsDetailPresentation(isPresented: $showingProcesses, size: StatsPresentationSize.large) {
            ProcessesSheet(
                processes: processes,
                processCount: processCount,
                terminateProcess: terminateProcess,
                loadProcesses: loadProcesses
            )
        }
    }
}

struct DockerCard: View {
    let docker: DockerStats
    let cpuHistory: [StatsPoint]
    let memoryHistory: [StatsPoint]
    let style: StatsVisualStyle
    let loadDockerStats: (() async throws -> DockerStats)?
    let performDockerAction: ((DockerContainerAction, DockerContainer) async throws -> DockerStats)?
    @State private var showingDetails = false

    var body: some View {
        Button {
            showingDetails = true
        } label: {
            AppleCard(style: style, minHeight: style.metricMinHeight) {
                VStack(alignment: .leading, spacing: 18) {
                    CardHeader(
                        icon: "shippingbox",
                        title: String(localized: "Docker"),
                        titleColor: .blue,
                        trailing: trailing,
                        showsChevron: true,
                        style: style
                    )

                    HStack(alignment: .bottom, spacing: 14) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(metricLabel)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(style.secondaryText)

                            Text(metricValue)
                                .font(.system(size: style.metricValueSize, weight: .bold, design: .rounded))
                                .foregroundStyle(style.primaryText)
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.55)

                            Text(footer)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(style.secondaryText)
                                .lineLimit(2)
                                .minimumScaleFactor(0.78)
                        }

                        Spacer(minLength: 8)

                        MetricPreviewChart(
                            history: chartHistory,
                            color: .blue,
                            yDomain: chartYDomain,
                            style: style
                        )
                        .frame(width: style.metricPreviewWidth, height: style.metricPreviewHeight)
                    }

                    if style.density == .detailed {
                        MetricDetailGrid(items: detailItems, style: style)

                        if docker.isAvailable, !docker.topContainers.isEmpty {
                            VStack(spacing: 12) {
                                ForEach(docker.topContainers.prefix(3)) { container in
                                    DockerContainerCardRow(container: container, style: style)
                                }
                            }
                        }
                    }
                }
                .padding(style.cardPadding)
            }
        }
        .buttonStyle(.plain)
        .statsDetailPresentation(isPresented: $showingDetails, size: StatsPresentationSize.large) {
            DockerDetailsSheet(
                docker: docker,
                loadDockerStats: loadDockerStats,
                performDockerAction: performDockerAction
            )
        }
    }

    private var trailing: String {
        guard docker.isAvailable else { return String(localized: "Unavailable") }
        if docker.runningCount == 1 { return String(localized: "1 running") }
        return String(format: String(localized: "%lld running"), Int64(docker.runningCount))
    }

    private var metricLabel: String {
        docker.isAvailable ? String(localized: "Running") : String(localized: "Status")
    }

    private var metricValue: String {
        guard docker.isAvailable else { return String(localized: "No Data") }
        return "\(docker.runningCount)"
    }

    private var footer: String {
        guard docker.isAvailable else { return docker.availability.message }
        if docker.totalCount == 0 {
            return String(localized: "No containers reported")
        }
        return String(
            format: String(localized: "%lld containers reported"),
            Int64(docker.totalCount)
        )
    }

    private var chartHistory: [StatsPoint] {
        docker.isAvailable ? cpuHistory : memoryHistory
    }

    private var chartYDomain: ClosedRange<Double> {
        guard docker.isAvailable else { return 0...100 }
        let highestValue = chartHistory.reduce(docker.aggregateCPUPercent) { partialResult, point in
            max(partialResult, point.value)
        }
        let upperBound = max(100, (highestValue / 100).rounded(.up) * 100)
        return 0...upperBound
    }

    private var detailItems: [MetricDetailItem] {
        [
            MetricDetailItem(title: String(localized: "CPU"), value: formatPercent(docker.aggregateCPUPercent), color: .pink),
            MetricDetailItem(title: String(localized: "Memory"), value: formatPercent(docker.memoryPercent), color: .blue),
            MetricDetailItem(title: String(localized: "Stopped"), value: "\(docker.stoppedCount)", color: .secondary),
            MetricDetailItem(title: String(localized: "Unhealthy"), value: "\(docker.unhealthyCount)", color: .red)
        ]
    }
}
