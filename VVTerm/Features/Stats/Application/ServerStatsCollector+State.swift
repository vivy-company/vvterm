import Combine
import Foundation
import os.log

nonisolated enum ServerStatsCollectionFailure: Equatable, Sendable {
    case securityApprovalCancelled
    case securityApprovalExpired
    case securityApprovalUnavailable
    case external(detail: String)
}

nonisolated struct ServerStatsCollectionState: Equatable, Sendable {
    nonisolated enum Phase: Equatable, Sendable {
        case idle
        case starting(attemptID: UUID)
        case startingPaused(attemptID: UUID)
        case collecting(attemptID: UUID)
        case paused(attemptID: UUID)
        case approvalRequired(ServerStatsApprovalRequest)
        case failed(ServerStatsCollectionFailure)

        var attemptID: UUID? {
            switch self {
            case .starting(let attemptID),
                 .startingPaused(let attemptID),
                 .collecting(let attemptID),
                 .paused(let attemptID):
                return attemptID
            case .idle, .approvalRequired, .failed:
                return nil
            }
        }
    }

    private(set) var phase: Phase = .idle

    var isCollecting: Bool {
        switch phase {
        case .starting, .collecting:
            return true
        case .idle, .startingPaused, .paused, .approvalRequired, .failed:
            return false
        }
    }

    var isPolling: Bool {
        if case .collecting = phase { return true }
        return false
    }

    var approvalRequest: ServerStatsApprovalRequest? {
        guard case .approvalRequired(let request) = phase else { return nil }
        return request
    }

    mutating func start(attemptID: UUID) {
        phase = .starting(attemptID: attemptID)
    }

    @discardableResult
    mutating func markConnected(attemptID: UUID) -> Bool {
        switch phase {
        case .starting(let currentAttemptID) where currentAttemptID == attemptID:
            phase = .collecting(attemptID: attemptID)
            return true
        case .startingPaused(let currentAttemptID) where currentAttemptID == attemptID:
            phase = .paused(attemptID: attemptID)
            return true
        default:
            return false
        }
    }

    @discardableResult
    mutating func pause(attemptID: UUID) -> Bool {
        switch phase {
        case .starting(let currentAttemptID) where currentAttemptID == attemptID:
            phase = .startingPaused(attemptID: attemptID)
            return true
        case .collecting(let currentAttemptID) where currentAttemptID == attemptID:
            phase = .paused(attemptID: attemptID)
            return true
        case .startingPaused(let currentAttemptID) where currentAttemptID == attemptID:
            return true
        case .paused(let currentAttemptID) where currentAttemptID == attemptID:
            return true
        default:
            return false
        }
    }

    @discardableResult
    mutating func resume(attemptID: UUID) -> Bool {
        switch phase {
        case .startingPaused(let currentAttemptID) where currentAttemptID == attemptID:
            phase = .starting(attemptID: attemptID)
            return true
        case .paused(let currentAttemptID) where currentAttemptID == attemptID:
            phase = .collecting(attemptID: attemptID)
            return true
        case .starting(let currentAttemptID) where currentAttemptID == attemptID:
            return true
        case .collecting(let currentAttemptID) where currentAttemptID == attemptID:
            return true
        default:
            return false
        }
    }

    @discardableResult
    mutating func finish(
        attemptID: UUID,
        failure: ServerStatsCollectionFailure? = nil
    ) -> Bool {
        guard phase.attemptID == attemptID else { return false }
        if let failure {
            phase = .failed(failure)
        } else {
            phase = .idle
        }
        return true
    }

    mutating func stop() {
        phase = .idle
    }

    @discardableResult
    mutating func requireApproval(
        attemptID: UUID,
        request: ServerStatsApprovalRequest
    ) -> Bool {
        guard phase.attemptID == attemptID else { return false }
        phase = .approvalRequired(request)
        return true
    }

    @discardableResult
    mutating func resolveApproval(
        _ request: ServerStatsApprovalRequest,
        failure: ServerStatsCollectionFailure? = nil
    ) -> Bool {
        guard phase == .approvalRequired(request) else { return false }
        if let failure {
            phase = .failed(failure)
        } else {
            phase = .idle
        }
        return true
    }
}
