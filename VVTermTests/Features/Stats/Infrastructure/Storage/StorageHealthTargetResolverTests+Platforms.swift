import XCTest
@testable import VVTerm

extension StorageHealthTargetResolverTests {
    func testDarwinParserAcceptsOnlyExplicitWholeDiskIdentifiers() throws {
        let whole = try XCTUnwrap(StorageHealthTargetResolver.parseDarwinDiskInfo(
            marked(try plistString([
                "DeviceIdentifier": "/dev/disk12",
                "WholeDisk": true
            ]))
        ))
        let partition = try XCTUnwrap(StorageHealthTargetResolver.parseDarwinDiskInfo(
            marked(try plistString([
                "DeviceIdentifier": "disk12s1",
                "WholeDisk": true
            ]))
        ))

        XCTAssertEqual(whole.wholeDiskIdentifier, "disk12")
        XCTAssertNil(partition.wholeDiskIdentifier)
    }

    func testDarwinParserReturnsVirtualCapabilityOnlyForExplicitVirtualValues() throws {
        let virtual = try XCTUnwrap(StorageHealthTargetResolver.parseDarwinDiskInfo(
            marked(try plistString([
                "DeviceIdentifier": "disk7",
                "WholeDisk": true,
                "VirtualOrPhysical": "Virtual"
            ]))
        ))
        let diskImage = try XCTUnwrap(StorageHealthTargetResolver.parseDarwinDiskInfo(
            marked(try plistString([
                "DeviceIdentifier": "disk8",
                "WholeDisk": true,
                "MediaType": "Disk Image"
            ]))
        ))
        let unknown = try XCTUnwrap(StorageHealthTargetResolver.parseDarwinDiskInfo(
            marked(try plistString([
                "DeviceIdentifier": "disk9",
                "WholeDisk": true,
                "VirtualOrPhysical": "Unknown"
            ]))
        ))

        XCTAssertEqual(StorageHealthTargetResolver.darwinUnavailableReason(for: virtual), .virtualDevice)
        XCTAssertEqual(StorageHealthTargetResolver.darwinUnavailableReason(for: diskImage), .virtualDevice)
        XCTAssertNil(StorageHealthTargetResolver.darwinUnavailableReason(for: unknown))
    }

    func testDarwinResolutionCommandUsesPlistAndIsReadOnly() throws {
        let command = try XCTUnwrap(
            StorageHealthTargetResolver.darwinResolutionCommand(identifier: "/Volumes/User's Data")
        )
        XCTAssertTrue(command.contains("diskutil info -plist"))
        XCTAssertTrue(command.contains("User"))
        XCTAssertFalse(command.contains("User's Data"))
        assertReadOnly(command)
    }

