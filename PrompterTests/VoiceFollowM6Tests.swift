import AVFoundation
import CoreGraphics
import XCTest
@testable import Prompter

@MainActor
final class VoiceFollowM6Tests: XCTestCase {
    private let en = Locale(identifier: "en-US")

    private func makeReport(_ availability: VoiceFollowAvailability, resolved: String? = "en-US") -> SpeechAvailabilityReport {
        SpeechAvailabilityReport(speechPermission: .authorized, microphonePermission: .granted,
                                 requestedLocaleIdentifier: "en-US", resolvedLocaleIdentifier: resolved,
                                 recognizerExists: true, recognizerIsAvailable: true,
                                 supportsOnDeviceRecognition: true, availability: availability)
    }

    private func locales(_ ids: [String]) -> [Locale] { ids.map { Locale(identifier: $0) } }

    // MARK: 1. Locale pass (plan section 6.4)

    func testLocalePassAcrossTargetMarkets() {
        let supported = locales(["en-US", "en-GB", "ja-JP", "ko-KR", "ar-SA", "es-ES", "es-MX", "es-US", "pt-PT", "pt-BR", "zh-CN"])
        // English defaults to en-US when no region matches.
        XCTAssertEqual(SpeechLocaleResolver.resolve(candidate: Locale(identifier: "en"), supported: supported).map(SpeechLocaleResolver.bcp47), "en-US")
        XCTAssertEqual(SpeechLocaleResolver.resolve(candidate: Locale(identifier: "en-GB"), supported: supported).map(SpeechLocaleResolver.bcp47), "en-GB")
        // Japanese, Korean, Arabic.
        XCTAssertEqual(SpeechLocaleResolver.resolve(candidate: Locale(identifier: "ja"), supported: supported).map(SpeechLocaleResolver.bcp47), "ja-JP")
        XCTAssertEqual(SpeechLocaleResolver.resolve(candidate: Locale(identifier: "ko"), supported: supported).map(SpeechLocaleResolver.bcp47), "ko-KR")
        XCTAssertEqual(SpeechLocaleResolver.resolve(candidate: Locale(identifier: "ar"), supported: supported).map(SpeechLocaleResolver.bcp47), "ar-SA")
        // Latin American Spanish prefers es-MX over es-ES.
        XCTAssertEqual(SpeechLocaleResolver.resolve(candidate: Locale(identifier: "es-419"), supported: supported).map(SpeechLocaleResolver.bcp47), "es-MX")
        // Portuguese prefers pt-BR over pt-PT.
        XCTAssertEqual(SpeechLocaleResolver.resolve(candidate: Locale(identifier: "pt"), supported: supported).map(SpeechLocaleResolver.bcp47), "pt-BR")
        // Chinese (Taiwan) never crosses to Simplified zh-CN -> nil -> unavailable fallback.
        XCTAssertNil(SpeechLocaleResolver.resolve(candidate: Locale(identifier: "zh-TW"), supported: supported))
        let report = SpeechAvailability.evaluate(requested: Locale(identifier: "zh-TW"),
                                                 resolved: nil,
                                                 recognizerExists: false,
                                                 recognizerIsAvailable: false,
                                                 supportsOnDeviceRecognition: false,
                                                 speechPermission: .authorized,
                                                 microphonePermission: .granted)
        XCTAssertEqual(report.availability, .unavailable(.recognizerMissing))
    }

    // MARK: 2. Interruptions, route changes, backgrounding (plan section 10.3)

    func testAudioInterruptionPausesAndResumesCleanly() {
        let fake = FakeSpeechRecognizer()
        var sources: [FakeAudioSource] = []
        let c = VoiceFollowController(
            recognizer: fake,
            availabilityCheck: { _ in self.makeReport(.available(localeIdentifier: "en-US")) }
        )
        c.setAudioSourceProvider {
            let s = FakeAudioSource()
            sources.append(s)
            return s
        }
        c.prepare()
        let initial = FakeAudioSource()
        c.startListening(audioSource: initial)
        XCTAssertEqual(c.state, .listening)

        // Phone call / Siri begins.
        c.handleAudioInterruption(began: true, shouldResume: false)
        XCTAssertEqual(c.state, .pausedByUser)
        XCTAssertTrue(initial.stopped)

        // Interruption ends with shouldResume = true.
        c.handleAudioInterruption(began: false, shouldResume: true)
        XCTAssertEqual(c.state, .listening)
        XCTAssertEqual(sources.count, 1)
        XCTAssertTrue(sources[0].started)
    }

