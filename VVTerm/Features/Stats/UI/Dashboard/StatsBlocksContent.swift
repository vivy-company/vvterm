import SwiftUI

struct StatsBlocksContent: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(StatsResolvedAppearance.storageKey) private var appearanceMode = "system"

    let serverName: String
    let snapshot: ServerStatsPresentationSnapshot
    let preferences: StatsPreferences
    let storageVolumes: [VolumeInfo]
    let hiddenStorageVolumeIDs: Set<VolumeIdentity>
    let backgroundColor: Color
    let surface: StatsVisualStyle.Surface
    let constrainsWidth: Bool
    let usesPagePadding: Bool
    let isDockerUnlocked: Bool
    let showsCustomizationEntryPoint: Bool
    let customizeAction: (() -> Void)?
    let dockerUpgradeAction: (() -> Void)?
    let terminateProcess: ((ProcessInfo) async throws -> Void)?
    let loadProcesses: (() async throws -> [ProcessInfo])?
    let loadDockerStats: (() async throws -> DockerStats)?
    let performDockerAction: ((DockerContainerAction, DockerContainer) async throws -> DockerStats)?
    let loadStorageHealth: ((VolumeInfo) async throws -> StorageHealthResult)?
    let setStorageVolumeVisibility: (VolumeInfo, Bool) -> Void
    let setStorageVolumesVisibility: ([VolumeInfo], Bool) -> Void

    static func pageBackground(
        for preferencesStyle: StatsPreferences.Style,
        backgroundColor: Color,
        colorScheme: ColorScheme = .dark
    ) -> Color {
        if preferencesStyle == .classic {
            return ClassicStatsCardSurfaceStyle.make(for: backgroundColor).pageBackground
        }
        #if os(macOS)
        return colorScheme == .light
            ? StatsVisualStyle(preferencesStyle: preferencesStyle, colorScheme: colorScheme).pageBackground
            : backgroundColor
        #else
        return StatsVisualStyle(preferencesStyle: preferencesStyle, colorScheme: colorScheme).pageBackground
        #endif
    }

    var body: some View {
        let resolvedColorScheme = StatsResolvedAppearance.colorScheme(from: appearanceMode, fallback: colorScheme)
        let style = StatsVisualStyle(
            preferencesStyle: preferences.style,
            surface: surface,
            colorScheme: resolvedColorScheme
        )
        let classicSurfaceStyle = ClassicStatsCardSurfaceStyle.make(for: backgroundColor)

        if preferences.style == .classic {
            ClassicStatsContent(
                serverName: serverName,
                stats: snapshot.stats,
                visibleBlocks: preferences.visibleBlocks,
                surfaceStyle: classicSurfaceStyle,
                isDockerUnlocked: isDockerUnlocked,
                showsCustomizationEntryPoint: showsCustomizationEntryPoint,
                customizeAction: customizeAction,
                dockerUpgradeAction: dockerUpgradeAction,
                terminateProcess: terminateProcess,
                loadProcesses: loadProcesses,
                loadDockerStats: loadDockerStats,
                performDockerAction: performDockerAction,
                loadStorageHealth: loadStorageHealth,
                storageVolumes: storageVolumes,
                visibleStorageVolumes: visibleStorageVolumes,
                hiddenStorageVolumeIDs: hiddenStorageVolumeIDs,
                setStorageVolumeVisibility: setStorageVolumeVisibility,
                setStorageVolumesVisibility: setStorageVolumesVisibility
            )
            .padding(usesPagePadding ? 16 : 0)
            .drawingGroup()
            .frame(maxWidth: constrainsWidth ? nil : .infinity)
        } else {
            VStack(spacing: style.cardSpacing) {
                responsiveGrid(style: style)

                if showsCustomizationEntryPoint, let customizeAction {
                    StatsCustomizeButton(style: style, action: customizeAction)
                        .padding(.top, 2)
                }
            }
            .padding(.horizontal, usesPagePadding ? style.horizontalPadding : 0)
            .padding(.top, usesPagePadding ? style.topPadding : 0)
            .padding(.bottom, usesPagePadding ? style.bottomPadding : 0)
            .frame(maxWidth: constrainsWidth ? style.gridMaximumWidth : .infinity)
            .frame(maxWidth: .infinity)
        }
    }

    private var renderedBlocks: [StatsPreferences.BlockID] {
        preferences.visibleBlocks.filter(shouldRenderBlock)
    }

    private func responsiveGrid(style: StatsVisualStyle) -> some View {
        StatsFoldAwareGrid { division in
            cardsGrid(style: style, division: division)
        }
    }

    private func cardsGrid(style: StatsVisualStyle, division: ClosedRange<CGFloat>?) -> some View {
        StatsCardsGridLayout(
            minimumColumnWidth: style.gridMinimumColumnWidth,
            spacing: style.cardSpacing,
            preferredColumnSpans: renderedBlocks.map { blockID in
                blockID == .docker && isDockerUnlocked ? 2 : 1
            },
            division: division
        ) {
            ForEach(renderedBlocks, id: \.self) { blockID in
                statsBlock(blockID, style: style)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("vvterm.stats.card.\(blockID.rawValue)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func shouldRenderBlock(_ blockID: StatsPreferences.BlockID) -> Bool {
        switch blockID {
        case .gpu:
            return shouldShowGPU
        case .docker:
            return isDockerUnlocked || dockerUpgradeAction != nil
        case .system, .cpu, .memory, .network, .storage, .processes:
            return true
        }
    }

    @ViewBuilder
    private func statsBlock(_ blockID: StatsPreferences.BlockID, style: StatsVisualStyle) -> some View {
        switch blockID {
        case .system:
            SystemOverviewCard(
                serverName: serverName,
                stats: snapshot.stats,
                style: style
            )
        case .cpu:
            CPUCard(
                stats: snapshot.stats,
                history: snapshot.cpuHistory,
                style: style
            )
        case .memory:
            MemoryCard(
                stats: snapshot.stats,
                history: snapshot.memoryHistory,
                style: style
            )
        case .gpu:
            if shouldShowGPU {
                GPUCard(
                    stats: snapshot.stats,
                    histories: snapshot.gpuHistories,
                    style: style
                )
            }
        case .network:
            NetworkCard(
                stats: snapshot.stats,
                rxHistory: snapshot.networkRxHistory,
                txHistory: snapshot.networkTxHistory,
                style: style
            )
        case .storage:
            StorageCard(
                volumes: storageVolumes,
                visibleVolumes: visibleStorageVolumes,
                hiddenVolumeIDs: hiddenStorageVolumeIDs,
                style: style,
                loadStorageHealth: loadStorageHealth,
                setVolumeVisibility: setStorageVolumeVisibility,
                setVolumesVisibility: setStorageVolumesVisibility
            )
        case .processes:
            ProcessesCard(
                processes: snapshot.stats.topProcesses,
                processCount: snapshot.stats.processCount,
                style: style,
                terminateProcess: terminateProcess,
                loadProcesses: loadProcesses
            )
        case .docker:
            if isDockerUnlocked {
                DockerCard(
                    docker: snapshot.stats.docker,
                    cpuHistory: snapshot.dockerCPUHistory,
                    memoryHistory: snapshot.dockerMemoryHistory,
                    style: style,
                    loadDockerStats: loadDockerStats,
                    performDockerAction: performDockerAction
                )
            } else if let dockerUpgradeAction {
                LockedDockerCard(style: style, action: dockerUpgradeAction)
            }
        }
    }

    private var shouldShowGPU: Bool {
        !snapshot.stats.hardware.gpus.isEmpty || !snapshot.stats.gpuSamples.isEmpty
    }

    private var visibleStorageVolumes: [VolumeInfo] {
        StorageVolumePresentationPolicy.visibleVolumes(
            from: storageVolumes,
            hiddenVolumeIDs: hiddenStorageVolumeIDs
        )
    }
}
