import AVFoundation
import CoreGraphics
import Foundation
import Speech

/// Full voice-follow state machine (plan section 5.6).
enum VoiceFollowState: Equatable, Sendable {
    case off
    case checkingAvailability
    case needsPermission(speech: Bool, microphone: Bool)
    case unavailable(VoiceFollowUnavailableReason)
    case ready
    case listening
    case pausedByUser
    case manualOverride
    case lost
    /// Recognition or audio failed mid-run. Constant scroll continues; never crashes.
    case fallback(VoiceFollowRecognitionFailure)

    var isActiveSession: Bool {
        switch self {
        case .listening, .manualOverride, .lost, .fallback: return true
        default: return false
        }
    }
}

/// Draft copy (plan section 6.6, pending Diane's review).
enum VoiceFollowCopy {
    static let unavailableMessage =
        "Voice-follow isn't available for this language on this device. Your script will scroll at the speed you set."
    static let permissionDeniedMessage =
        "Voice-follow needs Microphone and Speech Recognition access. You can turn them on in Settings."
    static let fallbackMessage =
        "Voice-follow stopped. Your script will scroll at the speed you set."
    static let introTitle = "Let your script follow your voice"
    static let introMessage =
        "Steady Prompter listens through your microphone and recognizes your speech on your device to scroll at your pace. To follow your voice, it doesn't send your audio to Apple or anywhere else."
}

/// Owns availability checks, permissions, recognizer, audio source, aligner, and speed controller
/// (plan section 5.1). Runs on the main actor.
@MainActor
final class VoiceFollowController: ObservableObject {
    @Published private(set) var state: VoiceFollowState = .off
    @Published private(set) var isListening = false
    @Published private(set) var statusMessage: String?
    /// True when the user denied Speech or Mic permission and Settings is the way to enable it.
    @Published private(set) var needsSettingsRedirect = false
    /// True while listening and eased to a stop during a pause (dims the listening indicator, section 8).
    @Published private(set) var isPausedInSpeech = false
    /// Latest recognized words of the current task (in memory only; discarded on stop).
    @Published private(set) var latestWords: [RecognizedWord] = []

    var onEvent: ((RecognitionEvent) -> Void)?
    var onFlash: ((String) -> Void)?

    let tuning: VoiceFollowTuning
    private let recognizer: SpeechRecognizing
    private var audioSource: PrompterAudioSource?
    private var eventTask: Task<Void, Never>?
    private var overrideResumeTask: Task<Void, Never>?
    private let availabilityCheck: (Locale) -> SpeechAvailabilityReport
    private let speechPermissionRequester: () async -> SpeechPermission
    private let micPermissionRequester: () async -> MicrophonePermission
    private let clock: () -> TimeInterval
    private(set) var locale: Locale?
    private var failureObserver: NSObjectProtocol?
    private var interruptionObservers: [NSObjectProtocol] = []
    private var pausedByInterruption = false
    private var pausedByBackground = false
    private var audioSourceProvider: (() -> PrompterAudioSource)?
    private let overrideResumeDelay: TimeInterval
    /// Incremented by stop(); an in-flight permission request that finishes afterwards is ignored.
    private var sessionGeneration = 0

    // Alignment and speed drive (M3/M4).
    private var lines: [ScriptLine] = []
    private var lineTops: [Int: CGFloat] = [:]
    private var defaultLineHeight: CGFloat = 60
    private var aligner = ScriptAligner(tokens: [])
    private var consumer = PartialResultConsumer()
    private var speedController = VoiceSpeedController()
    private var offsetMap = TokenOffsetMap(tokens: [], lines: [], lineTops: [:])
    private var lastWordTime: TimeInterval?
    private weak var engine: ScrollEngine?
    private var reduceMotion = false

    /// Duration after the last manual input before voice-follow resumes (plan section 8, section 14 #8).
    static let overrideResumeDelay: TimeInterval = 2.0