    func testAudioRouteChangeRestartsSourceWithoutLosingPosition() async {
        let fake = FakeSpeechRecognizer()
        let lines = ScriptOutline.lines("Welcome to the show everyone today")
        var created: [FakeAudioSource] = []
        let c = VoiceFollowController(
            recognizer: fake,
            availabilityCheck: { _ in self.makeReport(.available(localeIdentifier: "en-US")) }
        )
        c.setAudioSourceProvider {
            let s = FakeAudioSource()
            created.append(s)
            return s
        }
        c.updateScript(lines: lines, lineTops: [0: 0], defaultLineHeight: 60)
        c.prepare()
        let first = FakeAudioSource()
        c.startListening(audioSource: first)

        fake.emit(RecognitionEvent(text: "welcome to the", isFinal: true, taskID: 0))
        for _ in 0..<40 where c.alignerPosition < 2 { try? await Task.sleep(for: .milliseconds(15)) }
        XCTAssertEqual(c.alignerPosition, 2)

        // Headset unplugged -> swaps to fresh audio source, keeps aligner position.
        c.handleAudioRouteChange(reason: .oldDeviceUnavailable)
        XCTAssertTrue(first.stopped)
        XCTAssertEqual(created.count, 1)
        XCTAssertTrue(created[0].started)
        XCTAssertEqual(c.state, .listening)
        XCTAssertEqual(c.alignerPosition, 2)
    }

    func testBackgroundingPausesAndForegroundResumesWhenPlaying() {
        var resumed: [FakeAudioSource] = []
        let c = VoiceFollowController(
            recognizer: FakeSpeechRecognizer(),
            availabilityCheck: { _ in self.makeReport(.available(localeIdentifier: "en-US")) }
        )
        c.setAudioSourceProvider {
            let s = FakeAudioSource()
            resumed.append(s)
            return s
        }
        c.prepare()
        let first = FakeAudioSource()
        c.startListening(audioSource: first)
        c.handleScenePhaseChange(active: false, isPlaying: true)
        XCTAssertEqual(c.state, .pausedByUser)
        XCTAssertTrue(first.stopped)

        c.handleScenePhaseChange(active: true, isPlaying: true)
        XCTAssertEqual(c.state, .listening)
        XCTAssertEqual(resumed.count, 1)
    }

    // MARK: 3. Camera switching while listening

    func testCameraSwitchingHandsOffAudioSourceWithoutLosingPosition() async {
        let fake = FakeSpeechRecognizer()
        let lines = ScriptOutline.lines("One two three four five six")
        let c = VoiceFollowController(
            recognizer: fake,
            availabilityCheck: { _ in self.makeReport(.available(localeIdentifier: "en-US")) }
        )
        c.updateScript(lines: lines, lineTops: [0: 0], defaultLineHeight: 60)
        c.prepare()
        let engineSource = FakeAudioSource()
        c.startListening(audioSource: engineSource)

        fake.emit(RecognitionEvent(text: "one two three", isFinal: true, taskID: 0))
        for _ in 0..<40 where c.alignerPosition < 2 { try? await Task.sleep(for: .milliseconds(15)) }
        XCTAssertEqual(c.alignerPosition, 2)

        // Toggle camera ON: switch to capture source.
        let captureSource = FakeAudioSource()
        c.switchAudioSource(to: captureSource)
        XCTAssertTrue(engineSource.stopped)
        XCTAssertTrue(captureSource.started)
        XCTAssertEqual(c.state, .listening)
        XCTAssertEqual(c.alignerPosition, 2)

        // Toggle camera OFF: switch back to engine source; if new source fails, drops cleanly to fallback.
        let failingSource = FakeAudioSource()
        failingSource.startError = AudioSourceError.audioInputUnavailable
        c.switchAudioSource(to: failingSource)
        XCTAssertTrue(captureSource.stopped)
        XCTAssertEqual(c.state, .fallback(.audioUnavailable))
        XCTAssertEqual(c.statusMessage, VoiceFollowCopy.fallbackMessage)
    }

    // MARK: 4. Keyboard override and automatic resume

