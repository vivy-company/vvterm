import Foundation

// MARK: - Split Direction

nonisolated enum TerminalSplitDirection: String, Codable, Equatable, Sendable {
    case horizontal  // left | right
    case vertical    // top / bottom
}

nonisolated enum TerminalSplitPlacement: Equatable, Sendable {
    case right
    case left
    case down
    case up

    var direction: TerminalSplitDirection {
        switch self {
        case .right, .left:
            return .horizontal
        case .down, .up:
            return .vertical
        }
    }

    var insertsBeforeSource: Bool {
        switch self {
        case .left, .up:
            return true
        case .right, .down:
            return false
        }
    }
}

nonisolated enum TerminalSplitFocusDirection: Equatable, Sendable {
    case above
    case below
    case left
    case right
}

nonisolated enum TerminalSplitResizeDirection: Equatable, Sendable {
    case up
    case down
    case left
    case right

    var splitDirection: TerminalSplitDirection {
        switch self {
        case .left, .right:
            return .horizontal
        case .up, .down:
            return .vertical
        }
    }

    var ratioSign: Double {
        switch self {
        case .up, .left:
            return -1
        case .down, .right:
            return 1
        }
    }
}
