import Foundation
import simd

enum FaceFilterPreset: String, CaseIterable, Identifiable {
    case original
    case smoothing
    case slimFace
    case babyFace
    case youthful
    case aging

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: return "原圖"
        case .smoothing: return "磨皮"
        case .slimFace: return "瘦臉"
        case .babyFace: return "嬰兒化"
        case .youthful: return "年輕化"
        case .aging: return "老化"
        }
    }
}

struct FaceFilterSettings: Equatable {
    var preset: FaceFilterPreset = .original
    var smoothing: Float = 0
    var slimFace: Float = 0
    var eyeEnlarge: Float = 0
    var age: Float = 0

    var isEnabled: Bool {
        preset != .original || smoothing > 0.01 || slimFace > 0.01 || eyeEnlarge > 0.01 || abs(age) > 0.01
    }

    var babyFaceStrength: Float {
        preset == .babyFace ? 1 : 0
    }

    mutating func apply(_ preset: FaceFilterPreset) {
        self.preset = preset
        switch preset {
        case .original:
            smoothing = 0
            slimFace = 0
            eyeEnlarge = 0
            age = 0
        case .smoothing:
            smoothing = 0.72
            slimFace = 0
            eyeEnlarge = 0
            age = 0
        case .slimFace:
            smoothing = 0.18
            slimFace = 0.78
            eyeEnlarge = 0
            age = 0
        case .babyFace:
            smoothing = 0.88
            slimFace = 0.22
            eyeEnlarge = 0.86
            age = -0.35
        case .youthful:
            smoothing = 0.62
            slimFace = 0.28
            eyeEnlarge = 0.32
            age = -0.7
        case .aging:
            smoothing = 0.08
            slimFace = 0
            eyeEnlarge = 0
            age = 0.82
        }
    }
}

struct FaceFilterLandmarks: Equatable {
    var hasFace = false
    var faceCenter = SIMD2<Float>(0.5, 0.5)
    var faceRadius = SIMD2<Float>(0.18, 0.24)
    var leftEye = SIMD2<Float>(0.42, 0.42)
    var rightEye = SIMD2<Float>(0.58, 0.42)
    var eyeRadius: Float = 0.045
    var mouth = SIMD2<Float>(0.5, 0.62)
    var jawLeft = SIMD2<Float>(0.36, 0.58)
    var jawRight = SIMD2<Float>(0.64, 0.58)
    var chin = SIMD2<Float>(0.5, 0.72)

    mutating func blend(toward other: FaceFilterLandmarks, alpha: Float) {
        let a = max(0, min(1, alpha))
        hasFace = other.hasFace
        guard other.hasFace else { return }
        faceCenter = mix(faceCenter, other.faceCenter, t: a)
        faceRadius = mix(faceRadius, other.faceRadius, t: a)
        leftEye = mix(leftEye, other.leftEye, t: a)
        rightEye = mix(rightEye, other.rightEye, t: a)
        eyeRadius = eyeRadius + (other.eyeRadius - eyeRadius) * a
        mouth = mix(mouth, other.mouth, t: a)
        jawLeft = mix(jawLeft, other.jawLeft, t: a)
        jawRight = mix(jawRight, other.jawRight, t: a)
        chin = mix(chin, other.chin, t: a)
    }

    private func mix(_ a: SIMD2<Float>, _ b: SIMD2<Float>, t: Float) -> SIMD2<Float> {
        a + (b - a) * t
    }
}

struct FaceFilterUniforms {
    var smoothing: Float = 0
    var slimFace: Float = 0
    var eyeEnlarge: Float = 0
    var age: Float = 0
    var babyFace: Float = 0
    var texelWidth: Float = 1
    var texelHeight: Float = 1
    var hasFace: Float = 0
    var faceCenter = SIMD2<Float>(0.5, 0.5)
    var faceRadius = SIMD2<Float>(0.18, 0.24)
    var leftEye = SIMD2<Float>(0.42, 0.42)
    var rightEye = SIMD2<Float>(0.58, 0.42)
    var eyeRadius: Float = 0.045
    var mouth = SIMD2<Float>(0.5, 0.62)
    var jawLeft = SIMD2<Float>(0.36, 0.58)
    var jawRight = SIMD2<Float>(0.64, 0.58)
    var chin = SIMD2<Float>(0.5, 0.72)
}
