import XCTest
@testable import Prompter

final class SpeechAvailabilityTests: XCTestCase {
    private func locales(_ ids: [String]) -> [Locale] { ids.map { Locale(identifier: $0) } }

    private func evaluate(speech: SpeechPermission = .authorized,
                          mic: MicrophonePermission = .granted,
                          resolved: String? = "en-US",
                          exists: Bool = true,
                          available: Bool = true,
                          onDevice: Bool = true) -> VoiceFollowAvailability {
        SpeechAvailability.evaluate(requested: Locale(identifier: "en-US"),
                                    resolved: resolved.map { Locale(identifier: $0) },
                                    recognizerExists: exists,
                                    recognizerIsAvailable: available,
                                    supportsOnDeviceRecognition: onDevice,
                                    speechPermission: speech,
                                    microphonePermission: mic).availability
    }

    // MARK: Availability

    func testAvailableWhenAuthorizedAndOnDevice() {
        XCTAssertEqual(evaluate(), .available(localeIdentifier: "en-US"))
        XCTAssertTrue(evaluate().isAvailable)
    }

    func testNeedsPermissionBeforePrompts() {
        XCTAssertEqual(evaluate(speech: .notDetermined, mic: .undetermined),
                       .needsPermission(speech: true, microphone: true))
        XCTAssertEqual(evaluate(speech: .authorized, mic: .undetermined),
                       .needsPermission(speech: false, microphone: true))
        XCTAssertEqual(evaluate(speech: .notDetermined, mic: .granted),
                       .needsPermission(speech: true, microphone: false))
    }

    func testDeniedPermissionsAreUnavailable() {
        XCTAssertEqual(evaluate(speech: .denied), .unavailable(.speechPermissionDenied))
        XCTAssertEqual(evaluate(mic: .denied), .unavailable(.microphonePermissionDenied))
        XCTAssertEqual(evaluate(speech: .restricted), .unavailable(.deviceNotSupported))
    }

    func testNetworkOnlyLocaleIsUnavailableEvenIfRecognizerIsAvailable() {
        // Never fall back to network recognition (plan section 6.6).
        XCTAssertEqual(evaluate(available: true, onDevice: false),
                       .unavailable(.onDeviceRecognitionUnsupported))
    }

    func testMissingOrUnavailableRecognizer() {
        XCTAssertEqual(evaluate(resolved: nil, exists: false), .unavailable(.recognizerMissing))
        XCTAssertEqual(evaluate(exists: false), .unavailable(.recognizerMissing))
        XCTAssertEqual(evaluate(available: false), .unavailable(.recognizerUnavailable))
    }

    func testDeniedPermissionWinsOverMissingRecognizer() {
        XCTAssertEqual(evaluate(speech: .denied, resolved: nil, exists: false),
                       .unavailable(.speechPermissionDenied))
    }

    // MARK: Locale resolution

    func testExactLocaleMatch() {
        let r = SpeechLocaleResolver.resolve(candidate: Locale(identifier: "en-GB"),
                                             supported: locales(["en-US", "en-GB", "ja-JP"]))
        XCTAssertEqual(r.map(SpeechLocaleResolver.bcp47), "en-GB")
    }

    func testEnglishWithoutRegionMatchDefaultsToUS() {
        let r = SpeechLocaleResolver.resolve(candidate: Locale(identifier: "en"),
                                             supported: locales(["en-AU", "en-GB", "en-US"]))
        XCTAssertEqual(r.map(SpeechLocaleResolver.bcp47), "en-US")
    }

    func testRegionalVariantFallsBackToSameLanguage() {
        let r = SpeechLocaleResolver.resolve(candidate: Locale(identifier: "es-419"),
                                             supported: locales(["en-US", "es-ES", "es-MX"]))
        XCTAssertEqual(r?.language.languageCode?.identifier, "es")
    }

    func testUnsupportedLanguageReturnsNil() {
        let r = SpeechLocaleResolver.resolve(candidate: Locale(identifier: "xx-XX"),
                                             supported: locales(["en-US", "ja-JP"]))
        XCTAssertNil(r)
    }

    func testTraditionalChineseNeverFallsBackToSimplified() {
        let supported = locales(["en-US", "zh-CN"])
        XCTAssertNil(SpeechLocaleResolver.resolve(candidate: Locale(identifier: "zh-TW"), supported: supported))
        XCTAssertNil(SpeechLocaleResolver.resolve(candidate: Locale(identifier: "zh-Hant-HK"), supported: supported))
    }

    func testTraditionalChineseUsesTraditionalWhenSupported() {
        let r = SpeechLocaleResolver.resolve(candidate: Locale(identifier: "zh-TW"),
                                             supported: locales(["zh-CN", "zh-TW"]))
        XCTAssertEqual(r.map(SpeechLocaleResolver.bcp47), "zh-TW")
        let hk = SpeechLocaleResolver.resolve(candidate: Locale(identifier: "zh-HK"),
                                              supported: locales(["zh-CN", "zh-TW"]))
        XCTAssertEqual(hk.map(SpeechLocaleResolver.chineseScript), "Hant")
    }

    func testSimplifiedChineseNeverFallsBackToTraditional() {
        XCTAssertNil(SpeechLocaleResolver.resolve(candidate: Locale(identifier: "zh-CN"),
                                                  supported: locales(["zh-TW"])))
    }

    func testCandidateDefaultsToDeviceLanguage() {
        XCTAssertEqual(SpeechLocaleResolver.candidate(setting: "ja-JP", preferredLanguages: ["en-US"]).identifier, "ja-JP")
        XCTAssertEqual(SpeechLocaleResolver.candidate(setting: nil, scriptLanguage: "ko-KR", preferredLanguages: ["en-US"]).identifier, "ko-KR")
        XCTAssertEqual(SpeechLocaleResolver.candidate(setting: nil, preferredLanguages: ["pt-BR", "en-US"]).identifier, "pt-BR")
    }

    // MARK: Live runtime check (Simulator)

    func testRuntimeCheckForEnglishAndJapaneseDoesNotCrash() {
        for id in ["en-US", "ja-JP", "zh-TW"] {
            let report = SpeechAvailability.check(candidate: Locale(identifier: id))
            print("VF-AVAIL \(id): \(report.debugSummary)")
            XCTAssertEqual(report.requestedLocaleIdentifier, id)
        }
        print("VF-AVAIL on-device locales: \(SpeechAvailability.onDeviceSupportedLocales().map(SpeechLocaleResolver.bcp47))")
    }
}
