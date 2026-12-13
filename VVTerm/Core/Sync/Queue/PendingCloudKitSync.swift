import CloudKit
import Combine
import Foundation

nonisolated struct PendingCloudKitMutation: Codable, Equatable, Identifiable, Sendable {
    static let maximumRetryCount = 64

    let id: UUID
    let payload: PendingCloudKitMutationPayload
    let createdAt: Date
    private(set) var retryCount: Int
    var nextRetryAt: Date?
    var lastErrorCode: String?
    var lastErrorDescription: String?

    private static let baseRetryDelay: TimeInterval = 30
    private static let maximumRetryDelay: TimeInterval = 3_600
    private static let maximumRetryExponent = 7

    private enum CodingKeys: String, CodingKey {
        case id
        case payload
        case createdAt
        case retryCount
        case nextRetryAt
        case lastErrorCode
        case lastErrorDescription
    }

    init(
        id: UUID = UUID(),
        payload: PendingCloudKitMutationPayload,
        createdAt: Date = Date(),
        retryCount: Int = 0,
        nextRetryAt: Date? = nil,
        lastErrorCode: String? = nil,
        lastErrorDescription: String? = nil
    ) {
        self.id = id
        self.payload = payload
        self.createdAt = createdAt
        self.retryCount = Self.boundedRetryCount(retryCount)
        self.nextRetryAt = nextRetryAt
        self.lastErrorCode = lastErrorCode
        self.lastErrorDescription = lastErrorDescription
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        payload = try container.decode(PendingCloudKitMutationPayload.self, forKey: .payload)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        retryCount = Self.boundedRetryCount(try container.decode(Int.self, forKey: .retryCount))
        nextRetryAt = try container.decodeIfPresent(Date.self, forKey: .nextRetryAt)
        lastErrorCode = try container.decodeIfPresent(String.self, forKey: .lastErrorCode)
        lastErrorDescription = try container.decodeIfPresent(String.self, forKey: .lastErrorDescription)
    }

    var entityKey: String { payload.entityKey }
    var drainPriority: Int { payload.drainPriority }
    var entityDescription: String { payload.description }

    static func drainsBefore(_ lhs: PendingCloudKitMutation, _ rhs: PendingCloudKitMutation) -> Bool {
        if lhs.drainPriority != rhs.drainPriority {
            return lhs.drainPriority < rhs.drainPriority
        }

        if lhs.createdAt != rhs.createdAt {
            return lhs.createdAt < rhs.createdAt
        }

        return lhs.id.uuidString < rhs.id.uuidString
    }

    func canAttempt(at date: Date) -> Bool {
        guard let nextRetryAt else { return true }
        return nextRetryAt <= date
    }

    func withFailure(error: Error, at date: Date = Date()) -> PendingCloudKitMutation {
        var copy = self
        copy.retryCount = Self.boundedRetryCount(copy.retryCount)
        if copy.retryCount < Self.maximumRetryCount {
            copy.retryCount += 1
        }
        copy.lastErrorDescription = error.localizedDescription
        copy.lastErrorCode = Self.errorCodeString(for: error)

        let exponent = min(max(copy.retryCount - 1, 0), Self.maximumRetryExponent)
        let delay = min(
            Self.baseRetryDelay * pow(2, Double(exponent)),
            Self.maximumRetryDelay
        )
        copy.nextRetryAt = date.addingTimeInterval(delay)
        return copy
    }

    static func errorCodeString(for error: Error) -> String? {
        if let ckError = error as? CKError {
            return String(describing: ckError.code)
        }
        if let localizedError = error as? LocalizedError, let description = localizedError.errorDescription {
            return description
        }
        return error.localizedDescription
    }

    private static func boundedRetryCount(_ retryCount: Int) -> Int {
        min(max(retryCount, 0), maximumRetryCount)
    }
}

nonisolated enum PendingCloudKitMutationQuarantineReason: String, Codable, Equatable, Error, Sendable {
    case unreadableLegacyRecord
    case missingOrConflictingPayload
    case mismatchedEntityKey
    case unsupportedOperation
}

nonisolated struct PendingCloudKitMutationQuarantine: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let legacyMutationID: UUID?
    let reason: PendingCloudKitMutationQuarantineReason
    let encodedLegacyRecord: Data
    let quarantinedAt: Date
}

nonisolated enum PendingCloudKitQueueHealth: Equatable, Sendable {
    case ready
    case migrationBlocked
}

nonisolated struct PendingCloudKitQueueSummary: Equatable, Sendable {
    let pendingOperationCount: Int
    let hasPendingFailure: Bool
    let quarantinedOperationCount: Int
    let health: PendingCloudKitQueueHealth

    static let empty = PendingCloudKitQueueSummary(
        pendingOperationCount: 0,
        hasPendingFailure: false,
        quarantinedOperationCount: 0,
        health: .ready
    )
}
