#if os(iOS)
import SwiftUI
import UIKit

/// A List header does not deliver SwiftUI drops. Give its title a local UIKit drag target.
struct ServerGroupDragHandle: UIViewRepresentable {
    let server: Server
    let toggle: () -> Void
    let move: (UUID) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.accessibilityTraits.insert(.header)
        button.addTarget(context.coordinator, action: #selector(Coordinator.tap), for: .touchUpInside)
        let drag = UIDragInteraction(delegate: context.coordinator)
        drag.isEnabled = true
        button.addInteraction(drag)
        button.addInteraction(UIDropInteraction(delegate: context.coordinator))
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.handle = self
        button.accessibilityLabel = server.name
        button.accessibilityIdentifier = "vvterm.sessions.server.\(server.id)"
    }

    final class Coordinator: NSObject, UIDragInteractionDelegate, UIDropInteractionDelegate {
        var handle: ServerGroupDragHandle

        init(_ handle: ServerGroupDragHandle) { self.handle = handle }

        @objc func tap() { handle.toggle() }

        func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
            let item = UIDragItem(itemProvider: NSItemProvider(object: handle.server.name as NSString))
            item.localObject = handle.server.id
            item.previewProvider = { [weak self, weak view = interaction.view] in
                self?.sectionPreview(from: view).map { UIDragPreview(view: $0.view) }
            }
            return [item]
        }

        // List exposes its rows and headers as separate views. Lift the visible part
        // of their shared section, including any tabs below the handle.
        private func sectionPreview(from handle: UIView?) -> UITargetedDragPreview? {
            guard let handle, let window = handle.window else { return nil }
            let ancestors = sequence(first: handle, next: { $0.superview })
            guard let list = ancestors.first(where: { $0 is UICollectionView }) as? UICollectionView,
                  let attributes = list.collectionViewLayout.layoutAttributesForElements(in: list.bounds) else { return nil }
            let title = handle.convert(handle.bounds, to: list)
            let center = CGPoint(x: title.midX, y: title.midY)
            guard let header = attributes.first(where: { $0.frame.contains(center) }) else { return nil }
            let section = attributes.filter { $0.indexPath.section == header.indexPath.section }
            let visible = section.reduce(header.frame) { $0.union($1.frame) }.intersection(list.bounds)
            let rect = list.convert(visible, to: window).intersection(window.bounds)
            guard !rect.isEmpty,
                  let snapshot = window.resizableSnapshotView(from: rect, afterScreenUpdates: false, withCapInsets: .zero) else { return nil }
            let target = UIDragPreviewTarget(container: window, center: CGPoint(x: rect.midX, y: rect.midY))
            return UITargetedDragPreview(view: snapshot, parameters: UIDragPreviewParameters(), target: target)
        }

        func dragInteraction(_ interaction: UIDragInteraction, previewForLifting item: UIDragItem,
                             session: UIDragSession) -> UITargetedDragPreview? {
            sectionPreview(from: interaction.view)
        }

        func dragInteraction(_ interaction: UIDragInteraction, sessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool {
            true
        }

        func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
            session.localDragSession != nil && session.items.first?.localObject is UUID
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
            UIDropProposal(operation: .move)
        }

        func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
            guard let source = session.items.first?.localObject as? UUID else { return }
            _ = handle.move(source)
        }
    }
}
#endif
