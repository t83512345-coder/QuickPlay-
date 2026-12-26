import AVFoundation
import Foundation
import MediaToolbox

/// Captures live PCM from an `AVPlayerItem` through `MTAudioProcessingTap`.
/// HLS streams on iOS often never invoke the tap; callers should watch for silence and fall back.
final class PlayerAudioTap: @unchecked Sendable {
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    var onFirstBuffer: (() -> Void)?

    private var tap: MTAudioProcessingTap?
    private let lock = NSLock()
    private var format = AudioStreamBasicDescription()
    private var hasFormat = false
    private var didReceiveBuffer = false
    private let callbackQueue = DispatchQueue(label: "com.quickplay.audio-tap", qos: .userInitiated)

    deinit {
        tap = nil
    }

    @MainActor
    func attach(to item: AVPlayerItem) async -> String? {
        detach(from: item)
        didReceiveBuffer = false

        let ready = await waitUntilReady(item)
        if item.status == .failed {
            return item.error?.localizedDescription ?? "播放器尚未就緒，無法擷取音訊。"
        }
        if !ready {
            return "播放器尚未進入可播放狀態，暫時無法辨識音軌。"
        }

        guard let audioTrack = await waitForAudioTrack(item) else {
            return "無音訊軌道"
        }

        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque()),
            init: audioTapInit,
            finalize: audioTapFinalize,
            prepare: audioTapPrepare,
            unprepare: audioTapUnprepare,
            process: audioTapProcess
        )

        // Xcode 16 / Swift 6.0 still imports tapOut as Unmanaged.
        // Xcode 26 / Swift 6.2 marks the parameter as retained and returns MTAudioProcessingTap? directly.
        #if compiler(>=6.2)
        var created: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &created
        )
        guard status == noErr, let created else { return "無法建立即時音訊擷取。" }
        let retained = created
        #else
        var created: Unmanaged<MTAudioProcessingTap>?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &created
        )
        guard status == noErr, let created else { return "無法建立即時音訊擷取。" }
        let retained = created.takeRetainedValue()
        #endif

        let params = AVMutableAudioMixInputParameters(track: audioTrack)
        params.audioTapProcessor = retained
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        item.audioMix = mix
        tap = retained
        return nil
    }

    @MainActor
    private func waitUntilReady(_ item: AVPlayerItem) async -> Bool {
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            switch item.status {
            case .readyToPlay:
                return true
            case .failed:
                return false
            default:
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        }
        return item.status == .readyToPlay
    }

    @MainActor
    private func waitForAudioTrack(_ item: AVPlayerItem) async -> AVAssetTrack? {
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline {
            let asset = await item.asset
            if let track = try? await asset.loadTracks(withMediaType: .audio).first {
                return track
            }
            if let track = item.tracks.compactMap(\.assetTrack).first(where: { $0.mediaType == .audio }) {
                return track
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        let asset = await item.asset
        return try? await asset.loadTracks(withMediaType: .audio).first
    }

    @MainActor
    func detach(from item: AVPlayerItem? = nil) {
        item?.audioMix = nil
        tap = nil
        lock.lock()
        hasFormat = false
        lock.unlock()
    }

    fileprivate func storeFormat(_ asbd: AudioStreamBasicDescription) {
        lock.lock()
        format = asbd
        hasFormat = true
        lock.unlock()
    }

    fileprivate func handleProcess(
        bufferList: UnsafeMutablePointer<AudioBufferList>,
        frames: CMItemCount
    ) {
        lock.lock()
        let asbd = format
        let ready = hasFormat
        lock.unlock()
        guard ready, frames > 0 else { return }
        guard let pcm = AudioPCM.makePCMBuffer(from: bufferList, format: asbd, frames: frames),
              let copied = AudioPCM.copyBuffer(pcm) else {
            return
        }

        callbackQueue.async { [weak self] in
            guard let self else { return }
            if !self.didReceiveBuffer {
                self.didReceiveBuffer = true
                self.onFirstBuffer?()
            }
            self.onBuffer?(copied)
        }
    }
}

private func audioTapSelf(_ tap: MTAudioProcessingTap) -> PlayerAudioTap {
    Unmanaged<PlayerAudioTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
}

private let audioTapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, tapStorageOut in
    tapStorageOut.pointee = clientInfo
}

private let audioTapFinalize: MTAudioProcessingTapFinalizeCallback = { _ in }

private let audioTapPrepare: MTAudioProcessingTapPrepareCallback = { tap, _, processingFormat in
    audioTapSelf(tap).storeFormat(processingFormat.pointee)
}

private let audioTapUnprepare: MTAudioProcessingTapUnprepareCallback = { _ in }

private let audioTapProcess: MTAudioProcessingTapProcessCallback = {
    tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
    var timeRange = CMTimeRange.zero
    let status = MTAudioProcessingTapGetSourceAudio(
        tap,
        numberFrames,
        bufferListInOut,
        flagsOut,
        &timeRange,
        numberFramesOut
    )
    guard status == noErr else { return }
    audioTapSelf(tap).handleProcess(bufferList: bufferListInOut, frames: numberFramesOut.pointee)
}
