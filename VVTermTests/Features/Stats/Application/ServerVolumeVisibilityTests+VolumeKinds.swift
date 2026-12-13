import XCTest
@testable import VVTerm

extension ServerVolumeVisibilityTests {
    func testVolumeKindClassifiesContainerAndNetworkMounts() {
        XCTAssertEqual(
            VolumeKind.classify(source: "overlay", mountPoint: "/var/lib/docker/overlay2/x", fileSystem: "overlay"),
            .container
        )
        XCTAssertEqual(
            VolumeKind.classify(source: "nas:/exports/media", mountPoint: "/media", fileSystem: "nfs4"),
            .network
        )
    }

    func testOverlayRootDefaultsVisibleAndRemainsEligibleForIndividualControl() {
        let serverID = UUID()
        let root = makeVolume(
            mountPoint: "/",
            source: "overlay",
            fileSystem: "overlay"
        )
        let docker = makeVolume(
            mountPoint: "/var/lib/docker/overlay2/x/merged",
            source: "overlay",
            fileSystem: "overlay"
        )
        let store = makeStore()

        XCTAssertEqual(VolumeVisibilityPolicy.containerVolumeIDs(in: [root, docker]), [docker.identity])
        XCTAssertEqual(
            store.hiddenVolumeIDs(for: serverID, volumes: [root, docker]),
            [docker.identity]
        )

        store.setVolume(root, isVisible: false, for: serverID)

        XCTAssertEqual(
            store.hiddenVolumeIDs(for: serverID, volumes: [root, docker]),
            [root.identity, docker.identity]
        )
        XCTAssertEqual(store.preferences.visibilityOverrides(for: serverID), [root.identity: false])
    }

    func makeVolume(
        mountPoint: String,
        source: String = "/dev/disk0",
        fileSystem: String = "ext4",
        stableIdentifier: String? = nil
    ) -> VolumeInfo {
        VolumeInfo(
            platform: .linux,
            mountPoint: mountPoint,
            source: source,
            fileSystem: fileSystem,
            stableIdentifier: stableIdentifier,
            used: 400,
            total: 1_000
        )
    }

    func makeStore() -> ServerVolumeVisibilityStore {
        ServerVolumeVisibilityStore(
            persistence: UserDefaultsServerVolumeVisibilityPersistence(defaults: defaults)
        )
    }
}

@MainActor
final class ServerVolumeVisibilityPersistenceSpy:
    ServerVolumeVisibilityPreferencesPersisting {
    private let initial: ServerVolumeVisibilityPreferences
    private(set) var savedPreferences: [ServerVolumeVisibilityPreferences] = []

    init(initial: ServerVolumeVisibilityPreferences) {
        self.initial = initial
    }

    func loadPreferences() -> ServerVolumeVisibilityPreferences {
        initial
    }

    func savePreferences(_ preferences: ServerVolumeVisibilityPreferences) {
        savedPreferences.append(preferences)
    }
}

struct LegacyServerVolumeVisibilityPreferences: Encodable {
    let schemaVersion = 1
    let hiddenVolumeIDsByServer: [String: Set<VolumeIdentity>]
}