    init(recognizer: SpeechRecognizing = OnDeviceSpeechRecognizer(),
         tuning: VoiceFollowTuning = .default,
         availabilityCheck: @escaping (Locale) -> SpeechAvailabilityReport = { SpeechAvailability.check(candidate: $0) },
         speechPermissionRequester: @escaping () async -> SpeechPermission = {
             await withCheckedContinuation { c in
                 SFSpeechRecognizer.requestAuthorization { c.resume(returning: SpeechPermission($0)) }
             }
         },
         micPermissionRequester: @escaping () async -> MicrophonePermission = {
             let granted = await AVAudioApplication.requestRecordPermission()
             return granted ? .granted : .denied
         },
         overrideResumeDelay: TimeInterval = 2.0,
         clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.recognizer = recognizer
        self.tuning = tuning
        self.availabilityCheck = availabilityCheck
        self.speechPermissionRequester = speechPermissionRequester
        self.micPermissionRequester = micPermissionRequester
        self.overrideResumeDelay = overrideResumeDelay
        self.clock = clock
        self.speedController = VoiceSpeedController(tuning: tuning)
        registerSystemAudioObservers()
    }

    deinit {
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        interruptionObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    /// Registers a provider used to recreate the active audio source when resuming from an interruption
    /// or audio route change (plan section 10.3).
    func setAudioSourceProvider(_ provider: @escaping () -> PrompterAudioSource) {
        audioSourceProvider = provider
    }

    // MARK: Script and engine wiring

    func attach(engine: ScrollEngine, reduceMotion: Bool = false) {
        self.engine = engine
        self.reduceMotion = reduceMotion
    }

    func updateScript(lines: [ScriptLine], lineTops: [Int: CGFloat], defaultLineHeight: CGFloat) {
        self.lines = lines
        self.lineTops = lineTops
        self.defaultLineHeight = max(1, defaultLineHeight)
        let activeLocale = locale ?? SpeechLocaleResolver.candidate(setting: nil)
        let tokens = ScriptTokenizer.tokenize(lines: lines, locale: activeLocale)
        let cjk = ScriptTokenizer.isCJK(activeLocale)
        aligner = ScriptAligner(tokens: tokens, tuning: tuning, cjk: cjk)
        consumer = PartialResultConsumer(locale: activeLocale, tuning: tuning)
        offsetMap = TokenOffsetMap(tokens: tokens, lines: lines, lineTops: lineTops, defaultLineHeight: self.defaultLineHeight)
        // If edited while listening, keep the aligner synced to the current reading line instead of jumping to top.
        if state.isActiveSession, let engine {
            aligner.resync(toLine: offsetMap.lineID(at: engine.offset))
        }
    }

    /// Current aligner token index, exposed for tests.
    var alignerPosition: Int { aligner.pos }

    func updateLayout(lineTops: [Int: CGFloat], defaultLineHeight: CGFloat) {
        self.lineTops = lineTops
        self.defaultLineHeight = max(1, defaultLineHeight)
        offsetMap = TokenOffsetMap(tokens: aligner.tokens, lines: lines, lineTops: lineTops, defaultLineHeight: self.defaultLineHeight)
    }

    // MARK: Availability and permissions (sections 6.6, 10.2)

    /// Checks availability for the chosen locale and moves to ready / needsPermission / unavailable.
    @discardableResult
    func prepare(locale candidate: Locale = SpeechLocaleResolver.candidate(setting: nil)) -> VoiceFollowState {
        state = .checkingAvailability
        statusMessage = nil
        needsSettingsRedirect = false
        let report = availabilityCheck(candidate)
        switch report.availability {
        case .available(let id):
            let resolved = Locale(identifier: id)
            let changed = locale?.identifier != resolved.identifier
            locale = resolved
            if changed && !lines.isEmpty {
                updateScript(lines: lines, lineTops: lineTops, defaultLineHeight: defaultLineHeight)
            }
            state = .ready
        case .needsPermission(let speech, let mic):
            locale = report.resolvedLocaleIdentifier.map { Locale(identifier: $0) }
            state = .needsPermission(speech: speech, microphone: mic)
        case .unavailable(let reason):
            enterUnavailable(reason)
        }
        return state
    }

    /// Requests missing Speech / Microphone permissions in section 10.2 order, then re-checks availability.
    @discardableResult
    func requestPermissionsAndPrepare(locale candidate: Locale = SpeechLocaleResolver.candidate(setting: nil)) async -> VoiceFollowState {
        let initial = prepare(locale: candidate)
        guard case .needsPermission(let needSpeech, let needMic) = initial else { return initial }
        let generation = sessionGeneration
        if needSpeech {
            let speech = await speechPermissionRequester()
            guard generation == sessionGeneration else { return state }
            if speech == .denied {
                enterUnavailable(.speechPermissionDenied)
                return state
            }
            if speech == .restricted {
                enterUnavailable(.deviceNotSupported)
                return state
            }
        }
        if needMic {
            let mic = await micPermissionRequester()
            guard generation == sessionGeneration else { return state }
            if mic == .denied {
                enterUnavailable(.microphonePermissionDenied)
                return state
            }
        }
        return prepare(locale: candidate)
    }

    private func enterUnavailable(_ reason: VoiceFollowUnavailableReason) {
        detachEngineDrive()
        state = .unavailable(reason)
        switch reason {
        case .speechPermissionDenied, .microphonePermissionDenied:
            statusMessage = VoiceFollowCopy.permissionDeniedMessage
            needsSettingsRedirect = true
        case .deviceNotSupported, .recognizerMissing, .recognizerUnavailable, .onDeviceRecognitionUnsupported:
            statusMessage = VoiceFollowCopy.unavailableMessage
            needsSettingsRedirect = false
        }
        if let msg = statusMessage { onFlash?(msg) }
    }

    // MARK: Listening lifecycle

    /// Starts listening with the given audio source. Only starts from .ready or .pausedByUser.
    func startListening(audioSource: PrompterAudioSource) {
        guard state == .ready || state == .pausedByUser, let locale else { return }
        do {
            try recognizer.start(locale: locale)
        } catch let error as RecognitionStartError {
            if case .unavailable(let reason) = error { enterUnavailable(reason) }
            return
        } catch {
            enterFallback(.recognitionError(error.localizedDescription))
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
            // Never crash (including if the DEBUG fallback placeholder is reached): drop to manual scroll.
            audioSource.stop()
            recognizer.stop()
            enterFallback(.audioUnavailable)
            return
        }
        self.audioSource = audioSource
        listenForEvents()
        if failureObserver == nil {
            failureObserver = NotificationCenter.default.addObserver(
                forName: VoiceFollowRecognitionFailure.notification, object: recognizer, queue: .main) { [weak self] note in
                guard let failure = note.userInfo?[VoiceFollowRecognitionFailure.notificationKey] as? VoiceFollowRecognitionFailure else { return }
                MainActor.assumeIsolated { self?.handleFailure(failure) }
            }
        }
        statusMessage = nil
        needsSettingsRedirect = false
        isPausedInSpeech = false
        speedController.reset()
        lastWordTime = clock()
        aligner.setPaused(false)
        if let engine {
            let line = offsetMap.lineID(at: engine.offset)
            aligner.resync(toLine: line)
            attachEngineDrive(engine)
        }
        state = .listening
        isListening = true
    }

    /// Pause keeps the toggle on; listening can resume later (section 5.6).
    func pauseListening() {
        guard state == .listening || state == .manualOverride || state == .lost else { return }
        overrideResumeTask?.cancel()
        overrideResumeTask = nil
        stopAudioAndRecognition()
        detachEngineDrive()
        aligner.setPaused(true)
        state = .pausedByUser
    }

    func stop() {
        sessionGeneration += 1
        pausedByInterruption = false
        pausedByBackground = false
        overrideResumeTask?.cancel()
        overrideResumeTask = nil
        stopAudioAndRecognition()
        detachEngineDrive()
        latestWords = []
        statusMessage = nil
        needsSettingsRedirect = false
        isPausedInSpeech = false
        speedController.reset()
        state = .off
    }

    // MARK: Manual override and re-sync (sections 7.5, 8, 14 #8)

    /// Called on drag, keyboard/clicker nav, or remote scrub/nav while voice-follow is active.
    func manualOverride(currentOffset: CGFloat) {
        guard state == .listening || state == .manualOverride || state == .lost else { return }
        aligner.setManualOverride(true)
        state = .manualOverride
        if let engine { engine.speedMultiplier = 0 }
        overrideResumeTask?.cancel()
        let delay = overrideResumeDelay
        overrideResumeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.state == .manualOverride else { return }
            let offset = self.engine?.offset ?? currentOffset
            let line = self.offsetMap.lineID(at: offset)
            self.aligner.setManualOverride(false)
            self.aligner.resync(toLine: line)
            self.lastWordTime = self.clock()
            self.state = .listening
        }
    }

