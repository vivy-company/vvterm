import Foundation
import XCTest
@testable import VVTerm

final class ServerStatsCollectorLifecycleTests: XCTestCase {
    @MainActor
    func testPresentationSnapshotUsesCurrentCollectorValues() {
        let collector = makeCollector(factory: StatsTestSessionFactory(behaviors: []))
        let timestamp = Date(timeIntervalSince1970: 42)
        let cpuPoint = StatsPoint(timestamp: timestamp, value: 55)
        let gpuPoint = StatsPoint(timestamp: timestamp, value: 34)

        collector.stats.cpuUsage = 55
        collector.cpuHistory = [cpuPoint]
        collector.gpuUtilizationHistoryByDeviceID = ["gpu-0": [gpuPoint]]

        let snapshot = collector.presentationSnapshot

        XCTAssertEqual(snapshot.stats.cpuUsage, 55)
        XCTAssertEqual(snapshot.cpuHistory.map(\.value), [55])
        XCTAssertEqual(snapshot.gpuHistories["gpu-0"]?.map(\.value), [34])
    }

    @MainActor
    func testUnknownSessionCreationFailureKeepsExternalDetail() async {
        let collector = ServerStatsCollector(
            dependencies: ServerStatsCollectorDependencies(
                makeOwnedConnection: { StatsTestConnection() },
                makeSession: { _, _, _ in throw StatsExternalTestError() },
                makeAttemptID: UUID.init
            )
        )

        await collector.startCollecting(for: StatsTestTarget())

        XCTAssertEqual(
            collector.collectionState.phase,
            .failed(.external(detail: "External stats failure."))
        )
    }

    @MainActor
    func testLiveApprovalErrorsMapToSemanticFailures() async {
        let cases: [(
            error: ServerSecurityApprovalError,
            failure: ServerStatsCollectionFailure
        )] = [
            (.cancelled, .securityApprovalCancelled),
            (.expired, .securityApprovalExpired),
            (.unavailable, .securityApprovalUnavailable)
        ]

        for testCase in cases {
            let target = StatsTestTarget()
            let request = makeHostKeyRequest()
            let reference = LiveServerStatsApprovalReference(
                request,
                serverID: target.serverID
            )
            let collector = ServerStatsCollector(
                dependencies: ServerStatsCollectorDependencies(
                    makeOwnedConnection: { StatsTestConnection() },
                    makeSession: { _, _, _ in
                        throw ServerStatsApprovalRequired(reference: reference)
                    },
                    makeAttemptID: UUID.init
                )
            )

            await collector.startCollecting(for: target)
            collector.resolveSecurityApproval(request, error: testCase.error)

            XCTAssertEqual(
                collector.collectionState.phase,
                .failed(testCase.failure)
            )
            XCTAssertNil(collector.approvalReferenceForPresentation)
        }
    }

    @MainActor
    func testPreparationApprovalKeepsTypedRequestWithoutStartingConnectionTask() async {
        let target = StatsTestTarget()
        let request = ServerStatsApprovalRequest(
            id: "host-key:\(target.serverID.uuidString)",
            serverID: target.serverID
        )
        let reference = StatsTestApprovalReference(request: request)
        let collector = ServerStatsCollector(
            dependencies: ServerStatsCollectorDependencies(
                makeOwnedConnection: { StatsTestConnection() },
                makeSession: { _, _, _ in
                    throw ServerStatsApprovalRequired(reference: reference)
                },
                makeAttemptID: UUID.init
            )
        )

        await collector.startCollecting(for: target)

        XCTAssertEqual(collector.collectionState.phase, .approvalRequired(request))
        XCTAssertTrue(collector.approvalReferenceForPresentation === reference)
        XCTAssertFalse(collector.isCollecting)

        collector.resolveSecurityApproval(request)
        XCTAssertEqual(collector.collectionState.phase, .idle)
    }

    @MainActor
    func testRepeatedOwnedStartKeepsOneAttemptAndUpdatesDockerPolicy() async throws {
        let runGate = StatsTestGate<Void>()
        let factory = StatsTestSessionFactory(behaviors: [.suspended(runGate)])
        let collector = makeCollector(factory: factory)
        let target = StatsTestTarget()

        await collector.startCollecting(for: target, collectDocker: false)
        let session = try XCTUnwrap(factory.sessions.first)
        await session.runStarted.wait()
        let attemptID = try XCTUnwrap(collector.collectionState.phase.attemptID)

        await collector.startCollecting(for: target, collectDocker: true)

        XCTAssertEqual(collector.collectionState.phase.attemptID, attemptID)
        XCTAssertEqual(factory.sessions.count, 1)
        XCTAssertEqual(factory.ownedConnections.count, 1)
        XCTAssertTrue(collector.isDockerCollectionEnabled)

        collector.stopCollecting()
        await runGate.waitUntilCancelled()
        await session.disconnected.wait()
        XCTAssertEqual(session.disconnectCount, 1)
    }

