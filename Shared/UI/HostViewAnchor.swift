import SwiftUI
import UIKit

struct HostViewAnchor: UIViewRepresentable {
    var onResolve: (UIView) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        DispatchQueue.main.async {
            onResolve(view)
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        DispatchQueue.main.async {
            onResolve(uiView)
        }
    }
}

enum OrientationHelper {
    static func request(_ mask: UIInterfaceOrientationMask, from view: UIView?) {
        guard let scene = view?.window?.windowScene else { return }
        if #available(iOS 16.0, *) {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        }
    }
}