    func testKeyboardNudgeOverrideAutoResumesAtNewLine() async {
        let engine = ScrollEngine()
        engine.speed = 60
        engine.maxOffset = 500
        let lines = ScriptOutline.lines("First line\nSecond line\nThird line")
        let c = VoiceFollowController(
            recognizer: FakeSpeechRecognizer(),
            availabilityCheck: { _ in self.makeReport(.available(localeIdentifier: "en-US")) },
            overrideResumeDelay: 0.08
        )
        c.attach(engine: engine)
        c.updateScript(lines: lines, lineTops: [0: 0, 1: 60, 2: 120], defaultLineHeight: 60)
        c.prepare()
        c.startListening(audioSource: FakeAudioSource())
        XCTAssertEqual(c.state, .listening)

        // Simulate keyboard Page Down nudge to line 2 (offset 120).
        engine.nudge(by: 120)
        c.manualOverride(currentOffset: engine.offset)
        XCTAssertEqual(c.state, .manualOverride)
        XCTAssertEqual(engine.speedMultiplier, 0)

        // Wait for override resume delay -> re-syncs to line 2 and resumes listening.
        for _ in 0..<30 where c.state == .manualOverride { try? await Task.sleep(for: .milliseconds(15)) }
        XCTAssertEqual(c.state, .listening)
        // Line 2 starts at token index 4 ("third"), so resync sets pos = 3.
        XCTAssertEqual(c.alignerPosition, 3)
    }

    // MARK: 5. Spoken years

    func testSpokenYearsMatchDigits() {
        XCTAssertEqual(ScriptTokenizer.englishNumberRun(["nineteen", "eighty", "four"])?.value, 1984)
        XCTAssertEqual(ScriptTokenizer.englishNumberRun(["twenty", "twenty", "six"])?.value, 2026)
        XCTAssertEqual(ScriptTokenizer.englishNumberRun(["nineteen", "twelve"])?.value, 1912)
        XCTAssertEqual(ScriptTokenizer.englishNumberRun(["twenty", "oh", "five"])?.value, 2005)
        XCTAssertEqual(ScriptTokenizer.englishNumberRun(["two", "thousand", "and", "six"])?.value, 2006)

        let scriptTokens = ScriptTokenizer.tokenize(lines: ScriptOutline.lines("In 1984 and 2026 we built it."), locale: en)
        var aligner = ScriptAligner(tokens: scriptTokens)
        let spoken = ScriptTokenizer.normalize(
            words: ["in", "nineteen", "eighty", "four", "and", "twenty", "twenty", "six", "we", "built", "it"].map { RecognizedWord(text: $0) },
            locale: en
        )
        XCTAssertEqual(spoken.map(\.norm), ["in", "1984", "and", "2026", "we", "built", "it"])
        for (i, var w) in spoken.enumerated() {
            w.stable = true
            aligner.feed(w, at: Double(i) * 0.4)
        }
        XCTAssertEqual(aligner.pos, scriptTokens.count - 1)
    }

    // MARK: 6. Filler-word check in skip rule

    func testAllFillerRunDoesNotTriggerSkip() {
        let text = """
        Welcome to the studio today everyone.
        Alpha bravo charlie delta echo foxtrot golf hotel india juliet.
        And so it is in the moment now.
        """
        let tokens = ScriptTokenizer.tokenize(lines: ScriptOutline.lines(text), locale: en)
        var aligner = ScriptAligner(tokens: tokens)
        for (i, w) in ["welcome", "to", "the"].enumerated() {
            var n = ScriptTokenizer.normalize(words: [RecognizedWord(text: w)], locale: en)[0]
            n.stable = true
            aligner.feed(n, at: Double(i) * 0.4)
        }
        let before = aligner.pos
        // "and so it is" is 4 words further ahead, unique, but 100% common filler -> must NOT skip.
        for (i, w) in ["and", "so", "it", "is"].enumerated() {
            var n = ScriptTokenizer.normalize(words: [RecognizedWord(text: w)], locale: en)[0]
            n.stable = true
            let event = aligner.feed(n, at: 2 + Double(i) * 0.4)
            if case .skipped = event { XCTFail("All-filler run must not trigger a skip") }
        }
        XCTAssertEqual(aligner.pos, before)
    }

    // MARK: 7. Edge cases: script edit, font size, orientation changes during listening

    func testScriptEditAndLayoutChangesDuringListeningPreservePlace() {
        let engine = ScrollEngine()
        engine.speed = 60
        engine.maxOffset = 600
        engine.offset = 60 // at line 1
        let c = VoiceFollowController(
            recognizer: FakeSpeechRecognizer(),
            availabilityCheck: { _ in self.makeReport(.available(localeIdentifier: "en-US")) }
        )
        c.attach(engine: engine)
        let lines = ScriptOutline.lines("First line here\nSecond line here\nThird line here")
        c.updateScript(lines: lines, lineTops: [0: 0, 1: 60, 2: 120], defaultLineHeight: 60)
        c.prepare()
        c.startListening(audioSource: FakeAudioSource())
        XCTAssertEqual(c.alignerPosition, 2) // just before line 1 ("second")

        // Script edited while listening: stays synced to line 1 instead of resetting to -1.
        let edited = ScriptOutline.lines("First line updated here\nSecond line revised\nThird line here")
        c.updateScript(lines: edited, lineTops: [0: 0, 1: 60, 2: 120], defaultLineHeight: 60)
        XCTAssertEqual(c.alignerPosition, 3) // just before line 1 ("second", index 4)
        XCTAssertEqual(c.state, .listening)

        // Font size / orientation reflow updates lineTops without disturbing state or position.
        c.updateLayout(lineTops: [0: 0, 1: 90, 2: 180], defaultLineHeight: 90)
        XCTAssertEqual(c.alignerPosition, 3)
        XCTAssertEqual(c.state, .listening)
    }

