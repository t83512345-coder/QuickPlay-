import SwiftUI
import UIKit

enum PlayerPanAxis {
    case horizontal
    case verticalLeft
    case verticalRight
}

struct PlayerGestureView: UIViewRepresentable {
    var isLocked: Bool
    var onSingleTap: () -> Void
    var onDoubleTapLeft: () -> Void
    var onDoubleTapRight: () -> Void
    var onPanBegan: (PlayerPanAxis) -> Void
    var onPanChanged: (PlayerPanAxis, CGPoint, CGSize) -> Void
    var onPanEnded: (PlayerPanAxis) -> Void
    var onLongPressBegan: () -> Void
    var onLongPressEnded: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = false
        SystemVolumeController.shared.attach(to: view)

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = context.coordinator

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        singleTap.delegate = context.coordinator

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator

        let longPress = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.35
        longPress.allowableMovement = 12
        longPress.delegate = context.coordinator

        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(singleTap)
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(longPress)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
        SystemVolumeController.shared.attach(to: uiView)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PlayerGestureView
        private var lockedAxis: PlayerPanAxis?
        private var panStartPoint: CGPoint = .zero
        private let axisLockThreshold: CGFloat = 9

        init(parent: PlayerGestureView) {
            self.parent = parent
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            parent.onSingleTap()
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard !parent.isLocked, let view = gesture.view else { return }
            let x = gesture.location(in: view).x
            if x < view.bounds.midX {
                parent.onDoubleTapLeft()
            } else {
                parent.onDoubleTapRight()
            }
        }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard !parent.isLocked, let view = gesture.view else { return }
            let translation = gesture.translation(in: view)
            let size = view.bounds.size

            switch gesture.state {
            case .began:
                lockedAxis = nil
                panStartPoint = gesture.location(in: view)
            case .changed:
                if lockedAxis == nil {
                    let distance = hypot(translation.x, translation.y)
                    guard distance >= axisLockThreshold else { return }
                    if abs(translation.x) >= abs(translation.y) {
                        lockedAxis = .horizontal
                    } else if panStartPoint.x < view.bounds.midX {
                        lockedAxis = .verticalLeft
                    } else {
                        lockedAxis = .verticalRight
                    }
                    if let lockedAxis {
                        parent.onPanBegan(lockedAxis)
                    }
                }
                if let lockedAxis {
                    parent.onPanChanged(lockedAxis, translation, size)
                }
            case .ended, .cancelled, .failed:
                if let lockedAxis {
                    parent.onPanEnded(lockedAxis)
                }
                lockedAxis = nil
            default:
                break
            }
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard !parent.isLocked else { return }
            switch gesture.state {
            case .began:
                parent.onLongPressBegan()
            case .ended, .cancelled, .failed:
                parent.onLongPressEnded()
            default:
                break
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            false
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if parent.isLocked {
                return gestureRecognizer is UITapGestureRecognizer && (gestureRecognizer as? UITapGestureRecognizer)?.numberOfTapsRequired == 1
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if touch.view is UIControl {
                return false
            }
            return true
        }
    }
}
