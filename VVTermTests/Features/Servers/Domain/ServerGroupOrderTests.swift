import Foundation
import Testing
@testable import VVTerm

struct ServerGroupOrderTests {
    @Test func movePreservesHiddenPositionsAndSurvivesAStorageRoundTrip() {
        let workspace = UUID()
        let other = Server(workspaceId: UUID(), name: "B", host: "b", username: "test")
        let a = Server(workspaceId: workspace, name: "A", host: "a", username: "test")
        let c = Server(workspaceId: workspace, name: "C", host: "c", username: "test")
        let d = Server(workspaceId: workspace, name: "D", host: "d", username: "test")
        let all = [d, c, other, a]
        var order = ServerGroupOrder()
        #expect(order.ordered(all) == [a, other, c, d])
        let movedAcrossWorkspaces = order.move(a.id, to: other.id, visible: all, all: all)
        #expect(!movedAcrossWorkspaces)
        let movedUp = order.move(d.id, to: a.id, visible: [a, d], all: all)
        #expect(movedUp)
        order = ServerGroupOrder(rawValue: order.rawValue)
        #expect(order.ordered(all) == [d, other, c, a])
        let new = Server(workspaceId: workspace, name: "Added", host: "new", username: "test")
        #expect(order.ordered([a, d, new]) == [d, a, new])
        let movedDown = order.move(d.id, to: a.id, visible: [a, d], all: all)
        #expect(movedDown)
        #expect(order.ordered(all) == [a, other, c, d])
    }

    @Test func nativeMovesPreserveHiddenServersAndRejectStaleDestinations() {
        let workspace = UUID()
        let servers = ["A", "B", "C", "D", "E"].map {
            Server(workspaceId: workspace, name: $0, host: $0, username: "test")
        }
        let visible = [servers[0], servers[2], servers[3], servers[4]]
        var order = ServerGroupOrder()
        let sources = [servers[0].id, servers[2].id]
        let movedToEnd = order.move(sources, before: nil, visible: visible, all: servers)
        #expect(movedToEnd)
        #expect(order.ordered(servers).map(\.name) == ["D", "B", "E", "A", "C"])
        let movedToHidden = order.move(sources, before: servers[1].id, visible: visible, all: servers)
        #expect(!movedToHidden)
        let movedUnknown = order.move([UUID()], before: nil, visible: visible, all: servers)
        #expect(!movedUnknown)
        let movedToStart = order.move(sources, before: servers[3].id, visible: visible, all: servers)
        #expect(movedToStart)
        #expect(order.ordered(servers) == servers)
    }
}
