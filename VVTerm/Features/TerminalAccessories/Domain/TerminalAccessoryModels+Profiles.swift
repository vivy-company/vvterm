import Foundation

nonisolated extension TerminalAccessoryProfile {
    static let schemaVersion = 2
    static let recordType = "UserPreference"
    static let recordName = "terminalAccessory.v1"

    static let minActiveItems = 4
    static let maxActiveItems = 28
    static let maxCustomActions = 100
    static let maxCustomActionTitleLength = 24
    static let maxCommandContentLength = 2048

    static let defaultActiveItems: [TerminalAccessoryItemRef] = [
        .system(.escape),
        .system(.tab),
        .system(.arrowUp),
        .system(.arrowDown),
        .system(.arrowLeft),
        .system(.arrowRight),
        .system(.backspace),
        .system(.ctrlC),
        .system(.ctrlD),
        .system(.ctrlZ),
        .system(.ctrlL),
        .system(.home),
        .system(.end),
        .system(.pageUp),
        .system(.pageDown)
    ]

    static func defaultValue(lastWriterDeviceId: String) -> TerminalAccessoryProfile {
        TerminalAccessoryProfile(
            schemaVersion: schemaVersion,
            layout: TerminalAccessoryLayout(
                version: 1,
                activeItems: defaultActiveItems,
                updatedAt: .distantPast
            ),
            customActions: [],
            updatedAt: .distantPast,
            lastWriterDeviceId: lastWriterDeviceId
        )
    }

    static var availableSystemActions: [TerminalAccessorySystemActionID] {
        TerminalAccessorySystemActionID.allCases.filter { $0 != .unknown }
    }

    func normalized() -> TerminalAccessoryProfile {
        var customActionsByID: [UUID: TerminalAccessoryCustomAction] = [:]
        for action in customActions {
            let normalizedAction = action.normalized()
            if let existing = customActionsByID[normalizedAction.id] {
                if normalizedAction.updatedAt > existing.updatedAt {
                    customActionsByID[normalizedAction.id] = normalizedAction
                }
            } else {
                customActionsByID[normalizedAction.id] = normalizedAction
            }
        }

        let normalizedActions = customActionsByID.values.sorted { lhs, rhs in
            if lhs.updatedAt == rhs.updatedAt {
                return lhs.id.uuidString < rhs.id.uuidString
            }
            return lhs.updatedAt > rhs.updatedAt
        }

        let limitedActiveActionIDs = Set(
            normalizedActions
                .filter { !$0.isDeleted }
                .prefix(Self.maxCustomActions)
                .map(\.id)
        )

        let normalizedAndLimitedActions = normalizedActions.filter {
            $0.isDeleted || limitedActiveActionIDs.contains($0.id)
        }

        let activeActionIDs = Set(normalizedAndLimitedActions.filter { !$0.isDeleted }.map(\.id))

        var seenItems = Set<TerminalAccessoryItemRef>()
        var normalizedItems: [TerminalAccessoryItemRef] = []

        for item in layout.activeItems {
            switch item {
            case .system(let actionID):
                guard actionID != .unknown else { continue }
            case .custom(let actionID):
                guard activeActionIDs.contains(actionID) else { continue }
            }

            guard !seenItems.contains(item) else { continue }
            seenItems.insert(item)
            normalizedItems.append(item)
        }

        if normalizedItems.count > Self.maxActiveItems {
            normalizedItems = Array(normalizedItems.prefix(Self.maxActiveItems))
        }

        if normalizedItems.count < Self.minActiveItems {
            normalizedItems = Self.defaultActiveItems
        }

        return TerminalAccessoryProfile(
            schemaVersion: max(Self.schemaVersion, schemaVersion),
            layout: TerminalAccessoryLayout(
                version: max(1, layout.version),
                activeItems: normalizedItems,
                updatedAt: layout.updatedAt
            ),
            customActions: Array(normalizedAndLimitedActions),
            updatedAt: updatedAt,
            lastWriterDeviceId: lastWriterDeviceId
        )
    }

    static func merged(local: TerminalAccessoryProfile, remote: TerminalAccessoryProfile) -> TerminalAccessoryProfile {
        let normalizedLocal = local.normalized()
        let normalizedRemote = remote.normalized()

        let mergedLayout: TerminalAccessoryLayout
        if normalizedLocal.layout.updatedAt >= normalizedRemote.layout.updatedAt {
            mergedLayout = normalizedLocal.layout
        } else {
            mergedLayout = normalizedRemote.layout
        }

        var actionsByID: [UUID: TerminalAccessoryCustomAction] = [:]
        for action in normalizedRemote.customActions {
            actionsByID[action.id] = action
        }

        for action in normalizedLocal.customActions {
            if let existing = actionsByID[action.id] {
                if action.updatedAt >= existing.updatedAt {
                    actionsByID[action.id] = action
                }
            } else {
                actionsByID[action.id] = action
            }
        }

        let mergedActions = actionsByID.values.sorted { lhs, rhs in
            if lhs.updatedAt == rhs.updatedAt {
                return lhs.id.uuidString < rhs.id.uuidString
            }
            return lhs.updatedAt > rhs.updatedAt
        }

        let mergedUpdatedAt = max(
            normalizedLocal.updatedAt,
            normalizedRemote.updatedAt,
            mergedLayout.updatedAt,
            mergedActions.first?.updatedAt ?? .distantPast
        )

        let writerDeviceID: String
        if mergedUpdatedAt == normalizedLocal.updatedAt {
            writerDeviceID = normalizedLocal.lastWriterDeviceId
        } else if mergedUpdatedAt == normalizedRemote.updatedAt {
            writerDeviceID = normalizedRemote.lastWriterDeviceId
        } else if mergedLayout.updatedAt == normalizedLocal.layout.updatedAt {
            writerDeviceID = normalizedLocal.lastWriterDeviceId
        } else {
            writerDeviceID = normalizedRemote.lastWriterDeviceId
        }

        return TerminalAccessoryProfile(
            schemaVersion: max(normalizedLocal.schemaVersion, normalizedRemote.schemaVersion, Self.schemaVersion),
            layout: mergedLayout,
            customActions: Array(mergedActions),
            updatedAt: mergedUpdatedAt,
            lastWriterDeviceId: writerDeviceID
        )
        .normalized()
    }
}

private nonisolated extension TerminalAccessoryCustomAction {
    func normalized() -> TerminalAccessoryCustomAction {
        let sanitizedTitle: String
        let sanitizedCommandContent: String

        if isDeleted {
            sanitizedTitle = ""
            sanitizedCommandContent = ""
        } else {
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            sanitizedTitle = String(trimmedTitle.prefix(TerminalAccessoryProfile.maxCustomActionTitleLength))
            if kind == .command {
                sanitizedCommandContent = String(commandContent.prefix(TerminalAccessoryProfile.maxCommandContentLength))
            } else {
                sanitizedCommandContent = ""
            }
        }

        return TerminalAccessoryCustomAction(
            id: id,
            title: sanitizedTitle,
            kind: kind,
            commandContent: sanitizedCommandContent,
            commandSendMode: commandSendMode,
            shortcutKey: shortcutKey,
            shortcutModifiers: shortcutModifiers,
            updatedAt: updatedAt,
            deletedAt: deletedAt
        )
    }
}
