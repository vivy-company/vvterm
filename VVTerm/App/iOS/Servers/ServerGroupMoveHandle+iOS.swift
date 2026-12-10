#if os(iOS)
import SwiftUI
import UIKit

/// Move the list cell directly so the section stays under the finger through release.
struct ServerGroupMoveHandle: UIViewRepresentable {
    let server: Server
    let toggle: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(toggle: toggle) }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.accessibilityTraits.insert(.header)
        button.addTarget(context.coordinator, action: #selector(Coordinator.tap), for: .touchUpInside)
        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.drag(_:)))
        press.minimumPressDuration = 0.35
        button.addGestureRecognizer(press)
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.toggle = toggle
        button.accessibilityLabel = server.name
        button.accessibilityIdentifier = "vvterm.sessions.server.\(server.id)"
    }

    final class Coordinator: NSObject {
        var toggle: () -> Void
        weak var list: UICollectionView?
        var offset = CGFloat.zero

        init(toggle: @escaping () -> Void) { self.toggle = toggle }

        @objc func tap() { toggle() }

        @objc func drag(_ press: UILongPressGestureRecognizer) {
            switch press.state {
            case .began:
                guard let view = press.view,
                      let list = sequence(first: view, next: { $0.superview })
                        .first(where: { $0 is UICollectionView }) as? UICollectionView else { return }
                let point = press.location(in: list)
                guard let index = list.indexPathForItem(at: point),
                      let item = list.layoutAttributesForItem(at: index),
                      list.beginInteractiveMovementForItem(at: index) else { return }
                self.list = list
                offset = item.center.y - point.y
            case .changed:
                guard let list else { return }
                list.updateInteractiveMovementTargetPosition(
                    CGPoint(x: list.bounds.midX, y: press.location(in: list).y + offset)
                )
            case .ended:
                list?.endInteractiveMovement()
                list = nil
            case .cancelled, .failed:
                list?.cancelInteractiveMovement()
                list = nil
            default: break
            }
        }
    }
}
#endif
