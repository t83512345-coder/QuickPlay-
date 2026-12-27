import AVFoundation
import Foundation

final class BundledWhisperRecognizer {
    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let queue = DispatchQueue(label: "com.quickplay.bundled-whisper", qos: .userInitiated)
    private var languageCode: String?
    private var pending: [Float] = []
    private var running = false
    private var busy = false
    private var context: OpaquePointer?

    deinit {
        stop()
    }

    func start(languageCode: String?) throws {
        stop()
        guard BundledWhisperSupport.canUseBundledWhisper, let modelURL = BundledWhisperSupport.modelURL else {
            throw SubtitleRuntimeError.speechUnavailable
        }
        self.languageCode = languageCode
        pending.removeAll(keepingCapacity: true)
        running = true

        var loaded: OpaquePointer?
        queue.sync {
            loaded = Self.createContext(path: modelURL.path)
        }
        guard loaded != nil else {
            running = false
            throw SubtitleRuntimeError.audioUnavailable("無法載入內建 Whisper 模型。")
        }
        context = loaded
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard running else { return }
        guard let samples = Self.floatSamples(from: buffer), !samples.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, self.running else { return }
            self.pending.append(contentsOf: samples)
            self.drainIfNeeded()
        }
    }

    func stop() {
        running = false
        queue.sync {
            pending.removeAll()
            busy = false
            if let context {
                Self.destroyContext(context)
            }
            context = nil
        }
    }

    private func drainIfNeeded() {
        let minSamples = Int(AudioPCM.whisperSampleRate * 2.8)
        guard !busy, pending.count >= minSamples else { return }
        let take = min(pending.count, Int(AudioPCM.whisperSampleRate * 4.2))
        let chunk = Array(pending.prefix(take))
        pending.removeFirst(min(pending.count, Int(Double(take) * 0.72)))
        busy = true
        let language = languageCode
        let ctx = context
        queue.async { [weak self] in
            guard let self else { return }
            let text = Self.transcribe(context: ctx, samples: chunk, language: language)
            DispatchQueue.main.async {
                let cues = Self.cues(from: text)
                if let latest = cues.last, !latest.isEmpty {
                    self.onPartial?(latest)
                    self.onFinal?(latest)
                }
                self.queue.async {
                    self.busy = false
                    if self.running {
                        self.drainIfNeeded()
                    }
                }
            }
        }
    }

    private static func floatSamples(from buffer: AVAudioPCMBuffer) -> [Float]? {
        if let converted = AudioPCM.convertToWhisperFloat32(buffer),
           let channel = converted.floatChannelData {
            let count = Int(converted.frameLength)
            return Array(UnsafeBufferPointer(start: channel[0], count: count))
        }
        if let converted = AudioPCM.convertToWhisperPCM(buffer),
           let channel = converted.int16ChannelData {
            let count = Int(converted.frameLength)
            return (0..<count).map { Float(channel[0][$0]) / 32768.0 }
        }
        return nil
    }

    #if !QUICKPLAY_EXTENSION
    private static func createContext(path: String) -> OpaquePointer? {
        path.withCString { QPWhisperCreate($0) }
    }

    private static func destroyContext(_ context: OpaquePointer) {
        QPWhisperDestroy(context)
    }

    private static func transcribe(context: OpaquePointer?, samples: [Float], language: String?) -> String? {
        guard let context, !samples.isEmpty else { return nil }
        let cString: UnsafeMutablePointer<CChar>? = samples.withUnsafeBufferPointer { buffer in
            if let language, !language.isEmpty {
                return language.withCString { lang in
                    QPWhisperTranscribe(context, buffer.baseAddress, Int32(buffer.count), lang)
                }
            }
            return QPWhisperTranscribe(context, buffer.baseAddress, Int32(buffer.count), nil)
        }
        guard let cString else { return nil }
        defer { free(cString) }
        let text = String(cString: cString).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
    #else
    private static func createContext(path: String) -> OpaquePointer? { nil }
    private static func destroyContext(_ context: OpaquePointer) {}
    private static func transcribe(context: OpaquePointer?, samples: [Float], language: String?) -> String? { nil }
    #endif

    private static func cues(from text: String?) -> [String] {
        guard let text, !text.isEmpty else { return [] }
        return text
            .split(whereSeparator: \.isNewline)
            .flatMap { SubtitleCueFormatter.sentences(from: String($0)) }
            .map { SubtitleCueFormatter.trimmedCue($0) }
            .filter { !$0.isEmpty }
    }
}
