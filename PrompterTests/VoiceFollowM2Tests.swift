import AVFoundation
import XCTest
@testable import Prompter

/// Scripted recognizer for tests: replays events and records lifecycle calls.
final class FakeSpeechRecognizer: SpeechRecognizing, @unchecked Sendable {
    let events: AsyncStream<RecognitionEvent>
    let continuation: AsyncStream<RecognitionEvent>.Continuation
    private(set) var startedLocales: [Locale] = []
    private(set) var stopCount = 0
    var startError: Error?

    init() {
        var c: AsyncStream<RecognitionEvent>.Continuation!
        events = AsyncStream { c = $0 }
        continuation = c
    }

    func start(locale: Locale) throws {
        if let startError { throw startError }
        startedLocales.append(locale)
    }

    func stop() { stopCount += 1 }
    func append(_ buffer: AVAudioPCMBuffer) {}
    func append(sampleBuffer: CMSampleBuffer) {}

    func emit(_ event: RecognitionEvent) { continuation.yield(event) }

    func fail(_ failure: VoiceFollowRecognitionFailure) {
        NotificationCenter.default.post(name: VoiceFollowRecognitionFailure.notification, object: self,
                                        userInfo: [VoiceFollowRecognitionFailure.notificationKey: failure])
    }
}

final class FakeAudioSource: PrompterAudioSource, @unchecked Sendable {
    var startError: Error?
    private(set) var started = false
    private(set) var stopped = false
    func start(handler: @escaping @Sendable (PrompterAudioBuffer) -> Void) throws {
        if let startError { throw startError }
        started = true
    }
    func stop() { stopped = true }
}

@MainActor
final class VoiceFollowM2Tests: XCTestCase {
    private func report(_ availability: VoiceFollowAvailability, resolved: String? = "en-US") -> SpeechAvailabilityReport {
        SpeechAvailabilityReport(speechPermission: .authorized, microphonePermission: .granted,
                                 requestedLocaleIdentifier: "en-US", resolvedLocaleIdentifier: resolved,
                                 recognizerExists: true, recognizerIsAvailable: true,
                                 supportsOnDeviceRecognition: true, availability: availability)
    }

    // MARK: Restart policy (plan section 6.5)

    func testRestartAtFiftySeconds() {
        let t = VoiceFollowTuning.default
        XCTAssertFalse(RestartPolicy.shouldRestart(taskAge: 49.9, silence: 0, tuning: t))
        XCTAssertTrue(RestartPolicy.shouldRestart(taskAge: 50, silence: 0, tuning: t))
    }

    func testEarlyRestartOnlyAtPauseAfterFortySeconds() {
        let t = VoiceFollowTuning.default
        XCTAssertFalse(RestartPolicy.shouldRestart(taskAge: 45, silence: 0.3, tuning: t))
        XCTAssertTrue(RestartPolicy.shouldRestart(taskAge: 45, silence: 0.8, tuning: t))
        XCTAssertFalse(RestartPolicy.shouldRestart(taskAge: 30, silence: 5, tuning: t))
    }

    func testTuningDefaultsMatchPlan() {
        let t = VoiceFollowTuning.default
        XCTAssertEqual(t.restartAfter, 50)
        XCTAssertEqual(t.maxRestartFailures, 3)
        XCTAssertEqual(t.forwardWindow, 6)
        XCTAssertEqual(t.skipRunMin, 4)
        XCTAssertEqual(t.repeatRun, 3)
        XCTAssertEqual(t.reviseWindow, 4)
    }

    // MARK: Controller states wired to availability (section 6.6)

    func testPrepareAvailableIsReady() {
        let c = VoiceFollowController(recognizer: FakeSpeechRecognizer(),
                                      availabilityCheck: { _ in self.report(.available(localeIdentifier: "en-US")) })
        XCTAssertEqual(c.prepare(locale: Locale(identifier: "en-US")), .ready)
    }

    func testPrepareNeedsPermission() {
        let c = VoiceFollowController(recognizer: FakeSpeechRecognizer(),
                                      availabilityCheck: { _ in self.report(.needsPermission(speech: true, microphone: false)) })
        XCTAssertEqual(c.prepare(), .needsPermission(speech: true, microphone: false))
    }

    func testPrepareUnavailableNeverListens() {
        let fake = FakeSpeechRecognizer()
        let audio = FakeAudioSource()
        let c = VoiceFollowController(recognizer: fake,
                                      availabilityCheck: { _ in self.report(.unavailable(.onDeviceRecognitionUnsupported)) })
        XCTAssertEqual(c.prepare(), .unavailable(.onDeviceRecognitionUnsupported))
        c.startListening(audioSource: audio)
        XCTAssertFalse(audio.started)
        XCTAssertTrue(fake.startedLocales.isEmpty)
        XCTAssertEqual(c.state, .unavailable(.onDeviceRecognitionUnsupported))
    }

