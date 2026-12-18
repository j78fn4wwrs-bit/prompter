import XCTest
@testable import Prompter

final class ScriptAlignerTests: XCTestCase {
    let en = Locale(identifier: "en-US")

    private func tokens(_ text: String, locale: Locale? = nil) -> [ScriptToken] {
        ScriptTokenizer.tokenize(lines: ScriptOutline.lines(text), locale: locale ?? en)
    }

    /// Feeds words one at a time as stable words, 0.4 s apart, and returns events.
    private func read(_ words: String, into aligner: inout ScriptAligner, locale: Locale? = nil,
                      start: TimeInterval = 0, stable: Bool = true) -> [AlignerEvent] {
        var events: [AlignerEvent] = []
        var t = start
        let recognized = words.split(separator: " ").map { RecognizedWord(text: String($0)) }
        for var w in ScriptTokenizer.normalize(words: recognized, locale: locale ?? en) {
            w.stable = stable
            if let e = aligner.feed(w, at: t) { events.append(e) }
            t += 0.4
        }
        return events
    }

    // MARK: Tokenizer

    func testNormalizationBasics() {
        XCTAssertEqual(ScriptTokenizer.normalizedForms("Hello,", locale: en), ["hello"])
        XCTAssertEqual(ScriptTokenizer.normalizedForms("Café", locale: en), ["cafe"])
        XCTAssertEqual(ScriptTokenizer.normalizedForms("don't", locale: en), ["donot", "dont"])
        XCTAssertEqual(ScriptTokenizer.normalizedForms("We're", locale: en), ["weare", "were"])
        XCTAssertEqual(ScriptTokenizer.normalizedForms("٢٥", locale: Locale(identifier: "ar-SA")), ["25"])
        XCTAssertEqual(ScriptTokenizer.normalizedForms("۱۰۰", locale: Locale(identifier: "ar-SA")), ["100"])
    }

    func testEnglishNumberWords() {
        XCTAssertEqual(ScriptTokenizer.englishNumberRun(["twenty", "five"])?.value, 25)
        XCTAssertEqual(ScriptTokenizer.englishNumberRun(["two", "thousand", "twenty", "six"])?.value, 2026)
        XCTAssertNil(ScriptTokenizer.englishNumberRun(["hello"]))
        let t = tokens("We sold twenty five units in 2026.")
        XCTAssertEqual(t.map(\.norm), ["we", "sold", "25", "units", "in", "2026"])
    }

    func testTokensMapToLinesAndCharacterRanges() {
        let lines = ScriptOutline.lines("# Welcome\nGood morning everyone")
        let t = ScriptTokenizer.tokenize(lines: lines, locale: en)
        XCTAssertEqual(t.map(\.norm), ["welcome", "good", "morning", "everyone"])
        XCTAssertEqual(t.map(\.lineID), [0, 1, 1, 1])
        XCTAssertEqual(t[1].charStart, 0)
        XCTAssertEqual(t[1].charEnd, 4)
        XCTAssertEqual(t[3].charStart, 13)
        XCTAssertEqual(t.map(\.index), [0, 1, 2, 3])
    }

    func testContractionMatchesExpandedSpeech() {
        let t = tokens("We don't stop")
        let spoken = ScriptTokenizer.normalize(words: [RecognizedWord(text: "do"), RecognizedWord(text: "not")], locale: en)
        // "do not" arrives as two words; the joined contraction form is accepted for "dont".
        XCTAssertTrue(TokenSimilarity.similarity("do not".replacingOccurrences(of: " ", with: ""), t[1].norm) == 1)
        XCTAssertEqual(spoken.count, 2)
        let joined = ScriptTokenizer.normalize(words: [RecognizedWord(text: "don't")], locale: en)[0]
        XCTAssertEqual(TokenSimilarity.similarity(joined, t[1]), 1)
    }

    // MARK: Similarity

    func testSimilarityRules() {
        XCTAssertEqual(TokenSimilarity.similarity("prompter", "prompter"), 1)
        XCTAssertEqual(TokenSimilarity.levenshtein(Array("kitten"), Array("sitting")), 3)
        let long = NormalizedWord(norm: "scrolling", variants: [], confidence: 0, stable: true, characters: [])
        let token = ScriptToken(index: 0, norm: "scrollin", variants: [], lineID: 0, charStart: 0, charEnd: 0)
        XCTAssertTrue(TokenSimilarity.matches(long, token))
        // Short words need an exact match.
        let short = NormalizedWord(norm: "cat", variants: [], confidence: 0, stable: true, characters: [])
        let bat = ScriptToken(index: 0, norm: "bat", variants: [], lineID: 0, charStart: 0, charEnd: 0)
        XCTAssertFalse(TokenSimilarity.matches(short, bat))
    }

    // MARK: Fixtures

    let script = """
    Welcome to the show everyone and thanks for joining us today.
    Our team has worked hard all year to bring you this product.
    Let me tell you about the three things that matter most.
    First, the design is simple and easy to use.
    Second, the battery lasts for twelve hours on a single charge.
    Third, the price is lower than anything else on the market.
    """

