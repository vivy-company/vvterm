import Darwin
import Foundation
import os

nonisolated enum SSHAddressConnector {
    struct Candidate: Sendable {
        let family: SSHAddressFamily
        let socketFamily: Int32
        let socketType: Int32
        let protocolNumber: Int32
        let address: Data
        let addressLength: socklen_t
    }

    private struct PendingSocket {
        let descriptor: Int32
        let family: SSHAddressFamily
        let originalFlags: Int32
        let attemptToken: SSHStartupTrace.Token?
    }

    private final class ResolutionState: Sendable {
        private enum Status {
            case waiting
            case suspended(CheckedContinuation<[Candidate], Error>)
            case finished
        }

        private let status = OSAllocatedUnfairLock(initialState: Status.waiting)

        func install(_ continuation: CheckedContinuation<[Candidate], Error>) -> Bool {
            let wasCancelled = status.withLock { state -> Bool in
                guard case .waiting = state else { return true }
                state = .suspended(continuation)
                return false
            }
            if wasCancelled {
                continuation.resume(throwing: CancellationError())
            }
            return !wasCancelled
        }

        func complete(_ result: Result<[Candidate], Error>) {
            let continuation = status.withLock { state -> CheckedContinuation<[Candidate], Error>? in
                guard case .suspended(let continuation) = state else { return nil }
                state = .finished
                return continuation
            }
            continuation?.resume(with: result)
        }

        func cancel() {
            let continuation = status.withLock { state -> CheckedContinuation<[Candidate], Error>? in
                switch state {
                case .waiting:
                    state = .finished
                    return nil
                case .suspended(let continuation):
                    state = .finished
                    return continuation
                case .finished:
                    return nil
                }
            }
            continuation?.resume(throwing: CancellationError())
        }
    }

    static func connect(
        host: String,
        port: Int,
        trace: SSHStartupTrace?
    ) async throws -> Int32 {
        if resolutionFlags(for: host) & AI_NUMERICHOST != 0 {
            let candidates = try resolvedCandidates(host: host, port: port)
            return try await connect(candidates: candidates, trace: trace)
        }
        return try await connect(resolving: { family in
            try await resolveCancellable(host: host, port: port, family: family)
        }, trace: trace)
    }

    static func connect(
        resolving resolve: @escaping @Sendable (Int32) async throws -> [Candidate],
        trace: SSHStartupTrace?
    ) async throws -> Int32 {
        // Resolve each family independently: an unanswered AAAA query must not
        // hold an already usable IPv4 address, or vice versa.
        try await withThrowingTaskGroup(of: Result<Int32, Error>.self) { group in
            for family in [AF_INET6, AF_INET] {
                group.addTask {
                    let token = trace?.begin(.dnsResolution)
                    let candidates: [Candidate]
                    do {
                        candidates = try await resolve(family)
                        try Task.checkCancellation()
                        if let token {
                            trace?.end(token, detail: SSHAddressFamily(rawValue: family).rawValue)
                        }
                    } catch {
                        if let token {
                            trace?.end(token, outcome: error is CancellationError ? "cancelled" : "failed",
                                       detail: SSHAddressFamily(rawValue: family).rawValue)
                        }
                        return .failure(error)
                    }
                    if !candidates.isEmpty {
                        trace?.recordOnce(.dnsFirstAddress, detail: SSHAddressFamily(rawValue: family).rawValue)
                    }
                    do {
                        let descriptor = try await connect(
                            candidates: candidates,
                            trace: trace
                        )
                        if Task.isCancelled {
                            Darwin.close(descriptor)
                            return .failure(CancellationError())
                        }
                        return .success(descriptor)
                    } catch {
                        return .failure(error)
                    }
                }
            }
            var lastError: Error = SSHError.connectionFailed("No usable addresses")
            while let result = try await group.next() {
                switch result {
                case .failure(let error):
                    lastError = error
                case .success(let descriptor):
                    group.cancelAll()
                    // A second connect can finish at the same time as the winner.
                    // Drain and close it before transferring ownership to the caller.
                    for try await remaining in group {
                        if case .success(let unused) = remaining { Darwin.close(unused) }
                    }
                    if Task.isCancelled {
                        Darwin.close(descriptor)
                        throw CancellationError()
                    }
                    return descriptor
                }
            }
            try Task.checkCancellation()
            throw lastError
        }
    }

    static func connect(
        candidates: [Candidate],
        trace: SSHStartupTrace?,
        timeout: Duration = .seconds(8)
    ) async throws -> Int32 {
        let ordered = interleaved(candidates).prefix(SSHAddressCandidatePolicy.maximumCandidateCount)
        guard !ordered.isEmpty else {
            throw SSHError.connectionFailed("No usable addresses")
        }

        let candidateList = Array(ordered)
        let offsets = SSHAddressCandidatePolicy.launchOffsets(candidateCount: candidateList.count)
        let startedAt = ContinuousClock.now
        let deadline = startedAt.advanced(by: timeout)
        var pending: [PendingSocket] = []
        var nextCandidate = 0
        var lastError: Int32 = 0
        var unfinishedAttemptOutcome = "abandoned"

        defer {
            for item in pending {
                Darwin.close(item.descriptor)
                if let attemptToken = item.attemptToken {
                    trace?.end(
                        attemptToken,
                        outcome: unfinishedAttemptOutcome,
                        detail: item.family.rawValue
                    )
                }
            }
        }

        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let elapsed = startedAt.duration(to: .now)

            while nextCandidate < candidateList.count {
                if elapsed < offsets[nextCandidate], !pending.isEmpty {
                    break
                }
                let candidate = candidateList[nextCandidate]
                nextCandidate += 1
                let attemptToken = trace?.begin(.tcpAddressAttempt)

                let descriptor = Darwin.socket(
                    candidate.socketFamily,
                    candidate.socketType,
                    candidate.protocolNumber
                )
                guard descriptor >= 0 else {
                    lastError = errno
                    if let attemptToken {
                        trace?.end(attemptToken, outcome: "failed", detail: candidate.family.rawValue)
                    }
                    continue
                }

                let originalFlags = fcntl(descriptor, F_GETFL, 0)
                _ = fcntl(descriptor, F_SETFL, originalFlags | O_NONBLOCK)
                let result = candidate.address.withUnsafeBytes { bytes -> Int32 in
                    guard let baseAddress = bytes.baseAddress else { return -1 }
                    return Darwin.connect(
                        descriptor,
                        baseAddress.assumingMemoryBound(to: sockaddr.self),
                        candidate.addressLength
                    )
                }

                if result == 0 {
                    _ = fcntl(descriptor, F_SETFL, originalFlags)
                    if let attemptToken { trace?.end(attemptToken, detail: candidate.family.rawValue) }
                    unfinishedAttemptOutcome = "superseded"
                    return descriptor
                }

                if errno == EINPROGRESS {
                    pending.append(
                        PendingSocket(
                            descriptor: descriptor,
                            family: candidate.family,
                            originalFlags: originalFlags,
                            attemptToken: attemptToken
                        )
                    )
                } else {
                    lastError = errno
                    Darwin.close(descriptor)
                    if let attemptToken {
                        trace?.end(attemptToken, outcome: "failed", detail: candidate.family.rawValue)
                    }
                }
            }

            if pending.isEmpty, nextCandidate >= candidateList.count {
                break
            }

            var pollDescriptors = pending.map {
                pollfd(fd: $0.descriptor, events: Int16(POLLOUT), revents: 0)
            }
            let pollResult = Darwin.poll(&pollDescriptors, nfds_t(pollDescriptors.count), 50)
            if pollResult < 0, errno != EINTR {
                lastError = errno
                break
            }

            for index in pollDescriptors.indices.reversed() where pollDescriptors[index].revents != 0 {
                let item = pending[index]
                var socketError: Int32 = 0
                var length = socklen_t(MemoryLayout<Int32>.size)
                _ = getsockopt(item.descriptor, SOL_SOCKET, SO_ERROR, &socketError, &length)
                if socketError == 0 {
                    pending.remove(at: index)
                    _ = fcntl(item.descriptor, F_SETFL, item.originalFlags)
                    if let attemptToken = item.attemptToken {
                        trace?.end(attemptToken, detail: item.family.rawValue)
                    }
                    unfinishedAttemptOutcome = "superseded"
                    return item.descriptor
                }
                lastError = socketError
                Darwin.close(item.descriptor)
                pending.remove(at: index)
                if let attemptToken = item.attemptToken {
                    trace?.end(attemptToken, outcome: "failed", detail: item.family.rawValue)
                }
            }
        }

        unfinishedAttemptOutcome = "failed"
        let message = lastError == 0 ? "Connection timed out" : String(cString: strerror(lastError))
        throw SSHError.connectionFailed("Failed to connect: \(message)")
    }

    static func resolvedCandidates(host: String, port: Int, family: Int32 = AF_UNSPEC) throws -> [Candidate] {
        var hints = addrinfo()
        hints.ai_family = family
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP
        hints.ai_flags = resolutionFlags(for: host)
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &result)
        guard status == 0, let first = result else {
            throw SSHError.connectionFailed("Failed to resolve host")
        }
        defer { freeaddrinfo(result) }

        var candidates: [Candidate] = []
        var current: UnsafeMutablePointer<addrinfo>? = first
        while let item = current {
            let info = item.pointee
            if let address = info.ai_addr, info.ai_addrlen > 0 {
                candidates.append(
                    Candidate(
                        family: SSHAddressFamily(rawValue: info.ai_family),
                        socketFamily: info.ai_family,
                        socketType: info.ai_socktype == 0 ? SOCK_STREAM : info.ai_socktype,
                        protocolNumber: info.ai_protocol,
                        address: Data(bytes: address, count: Int(info.ai_addrlen)),
                        addressLength: info.ai_addrlen
                    )
                )
            }
            current = info.ai_next
        }
        return candidates
    }

    static func resolutionFlags(for host: String) -> Int32 {
        var ipv4Address = in_addr()
        if host.withCString({ inet_pton(AF_INET, $0, &ipv4Address) }) == 1 {
            return AI_NUMERICHOST | AI_NUMERICSERV
        }

        var ipv6Address = in6_addr()
        if host.withCString({ inet_pton(AF_INET6, $0, &ipv6Address) }) == 1 {
            return AI_NUMERICHOST | AI_NUMERICSERV
        }

        return AI_NUMERICSERV
    }

    private static func resolveCancellable(host: String, port: Int, family: Int32) async throws -> [Candidate] {
        let state = ResolutionState()
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                guard state.install(continuation) else { return }
                DispatchQueue.global(qos: .userInitiated).async {
                    state.complete(Result {
                        try resolvedCandidates(host: host, port: port, family: family)
                    })
                }
            }
        }, onCancel: {
            state.cancel()
        })
    }

    private static func interleaved(_ candidates: [Candidate]) -> [Candidate] {
        SSHAddressCandidatePolicy.interleaved(candidates) { $0.family }
    }
}