    // MARK: M7 hardening

    /// Events must still reach the controller after pause/resume and stop/start cycles
    /// (the recognition event stream has a single consumer).
    func testEventsStillDeliveredAfterPauseResumeAndStopStart() async {
        let fake = FakeSpeechRecognizer()
        let c = VoiceFollowController(recognizer: fake,
                                      availabilityCheck: { _ in self.makeReport(.available(localeIdentifier: "en-US")) })
        var received: [Int] = []
        c.onEvent = { received.append($0.taskID) }
        c.prepare()
        c.startListening(audioSource: FakeAudioSource())
        fake.emit(RecognitionEvent(text: "one", isFinal: false, taskID: 0))
        for _ in 0..<50 where received.count < 1 { try? await Task.sleep(for: .milliseconds(20)) }

        c.pauseListening()
        c.startListening(audioSource: FakeAudioSource())
        XCTAssertEqual(c.state, .listening)
        fake.emit(RecognitionEvent(text: "two", isFinal: false, taskID: 1))
        for _ in 0..<50 where received.count < 2 { try? await Task.sleep(for: .milliseconds(20)) }

        c.stop()
        c.prepare()
        c.startListening(audioSource: FakeAudioSource())
        XCTAssertEqual(c.state, .listening)
        fake.emit(RecognitionEvent(text: "three", isFinal: false, taskID: 2))
        for _ in 0..<50 where received.count < 3 { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(received, [0, 1, 2])
        c.stop()
    }

    /// Repeated stop calls and stop while not listening are harmless.
    func testRepeatedStopIsSafe() {
        let fake = FakeSpeechRecognizer()
        let audio = FakeAudioSource()
        let c = VoiceFollowController(recognizer: fake,
                                      availabilityCheck: { _ in self.makeReport(.available(localeIdentifier: "en-US")) })
        c.stop()
        c.prepare()
        c.startListening(audioSource: audio)
        c.stop()
        c.stop()
        XCTAssertEqual(c.state, .off)
        XCTAssertFalse(c.isListening)
        XCTAssertTrue(audio.stopped)
    }

    /// Plan sections 7.7 and 14: every tunable default.
    func testAllTuningDefaultsMatchPlanSections77And14() {
        let t = VoiceFollowTuning.default
        XCTAssertEqual(t.forwardWindow, 6)
        XCTAssertEqual(t.fuzzyMin, 0.75)
        XCTAssertEqual(t.confMin, 0.3)
        XCTAssertEqual(t.skipWindow, 60)
        XCTAssertEqual(t.skipRunMin, 4)
        XCTAssertEqual(t.backWindow, 25)
        XCTAssertEqual(t.repeatRun, 3)
        XCTAssertEqual(t.pauseGap, 0.8)          // section 14 #7
        XCTAssertEqual(t.adlibSlowAfter, 2.5)    // section 14 #6
        XCTAssertEqual(t.lostAfter, 8)
        XCTAssertEqual(t.paceWindow, 6)
        XCTAssertEqual(t.minWPS, 0.8)
        XCTAssertEqual(t.maxWPS, 5.0)
        XCTAssertEqual(t.Kp, 1.2)
        XCTAssertEqual(t.tau, 0.35)
        XCTAssertEqual(t.maxAccel, 250)
        XCTAssertEqual(t.maxSpeedFactor, 2.5)
        XCTAssertEqual(t.absoluteMaxSpeed, 300)
        XCTAssertEqual(t.glideMaxDuration, 0.6)
        XCTAssertEqual(t.restartAfter, 50)
        XCTAssertEqual(t.maxRestartFailures, 3)
        XCTAssertEqual(t.fallbackHold, 2)
        XCTAssertEqual(t.reviseWindow, 4)
        XCTAssertEqual(VoiceFollowController.overrideResumeDelay, 2.0)  // section 14 #8
    }
}
