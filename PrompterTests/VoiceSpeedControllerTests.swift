import CoreGraphics
import XCTest
@testable import Prompter

final class VoiceSpeedControllerTests: XCTestCase {
    private let en = Locale(identifier: "en-US")

    private func makeMap(_ text: String, lineHeight: CGFloat = 60) -> (tokens: [ScriptToken], map: TokenOffsetMap) {
        let lines = ScriptOutline.lines(text)
        let tokens = ScriptTokenizer.tokenize(lines: lines, locale: en)
        var tops: [Int: CGFloat] = [:]
        for line in lines { tops[line.id] = CGFloat(line.id) * lineHeight }
        let map = TokenOffsetMap(tokens: tokens, lines: lines, lineTops: tops, defaultLineHeight: lineHeight)
        return (tokens, map)
    }

    // MARK: Regression: constant scroll unchanged when voice-follow is off

    func testConstantScrollUnchangedWhenVoiceFollowOff() {
        let engine = ScrollEngine()
        engine.speed = 60
        engine.maxOffset = 500
        engine.externalDrive = false
        // Changing speedMultiplier must have zero effect when externalDrive is false.
        engine.speedMultiplier = 0.0
        var frameHookCalled = false
        engine.onFrame = { _ in frameHookCalled = true }

        engine.play()
        engine.step(at: 1.0) // primes lastTimestamp
        engine.step(at: 2.0) // dt = 1.0 s -> +60 pt
        XCTAssertEqual(engine.offset, 60, accuracy: 0.001)
        XCTAssertFalse(frameHookCalled)
        XCTAssertTrue(engine.isPlaying)

        engine.speedMultiplier = 2.5
        engine.step(at: 2.5) // dt = 0.5 s -> +30 pt
        XCTAssertEqual(engine.offset, 90, accuracy: 0.001)

        // Reaching maxOffset stops playback exactly as before.
        engine.step(at: 10.0) // dt = 7.5 s -> clamped at 500
        XCTAssertEqual(engine.offset, 500, accuracy: 0.001)
        XCTAssertFalse(engine.isPlaying)
    }

    func testExternalDriveAppliesMultiplierAndAllowsZeroHold() {
        let engine = ScrollEngine()
        engine.speed = 60
        engine.maxOffset = 500
        engine.externalDrive = true
        engine.speedMultiplier = 0.0
        var dts: [CFTimeInterval] = []
        engine.onFrame = { dts.append($0) }

        engine.play()
        engine.step(at: 1.0)
        engine.step(at: 1.5) // hold at 0 without pausing
        XCTAssertEqual(engine.offset, 0, accuracy: 0.001)
        XCTAssertTrue(engine.isPlaying)
        XCTAssertEqual(dts.count, 1)

        engine.speedMultiplier = 1.5
        engine.step(at: 2.5) // 60 * 1.5 * 1.0 = 90
        XCTAssertEqual(engine.offset, 90, accuracy: 0.001)
        XCTAssertTrue(engine.isPlaying)
    }

    func testGlideMovesSmoothlyAndNeverSnaps() {
        let engine = ScrollEngine()
        engine.speed = 60
        engine.maxOffset = 1000
        engine.offset = 100
        engine.glide(to: 400, maxDuration: 0.6)
        XCTAssertTrue(engine.isJumping)

        engine.step(at: 10.0) // t = 0
        XCTAssertEqual(engine.offset, 100, accuracy: 0.001)
        engine.step(at: 10.3) // halfway
        XCTAssertGreaterThan(engine.offset, 150)
        XCTAssertLessThan(engine.offset, 350)
        engine.step(at: 10.65) // finished
        XCTAssertEqual(engine.offset, 400, accuracy: 0.001)
        XCTAssertFalse(engine.isJumping)
    }

    // MARK: TokenOffsetMap