    func testListeningPauseAndStop() {
        let fake = FakeSpeechRecognizer()
        let audio = FakeAudioSource()
        let c = VoiceFollowController(recognizer: fake,
                                      availabilityCheck: { _ in self.report(.available(localeIdentifier: "en-US")) })
        c.prepare()
        c.startListening(audioSource: audio)
        XCTAssertEqual(c.state, .listening)
        XCTAssertTrue(c.isListening)
        XCTAssertTrue(audio.started)
        XCTAssertEqual(fake.startedLocales.map { $0.identifier }, ["en-US"])
        c.pauseListening()
        XCTAssertEqual(c.state, .pausedByUser)
        XCTAssertTrue(audio.stopped)
        c.startListening(audioSource: FakeAudioSource())
        XCTAssertEqual(c.state, .listening)
        c.stop()
        XCTAssertEqual(c.state, .off)
        XCTAssertFalse(c.isListening)
    }

    func testAudioSourceFailureFallsBack() {
        let fake = FakeSpeechRecognizer()
        let audio = FakeAudioSource()
        audio.startError = AudioSourceError.audioInputUnavailable
        let c = VoiceFollowController(recognizer: fake,
                                      availabilityCheck: { _ in self.report(.available(localeIdentifier: "en-US")) })
        c.prepare()
        c.startListening(audioSource: audio)
        XCTAssertEqual(c.state, .fallback(.audioUnavailable))
        XCTAssertFalse(c.isListening)
    }

    func testRecognizerStartRefusalIsUnavailable() {
        let fake = FakeSpeechRecognizer()
        fake.startError = RecognitionStartError.unavailable(.onDeviceRecognitionUnsupported)
        let c = VoiceFollowController(recognizer: fake,
                                      availabilityCheck: { _ in self.report(.available(localeIdentifier: "en-US")) })
        c.prepare()
        c.startListening(audioSource: FakeAudioSource())
        XCTAssertEqual(c.state, .unavailable(.onDeviceRecognitionUnsupported))
    }

    func testEventsReachHandlerAndRestartFailureFallsBack() async {
        let fake = FakeSpeechRecognizer()
        let c = VoiceFollowController(recognizer: fake,
                                      availabilityCheck: { _ in self.report(.available(localeIdentifier: "en-US")) })
        var received: [RecognitionEvent] = []
        c.onEvent = { received.append($0) }
        c.prepare()
        c.startListening(audioSource: FakeAudioSource())
        fake.emit(RecognitionEvent(text: "hello there", isFinal: false, taskID: 0))
        fake.emit(RecognitionEvent(text: "hello there friend", isFinal: false, taskID: 1))
        for _ in 0..<50 where received.count < 2 { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(received.map(\.taskID), [0, 1])
        XCTAssertEqual(c.latestWords.map(\.text), ["hello", "there", "friend"])

        fake.fail(.restartFailuresExceeded)
        for _ in 0..<50 where c.state == .listening { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(c.state, .fallback(.restartFailuresExceeded))
        XCTAssertFalse(c.isListening)
    }

    // MARK: Audio source swap point (section 10.3)

    func testDefaultCaptureStrategyIsDualOutput() {
        XCTAssertEqual(PrompterAudioSourceFactory.captureStrategy, .dualOutput)
        let source = PrompterAudioSourceFactory.makeCaptureSource(session: AVCaptureSession(),
                                                                 sessionQueue: DispatchQueue(label: "t"))
        XCTAssertTrue(source is CaptureSessionAudioSource)
    }

    func testFallbackStrategySelectsAssetWriterSourceAndFailsLoudly() {
        let source = PrompterAudioSourceFactory.makeCaptureSource(session: AVCaptureSession(),
                                                                 sessionQueue: DispatchQueue(label: "t"),
                                                                 strategy: .assetWriterFallback)
        XCTAssertTrue(source is AssetWriterAudioSource)
        XCTAssertThrowsError(try source.start { _ in }) { error in
            XCTAssertEqual(error as? AudioSourceError, .fallbackNotImplemented)
        }
    }

    func testDualOutputSourceAddsAndRemovesAudioDataOutput() throws {
        let session = AVCaptureSession()
        let source = CaptureSessionAudioSource(session: session, sessionQueue: DispatchQueue(label: "t"))
        try source.start { _ in }
        XCTAssertEqual(session.outputs.filter { $0 is AVCaptureAudioDataOutput }.count, 1)
        source.stop()
        XCTAssertEqual(session.outputs.filter { $0 is AVCaptureAudioDataOutput }.count, 0)
    }
}
