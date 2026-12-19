import Speech
import XCTest
@testable import Prompter

final class CaptionTests: XCTestCase {
    func testSRTFormattingExactTimestampsAndMultiline() {
        let cues = [
            CaptionCue(id: 1, start: 0.0, end: 2.5, lines: ["Hello world!"]),
            CaptionCue(id: 2, start: 65.123, end: 3661.987, lines: ["Line one", "Line two with & <chars>"])
        ]
        let srt = CaptionExporter.formatSRT(cues)
        let expected = """
        1
        00:00:00,000 --> 00:00:02,500
        Hello world!

        2
        00:01:05,123 --> 01:01:01,987
        Line one
        Line two with & <chars>
        """ + "\n"
        XCTAssertEqual(srt, expected)
        XCTAssertEqual(CaptionExporter.formatSRT([]), "")
    }

    func testWebVTTFormattingExactTimestampsAndHeader() {
        let cues = [
            CaptionCue(id: 1, start: 0.5, end: 3.25, lines: ["First cue"]),
            CaptionCue(id: 2, start: 3.25, end: 7.005, lines: ["Second cue", "Second line"])
        ]
        let vtt = CaptionExporter.formatWebVTT(cues)
        let expected = """
        WEBVTT

        00:00:00.500 --> 00:00:03.250
        First cue

        00:00:03.250 --> 00:00:07.005
        Second cue
        Second line
        """ + "\n"
        XCTAssertEqual(vtt, expected)
        XCTAssertEqual(CaptionExporter.formatWebVTT([]), "WEBVTT\n")
    }

    func testWriteSidecarsCreatesSRTAndVTTAlongsideVideo() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("CaptionTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let videoURL = dir.appendingPathComponent("take-01.mov")
        try Data("stub".utf8).write(to: videoURL)
        let cues = [CaptionCue(id: 1, start: 0.0, end: 2.0, lines: ["Testing sidecar export."])]

        let result = try CaptionExporter.writeSidecars(cues: cues, alongside: videoURL)
        XCTAssertEqual(result.cueCount, 1)
        XCTAssertEqual(result.srtURL.lastPathComponent, "take-01.srt")
        XCTAssertEqual(result.vttURL.lastPathComponent, "take-01.vtt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.srtURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.vttURL.path))
        XCTAssertTrue(try String(contentsOf: result.srtURL, encoding: .utf8).contains("00:00:00,000 --> 00:00:02,000"))
        XCTAssertTrue(try String(contentsOf: result.vttURL, encoding: .utf8).hasPrefix("WEBVTT"))
    }

    func testCueSegmentationRespectsLineWidthAndTwoLineLimit() {
        let sentence = "Steady Prompter keeps your script moving smoothly while you speak naturally on camera without looking away."
        let rawWords = sentence.split(separator: " ").enumerated().map { idx, token in
            CaptionWord(text: String(token), start: Double(idx) * 0.35, duration: 0.3)
        }
        let cues = CaptionTrackBuilder.buildCues(from: rawWords)
        XCTAssertGreaterThanOrEqual(cues.count, 2)
        for (i, cue) in cues.enumerated() {
            XCTAssertEqual(cue.id, i + 1)
            XCTAssertLessThanOrEqual(cue.lines.count, 2, "Cue exceeded 2 lines: \(cue.text)")
            for line in cue.lines {
                XCTAssertLessThanOrEqual(line.count, 42, "Line exceeded 42 chars: \(line)")
            }
            XCTAssertLessThan(cue.start, cue.end)
            if i > 0 {
                XCTAssertGreaterThanOrEqual(cue.start, cues[i - 1].end, "Cues must be strictly non-overlapping")
            }
        }
    }

    func testMonotonicNonOverlappingWithOutOfOrderAndOverlappingSegments() {
        let messyWords = [
            CaptionWord(text: "second", start: 2.0, duration: 1.5),
            CaptionWord(text: "first", start: 0.5, duration: 2.0),
            CaptionWord(text: "third", start: 4.5, duration: 0.2),
            CaptionWord(text: "fourth", start: 6.2, duration: 0.4)
        ]
        let cues = CaptionTrackBuilder.buildCues(from: messyWords)
        XCTAssertFalse(cues.isEmpty)
        for i in 0..<cues.count {
            XCTAssertGreaterThanOrEqual(cues[i].start, 0)
            XCTAssertLessThan(cues[i].start, cues[i].end)
            if i > 0 {
                XCTAssertGreaterThanOrEqual(cues[i].start, cues[i - 1].end)
            }
        }
    }

    func testWordsFromRecognitionEvent() {
        let event = RecognitionEvent(
            words: [
                RecognizedWord(text: "Hello", confidence: 0.95, start: 1.0, duration: 0.4),
                RecognizedWord(text: "world", confidence: 0.92, start: 1.5, duration: 0.5)
            ],
            isFinal: true,
            taskID: 1
        )
        let words = CaptionTrackBuilder.words(from: event)
        XCTAssertEqual(words.count, 2)
        XCTAssertEqual(words[0].text, "Hello")
        XCTAssertEqual(words[1].start, 1.5, accuracy: 0.001)
    }

    func testOnDeviceOnlyEnforcementRejectsWhenUnsupported() async {
        let unsupportedReport = SpeechAvailability.evaluate(
            requested: Locale(identifier: "en-US"),
            resolved: Locale(identifier: "en-US"),
            recognizerExists: true,
            recognizerIsAvailable: true,
            supportsOnDeviceRecognition: false,
            speechPermission: .authorized,
            microphonePermission: .granted
        )
        let transcriber = OnDeviceCaptionTranscriber(
            availabilityCheck: { _ in unsupportedReport }
        )
        let dummyURL = URL(fileURLWithPath: "/tmp/nonexistent-recording.mov")
        do {
            _ = try await transcriber.transcribeFile(at: dummyURL, locale: Locale(identifier: "en-US"))
            XCTFail("Expected CaptionError.onDeviceUnsupported")
        } catch let error as CaptionError {
            XCTAssertEqual(error, .onDeviceUnsupported)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        // Also verify OnDeviceRecognition.makeURLRequest returns nil when recognizer lacks on-device support.
        if let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")) {
            let req = OnDeviceRecognition.makeURLRequest(for: recognizer, url: dummyURL)
            if recognizer.supportsOnDeviceRecognition {
                XCTAssertNotNil(req)
                XCTAssertTrue(req?.requiresOnDeviceRecognition == true)
            } else {
                XCTAssertNil(req)
            }
        }
    }

    func testProGatingAndDefaultOff() {
        XCTAssertFalse(CaptionSettings.defaultEnabled)
        XCTAssertFalse(CaptionSettings.isEffectivelyEnabled(userSetting: false, isPro: false))
        XCTAssertFalse(CaptionSettings.isEffectivelyEnabled(userSetting: true, isPro: false))
        XCTAssertFalse(CaptionSettings.isEffectivelyEnabled(userSetting: false, isPro: true))
        XCTAssertTrue(CaptionSettings.isEffectivelyEnabled(userSetting: true, isPro: true))
    }
}
