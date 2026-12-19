import Foundation
import Speech

/// Protocol for post-recording on-device caption transcription (testable without live audio hardware).
protocol CaptionTranscribing: Sendable {
    func transcribeFile(at url: URL, locale: Locale) async throws -> [CaptionWord]
}

/// Strictly on-device file transcriber using SFSpeechURLRecognitionRequest.
/// Never falls back to server/network recognition.
struct OnDeviceCaptionTranscriber: CaptionTranscribing {
    private let availabilityCheck: @Sendable (Locale) -> SpeechAvailabilityReport

    init(availabilityCheck: @escaping @Sendable (Locale) -> SpeechAvailabilityReport = { SpeechAvailability.check(candidate: $0) }) {
        self.availabilityCheck = availabilityCheck
    }

    /// Validates on-device availability for locale and returns the resolved locale,
    /// or throws CaptionError.onDeviceUnsupported / .permissionDenied.
    func validateOnDeviceAvailability(locale: Locale) throws -> Locale {
        let report = availabilityCheck(locale)
        switch report.availability {
        case .available(let id):
            return Locale(identifier: id)
        case .needsPermission:
            throw CaptionError.permissionDenied
        case .unavailable(let reason):
            switch reason {
            case .speechPermissionDenied, .microphonePermissionDenied:
                throw CaptionError.permissionDenied
            case .deviceNotSupported, .recognizerMissing, .recognizerUnavailable, .onDeviceRecognitionUnsupported:
                throw CaptionError.onDeviceUnsupported
            }
        }
    }

    func transcribeFile(at url: URL, locale: Locale) async throws -> [CaptionWord] {
        let resolvedLocale = try validateOnDeviceAvailability(locale: locale)
        guard let recognizer = SFSpeechRecognizer(locale: resolvedLocale),
              let request = OnDeviceRecognition.makeURLRequest(for: recognizer, url: url) else {
            throw CaptionError.onDeviceUnsupported
        }

        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            let lock = NSLock()
            func finish(_ result: Result<[CaptionWord], Error>) {
                lock.lock()
                defer { lock.unlock() }
                guard !resumed else { return }
                resumed = true
                continuation.resume(with: result)
            }

            let task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    let words = result.bestTranscription.segments.map { seg in
                        CaptionWord(text: seg.substring, start: seg.timestamp, duration: seg.duration)
                    }
                    finish(.success(words))
                } else if let error {
                    finish(.failure(CaptionError.recognitionFailed(error.localizedDescription)))
                }
            }
            if task.state == .canceling {
                finish(.failure(CaptionError.onDeviceUnsupported))
            }
        }
    }

    /// End-to-end helper: transcribes on-device, segments cues, and writes .srt and .vtt sidecars.
    func generateSidecars(for mediaURL: URL,
                          locale: Locale,
                          options: CaptionTrackBuilder.Options = .default) async throws -> CaptionExportResult {
        let words = try await transcribeFile(at: mediaURL, locale: locale)
        let cues = CaptionTrackBuilder.buildCues(from: words, options: options)
        guard !cues.isEmpty else { throw CaptionError.noSpeechDetected }
        return try CaptionExporter.writeSidecars(cues: cues, alongside: mediaURL)
    }
}
