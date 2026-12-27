import AVFoundation
import MetalKit
import SwiftUI

struct FaceFilterMetalView: UIViewRepresentable {
    let player: AVPlayer
    var fillsScreen: Bool
    @ObservedObject var controller: FaceFilterController

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.backgroundColor = .black
        view.isOpaque = true
        controller.renderer.attach(to: view)
        controller.renderer.bind(item: player.currentItem)
        controller.renderer.update(settings: controller.settings)
        controller.renderer.updateFillMode(fillsScreen)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        controller.renderer.bind(item: player.currentItem)
        controller.renderer.update(settings: controller.settings)
        controller.renderer.updateFillMode(fillsScreen)
        SystemVolumeController.shared.attach(to: uiView)
    }

    static func dismantleUIView(_ uiView: MTKView, coordinator: ()) {
        uiView.delegate = nil
    }
}

struct FaceFilterDrawer: View {
    @ObservedObject var controller: FaceFilterController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("即時人臉濾鏡", systemImage: "wand.and.stars")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                Spacer()
                Button("完成") {
                    controller.showDrawer = false
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(FaceFilterPreset.allCases) { preset in
                        Button {
                            controller.applyPreset(preset)
                        } label: {
                            Text(preset.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    controller.settings.preset == preset ? Color.accentColor : Color.white.opacity(0.14),
                                    in: Capsule()
                                )
                        }
                    }
                }
            }

            sliderRow(title: "磨皮", value: controller.settings.smoothing) { controller.updateSmoothing($0) }
            sliderRow(title: "瘦臉", value: controller.settings.slimFace) { controller.updateSlimFace($0) }
            sliderRow(title: "大眼", value: controller.settings.eyeEnlarge) { controller.updateEyeEnlarge($0) }
            ageSlider
        }
        .padding(14)
        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private func sliderRow(title: String, value: Float, onChange: @escaping (Float) -> Void) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 36, alignment: .leading)
            Slider(
                value: Binding(
                    get: { Double(value) },
                    set: { onChange(Float($0)) }
                ),
                in: 0...1
            )
            .tint(.white)
            Text("\(Int((value * 100).rounded()))")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.8))
                .frame(width: 28, alignment: .trailing)
        }
    }

    private var ageSlider: some View {
        HStack(spacing: 10) {
            Text("年齡感")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 36, alignment: .leading)
            Slider(
                value: Binding(
                    get: { Double(controller.settings.age) },
                    set: { controller.updateAge(Float($0)) }
                ),
                in: -1...1
            )
            .tint(.white)
            Text(ageLabel(controller.settings.age))
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white.opacity(0.8))
                .frame(width: 36, alignment: .trailing)
        }
    }

    private func ageLabel(_ value: Float) -> String {
        if value < -0.15 { return "年輕" }
        if value > 0.15 { return "老化" }
        return "自然"
    }
}