    /// Re-syncs the aligner to lineID (from overlay "Re-sync" button, tapping a line while lost,
    /// or marker/top jumps).
    func resync(toLine lineID: Int, glide: Bool = false) {
        overrideResumeTask?.cancel()
        overrideResumeTask = nil
        aligner.resync(toLine: lineID)
        lastWordTime = clock()
        if state == .lost || state == .manualOverride {
            state = .listening
        }
        if glide, let engine, let target = lineTops[lineID] {
            engine.glide(to: target, maxDuration: tuning.glideMaxDuration, reduceMotion: reduceMotion)
        }
    }

    /// Re-syncs to whichever line is currently at the reading line.
    func resyncToCurrentLine() {
        let offset = engine?.offset ?? 0
        resync(toLine: offsetMap.lineID(at: offset), glide: false)
    }

    // MARK: Camera source switching and interruptions (plan sections 6.7 and 10.3)

    /// Hands off microphone audio to newSource (e.g. toggling camera on/off while listening)
    /// without restarting the aligner or losing the current position.
    func switchAudioSource(to newSource: PrompterAudioSource) {
        guard state == .listening || state == .manualOverride || state == .lost else { return }
        audioSource?.stop()
        audioSource = nil
        do {
            try newSource.start { [recognizer] buffer in
                switch buffer {
                case .pcm(let pcm): recognizer.append(pcm)
                case .sample(let sample): recognizer.append(sampleBuffer: sample)
                }
            }
            audioSource = newSource
        } catch {
            newSource.stop()
            enterFallback(.audioUnavailable)
        }
    }