    @MainActor
    func testPauseAndResumeKeepSessionCacheAndSuspendPolling() async throws {
        let snapshotGate = StatsTestGate<ServerStats>()
        let firstPollWait = StatsTestGate<Void>()
        let secondPollWait = StatsTestGate<Void>()
        var pollWaits = [firstPollWait, secondPollWait]
        let factory = StatsTestSessionFactory(behaviors: [.collect(snapshotGate)])
        let collector = makeCollector(
            factory: factory,
            waitForNextPoll: {
                guard !pollWaits.isEmpty else {
                    try await Task.sleep(for: .seconds(60))
                    return
                }
                try await pollWaits.removeFirst().wait()
            }
        )
        let target = StatsTestTarget()

        await collector.startCollecting(for: target)
        let session = try XCTUnwrap(factory.sessions.first)
        await session.collectionStarted.wait()

        var snapshot = ServerStats()
        snapshot.cpuUsage = 42
        snapshotGate.succeed(with: snapshot)
        await firstPollWait.waitUntilStarted()
        let attemptID = try XCTUnwrap(collector.collectionState.phase.attemptID)

        collector.pauseCollecting()
        XCTAssertEqual(collector.collectionState.phase, .paused(attemptID: attemptID))
        XCTAssertFalse(collector.isCollecting)
        XCTAssertEqual(collector.stats.cpuUsage, 42)

        firstPollWait.succeed(with: ())
        await secondPollWait.waitUntilStarted()
        XCTAssertEqual(session.collectionStarted.recordedCount, 1)
        XCTAssertEqual(factory.sessions.count, 1)
        XCTAssertEqual(factory.ownedConnections.count, 1)

        await collector.startCollecting(for: target)
        XCTAssertTrue(collector.isCollecting)
        XCTAssertEqual(factory.sessions.count, 1)
        XCTAssertEqual(factory.ownedConnections.count, 1)
        XCTAssertEqual(collector.stats.cpuUsage, 42)

        secondPollWait.succeed(with: ())
        await session.collectionStarted.wait(for: 2)
        XCTAssertEqual(session.collectionStarted.recordedCount, 2)

        collector.stopCollecting()
        await snapshotGate.waitUntilCancelled()
        await session.disconnected.wait()
        XCTAssertEqual(session.disconnectCount, 1)
    }

    @MainActor
    func testRuntimeStoreRetainsOneCollectorPerServerUntilRelease() {
        var collectorCount = 0
        let store = ServerStatsRuntimeStore {
            collectorCount += 1
            return ServerStatsCollector(
                dependencies: ServerStatsCollectorDependencies(
                    makeOwnedConnection: { StatsTestConnection() },
                    makeSession: { _, _, _ in throw StatsTestError.incompatibleConnection },
                    makeAttemptID: UUID.init
                )
            )
        }
        let firstServerID = UUID()
        let secondServerID = UUID()

        let first = store.collector(for: firstServerID)
        let repeatedFirst = store.collector(for: firstServerID)
        let second = store.collector(for: secondServerID)

        XCTAssertTrue(first === repeatedFirst)
        XCTAssertFalse(first === second)
        XCTAssertEqual(collectorCount, 2)

        store.releaseCollector(for: firstServerID)
        let replacementFirst = store.collector(for: firstServerID)

        XCTAssertFalse(first === replacementFirst)
        XCTAssertEqual(collectorCount, 3)
    }

    @MainActor
    func testBackgroundStopsPausedStatsAndResumeUsesANewConnection() async throws {
        let factory = StatsTestSessionFactory(behaviors: [])
        let store = ServerStatsRuntimeStore { self.makeCollector(factory: factory) }
        let target = StatsTestTarget()
        let collector = store.collector(for: target.serverID)
        await collector.startCollecting(for: target)
        let first = try XCTUnwrap(factory.sessions.first)
        await first.runStarted.wait()
        XCTAssertTrue(store.isCollecting(for: target.serverID))
        collector.pauseCollecting()
        store.stopForBackground()
        XCTAssertNil(collector.activeAttempt)
        await first.disconnected.wait()
        await collector.startCollecting(for: target)
        XCTAssertEqual(factory.sessions.count, 2)
        XCTAssertTrue(store.isCollecting(for: target.serverID))
        store.stopForBackground()
        XCTAssertFalse(store.isCollecting(for: target.serverID))
    }

    @MainActor
    func testRuntimeStoreReleaseStopsOwnedSessionExactlyOnce() async throws {
        let runGate = StatsTestGate<Void>()
        let factory = StatsTestSessionFactory(behaviors: [.suspended(runGate)])
        let store = ServerStatsRuntimeStore {
            self.makeCollector(factory: factory)
        }
        let serverID = UUID()
        let collector = store.collector(for: serverID)

        await collector.startCollecting(for: StatsTestTarget(serverID: serverID))
        let session = try XCTUnwrap(factory.sessions.first)
        await session.runStarted.wait()

        store.releaseCollector(for: serverID)
        store.releaseCollector(for: serverID)

        await runGate.waitUntilCancelled()
        await session.disconnected.wait()
        XCTAssertEqual(session.disconnectCount, 1)
    }
}
