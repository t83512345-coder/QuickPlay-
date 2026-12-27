import AVFoundation
import Combine
import CoreVideo
import Foundation
import Metal
import MetalKit
import QuartzCore
import Vision

@MainActor
final class FaceFilterController: ObservableObject {
    @Published var settings = FaceFilterSettings()
    @Published var showDrawer = false

    let renderer = FaceFilterRenderer()

    var isEnabled: Bool { settings.isEnabled }

    func applyPreset(_ preset: FaceFilterPreset) {
        settings.apply(preset)
        renderer.update(settings: settings)
    }

    func updateSmoothing(_ value: Float) {
        settings.smoothing = value
        settings.preset = .original
        renderer.update(settings: settings)
    }

    func updateSlimFace(_ value: Float) {
        settings.slimFace = value
        settings.preset = .original
        renderer.update(settings: settings)
    }

    func updateEyeEnlarge(_ value: Float) {
        settings.eyeEnlarge = value
        settings.preset = .original
        renderer.update(settings: settings)
    }

    func updateAge(_ value: Float) {
        settings.age = value
        settings.preset = .original
        renderer.update(settings: settings)
    }
}

final class FaceFilterRenderer: NSObject, MTKViewDelegate {
    private let visionQueue = DispatchQueue(label: "com.quickplay.face-vision", qos: .userInitiated)
    private let lock = NSLock()

    private var device: MTLDevice?
    private var commandQueue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var textureCache: CVMetalTextureCache?
    private var videoOutput: AVPlayerItemVideoOutput?
    private weak var playerItem: AVPlayerItem?
    private var displayLink: CADisplayLink?
    private weak var metalView: MTKView?

    private var settings = FaceFilterSettings()
    private var landmarks = FaceFilterLandmarks()
    private var fillsScreen = false
    private var frameIndex = 0
    private var visionBusy = false
    private var videoSize = CGSize(width: 1280, height: 720)

    func attach(to view: MTKView) {
        metalView = view
        if device == nil {
            setupMetal(for: view)
        }
        view.device = device
        view.delegate = self
        view.framebufferOnly = true
        view.colorPixelFormat = .bgra8Unorm
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = 30
        startDisplayLink()
    }

    func detach() {
        stopDisplayLink()
        detachVideoOutput()
        metalView?.delegate = nil
        metalView = nil
    }