    /// Handles AVAudioSession interruptions (phone calls, Siri, etc.).
    func handleAudioInterruption(began: Bool, shouldResume: Bool) {
        if began {
            guard state == .listening || state == .manualOverride || state == .lost else { return }
            pausedByInterruption = true
            pauseListening()
        } else if pausedByInterruption {
            pausedByInterruption = false
            guard shouldResume, state == .pausedByUser, let provider = audioSourceProvider else { return }
            startListening(audioSource: provider())
        }
    }

    /// Handles AVAudioSession route changes (headset plugged in or unplugged).
    func handleAudioRouteChange(reason: AVAudioSession.RouteChangeReason) {
        guard state == .listening || state == .manualOverride || state == .lost else { return }
        switch reason {
        case .oldDeviceUnavailable, .newDeviceAvailable:
            if let provider = audioSourceProvider {
                switchAudioSource(to: provider())
            }
        default:
            break
        }
    }

    /// Handles AVCaptureSession interruptions (iPad Split View / Slide Over when camera mode is on).
    func handleCaptureInterruption(began: Bool) {
        handleAudioInterruption(began: began, shouldResume: true)
    }

    /// Handles app backgrounding and returning to foreground.
    func handleScenePhaseChange(active: Bool, isPlaying: Bool) {
        if !active {
            guard state == .listening || state == .manualOverride || state == .lost else { return }
            pausedByBackground = true
            pauseListening()
        } else if pausedByBackground {
            pausedByBackground = false
            guard isPlaying, state == .pausedByUser, let provider = audioSourceProvider else { return }
            startListening(audioSource: provider())
        }
    }

