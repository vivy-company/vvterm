import Darwin
import Foundation
import os

nonisolated enum SSHAddressFamily: String, Equatable, Sendable {
    case ipv4
    case ipv6
    case other

    init(rawValue: Int32) {
        switch rawValue {
        case AF_INET:
            self = .ipv4
        case AF_INET6:
            self = .ipv6
        default:
            self = .other
        }
    }
}

nonisolated enum SSHAddressCandidatePolicy {
    static let fallbackDelay: Duration = .milliseconds(250)
    static let maximumCandidateCount = 8

    static func interleavedFamilies(_ families: [SSHAddressFamily]) -> [SSHAddressFamily] {
        interleaved(families) { $0 }
    }

    static func launchOffsets(candidateCount: Int) -> [Duration] {
        guard candidateCount > 0 else { return [] }
        let boundedCount = min(candidateCount, maximumCandidateCount)
        return (0..<boundedCount).map { fallbackDelay * $0 }
    }

    static func interleaved<Value>(
        _ values: [Value],
        family: (Value) -> SSHAddressFamily
    ) -> [Value] {
        guard let first = values.first else { return [] }
        let preferredFamily = family(first)
        let alternateFamily: SSHAddressFamily? = preferredFamily == .ipv6
            ? (values.contains { family($0) == .ipv4 } ? .ipv4 : nil)
            : (preferredFamily == .ipv4 && values.contains { family($0) == .ipv6 } ? .ipv6 : nil)
        guard let alternateFamily else { return values }

        let preferred = values.filter { family($0) == preferredFamily }
        let fallback = values.filter { family($0) == alternateFamily }
        let remaining = values.filter {
            family($0) != preferredFamily && family($0) != alternateFamily
        }
        var result: [Value] = []
        result.reserveCapacity(values.count)
        for index in 0..<max(preferred.count, fallback.count) {
            if index < preferred.count { result.append(preferred[index]) }
            if index < fallback.count { result.append(fallback[index]) }
        }
        return result + remaining
    }
}
