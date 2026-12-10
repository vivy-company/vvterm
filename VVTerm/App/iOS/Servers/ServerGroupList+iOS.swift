#if os(iOS)
import SwiftUI
import UIKit

/// Move one self-sizing cell per server. The tabs inside it keep their own menus and swipe actions.
@available(iOS 27, *)
struct ServerGroupList<Content: View>: UIViewControllerRepresentable {
    let servers: [Server]
    let move: (UUID, UUID?) -> Void
    @ViewBuilder let content: (Server) -> Content

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        let inherited = context.environment
        controller.update(servers: servers, move: move) { server in
            AnyView(content(server).modifier(ColumnEnvironment(inherited: inherited)))
        }
    }

    final class Controller: UICollectionViewController {
        private var servers: [Server] = []
        private var move: ((UUID, UUID?) -> Void)?
        private var render: ((Server) -> AnyView)?

        init() {
            let layout = UICollectionViewCompositionalLayout { _, _ in
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(100))
                let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
                let section = NSCollectionLayoutSection(group: group)
                // Scroll the last action clear of the floating buttons while drawing rows behind them.
                let bottom = ServerListScreen.floatingButtonSize + ServerListScreen.floatingButtonBottomPadding
                section.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 20, bottom: bottom, trailing: 20)
                section.interGroupSpacing = 20
                return section
            }
            super.init(collectionViewLayout: layout)
            installsStandardGestureForInteractiveMovement = false
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func viewDidLoad() {
            super.viewDidLoad()
            collectionView.register(GroupCell.self, forCellWithReuseIdentifier: GroupCell.reuseID)
            collectionView.selfSizingInvalidation = .enabledIncludingConstraints
            collectionView.backgroundColor = .clear
            collectionView.alwaysBounceVertical = true
            collectionView.keyboardDismissMode = .interactive
        }

        func update(servers newServers: [Server], move: @escaping (UUID, UUID?) -> Void,
                    render: @escaping (Server) -> AnyView) {
            self.move = move
            self.render = render
            if !servers.elementsEqual(newServers, by: { $0.id == $1.id }) {
                collectionView.cancelInteractiveMovement()
                servers = newServers
                collectionView.reloadData()
                return
            }
            servers = newServers
            for index in collectionView.indexPathsForVisibleItems where servers.indices.contains(index.item) {
                if let cell = collectionView.cellForItem(at: index) as? GroupCell {
                    configure(cell, server: servers[index.item])
                }
            }
        }

        private func configure(_ cell: GroupCell, server: Server) {
            guard let content = render?(server) else { return }
            cell.display(content, in: self)
        }

        override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            servers.count
        }

        override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: GroupCell.reuseID, for: indexPath) as! GroupCell
            configure(cell, server: servers[indexPath.item])
            return cell
        }

        override func collectionView(_ collectionView: UICollectionView, moveItemAt source: IndexPath, to destination: IndexPath) {
            let server = servers.remove(at: source.item)
            servers.insert(server, at: destination.item)
            move?(server.id, servers.dropFirst(destination.item + 1).first?.id)
        }
    }
}

/// A separate SwiftUI root prevents UIKit from collecting all tab actions into the server cell.
@available(iOS 27, *)
private final class GroupCell: UICollectionViewCell {
    static let reuseID = "ServerGroup"
    private var host: UIHostingController<AnyView>?

    func display(_ content: AnyView, in parent: UIViewController) {
        if let host {
            host.rootView = content
            return
        }
        let host = UIHostingController(rootView: content)
        host.sizingOptions = .intrinsicContentSize
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        parent.addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: contentView.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
        host.didMove(toParent: parent)
        self.host = host
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        host?.willMove(toParent: nil)
        host?.view.removeFromSuperview()
        host?.removeFromParent()
        host = nil
    }
}
#endif