    private func registerSystemAudioObservers() {
        let center = NotificationCenter.default
        interruptionObservers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let optionsRaw = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume)
            MainActor.assumeIsolated {
                self?.handleAudioInterruption(began: type == .began, shouldResume: shouldResume)
            }
        })
        interruptionObservers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
            MainActor.assumeIsolated {
                self?.handleAudioRouteChange(reason: reason)
            }
        })
    }

    // MARK: Engine frame drive

    private func attachEngineDrive(_ engine: ScrollEngine) {
        engine.externalDrive = true
        engine.speedMultiplier = 1.0
        engine.onFrame = { [weak self] dt in
            MainActor.assumeIsolated {
                self?.stepFrame(dt: dt)
            }
        }
    }

    private func detachEngineDrive() {
        engine?.onFrame = nil
        engine?.externalDrive = false
        engine?.speedMultiplier = 1.0
    }

    private func stepFrame(dt: TimeInterval) {
        guard let engine else { return }
        let now = clock()
        let speaking = lastWordTime.map { (now - $0) < tuning.pauseGap } ?? false
        isPausedInSpeech = (state == .listening) && !speaking

        if state == .listening, aligner.checkLost(now: now, speechDetected: speaking) {
            state = .lost
        }

        if state == .manualOverride {
            engine.speedMultiplier = 0
            return
        }

        let isFallback: Bool
        if case .fallback = state { isFallback = true } else { isFallback = false }
        let mult = speedController.update(
            dt: dt,
            now: now,
            isPlaying: engine.isPlaying,
            isPausedByUser: state == .pausedByUser,
            isLost: state == .lost,
            isFallback: isFallback,
            adlibSlow: aligner.adlibSlow(now: now),
            lastWordTime: lastWordTime,
            recentMatches: aligner.recentMatches,
            pos: aligner.pos,
            currentOffset: engine.offset,
            userSpeed: engine.speed,
            offsetMap: offsetMap
        )
        engine.speedMultiplier = mult
    }

    // MARK: Events and failures

    private func stopAudioAndRecognition() {
        audioSource?.stop()
        audioSource = nil
        recognizer.stop()
        // The event stream allows one consumer, so the event task is not cancelled here.
        // It lives as long as the controller; events outside a listening state are ignored.
        isListening = false
    }

    private func listenForEvents() {
        // Start the single consumer once; restarting it would attach a second iterator to the stream.
        guard eventTask == nil else { return }
        let stream = recognizer.events
        eventTask = Task { [weak self] in
            for await event in stream {
                guard let self else { return }
                self.handle(event)
            }
        }
    }

    private func handle(_ event: RecognitionEvent) {
        guard state == .listening || state == .lost || state == .manualOverride else { return }
        latestWords = event.words
        onEvent?(event)
        let now = clock()
        if !event.words.isEmpty { lastWordTime = now }
        guard !aligner.tokens.isEmpty else { return }
        let events = consumer.consume(event, aligner: &aligner, at: now)
        for e in events {
            switch e {
            case .skipped(let pos), .movedBack(let pos):
                if state == .lost { state = .listening }
                if let engine, let target = offsetMap.offset(forToken: pos) {
                    engine.glide(to: target, maxDuration: tuning.glideMaxDuration, reduceMotion: reduceMotion)
                }
            case .advanced:
                if state == .lost { state = .listening }
            case .lost:
                state = .lost
            case .unmatched, .resynced:
                break
            }
        }
    }

    private func handleFailure(_ failure: VoiceFollowRecognitionFailure) {
        guard state == .listening || state == .manualOverride || state == .lost else { return }
        enterFallback(failure)
    }

    private func enterFallback(_ failure: VoiceFollowRecognitionFailure) {
        overrideResumeTask?.cancel()
        overrideResumeTask = nil
        stopAudioAndRecognition()
        statusMessage = VoiceFollowCopy.fallbackMessage
        needsSettingsRedirect = false
        state = .fallback(failure)
        onFlash?(VoiceFollowCopy.fallbackMessage)
        // If not currently playing under engine drive, release externalDrive immediately.
        if engine?.isPlaying != true {
            detachEngineDrive()
        }
    }

    #if DEBUG
    /// Sets a specific visual state for unattended Simulator UI screenshot capture only.
    func applyDebugDemoState(_ demo: String) {
        switch demo {
        case "listening":
            statusMessage = nil
            needsSettingsRedirect = false
            isPausedInSpeech = false
            isListening = true
            state = .listening
        case "unavailable":
            enterUnavailable(.onDeviceRecognitionUnsupported)
        case "denied":
            enterUnavailable(.speechPermissionDenied)
        case "lost":
            isListening = true
            state = .lost
        case "paused":
            isListening = true
            state = .listening
            isPausedInSpeech = true
        case "manual":
            isListening = true
            state = .manualOverride
        default:
            break
        }
    }
    #endif
}