    func testWindowsResolutionParsesOneBoundedDiskNumber() {
        XCTAssertEqual(
            StorageHealthTargetResolver.parseWindowsResolution(
                marked(#"{"DiskNumbers":[7]}"#),
                deviceID: deviceID
            ),
            singleTarget(.windows(diskNumber: 7))
        )
        XCTAssertEqual(
            StorageHealthTargetResolver.parseWindowsResolution(
                marked(#"{"DiskNumbers":[7,8]}"#),
                deviceID: deviceID
            ),
            .unavailable(.unmapped)
        )
        XCTAssertEqual(
            StorageHealthTargetResolver.parseWindowsResolution(
                marked(#"{"DiskNumbers":[4294967296]}"#),
                deviceID: deviceID
            ),
            .unavailable(.unmapped)
        )
        XCTAssertEqual(
            StorageHealthTargetResolver.parseWindowsResolution(
                marked(#"{"DiskNumbers":[true]}"#),
                deviceID: deviceID
            ),
            .unavailable(.unmapped)
        )
    }

    func testWindowsResolutionNormalizesCapabilityErrors() {
        XCTAssertEqual(
            StorageHealthTargetResolver.parseWindowsResolution(
                marked(#"{"ProbeError":"Access denied"}"#),
                deviceID: deviceID
            ),
            .unavailable(.permissionDenied)
        )
        XCTAssertEqual(
            StorageHealthTargetResolver.parseWindowsResolution(
                marked(#"{"ProbeError":"Get-Volume was not found"}"#),
                deviceID: deviceID
            ),
            .unavailable(.toolMissing)
        )
    }

    func testWindowsResolutionScriptUsesNativeReadOnlyPipelineAndEscapesPaths() throws {
        let driveScript = try XCTUnwrap(StorageHealthTargetResolver.windowsResolutionScript(
            source: "C:\\",
            mountPoint: "C:\\"
        ))
        XCTAssertTrue(driveScript.contains("Get-Volume -DriveLetter 'C'"))
        XCTAssertTrue(driveScript.contains("Get-Partition"))
        XCTAssertTrue(driveScript.contains("Get-Disk"))
        assertReadOnly(driveScript)

        let pathScript = try XCTUnwrap(StorageHealthTargetResolver.windowsResolutionScript(
            source: #"\\?\Volume{user's-volume}\"#,
            mountPoint: ""
        ))
        XCTAssertTrue(pathScript.contains("user''s-volume"))
    }

    func testBSDResolutionMapsKnownDiskNamesAndRejectsAmbiguity() {
        XCTAssertEqual(
            StorageHealthTargetResolver.parseBSDResolution(
                marked("ada0 da1"),
                platform: .freebsd,
                source: "/dev/ada0p2",
                deviceID: deviceID
            ),
            singleTarget(.freeBSD(devicePath: "/dev/ada0"))
        )
        XCTAssertEqual(
            StorageHealthTargetResolver.parseBSDResolution(
                marked("sd0:abc wd1:def"),
                platform: .openbsd,
                source: "/dev/rsd0a",
                deviceID: deviceID
            ),
            singleTarget(.openBSD(devicePath: "/dev/sd0c"))
        )
        XCTAssertEqual(
            StorageHealthTargetResolver.parseBSDResolution(
                marked("wd1"),
                platform: .netbsd,
                source: "/dev/wd1e",
                deviceID: deviceID
            ),
            singleTarget(.netBSD(devicePath: "/dev/wd1d"))
        )
        XCTAssertEqual(
            StorageHealthTargetResolver.parseBSDResolution(
                marked("ada0 ada0p2"),
                platform: .freebsd,
                source: "/dev/ada0p2",
                deviceID: deviceID
            ),
            .unavailable(.unmapped)
        )
    }

    func testBSDResolutionCommandsUseReadOnlySysctlKeys() throws {
        let freeBSD = try XCTUnwrap(StorageHealthTargetResolver.bsdResolutionCommand(platform: .freebsd))
        let openBSD = try XCTUnwrap(StorageHealthTargetResolver.bsdResolutionCommand(platform: .openbsd))
        let netBSD = try XCTUnwrap(StorageHealthTargetResolver.bsdResolutionCommand(platform: .netbsd))

        XCTAssertTrue(freeBSD.contains("sysctl -n kern.disks"))
        XCTAssertTrue(openBSD.contains("sysctl -n hw.disknames"))
        XCTAssertTrue(netBSD.contains("sysctl -n hw.disknames"))
        for command in [freeBSD, openBSD, netBSD] {
            assertReadOnly(command)
        }
        XCTAssertNil(StorageHealthTargetResolver.bsdResolutionCommand(platform: .linux))
    }

    func volume(source: String, fileSystem: String) -> VolumeInfo {
        VolumeInfo(
            platform: .linux,
            mountPoint: "/data",
            source: source,
            fileSystem: fileSystem,
            used: 1,
            total: 2
        )
    }

    func singleTarget(
        _ kind: StorageHealthProbeTarget.Kind
    ) -> StorageHealthTargetResolution {
        .topology(StorageHealthResolvedTopology(
            kind: .physicalDevice,
            name: nil,
            findings: [],
            members: [.target(
                role: .data,
                StorageHealthProbeTarget(deviceID: deviceID, kind: kind),
                findings: []
            )]
        ))
    }

    func marked(_ payload: String) -> String {
        """
        \(StorageHealthTargetResolver.resolutionBeginMarker)
        \(payload)
        \(StorageHealthTargetResolver.resolutionEndMarker)
        """
    }

    func plistString(_ value: [String: Any]) throws -> String {
        let data = try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
        return try XCTUnwrap(String(data: data, encoding: .utf8))
    }

    func assertReadOnly(
        _ command: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let forbidden = [
            "sudo ", " smartctl -t", "mkfs", "diskpart", "Format-Volume",
            "Set-Disk", "Remove-Partition", "Initialize-Disk"
        ]
        for token in forbidden {
            XCTAssertFalse(command.localizedCaseInsensitiveContains(token), file: file, line: line)
        }
    }
}
