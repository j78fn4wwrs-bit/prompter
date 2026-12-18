import AVFoundation
import XCTest
@testable import Prompter

@MainActor
final class VoiceFollowM5Tests: XCTestCase {
    private func makeReport(_ availability: VoiceFollowAvailability, resolved: String? = "en-US") -> SpeechAvailabilityReport {
        SpeechAvailabilityReport(speechPermission: .authorized, microphonePermission: .granted,
                                 requestedLocaleIdentifier: "en-US", resolvedLocaleIdentifier: resolved,
                                 recognizerExists: true, recognizerIsAvailable: true,
                                 supportsOnDeviceRecognition: true, availability: availability)
    }

    func testProFeatureVoiceFollowMetadata() {
        XCTAssertEqual(ProFeature.voiceFollow.icon, "waveform")
        XCTAssertEqual(ProFeature.voiceFollow.headline, "Voice-follow scrolling is a Pro feature")
        XCTAssertEqual(ProStore.proID, "com.mikejohnson.prompter.pro")
    }

    func testVoiceFollowDefaultsOff() {
        let key = "test.voiceFollowDefault.\(UUID().uuidString)"
        XCTAssertFalse(UserDefaults.standard.bool(forKey: key))
        XCTAssertEqual(PrefKey.voiceFollowEnabled, "voiceFollowEnabled")
        XCTAssertEqual(PrefKey.voiceFollowLocale, "voiceFollowLocale")
        XCTAssertEqual(PrefKey.voiceFollowSeenIntro, "voiceFollowSeenIntro")
    }

    func testPermissionFlowGrantsAndBecomesReady() async {
        var speechGranted = false
        var micGranted = false
        let c = VoiceFollowController(
            recognizer: FakeSpeechRecognizer(),
            availabilityCheck: { _ in
                if speechGranted && micGranted {
                    return self.makeReport(.available(localeIdentifier: "en-US"))
                }
                return self.makeReport(.needsPermission(speech: !speechGranted, microphone: !micGranted))
            },
            speechPermissionRequester: {
                speechGranted = true
                return .authorized
            },
            micPermissionRequester: {
                micGranted = true
                return .granted
            }
        )
        let result = await c.requestPermissionsAndPrepare(locale: Locale(identifier: "en-US"))
        XCTAssertEqual(result, .ready)
        XCTAssertNil(c.statusMessage)
        XCTAssertFalse(c.needsSettingsRedirect)
    }

    func testPermissionFlowSpeechDeniedShowsSettingsMessage() async {
        var micAsked = false
        let c = VoiceFollowController(
            recognizer: FakeSpeechRecognizer(),
            availabilityCheck: { _ in self.makeReport(.needsPermission(speech: true, microphone: true)) },
            speechPermissionRequester: { .denied },
            micPermissionRequester: { micAsked = true; return .granted }
        )
        let result = await c.requestPermissionsAndPrepare(locale: Locale(identifier: "en-US"))
        XCTAssertEqual(result, .unavailable(.speechPermissionDenied))
        XCTAssertFalse(micAsked, "Should not prompt for mic after speech is denied")
        XCTAssertTrue(c.needsSettingsRedirect)
        XCTAssertEqual(c.statusMessage, VoiceFollowCopy.permissionDeniedMessage)
    }

    func testPermissionFlowMicDeniedShowsSettingsMessage() async {
        let c = VoiceFollowController(
            recognizer: FakeSpeechRecognizer(),
            availabilityCheck: { _ in self.makeReport(.needsPermission(speech: false, microphone: true)) },
            speechPermissionRequester: { .authorized },
            micPermissionRequester: { .denied }
        )
        let result = await c.requestPermissionsAndPrepare(locale: Locale(identifier: "en-US"))
        XCTAssertEqual(result, .unavailable(.microphonePermissionDenied))
        XCTAssertTrue(c.needsSettingsRedirect)
        XCTAssertEqual(c.statusMessage, VoiceFollowCopy.permissionDeniedMessage)
    }

    func testUnavailableLocaleShowsFallbackMessageWithoutSettingsButton() {
        let c = VoiceFollowController(
            recognizer: FakeSpeechRecognizer(),
            availabilityCheck: { _ in self.makeReport(.unavailable(.onDeviceRecognitionUnsupported)) }
        )
        XCTAssertEqual(c.prepare(locale: Locale(identifier: "zh-TW")), .unavailable(.onDeviceRecognitionUnsupported))
        XCTAssertEqual(c.statusMessage, VoiceFollowCopy.unavailableMessage)
        XCTAssertFalse(c.needsSettingsRedirect)
    }

    func testFallbackPlaceholderDropsToManualScrollWithoutCrashing() {
        let engine = ScrollEngine()
        engine.speed = 60
        engine.maxOffset = 500
        let c = VoiceFollowController(
            recognizer: FakeSpeechRecognizer(),
            availabilityCheck: { _ in self.makeReport(.available(localeIdentifier: "en-US")) }
        )
        c.attach(engine: engine)
        XCTAssertEqual(c.prepare(), .ready)
        // Reach the DEBUG-only section 10.3 fallback placeholder; must drop to manual scroll with message, never crash.
        let fallbackSource = PrompterAudioSourceFactory.makeCaptureSource(
            session: AVCaptureSession(),
            sessionQueue: DispatchQueue(label: "test.fallback"),
            strategy: .assetWriterFallback
        )
        c.startListening(audioSource: fallbackSource)
        XCTAssertEqual(c.state, .fallback(.audioUnavailable))
        XCTAssertEqual(c.statusMessage, VoiceFollowCopy.fallbackMessage)
        XCTAssertFalse(c.isListening)
        XCTAssertFalse(engine.externalDrive)
        XCTAssertEqual(engine.speedMultiplier, 1.0)
    }

    func testManualOverrideHoldsAndResyncRestoresListening() {
        let engine = ScrollEngine()
        engine.speed = 60
        engine.maxOffset = 500
        let lines = ScriptOutline.lines("First line\nSecond line\nThird line")
        let c = VoiceFollowController(
            recognizer: FakeSpeechRecognizer(),
            availabilityCheck: { _ in self.makeReport(.available(localeIdentifier: "en-US")) }
        )
        c.attach(engine: engine)
        c.updateScript(lines: lines, lineTops: [0: 0, 1: 60, 2: 120], defaultLineHeight: 60)
        c.prepare()
        c.startListening(audioSource: FakeAudioSource())
        XCTAssertEqual(c.state, .listening)
        XCTAssertTrue(engine.externalDrive)

        c.manualOverride(currentOffset: 60)
        XCTAssertEqual(c.state, .manualOverride)
        XCTAssertEqual(engine.speedMultiplier, 0)

        c.resync(toLine: 2, glide: true)
        XCTAssertEqual(c.state, .listening)
        XCTAssertTrue(engine.isJumping)

        c.stop()
        XCTAssertEqual(c.state, .off)
        XCTAssertFalse(engine.externalDrive)
    }
}