    func testTokenOffsetInterpolationAndLineLookup() {
        let (_, map) = makeMap("First line here\nSecond line here\nThird line here", lineHeight: 60)
        // First token on line 0 starts at char 0 -> offset 0.
        XCTAssertEqual(map.offset(forToken: 0) ?? -1, 0, accuracy: 0.01)
        // Second token on line 0 starts at char 6 of 15 -> 60 * 6/15 = 24.
        XCTAssertEqual(map.offset(forToken: 1) ?? -1, 24, accuracy: 0.5)
        // First token on line 1 starts at offset 60.
        XCTAssertEqual(map.offset(forToken: 3) ?? -1, 60, accuracy: 0.01)
        XCTAssertEqual(map.lineID(at: 0), 0)
        XCTAssertEqual(map.lineID(at: 59), 0)
        XCTAssertEqual(map.lineID(at: 60), 1)
        XCTAssertEqual(map.lineID(at: 125), 2)
        // 3 tokens per 60 pt line -> 20 pt/token.
        XCTAssertEqual(map.pointsPerToken(near: 3), 20, accuracy: 0.5)
    }

    // MARK: VoiceSpeedController

    func testAccelerationLimitAndSmoothPauseStop() {
        let (_, map) = makeMap("One two three four five\nSix seven eight nine ten", lineHeight: 60)
        var ctrl = VoiceSpeedController()
        let tuning = VoiceFollowTuning.default
        let dt = 1.0 / 60.0
        var prevSpeed = 0.0

        // Ramp up while speaking for 1.5 s.
        for step in 0..<90 {
            let now = Double(step) * dt
            _ = ctrl.update(dt: dt, now: now, isPlaying: true, isPausedByUser: false,
                            isLost: false, isFallback: false, adlibSlow: false,
                            lastWordTime: now, recentMatches: [(0, 0), (3, 1.0)],
                            pos: 2, currentOffset: 0, userSpeed: 60, offsetMap: map)
            let accel = abs(ctrl.currentSpeed - prevSpeed) / dt
            XCTAssertLessThanOrEqual(accel, tuning.maxAccel + 0.5)
            prevSpeed = ctrl.currentSpeed
        }
        XCTAssertGreaterThan(ctrl.currentSpeed, 30)

        // Silence > pauseGap (0.8 s) eases speed smoothly down to ~0 without violating maxAccel.
        let lastWord = 1.5
        for step in 0..<180 {
            let now = lastWord + Double(step) * dt
            _ = ctrl.update(dt: dt, now: now, isPlaying: true, isPausedByUser: false,
                            isLost: false, isFallback: false, adlibSlow: false,
                            lastWordTime: lastWord, recentMatches: [(0, 0), (3, 1.0)],
                            pos: 2, currentOffset: 30, userSpeed: 60, offsetMap: map)
            let accel = abs(ctrl.currentSpeed - prevSpeed) / dt
            XCTAssertLessThanOrEqual(accel, tuning.maxAccel + 0.5)
            prevSpeed = ctrl.currentSpeed
        }
        XCTAssertLessThan(ctrl.currentSpeed, 1.0)
    }

    func testFallbackHoldsSteadySpeedThenEasesToUserSpeed() {
        let (_, map) = makeMap("One two three four five\nSix seven eight nine ten", lineHeight: 60)
        var ctrl = VoiceSpeedController()
        let dt = 0.1
        // Establish a steady speed higher than userSpeed (e.g., ~100 pt/s vs userSpeed 60).
        for step in 0..<25 {
            let now = Double(step) * dt
            _ = ctrl.update(dt: dt, now: now, isPlaying: true, isPausedByUser: false,
                            isLost: false, isFallback: false, adlibSlow: false,
                            lastWordTime: now, recentMatches: [(0, 0), (5, 1.0)],
                            pos: 4, currentOffset: 0, userSpeed: 60, offsetMap: map)
        }
        let steady = ctrl.lastSteadySpeed ?? 0
        XCTAssertGreaterThan(steady, 75)

        // During first 2 s of fallback, holds near steady speed.
        for step in 0..<15 {
            let now = 3.0 + Double(step) * dt
            _ = ctrl.update(dt: dt, now: now, isPlaying: true, isPausedByUser: false,
                            isLost: false, isFallback: true, adlibSlow: false,
                            lastWordTime: 2.5, recentMatches: [],
                            pos: 4, currentOffset: 50, userSpeed: 60, offsetMap: map)
        }
        XCTAssertEqual(ctrl.currentSpeed, steady, accuracy: 5)

        // After fallbackHold (2 s), eases to userSpeed (60).
        for step in 0..<40 {
            let now = 5.1 + Double(step) * dt
            _ = ctrl.update(dt: dt, now: now, isPlaying: true, isPausedByUser: false,
                            isLost: false, isFallback: true, adlibSlow: false,
                            lastWordTime: 2.5, recentMatches: [],
                            pos: 4, currentOffset: 50, userSpeed: 60, offsetMap: map)
        }
        XCTAssertEqual(ctrl.currentSpeed, 60, accuracy: 1.0)
    }