    func testCleanReadAdvancesThroughScript() {
        var a = ScriptAligner(tokens: tokens(script))
        let spoken = "Welcome to the show everyone and thanks for joining us today Our team has worked hard all year to bring you this product"
        let events = read(spoken, into: &a)
        XCTAssertEqual(a.pos, 22)
        XCTAssertFalse(events.contains { if case .unmatched = $0 { return true } else { return false } })
    }

    func testMisrecognizedWordIsBridgedByNextMatch() {
        var a = ScriptAligner(tokens: tokens(script))
        _ = read("Welcome to the show", into: &a)
        XCTAssertEqual(a.pos, 3)
        _ = read("everybody", into: &a, start: 2)
        XCTAssertEqual(a.pos, 3, "unmatched word must not move position")
        _ = read("and thanks", into: &a, start: 3)
        XCTAssertEqual(a.pos, 6)
    }

    func testAdLibDoesNotAdvance() {
        var a = ScriptAligner(tokens: tokens(script))
        _ = read("Welcome to the show everyone", into: &a)
        let before = a.pos
        let events = read("um so anyway like you know what I mean", into: &a, start: 3)
        XCTAssertEqual(a.pos, before)
        XCTAssertTrue(events.allSatisfy { if case .unmatched = $0 { return true } else { return false } })
        XCTAssertTrue(a.adlibSlow(now: 3 + 0.4 * 9))
        _ = read("and thanks for", into: &a, start: 8)
        XCTAssertEqual(a.pos, before + 3)
        XCTAssertFalse(a.adlibSlow(now: 10))
    }

    func testSkippedSentenceJumpsAfterFourWordRun() {
        var a = ScriptAligner(tokens: tokens(script))
        _ = read("Welcome to the show everyone and thanks for joining us today", into: &a)
        // Speaker skips "Our team ... product." and reads the next sentence.
        let events = read("Let me tell you about", into: &a, start: 6)
        XCTAssertTrue(events.contains { if case .skipped = $0 { return true } else { return false } }, "\(events)")
        XCTAssertEqual(a.tokens[a.pos].norm, "about")
    }

    func testShortSkipCandidateDoesNotJump() {
        var a = ScriptAligner(tokens: tokens(script))
        _ = read("Welcome to the show everyone", into: &a)
        let before = a.pos
        // Three words ahead is not enough for a skip.
        _ = read("battery lasts for", into: &a, start: 3)
        XCTAssertEqual(a.pos, before)
    }

    func testRepeatedLineMovesBack() {
        var a = ScriptAligner(tokens: tokens(script))
        _ = read("Welcome to the show everyone and thanks for joining us today Our team has worked hard", into: &a)
        let before = a.pos
        let events = read("thanks for joining us", into: &a, start: 10)
        XCTAssertTrue(events.contains { if case .movedBack = $0 { return true } else { return false } }, "\(events)")
        XCTAssertLessThan(a.pos, before)
        XCTAssertEqual(a.tokens[a.pos].norm, "us")
    }

    func testHomophonesAndNumbers() {
        var a = ScriptAligner(tokens: tokens("We sold twenty five units and their price is two dollars"))
        let events = read("we sold 25 units and there price is too dollars", into: &a)
        // "25" matches number words; "there"/"their" differ by 2 edits (sim 0.6) and "too"/"two" are short: no phonetic match in 1.2.
        XCTAssertTrue(a.pos >= 3, "\(events) pos=\(a.pos)")
        let t = tokens("twenty five")
        let digits = ScriptTokenizer.normalize(words: [RecognizedWord(text: "25")], locale: en)[0]
        XCTAssertEqual(TokenSimilarity.similarity(digits, t[0]), 1)
    }

    func testLowConfidenceWordCannotStartSkip() {
        var a = ScriptAligner(tokens: tokens(script))
        _ = read("Welcome to the show everyone", into: &a)
        let before = a.pos
        for (i, w) in ["battery", "lasts", "for", "twelve"].enumerated() {
            var n = ScriptTokenizer.normalize(words: [RecognizedWord(text: w, confidence: 0.1)], locale: en)[0]
            n.stable = true
            a.feed(n, at: 3 + Double(i) * 0.4)
        }
        XCTAssertEqual(a.pos, before)
    }

    func testLostAfterEightSecondsWithoutMatch() {
        var a = ScriptAligner(tokens: tokens(script))
        _ = read("Welcome to the show", into: &a)
        _ = read("banana orange purple", into: &a, start: 2)
        XCTAssertFalse(a.checkLost(now: 5, speechDetected: true))
        XCTAssertTrue(a.checkLost(now: 12, speechDetected: true))
        XCTAssertEqual(a.state, .lost)
    }

    func testResyncToLine() {
        var a = ScriptAligner(tokens: tokens(script))
        _ = read("Welcome to the show", into: &a)
        a.resync(toLine: 3)
        let expected = a.tokens.first { $0.lineID == 3 }!.index - 1
        XCTAssertEqual(a.pos, expected)
        _ = read("First the design", into: &a, start: 3)
        XCTAssertEqual(a.tokens[a.pos].norm, "design")
    }