    func bind(item: AVPlayerItem?) {
        if playerItem === item, videoOutput != nil { return }
        detachVideoOutput()
        guard let item else { return }
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: attrs)
        item.add(output)
        videoOutput = output
        playerItem = item
    }

    func update(settings: FaceFilterSettings) {
        lock.lock()
        self.settings = settings
        lock.unlock()
    }

    func updateFillMode(_ fillsScreen: Bool) {
        self.fillsScreen = fillsScreen
        metalView?.contentMode = fillsScreen ? .scaleAspectFill : .scaleAspectFit
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard settingsSnapshot().isEnabled else { return }
        guard let drawable = view.currentDrawable,
              let descriptor = view.currentRenderPassDescriptor,
              let commandQueue,
              let pipeline,
              let texture = currentTexture() else {
            return
        }

        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

        var uniforms = makeUniforms(textureWidth: texture.width, textureHeight: texture.height)
        guard let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            return
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<FaceFilterUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func setupMetal(for view: MTKView) {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        self.device = device
        commandQueue = device.makeCommandQueue()
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)

        guard let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "faceFilterVertex"),
              let fragment = library.makeFunction(name: "faceFilterFragment") else {
            return
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
        pipeline = try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    private func startDisplayLink() {
        stopDisplayLink()
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func step() {
        metalView?.draw()
    }

    private func currentTexture() -> MTLTexture? {
        guard let videoOutput, let textureCache else { return nil }
        let time = videoOutput.itemTime(forHostTime: CACurrentMediaTime())
        guard videoOutput.hasNewPixelBuffer(forItemTime: time) || frameIndex == 0 else {
            return lastTexture
        }
        guard let buffer = videoOutput.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else {
            return lastTexture
        }

        videoSize = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        maybeDetectFaces(buffer)

        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            buffer,
            nil,
            .bgra8Unorm,
            width,
            height,
            0,
            &cvTexture
        )
        guard status == kCVReturnSuccess, let cvTexture, let texture = CVMetalTextureGetTexture(cvTexture) else {
            return lastTexture
        }
        lastTexture = texture
        frameIndex += 1
        return texture
    }

    private var lastTexture: MTLTexture?

    private func maybeDetectFaces(_ buffer: CVPixelBuffer) {
        frameIndex += 1
        guard frameIndex % 3 == 0 else { return }
        lock.lock()
        let busy = visionBusy
        if !busy { visionBusy = true }
        lock.unlock()
        guard !busy else { return }

        visionQueue.async { [weak self] in
            guard let self else { return }
            let request = VNDetectFaceLandmarksRequest()
            let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:])
            try? handler.perform([request])
            let detected = Self.landmarks(from: request.results?.first, buffer: buffer)
            DispatchQueue.main.async {
                self.lock.lock()
                if detected.hasFace {
                    if self.landmarks.hasFace {
                        self.landmarks.blend(toward: detected, alpha: 0.38)
                    } else {
                        self.landmarks = detected
                    }
                } else {
                    self.landmarks.hasFace = false
                }
                self.visionBusy = false
                self.lock.unlock()
            }
        }
    }

    private func makeUniforms(textureWidth: Int, textureHeight: Int) -> FaceFilterUniforms {
        lock.lock()
        let settings = self.settings
        let landmarks = self.landmarks
        lock.unlock()

        var uniforms = FaceFilterUniforms()
        uniforms.smoothing = settings.smoothing
        uniforms.slimFace = settings.slimFace
        uniforms.eyeEnlarge = settings.eyeEnlarge
        uniforms.age = settings.age
        uniforms.babyFace = settings.babyFaceStrength
        uniforms.texelWidth = 1 / Float(max(textureWidth, 1))
        uniforms.texelHeight = 1 / Float(max(textureHeight, 1))
        uniforms.hasFace = landmarks.hasFace ? 1 : 0
        uniforms.faceCenter = landmarks.faceCenter
        uniforms.faceRadius = landmarks.faceRadius
        uniforms.leftEye = landmarks.leftEye
        uniforms.rightEye = landmarks.rightEye
        uniforms.eyeRadius = landmarks.eyeRadius
        uniforms.mouth = landmarks.mouth
        uniforms.jawLeft = landmarks.jawLeft
        uniforms.jawRight = landmarks.jawRight
        uniforms.chin = landmarks.chin
        return uniforms
    }

    private func settingsSnapshot() -> FaceFilterSettings {
        lock.lock()
        defer { lock.unlock() }
        return settings
    }

    private func detachVideoOutput() {
        if let videoOutput, let playerItem {
            playerItem.remove(videoOutput)
        }
        videoOutput = nil
        playerItem = nil
        lastTexture = nil
    }

    private static func landmarks(from observation: VNFaceObservation?, buffer: CVPixelBuffer) -> FaceFilterLandmarks {
        var result = FaceFilterLandmarks()
        guard let observation, let landmarks = observation.landmarks else { return result }
        result.hasFace = true

        let box = observation.boundingBox
        func convert(_ point: CGPoint) -> SIMD2<Float> {
            let x = Float(box.origin.x + point.x * box.size.width)
            let y = Float(1 - (box.origin.y + point.y * box.size.height))
            return SIMD2<Float>(x, y)
        }
        func average(_ region: VNFaceLandmarkRegion2D?) -> SIMD2<Float>? {
            guard let region, region.pointCount > 0 else { return nil }
            var sum = SIMD2<Float>(repeating: 0)
            for index in 0..<region.pointCount {
                sum += convert(region.normalizedPoints[index])
            }
            return sum / Float(region.pointCount)
        }

        let minX = Float(box.origin.x)
        let maxX = Float(box.origin.x + box.size.width)
        let minY = Float(1 - (box.origin.y + box.size.height))
        let maxY = Float(1 - box.origin.y)
        result.faceCenter = SIMD2<Float>((minX + maxX) * 0.5, (minY + maxY) * 0.5)
        result.faceRadius = SIMD2<Float>(max(0.08, (maxX - minX) * 0.52), max(0.10, (maxY - minY) * 0.58))

        if let left = average(landmarks.leftEye) { result.leftEye = left }
        if let right = average(landmarks.rightEye) { result.rightEye = right }
        result.eyeRadius = max(0.025, Float(box.size.width) * 0.09)
        if let mouth = average(landmarks.outerLips) { result.mouth = mouth }

        if let contour = landmarks.faceContour, contour.pointCount > 4 {
            let points = (0..<contour.pointCount).map { convert(contour.normalizedPoints[$0]) }
            result.jawLeft = points[max(0, contour.pointCount / 6)]
            result.jawRight = points[min(contour.pointCount - 1, contour.pointCount * 5 / 6)]
            result.chin = points[contour.pointCount / 2]
        } else {
            result.jawLeft = SIMD2<Float>(minX + 0.08 * (maxX - minX), maxY - 0.22 * (maxY - minY))
            result.jawRight = SIMD2<Float>(maxX - 0.08 * (maxX - minX), maxY - 0.22 * (maxY - minY))
            result.chin = SIMD2<Float>((minX + maxX) * 0.5, maxY - 0.04 * (maxY - minY))
        }
        _ = buffer
        return result
    }
}
