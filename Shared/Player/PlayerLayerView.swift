import AVFoundation
import SwiftUI
import UIKit

final class PlayerLayerContainerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    var player: AVPlayer? {
        get { playerLayer.player }
        set { playerLayer.player = newValue }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspect
    }
}

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    var fillsScreen: Bool
    var onLayerReady: (AVPlayerLayer) -> Void

    func makeUIView(context: Context) -> PlayerLayerContainerView {
        let view = PlayerLayerContainerView()
        view.player = player
        view.playerLayer.videoGravity = fillsScreen ? .resizeAspectFill : .resizeAspect
        DispatchQueue.main.async {
            onLayerReady(view.playerLayer)
        }
        return view
    }

    func updateUIView(_ uiView: PlayerLayerContainerView, context: Context) {
        if uiView.player !== player {
            uiView.player = player
        }
        uiView.playerLayer.videoGravity = fillsScreen ? .resizeAspectFill : .resizeAspect
        onLayerReady(uiView.playerLayer)
        SystemVolumeController.shared.attach(to: uiView)
    }
}
