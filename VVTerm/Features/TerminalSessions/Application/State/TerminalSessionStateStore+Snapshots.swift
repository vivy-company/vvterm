import Combine
import Foundation
import os.log

struct TerminalServerSessionSnapshot: Equatable {
    let tabs: [TerminalTab]
    let selectedTabId: UUID?
    let connectionStatesByPane: [UUID: ConnectionState]
}

struct TerminalSessionNavigationState: Equatable {
    let tabCountsByServer: [UUID: Int]
    let connectedServerIds: Set<UUID>

    var serverIdsWithTabs: Set<UUID> {
        Set(tabCountsByServer.keys)
    }
}

struct TerminalPanePresentationState: Equatable {
    let connectionState: ConnectionState
    let disconnectReason: TerminalDisconnectReason?
    let hasEstablishedConnection: Bool
    let remoteSessionStatus: RemoteSessionStatus
    let transportState: ShellTransportState

    init(_ state: TerminalPaneState) {
        connectionState = state.connectionState
        disconnectReason = state.disconnectReason
        hasEstablishedConnection = state.hasEstablishedConnection
        remoteSessionStatus = state.remoteSessionStatus
        transportState = state.transportState
    }

    var activeTransport: ShellTransport { transportState.transport }
    var moshFallbackReason: MoshFallbackReason? { transportState.fallbackReason }
    var moshFallbackDiagnostics: MoshFallbackDiagnostics? { transportState.fallbackDiagnostics }
}

struct TerminalTabsSnapshot: Codable {
    private static let currentVersion = 3

    struct ServerSnapshot: Codable {
        let serverId: UUID
        let tabs: [TabSnapshot]
        let selectedTabId: UUID?
        let selectedView: String?
    }

    struct TabSnapshot: Codable {
        let id: UUID
        let serverId: UUID
        let title: String
        let createdAt: Date
        let layout: TerminalSplitNode?
        let focusedPaneId: UUID
        let rootPaneId: UUID
        let panePresentationOverrides: [UUID: TerminalPresentationOverrides]?
        let paneDisconnectReasons: [UUID: TerminalDisconnectReason]?
        let remoteSessionResumeContexts: [UUID: RemoteSessionLifecycleContext]?
        let startupActionReplayPendingPaneIds: Set<UUID>?
        let remoteSessionAttachments: [UUID: TerminalRemoteSessionAttachmentState]?

        private enum CodingKeys: String, CodingKey {
            case id
            case serverId
            case title
            case createdAt
            case layout
            case focusedPaneId
            case rootPaneId
            case panePresentationOverrides
            case paneDisconnectReasons
            case remoteSessionResumeContexts
            case startupActionReplayPendingPaneIds = "standaloneStartupActionPaneIds"
            case remoteSessionAttachments
            case eternalTerminalTmuxResumeContexts
            case tmuxAttachments
        }

        private struct LegacyTmuxAttachment: Decodable {
            let sessionName: String
            let ownership: RemoteSessionOwnership
            let managedSessionConfirmed: Bool?
        }

        private struct LegacyTmuxResumeContext: Decodable {
            let ownership: RemoteSessionOwnership
            let markerToken: String
        }