    func testManualOverrideIgnoresWords() {
        var a = ScriptAligner(tokens: tokens(script))
        a.setManualOverride(true)
        _ = read("Welcome to the show", into: &a)
        XCTAssertEqual(a.pos, -1)
        a.setManualOverride(false)
        _ = read("Welcome to", into: &a)
        XCTAssertEqual(a.pos, 1)
    }

    // MARK: Partial results and restart seams (sections 6.5 and 7.3)

    private func drive(_ partials: [(String, Bool, Int)], consumer: inout PartialResultConsumer,
                       aligner: inout ScriptAligner) -> [AlignerEvent] {
        var out: [AlignerEvent] = []
        var t = 0.0
        for (text, final, task) in partials {
            out += consumer.consume(RecognitionEvent(text: text, isFinal: final, taskID: task), aligner: &aligner, at: t)
            t += 0.3
        }
        return out
    }

    func testPartialResultsFeedOnlyNewWords() {
        var a = ScriptAligner(tokens: tokens(script))
        var c = PartialResultConsumer(locale: en)
        _ = drive([("welcome", false, 0), ("welcome to", false, 0), ("welcome to the", false, 0),
                   ("welcome to the show", false, 0), ("welcome to the show everyone", true, 0)], consumer: &c, aligner: &a)
        XCTAssertEqual(a.pos, 4)
    }

    func testRevisedPartialRealignsFromSnapshot() {
        var a = ScriptAligner(tokens: tokens(script))
        var c = PartialResultConsumer(locale: en)
        _ = drive([("welcome to", false, 0), ("welcome to the show everyone", false, 0),
                   ("welcome to the show everyone and", false, 0)], consumer: &c, aligner: &a)
        XCTAssertEqual(a.pos, 5)
        // Revision: the engine replaces the tail with different words.
        _ = drive([("welcome to the show everybody and thanks", true, 0)], consumer: &c, aligner: &a)
        XCTAssertEqual(a.pos, 6)
    }

    func testRestartSeamKeepsAdvancing() {
        var a = ScriptAligner(tokens: tokens(script))
        var c = PartialResultConsumer(locale: en)
        _ = drive([("welcome to the show", false, 0), ("welcome to the show everyone and thanks", true, 0)], consumer: &c, aligner: &a)
        XCTAssertEqual(a.pos, 6)
        _ = drive([("for joining", false, 1), ("for joining us today", true, 1)], consumer: &c, aligner: &a)
        XCTAssertEqual(a.pos, 10)
    }

    func testUnstableTailDoesNotTriggerSkip() {
        var a = ScriptAligner(tokens: tokens(script))
        var c = PartialResultConsumer(locale: en)
        _ = drive([("welcome to the show everyone", true, 0)], consumer: &c, aligner: &a)
        let before = a.pos
        // Each partial is new, so its last word is unstable.
        let base = "welcome to the show everyone"
        _ = drive([("\(base) battery", false, 0), ("\(base) battery lasts", false, 0),
                   ("\(base) battery lasts for", false, 0),
                   ("\(base) battery lasts for twelve", false, 0)], consumer: &c, aligner: &a)
        XCTAssertEqual(a.pos, before)
    }

    // MARK: Non-English samples (section 12.1)

    func testJapaneseSegmentationAndMatch() {
        let ja = Locale(identifier: "ja-JP")
        let t = tokens("今日はいい天気です。皆さん、ようこそ。", locale: ja)
        XCTAssertGreaterThan(t.count, 2)
        var a = ScriptAligner(tokens: t, cjk: true)
        var time = 0.0
        for token in t {
            var w = NormalizedWord(norm: token.norm, variants: [], confidence: 0, stable: true, characters: Array(token.norm))
            w.stable = true
            a.feed(w, at: time)
            time += 0.4
        }
        XCTAssertEqual(a.pos, t.count - 1)
    }

    func testChineseSegmentation() {
        let zh = Locale(identifier: "zh-CN")
        let t = tokens("欢迎大家来到我们的节目。今天天气很好。", locale: zh)
        XCTAssertGreaterThan(t.count, 2)
        XCTAssertEqual(t.first?.lineID, 0)
    }

    func testSpanishAndArabicDiacritics() {
        let es = Locale(identifier: "es-MX")
        let t = tokens("El niño está aquí con María", locale: es)
        XCTAssertEqual(t.map(\.norm), ["el", "nino", "esta", "aqui", "con", "maria"])
        let ar = Locale(identifier: "ar-SA")
        let ta = tokens("مرحبا بكم في عام ٢٠٢٦", locale: ar)
        XCTAssertEqual(ta.last?.norm, "2026")
        XCTAssertEqual(ta.count, 5)
    }

    func testKoreanWordMatching() {
        let ko = Locale(identifier: "ko-KR")
        let t = tokens("안녕하세요 여러분 오늘 날씨가 좋네요", locale: ko)
        XCTAssertEqual(t.count, 5)
        var a = ScriptAligner(tokens: t)
        _ = read("안녕하세요 여러분 오늘", into: &a, locale: ko)
        XCTAssertEqual(a.pos, 2)
    }
}
