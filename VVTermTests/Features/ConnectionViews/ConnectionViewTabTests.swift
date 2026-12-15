import XCTest
@testable import VVTerm

final class ConnectionViewTabTests: XCTestCase {
    func testDirectRexOffersOnlyTerminalEvenWhenItIsHiddenGlobally() {
        let settings = ConnectionViewTabConfiguration(
            order: [.stats, .files, .terminal], visibleTabs: [.stats, .files], defaultTab: .stats
        )
        let direct = settings.forConnection(.rex)
        XCTAssertEqual(direct.orderedVisibleTabs, [.terminal])
        XCTAssertEqual(direct.defaultTab, .terminal)
        for selection in ConnectionViewTabID.allCases {
            XCTAssertEqual(direct.effectiveView(for: selection), .terminal)
        }
        XCTAssertEqual(settings.forConnection(.rexSSH), settings)
        XCTAssertEqual(settings.forConnection(.standard), settings)
    }

    func testRawValuesPreserveStoredTabIdentifiers() throws {
        XCTAssertEqual(ConnectionViewTabID.stats.rawValue, "stats")
        XCTAssertEqual(ConnectionViewTabID.terminal.rawValue, "terminal")
        XCTAssertEqual(ConnectionViewTabID.files.rawValue, "files")

        let data = try JSONEncoder().encode(ConnectionViewTabID.allCases)
        let decoded = try JSONDecoder().decode([ConnectionViewTabID].self, from: data)

        XCTAssertEqual(decoded, ConnectionViewTabID.allCases)
    }

    func testConfigurationRepairsDuplicateOrderAndAppliesPlatformVisibility() {
        let configuration = ConnectionViewTabConfiguration(
            order: [.files, .files],
            visibleTabs: [],
            defaultTab: .terminal
        )

        XCTAssertEqual(configuration.order, [.files, .stats, .terminal])
        #if os(macOS)
        XCTAssertTrue(configuration.visibleTabs.isEmpty)
        #else
        XCTAssertEqual(configuration.visibleTabs, Set(ConnectionViewTabID.allCases))
        #endif
        XCTAssertEqual(configuration.defaultTab, .terminal)
    }

    func testConfigurationDecodingEnforcesInvariants() throws {
        let data = Data(
            #"{"order":["files","files"],"visibleTabs":[],"defaultTab":"terminal"}"#.utf8
        )

        let configuration = try JSONDecoder().decode(ConnectionViewTabConfiguration.self, from: data)

        XCTAssertEqual(configuration.order, [.files, .stats, .terminal])
        #if os(macOS)
        XCTAssertTrue(configuration.visibleTabs.isEmpty)
        XCTAssertEqual(configuration.defaultTab, .terminal)
        #else
        XCTAssertEqual(configuration.visibleTabs, Set(ConnectionViewTabID.allCases))
        XCTAssertEqual(configuration.effectiveDefaultTab, .terminal)
        #endif
    }
}
