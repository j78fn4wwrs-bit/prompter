import AVFoundation
import Foundation

/// Voice-follow state machine (plan section 5.6), recognition and availability part for M2.
enum VoiceFollowState: Equatable, Sendable {
    case off
    case checkingAvailability
    case needsPermission(speech: Bool, microphone: Bool)
    case unavailable(VoiceFollowUnavailableReason)
    case ready
    case listening
    case pausedByUser
    /// Recognition stopped mid-run (repeated failures, audio unavailable). Constant scroll continues.
    case fallback(VoiceFollowRecognitionFailure)
}

/// Owns availability checks, the recognizer, and the audio source (plan section 5.1).
/// Runs on the main actor. Recognition events arrive through an AsyncStream and are handled here,
/// then passed to `onEvent` (the partial-result consumer and aligner from M3).
@MainActor
final class VoiceFollowController: ObservableObject {
    @Published private(set) var state: VoiceFollowState = .off
    @Published private(set) var isListening = false
    /// Latest recognized words of the current task (in memory only; discarded on stop).
    @Published private(set) var latestWords: [RecognizedWord] = []

    var onEvent: ((RecognitionEvent) -> Void)?

    private let recognizer: SpeechRecognizing
    private var audioSource: PrompterAudioSource?
    private var eventTask: Task<Void, Never>?
    private let availabilityCheck: (Locale) -> SpeechAvailabilityReport
    private(set) var locale: Locale?
    private var failureObserver: NSObjectProtocol?

    init(recognizer: SpeechRecognizing = OnDeviceSpeechRecognizer(),
         availabilityCheck: @escaping (Locale) -> SpeechAvailabilityReport = { SpeechAvailability.check(candidate: $0) }) {
        self.recognizer = recognizer
        self.availabilityCheck = availabilityCheck
    }

    /// Checks availability for the chosen locale and moves to ready / needsPermission / unavailable.
    @discardableResult
    func prepare(locale candidate: Locale = SpeechLocaleResolver.candidate(setting: nil)) -> VoiceFollowState {
        state = .checkingAvailability
        let report = availabilityCheck(candidate)
        switch report.availability {
        case .available(let id):
            locale = Locale(identifier: id)
            state = .ready
        case .needsPermission(let speech, let mic):
            locale = report.resolvedLocaleIdentifier.map { Locale(identifier: $0) }
            state = .needsPermission(speech: speech, microphone: mic)
        case .unavailable(let reason):
            state = .unavailable(reason)
        }
        return state
    }

    /// Starts listening with the given audio source. Only starts from `.ready`.
    func startListening(audioSource: PrompterAudioSource) {
        guard state == .ready || state == .pausedByUser, let locale else { return }
        do {
            try recognizer.start(locale: locale)
        } catch let error as RecognitionStartError {
            if case .unavailable(let reason) = error { state = .unavailable(reason) }
            return
        } catch {
            state = .fallback(.recognitionError(error.localizedDescription))
            return
        }
        do {
            try audioSource.start { [recognizer] buffer in
                switch buffer {
                case .pcm(let pcm): recognizer.append(pcm)
                case .sample(let sample): recognizer.append(sampleBuffer: sample)
                }
            }
        } catch {
            recognizer.stop()
            state = .fallback(.audioUnavailable)
            return
        }
        self.audioSource = audioSource
        listenForEvents()
        // Recognizers report terminal failures through VoiceFollowRecognitionFailure.notification.
        if failureObserver == nil {
            failureObserver = NotificationCenter.default.addObserver(
                forName: VoiceFollowRecognitionFailure.notification, object: recognizer, queue: .main) { [weak self] note in
                guard let failure = note.userInfo?[VoiceFollowRecognitionFailure.notificationKey] as? VoiceFollowRecognitionFailure else { return }
                MainActor.assumeIsolated { self?.handleFailure(failure) }
            }
        }
        state = .listening
        isListening = true
    }

    /// Pause keeps the toggle on; listening can resume later (section 5.6).
    func pauseListening() {
        guard state == .listening else { return }
        stopAudioAndRecognition()
        state = .pausedByUser
    }

    func stop() {
        stopAudioAndRecognition()
        latestWords = []
        state = .off
    }

    private func stopAudioAndRecognition() {
        audioSource?.stop()
        audioSource = nil
        recognizer.stop()
        eventTask?.cancel()
        eventTask = nil
        isListening = false
    }

    private func listenForEvents() {
        eventTask?.cancel()
        let stream = recognizer.events
        eventTask = Task { [weak self] in
            for await event in stream {
                guard let self else { return }
                self.handle(event)
            }
        }
    }

    private func handle(_ event: RecognitionEvent) {
        guard state == .listening else { return }
        latestWords = event.words
        onEvent?(event)
    }

    private func handleFailure(_ failure: VoiceFollowRecognitionFailure) {
        guard state == .listening else { return }
        stopAudioAndRecognition()
        state = .fallback(failure)
    }
}
