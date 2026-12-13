import XCTest
@testable import VVTerm

extension StorageHealthParserTests {
    func testDarwinPlistPartialMetadataRemainsNonAlarming() throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["MediaName": "USB Bridge", "SMARTStatus": "Not Supported"],
            format: .xml,
            options: 0
        )

        let report = try report(from: StorageHealthParser.parseDarwinPlist(data, deviceID: deviceID))

        XCTAssertEqual(report.state, .unknown)
        XCTAssertTrue(report.attributes.contains { $0.key == "device.model" })
    }

    func testWindowsNativeParserNormalizesHealthAndIgnoresSerialAndPaths() throws {
        let output = #"""
        {
          "FriendlyName": "Example NVMe",
          "BusType": "NVMe",
          "HealthStatus": "Healthy",
          "OperationalStatus": ["OK"],
          "PhysicalHealthStatus": "Warning",
          "PhysicalOperationalStatus": ["Predictive Failure"],
          "Temperature": 43,
          "TemperatureMax": 70,
          "Wear": 12,
          "PowerOnHours": 500,
          "ReadErrorsCorrected": 3,
          "ReadErrorsUncorrected": 1,
          "WriteErrorsCorrected": 4,
          "WriteErrorsUncorrected": 0,
          "StartStopCycleCount": 5,
          "LoadUnloadCycleCount": 6,
          "SerialNumber": "SECRET-SERIAL",
          "Path": "\\\\?\\scsi#disk"
        }
        """#

        let report = try report(from: StorageHealthParser.parseWindowsNativeJSON(output, deviceID: deviceID))

        XCTAssertEqual(report.state, .warning)
        XCTAssertEqual(report.metrics.temperatureCelsius, 43)
        XCTAssertEqual(report.metrics.percentageUsed, 12)
        XCTAssertEqual(report.metrics.readErrorsUncorrected, 1)
        XCTAssertFalse(report.attributes.contains { attribute in
            attribute.key.localizedCaseInsensitiveContains("serial")
                || attribute.key.localizedCaseInsensitiveContains("path")
                || attribute.value == .text("SECRET-SERIAL")
        })
    }

    func testWindowsProbePermissionFailureIsTyped() {
        XCTAssertEqual(
            StorageHealthParser.parseWindowsNativeJSON(
                #"{"ProbeError":"Access is denied"}"#,
                deviceID: deviceID
            ),
            .unavailable(.permissionDenied)
        )
    }

    func testBSDMetadataParserWhitelistsDisplayFields() throws {
        let output = """
        Geom name: ada0
        Name: /dev/ada0
        Mediasize: 1000204886016 (932G)
        Sectorsize: 512
        descr: Example SSD
        ident: SECRET-SERIAL
        duid: SECRET-DUID
        rotationrate: 0
        """

        let report = try report(from: StorageHealthParser.parseBSDMetadata(output, deviceID: deviceID))

        XCTAssertEqual(report.state, .unknown)
        XCTAssertTrue(report.attributes.contains { $0.key == "device.model" })
        XCTAssertTrue(report.attributes.contains { $0.key == "device.media_size" })
        XCTAssertFalse(report.attributes.contains { attribute in
            attribute.key.contains("ident")
                || attribute.key.contains("duid")
                || attribute.value == .text("SECRET-SERIAL")
                || attribute.value == .text("SECRET-DUID")
                || attribute.value == .text("/dev/ada0")
        })
    }

    func testMergedReportUsesWorstStateAndCompletesMissingMetrics() throws {
        var nativeMetrics = StorageHealthMetrics()
        nativeMetrics.temperatureCelsius = 35
        let native = StorageHealthReport(
            deviceID: deviceID,
            state: .healthy,
            metrics: nativeMetrics,
            sources: [.windowsStorage]
        )
        var smartMetrics = StorageHealthMetrics()
        smartMetrics.percentageUsed = 8
        let smart = StorageHealthReport(
            deviceID: deviceID,
            state: .warning,
            metrics: smartMetrics,
            sources: [.smartctl]
        )

        let report = try report(from: StorageHealthParser.merged([.report(native), .report(smart)]))

        XCTAssertEqual(report.state, .warning)
        XCTAssertEqual(report.metrics.temperatureCelsius, 35)
        XCTAssertEqual(report.metrics.percentageUsed, 8)
        XCTAssertEqual(report.sources, [.windowsStorage, .smartctl])
    }

    func testReadOnlyProbeCommandsQuotePathsAndContainNoMutatingOperations() {
        let linux = StorageHealthProbe.linuxCommand(
            devicePath: "/dev/disk'quoted",
            isEMMC: true
        )
        XCTAssertTrue(linux.contains("/dev/disk"))
        XCTAssertTrue(linux.contains("quoted"))
        XCTAssertFalse(linux.contains("/dev/disk'quoted"))
        assertReadOnlyProbe(linux)

        let darwin = StorageHealthProbe.darwinCommand(
            nativeIdentifier: "/Volumes/O'Brien",
            smartctlDevicePath: "/dev/disk9"
        )
        XCTAssertTrue(darwin.contains("/Volumes/O"))
        XCTAssertTrue(darwin.contains("Brien"))
        XCTAssertFalse(darwin.contains("/Volumes/O'Brien"))
        assertReadOnlyProbe(darwin)

        for platform in [
            StorageHealthProbe.BSDPlatform.freeBSD,
            .openBSD,
            .netBSD
        ] {
            assertReadOnlyProbe(StorageHealthProbe.bsdCommand(
                platform: platform,
                devicePath: "/dev/disk'quoted"
            ))
        }

        let windows = StorageHealthProbe.windowsScript(diskNumber: UInt32.max)
        XCTAssertTrue(windows.contains("Get-StorageReliabilityCounter -Disk $disk"))
        XCTAssertTrue(windows.contains("Get-PhysicalDisk"))
        XCTAssertFalse(windows.localizedCaseInsensitiveContains("SerialNumber"))
        assertReadOnlyProbe(windows)
    }

    func testCapabilityMirrorsResultState() {
        XCTAssertEqual(
            StorageDeviceHealthResult.unavailable(.networkVolume).capability,
            .unavailable(.networkVolume)
        )
        XCTAssertEqual(
            StorageDeviceHealthResult.report(StorageHealthReport(
                deviceID: deviceID,
                sources: [.smartctl]
            )).capability,
            .supported
        )
    }

    func report(
        from result: StorageDeviceHealthResult,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> StorageHealthReport {
        guard case .report(let report) = result else {
            XCTFail("Expected health report, got \(result)", file: file, line: line)
            throw TestError.expectedReport
        }
        return report
    }

    private func assertReadOnlyProbe(
        _ command: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let lowercased = command.lowercased()
        XCTAssertFalse(lowercased.contains("sudo"), file: file, line: line)
        XCTAssertFalse(lowercased.contains("smartctl -t"), file: file, line: line)
        XCTAssertFalse(lowercased.contains("reset-storagereliabilitycounter"), file: file, line: line)
        XCTAssertFalse(lowercased.contains("start-storage"), file: file, line: line)
        XCTAssertFalse(lowercased.contains("format-volume"), file: file, line: line)
        XCTAssertFalse(lowercased.contains("clear-disk"), file: file, line: line)
    }

    private enum TestError: Error {
        case expectedReport
    }
}
