import Foundation
import XCTest
@testable import VVTerm

extension ServerStatsCollectorLifecycleTests {
    @MainActor
    func testReplacementCancelsFirstAttemptAndRejectsItsLateSnapshot() async throws {
        let staleSnapshotGate = StatsTestGate<ServerStats>(ignoresCancellation: true)
        let replacementGate = StatsTestGate<Void>()
        let factory = StatsTestSessionFactory(behaviors: [
            .collect(staleSnapshotGate),
            .suspended(replacementGate)
        ])
        let repeatedAttemptID = UUID()
        let collector = makeCollector(
            factory: factory,
            makeAttemptID: { repeatedAttemptID }
        )
        let target = StatsTestTarget()
        let firstConnection = StatsTestConnection()
        let replacementConnection = StatsTestConnection()

        await collector.startCollecting(for: target, using: firstConnection)
        let firstSession = try XCTUnwrap(factory.sessions.first)
        await staleSnapshotGate.waitUntilStarted()

        await collector.startCollecting(for: target, using: replacementConnection)
        let replacementSession = try XCTUnwrap(factory.sessions.last)
        await staleSnapshotGate.waitUntilCancelled()
        await replacementSession.runStarted.wait()
        let replacementAttemptID = try XCTUnwrap(collector.collectionState.phase.attemptID)
        XCTAssertEqual(replacementAttemptID, repeatedAttemptID)

        var staleStats = ServerStats()
        staleStats.cpuUsage = 91
        staleSnapshotGate.succeed(with: staleStats)
        await firstSession.runFinished.wait()

        XCTAssertEqual(
            collector.collectionState.phase,
            .starting(attemptID: replacementAttemptID)
        )
        XCTAssertEqual(collector.stats.cpuUsage, 0)

        collector.stopCollecting()
        await replacementGate.waitUntilCancelled()
    }

    @MainActor
    func testOwnerReleaseCancelsActiveConnectionTask() async throws {
        let runGate = StatsTestGate<Void>()
        let factory = StatsTestSessionFactory(behaviors: [.suspended(runGate)])
        weak var releasedCollector: ServerStatsCollector?

        do {
            let collector = makeCollector(factory: factory)
            releasedCollector = collector
            await collector.startCollecting(for: StatsTestTarget())
            let session = try XCTUnwrap(factory.sessions.first)
            await session.runStarted.wait()
        }

        await runGate.waitUntilCancelled()
        XCTAssertNil(releasedCollector)
    }

    @MainActor
    func testStopCancelsUserOperationAndRejectsCancellationIgnoringResult() async throws {
        let factory = StatsTestSessionFactory(behaviors: [.collect(nil)])
        let collector = makeCollector(factory: factory)
        let sessionTarget = StatsTestTarget()
        let connection = StatsTestConnection()

        await collector.startCollecting(for: sessionTarget, using: connection)
        let session = try XCTUnwrap(factory.sessions.first)
        await session.collectionStarted.wait()

        let dockerGate = StatsTestGate<DockerStats>(ignoresCancellation: true)
        session.dockerGate = dockerGate
        let operation = Task { @MainActor in
            try await collector.loadDockerStats()
        }
        await dockerGate.waitUntilStarted()

        collector.stopCollecting()
        await dockerGate.waitUntilCancelled()

        let staleDocker = DockerStats(
            availability: .available,
            containers: [],
            timestamp: Date(timeIntervalSince1970: 123)
        )
        dockerGate.succeed(with: staleDocker)

        do {
            _ = try await operation.value
            XCTFail("A stale operation must not return a result")
        } catch {
            // The attempt was invalidated before the cancellation-ignoring result returned.
        }
        XCTAssertNotEqual(collector.stats.docker, staleDocker)
    }

    @MainActor
    func testIndependentCollectorsDoNotShareAttemptOrCancellation() async throws {
        let firstGate = StatsTestGate<Void>()
        let secondGate = StatsTestGate<Void>()
        let firstFactory = StatsTestSessionFactory(behaviors: [.suspended(firstGate)])
        let secondFactory = StatsTestSessionFactory(behaviors: [.suspended(secondGate)])
        let firstCollector = makeCollector(factory: firstFactory)
        let secondCollector = makeCollector(factory: secondFactory)

        await firstCollector.startCollecting(for: StatsTestTarget())
        await secondCollector.startCollecting(for: StatsTestTarget())
        let firstSession = try XCTUnwrap(firstFactory.sessions.first)
        let secondSession = try XCTUnwrap(secondFactory.sessions.first)
        await firstSession.runStarted.wait()
        await secondSession.runStarted.wait()

        firstCollector.stopCollecting()
        await firstGate.waitUntilCancelled()

        XCTAssertTrue(secondCollector.isCollecting)
        XCTAssertNotEqual(
            firstSession.connectionIdentity,
            secondSession.connectionIdentity
        )

        secondCollector.stopCollecting()
        await secondGate.waitUntilCancelled()
    }

    @MainActor
    func makeCollector(
        factory: StatsTestSessionFactory,
        makeAttemptID: @escaping () -> UUID = UUID.init,
        waitForNextPoll: @escaping @MainActor @Sendable () async throws -> Void = {
            try await Task.sleep(for: .seconds(2))
        }
    ) -> ServerStatsCollector {
        ServerStatsCollector(
            dependencies: ServerStatsCollectorDependencies(
                makeOwnedConnection: { factory.makeOwnedConnection() },
                makeSession: { target, connection, ownership in
                    try factory.makeSession(
                        target: target,
                        connection: connection,
                        ownership: ownership
                    )
                },
                makeAttemptID: makeAttemptID,
                waitForNextPoll: waitForNextPoll
            )
        )
    }

    func makeHostKeyRequest() -> ServerSecurityApprovalRequest {
        .hostKey(
            KnownHostsManager.Challenge(
                id: UUID(),
                host: "stats.example.test",
                port: 22,
                fingerprint: "SHA256:test",
                keyType: 1,
                keyTypeName: "ssh-ed25519",
                kind: .firstUse,
                createdAt: .distantPast
            )
        )
    }
}
