import AVFoundation
import MediaPlayer
import UIKit

enum BrightnessController {
    static var current: CGFloat {
        UIScreen.main.brightness
    }

    static func set(_ value: CGFloat) {
        UIScreen.main.brightness = min(max(value, 0.01), 1)
    }
}

final class SystemVolumeController {
    static let shared = SystemVolumeController()

    private let volumeView = MPVolumeView(frame: CGRect(x: -1200, y: -1200, width: 120, height: 40))
    private weak var slider: UISlider?

    private init() {
        volumeView.alpha = 0.01
        volumeView.isUserInteractionEnabled = false
        volumeView.clipsToBounds = true
    }

    func attach(to view: UIView) {
        if volumeView.superview !== view {
            volumeView.removeFromSuperview()
            view.addSubview(volumeView)
        }
        resolveSlider()
    }

    var current: Float {
        AVAudioSession.sharedInstance().outputVolume
    }

    func set(_ value: Float) {
        resolveSlider()
        slider?.value = min(max(value, 0), 1)
    }

    private func resolveSlider() {
        if slider != nil { return }
        slider = findSlider(in: volumeView)
    }

    private func findSlider(in view: UIView) -> UISlider? {
        if let slider = view as? UISlider {
            return slider
        }
        for subview in view.subviews {
            if let slider = findSlider(in: subview) {
                return slider
            }
        }
        return nil
    }
}
