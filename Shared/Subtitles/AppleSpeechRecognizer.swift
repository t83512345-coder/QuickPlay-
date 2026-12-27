import AVFoundation
import Foundation
import Speech

final class AppleSpeechRecognizer: NSObject {
    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var localeIdentifier = "en-US"
    private var restartTask: Task<Void, Never>?
    private var pauseTask: Task<Void, Never>?
    private var usingOnDevice = true
    private let lock = NSLock()
    private var running = false
    private var lastCue = ""

    func start(localeIdentifier: String) async throws {
        stop()
        self.localeIdentifier = localeIdentifier

        let authorized = await requestAuthorization()
        guard authorized else { throw SubtitleRuntimeError.speechDenied }

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)), recognizer.isAvailable else {
            throw SubtitleRuntimeError.speechUnavailable
        }
        self.recognizer = recognizer
        usingOnDevice = recognizer.supportsOnDeviceRecognition
        running = true
        try beginTask()
        scheduleRestart()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let request = self.request
        let isRunning = running
        lock.unlock()
        guard isRunning else { return }
        request?.append(buffer)
    }

    func stop() {
        running = false
        restartTask?.cancel()
        restartTask = nil
        pauseTask?.cancel()
        pauseTask = nil
        lastCue = ""
        lock.lock()
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        lock.unlock()
    }

    private func beginTask() throws {
        guard let recognizer else { throw SubtitleRuntimeError.speechUnavailable }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = usingOnDevice && recognizer.supportsOnDeviceRecognition
        if #available(iOS 16.0, *) {
            request.addsPunctuation = true
        }

        lock.lock()
        self.request = request
        lock.unlock()

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self, self.running else { return }
            if let result {
                let cue = SubtitleCueFormatter.latestActiveCue(from: result.bestTranscription)
                if !cue.isEmpty {
                    self.lastCue = cue
                    if result.isFinal {
                        self.onFinal?(cue)
                    } else {
                        self.onPartial?(cue)
                    }
                    self.schedulePauseRecycle(afterSentence: cue)
                }
            }
            if let error {
                self.handleRecognitionError(error)
            }
        }
    }

    private func schedulePauseRecycle(afterSentence cue: String) {
        pauseTask?.cancel()
        let endsSentence = cue.last.map { ".?!。？！".contains($0) } ?? false
        let delay: UInt64 = endsSentence ? 700_000_000 : 1_100_000_000
        pauseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !Task.isCancelled, self.running else { return }
            if !self.lastCue.isEmpty {
                self.onFinal?(self.lastCue)
            }
            self.recycleTask()
        }
    }

    private func handleRecognitionError(_ error: Error) {
        let nsError = error as NSError
        // 1110 / 203 / 216 are common end-of-utterance or cancelled statuses.
        if nsError.domain == "kAFAssistantErrorDomain", [1110, 203, 216, 1700].contains(nsError.code) {
            recycleTask()
            return
        }
        if usingOnDevice {
            usingOnDevice = false
            recycleTask()
            return
        }
        onError?(error.localizedDescription)
        recycleTask()
    }

    private func recycleTask() {
        guard running else { return }
        pauseTask?.cancel()
        pauseTask = nil
        lastCue = ""
        lock.lock()
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        lock.unlock()
        do {
            try beginTask()
        } catch {
            onError?(error.localizedDescription)
        }
    }

    private func scheduleRestart() {
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                guard let self, self.running else { return }
                self.recycleTask()
            }
        }
    }

    private func requestAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }
}