    func testLostStateStopsScrollAndAdlibSlows() {
        let (_, map) = makeMap("One two three four five\nSix seven eight nine ten", lineHeight: 60)
        var ctrl = VoiceSpeedController()
        let dt = 0.1
        for step in 0..<20 {
            let now = Double(step) * dt
            _ = ctrl.update(dt: dt, now: now, isPlaying: true, isPausedByUser: false,
                            isLost: false, isFallback: false, adlibSlow: false,
                            lastWordTime: now, recentMatches: [],
                            pos: 0, currentOffset: 0, userSpeed: 60, offsetMap: map)
        }
        let normal = ctrl.currentSpeed
        XCTAssertEqual(normal, 60, accuracy: 2)

        // Ad-lib slows to half.
        for step in 0..<25 {
            let now = 2.0 + Double(step) * dt
            _ = ctrl.update(dt: dt, now: now, isPlaying: true, isPausedByUser: false,
                            isLost: false, isFallback: false, adlibSlow: true,
                            lastWordTime: now, recentMatches: [],
                            pos: 0, currentOffset: 0, userSpeed: 60, offsetMap: map)
        }
        XCTAssertEqual(ctrl.currentSpeed, 30, accuracy: 2)

        // Lost eases to 0.
        for step in 0..<25 {
            let now = 5.0 + Double(step) * dt
            _ = ctrl.update(dt: dt, now: now, isPlaying: true, isPausedByUser: false,
                            isLost: true, isFallback: false, adlibSlow: false,
                            lastWordTime: now, recentMatches: [],
                            pos: 0, currentOffset: 0, userSpeed: 60, offsetMap: map)
        }
        XCTAssertLessThan(ctrl.currentSpeed, 1)
    }

    // MARK: Bidirectional split contractions (Nihar M4 requirement)

    func testSplitContractionMatchesBothWays() {
        // Direction 1: script has "don't", speaker says "do not".
        let scriptContracted = ScriptTokenizer.tokenize(lines: ScriptOutline.lines("We don't stop here."), locale: en)
        var a1 = ScriptAligner(tokens: scriptContracted)
        let spokenExpanded = ScriptTokenizer.normalize(
            words: ["we", "do", "not", "stop", "here"].map { RecognizedWord(text: $0) },
            locale: en
        )
        XCTAssertEqual(spokenExpanded.map(\.norm), ["we", "donot", "stop", "here"])
        for (i, var w) in spokenExpanded.enumerated() {
            w.stable = true
            a1.feed(w, at: Double(i) * 0.4)
        }
        XCTAssertEqual(a1.pos, scriptContracted.count - 1)

        // Direction 2: script has "do not", speaker says "don't".
        let scriptExpanded = ScriptTokenizer.tokenize(lines: ScriptOutline.lines("We do not stop here."), locale: en)
        XCTAssertEqual(scriptExpanded.map(\.norm), ["we", "donot", "stop", "here"])
        var a2 = ScriptAligner(tokens: scriptExpanded)
        let spokenContracted = ScriptTokenizer.normalize(
            words: ["we", "don't", "stop", "here"].map { RecognizedWord(text: $0) },
            locale: en
        )
        for (i, var w) in spokenContracted.enumerated() {
            w.stable = true
            a2.feed(w, at: Double(i) * 0.4)
        }
        XCTAssertEqual(a2.pos, scriptExpanded.count - 1)

        // Also check punctuation on contractions ("it's," <-> "it is") and "we're" <-> "we are".
        let t3 = ScriptTokenizer.tokenize(lines: ScriptOutline.lines("It's ready, we are going."), locale: en)
        let w3 = ScriptTokenizer.normalize(
            words: ["it", "is", "ready", "we're", "going"].map { RecognizedWord(text: $0) },
            locale: en
        )
        XCTAssertEqual(t3.map(\.norm), w3.map(\.norm))
    }
}