        init(
            from tab: TerminalTab,
            paneStates: [UUID: TerminalPaneState],
            remoteSessionResolver: RemoteSessionAttachResolver
        ) {
            id = tab.id
            serverId = tab.serverId
            title = tab.title
            createdAt = tab.createdAt
            layout = tab.layout
            focusedPaneId = tab.focusedPaneId
            rootPaneId = tab.rootPaneId
            let overrides: [UUID: TerminalPresentationOverrides] = Dictionary(
                uniqueKeysWithValues: tab.allPaneIds.compactMap { paneId in
                    guard let overrides = paneStates[paneId]?.presentationOverrides,
                          !overrides.isEmpty else { return nil }
                    return (paneId, overrides)
                }
            )
            panePresentationOverrides = overrides.isEmpty ? nil : overrides
            let disconnectReasons: [UUID: TerminalDisconnectReason] = Dictionary(
                uniqueKeysWithValues: tab.allPaneIds.compactMap { paneId in
                    guard let reason = paneStates[paneId]?.disconnectReason else { return nil }
                    return (paneId, reason)
                }
            )
            paneDisconnectReasons = disconnectReasons.isEmpty ? nil : disconnectReasons
            let actionPaneIds = Set(tab.allPaneIds.filter {
                paneStates[$0]?.startupActionReplayPending == true
            })
            startupActionReplayPendingPaneIds = actionPaneIds.isEmpty ? nil : actionPaneIds
            let resumeContexts: [UUID: RemoteSessionLifecycleContext] = Dictionary(
                uniqueKeysWithValues: tab.allPaneIds.compactMap { paneId in
                    guard let context = paneStates[paneId]?.remoteSessionResumeContext else {
                        return nil
                    }
                    return (paneId, context)
                }
            )
            remoteSessionResumeContexts = resumeContexts.isEmpty ? nil : resumeContexts
            let attachments: [UUID: TerminalRemoteSessionAttachmentState] = Dictionary(
                uniqueKeysWithValues: tab.allPaneIds.compactMap { paneId in
                    remoteSessionResolver.attachment(for: paneId).map { (paneId, $0) }
                }
            )
            remoteSessionAttachments = attachments.isEmpty ? nil : attachments
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            serverId = try container.decode(UUID.self, forKey: .serverId)
            title = try container.decode(String.self, forKey: .title)
            createdAt = try container.decode(Date.self, forKey: .createdAt)
            layout = try container.decodeIfPresent(TerminalSplitNode.self, forKey: .layout)
            focusedPaneId = try container.decode(UUID.self, forKey: .focusedPaneId)
            rootPaneId = try container.decode(UUID.self, forKey: .rootPaneId)
            panePresentationOverrides = try container.decodeIfPresent(
                [UUID: TerminalPresentationOverrides].self,
                forKey: .panePresentationOverrides
            )
            paneDisconnectReasons = try container.decodeIfPresent(
                [UUID: TerminalDisconnectReason].self,
                forKey: .paneDisconnectReasons
            )
            startupActionReplayPendingPaneIds = try container.decodeIfPresent(
                Set<UUID>.self,
                forKey: .startupActionReplayPendingPaneIds
            )
            let attachments: [UUID: TerminalRemoteSessionAttachmentState]?
            if let current = try container.decodeIfPresent(
                [UUID: TerminalRemoteSessionAttachmentState].self,
                forKey: .remoteSessionAttachments
            ) {
                attachments = current
            } else {
                let legacy = try container.decodeIfPresent(
                    [UUID: LegacyTmuxAttachment].self,
                    forKey: .tmuxAttachments
                ) ?? [:]
                let migrated: [UUID: TerminalRemoteSessionAttachmentState] =
                    legacy.compactMapValues { attachment in
                    guard let identifier = try? RemoteSessionIdentifier(
                        backendIdentifier: .tmux,
                        validating: attachment.sessionName
                    ) else {
                        return nil
                    }
                    return TerminalRemoteSessionAttachmentState(
                        attachment: RemoteSessionAttachment(
                            identifier: identifier,
                            ownership: attachment.ownership
                        ),
                        managedSessionConfirmed: attachment.managedSessionConfirmed == true
                    )
                }
                attachments = migrated.isEmpty ? nil : migrated
            }
            remoteSessionAttachments = attachments

            if let current = try container.decodeIfPresent(
                [UUID: RemoteSessionLifecycleContext].self,
                forKey: .remoteSessionResumeContexts
            ) {
                remoteSessionResumeContexts = current
            } else {
                let legacy = try container.decodeIfPresent(
                    [UUID: LegacyTmuxResumeContext].self,
                    forKey: .eternalTerminalTmuxResumeContexts
                ) ?? [:]
                let migrated = legacy.reduce(
                    into: [UUID: RemoteSessionLifecycleContext]()
                ) { result, element in
                    guard let attachment = attachments?[element.key]?.attachment,
                          attachment.ownership == element.value.ownership,
                          let context = try? RemoteSessionLifecycleContext(
                              attachment: attachment,
                              legacyTmuxMarkerToken: element.value.markerToken
                          ) else {
                        return
                    }
                    result[element.key] = context
                }
                remoteSessionResumeContexts = migrated.isEmpty ? nil : migrated
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(serverId, forKey: .serverId)
            try container.encode(title, forKey: .title)
            try container.encode(createdAt, forKey: .createdAt)
            try container.encodeIfPresent(layout, forKey: .layout)
            try container.encode(focusedPaneId, forKey: .focusedPaneId)
            try container.encode(rootPaneId, forKey: .rootPaneId)
            try container.encodeIfPresent(
                panePresentationOverrides,
                forKey: .panePresentationOverrides
            )
            try container.encodeIfPresent(
                paneDisconnectReasons,
                forKey: .paneDisconnectReasons
            )
            try container.encodeIfPresent(
                remoteSessionResumeContexts,
                forKey: .remoteSessionResumeContexts
            )
            try container.encodeIfPresent(
                startupActionReplayPendingPaneIds,
                forKey: .startupActionReplayPendingPaneIds
            )
            try container.encodeIfPresent(
                remoteSessionAttachments,
                forKey: .remoteSessionAttachments
            )
        }

        func toTerminalTab() -> TerminalTab {
            TerminalTab(
                id: id,
                serverId: serverId,
                title: title,
                createdAt: createdAt,
                rootPaneId: rootPaneId,
                focusedPaneId: focusedPaneId,
                layout: layout
            )
        }
    }

    let version: Int
    let servers: [ServerSnapshot]

    private enum CodingKeys: String, CodingKey {
        case version
        case servers
    }

    init(servers: [ServerSnapshot]) {
        version = Self.currentVersion
        self.servers = servers
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        guard (1...Self.currentVersion).contains(version) else {
            throw DecodingError.dataCorruptedError(
                forKey: .version,
                in: container,
                debugDescription: "Unsupported terminal snapshot version"
            )
        }
        servers = try container.decode([ServerSnapshot].self, forKey: .servers)
    }
}
