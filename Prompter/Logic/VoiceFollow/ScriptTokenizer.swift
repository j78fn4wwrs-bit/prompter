import Foundation
import NaturalLanguage

/// One normalized script token mapped to its line and character range (plan section 7.1).
struct ScriptToken: Equatable, Sendable {
    let index: Int
    /// Canonical normalized form.
    let norm: String
    /// Alternative normalized forms that also count as equal (joined contraction, spelled number, digits).
    let variants: [String]
    let lineID: Int
    /// Character offsets within the line's displayed text.
    let charStart: Int
    let charEnd: Int
}

/// A normalized recognized word ready for alignment.
struct NormalizedWord: Equatable, Sendable {
    var norm: String
    var variants: [String]
    var confidence: Float
    var stable: Bool
    /// Character-level form for Japanese/Chinese fallback matching.
    var characters: [Character]
}

/// Normalization and tokenization for scripts and recognized speech (plan section 7.1).
enum ScriptTokenizer {
    // MARK: Script

    /// Builds tokens for the displayed script lines. Heading markers are already stripped by `ScriptOutline`.
    static func tokenize(lines: [ScriptLine], locale: Locale = Locale(identifier: "en-US")) -> [ScriptToken] {
        var tokens: [ScriptToken] = []
        for line in lines {
            let pieces = splitWords(line.text, locale: locale)
            var i = 0
            while i < pieces.count {
                // Join consecutive English number words into one numeric token.
                if isEnglish(locale), let (value, count) = englishNumberRun(pieces[i...].map(\.text)) {
                    let first = pieces[i]
                    let last = pieces[i + count - 1]
                    tokens.append(ScriptToken(index: tokens.count, norm: String(value),
                                              variants: [], lineID: line.id,
                                              charStart: first.start, charEnd: last.end))
                    i += count
                    continue
                }
                if isEnglish(locale), i + 1 < pieces.count,
                   let pair = splitContractionPair(pieces[i].text, pieces[i + 1].text) {
                    tokens.append(ScriptToken(index: tokens.count, norm: pair.norm,
                                              variants: [pair.joined], lineID: line.id,
                                              charStart: pieces[i].start, charEnd: pieces[i + 1].end))
                    i += 2
                    continue
                }
                let piece = pieces[i]
                let forms = normalizedForms(piece.text, locale: locale)
                if let primary = forms.first, !primary.isEmpty {
                    tokens.append(ScriptToken(index: tokens.count, norm: primary,
                                              variants: Array(forms.dropFirst()), lineID: line.id,
                                              charStart: piece.start, charEnd: piece.end))
                }
                i += 1
            }
        }
        return tokens
    }

    // MARK: Recognized words

    /// Normalizes recognized words, joining consecutive English number words.
    static func normalize(words: [RecognizedWord], locale: Locale = Locale(identifier: "en-US")) -> [NormalizedWord] {
        var out: [NormalizedWord] = []
        // Split any multi-word segments first (CJK engines may return phrases).
        var pieces: [(text: String, confidence: Float)] = []
        for w in words {
            for part in splitWords(w.text, locale: locale) {
                pieces.append((part.text, w.confidence))
            }
        }
        var i = 0
        while i < pieces.count {
            if isEnglish(locale), let (value, count) = englishNumberRun(pieces[i...].map(\.text)) {
                let conf = pieces[i..<(i + count)].map(\.confidence).min() ?? 0
                let norm = String(value)
                out.append(NormalizedWord(norm: norm, variants: [], confidence: conf, stable: false, characters: Array(norm)))
                i += count
                continue
            }
            if isEnglish(locale), i + 1 < pieces.count,
               let pair = splitContractionPair(pieces[i].text, pieces[i + 1].text) {
                let conf = min(pieces[i].confidence, pieces[i + 1].confidence)
                out.append(NormalizedWord(norm: pair.norm, variants: [pair.joined],
                                          confidence: conf, stable: false,
                                          characters: Array(pair.norm)))
                i += 2
                continue
            }
            let forms = normalizedForms(pieces[i].text, locale: locale)
            if let primary = forms.first, !primary.isEmpty {
                out.append(NormalizedWord(norm: primary, variants: Array(forms.dropFirst()),
                                          confidence: pieces[i].confidence, stable: false,
                                          characters: Array(primary)))
            }
            i += 1
        }
        return out
    }

    // MARK: Word splitting

    struct Piece: Equatable {
        var text: String
        var start: Int
        var end: Int
    }

    static func isCJK(_ locale: Locale) -> Bool {
        let lang = locale.language.languageCode?.identifier
        return lang == "ja" || lang == "zh"
    }

    static func isEnglish(_ locale: Locale) -> Bool {
        locale.language.languageCode?.identifier == "en"
    }

    /// Splits text into words. Japanese/Chinese use NLTokenizer word segmentation.
    static func splitWords(_ text: String, locale: Locale) -> [Piece] {
        var pieces: [Piece] = []
        if isCJK(locale) {
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = text
            tokenizer.setLanguage(locale.language.languageCode?.identifier == "ja" ? .japanese : .simplifiedChinese)
            tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
                let start = text.distance(from: text.startIndex, to: range.lowerBound)
                let end = text.distance(from: text.startIndex, to: range.upperBound)
                pieces.append(Piece(text: String(text[range]), start: start, end: end))
                return true
            }
            return pieces
        }
        var current = ""
        var start = 0
        for (i, ch) in text.enumerated() {
            if ch.isWhitespace {
                if !current.isEmpty {
                    pieces.append(Piece(text: current, start: start, end: i))
                    current = ""
                }
            } else {
                if current.isEmpty { start = i }
                current.append(ch)
            }
        }
        if !current.isEmpty {
            pieces.append(Piece(text: current, start: start, end: text.count))
        }
        return pieces
    }

    // MARK: Normalization

    /// Returns the canonical form followed by accepted alternatives. Empty if nothing remains.
    static func normalizedForms(_ raw: String, locale: Locale) -> [String] {
        var s = raw.precomposedStringWithCompatibilityMapping // NFKC
        s = s.lowercased()
        s = s.replacingOccurrences(of: "\u{2019}", with: "'")
        let latin = isLatinScript(s)
        if latin {
            s = s.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        }
        // Contractions (English), trimming outer punctuation while keeping internal apostrophes.
        let trimmedForContraction = s.trimmingCharacters(in: CharacterSet.punctuationCharacters.subtracting(CharacterSet(charactersIn: "'")))
        var forms: [String] = []
        if isEnglish(locale), let expanded = contractions[trimmedForContraction] {
            s = trimmedForContraction
            // Canonical form is the expanded phrase without spaces so one token stays one token.
            let joined = strip(s.replacingOccurrences(of: "'", with: ""))
            let expansion = expanded.replacingOccurrences(of: " ", with: "")
            forms = [expansion, joined]
        } else {
            forms = [strip(s.replacingOccurrences(of: "'", with: ""))]
        }
        forms = forms.map(westernDigits)
        // Digit sequences: canonical digit string without separators ("1,000" -> "1000").
        forms = forms.map { f in
            if f.contains(where: { $0.isNumber }) {
                let digits = f.filter { $0.isNumber }
                if f.allSatisfy({ $0.isNumber || $0 == "," || $0 == "." }) { return digits }
            }
            return f
        }
        // A single English number word as a standalone token.
        if isEnglish(locale), let v = numberWords[forms[0]] {
            forms.append(String(v))
        }
        var seen = Set<String>()
        return forms.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static func strip(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter {
            !CharacterSet.punctuationCharacters.contains($0) && !CharacterSet.symbols.contains($0)
        }))
    }

    private static func isLatinScript(_ s: String) -> Bool {
        for scalar in s.unicodeScalars where scalar.properties.isAlphabetic {
            // Latin letters are below U+0250 plus Latin Extended Additional.
            if !(scalar.value < 0x0250 || (0x1E00...0x1EFF).contains(scalar.value)) { return false }
        }
        return true
    }

    /// Eastern Arabic (U+0660) and Persian (U+06F0) digits to Western digits.
    static func westernDigits(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { scalar in
            if (0x0660...0x0669).contains(scalar.value) {
                return Unicode.Scalar(scalar.value - 0x0660 + 0x30)!
            }
            if (0x06F0...0x06F9).contains(scalar.value) {
                return Unicode.Scalar(scalar.value - 0x06F0 + 0x30)!
            }
            return scalar
        }))
    }

    static let contractions: [String: String] = [
        "don't": "do not", "doesn't": "does not", "didn't": "did not", "can't": "cannot",
        "couldn't": "could not", "shouldn't": "should not", "wouldn't": "would not",
        "won't": "will not", "isn't": "is not", "aren't": "are not", "wasn't": "was not",
        "weren't": "were not", "haven't": "have not", "hasn't": "has not", "hadn't": "had not",
        "it's": "it is", "that's": "that is", "there's": "there is", "here's": "here is",
        "what's": "what is", "he's": "he is", "she's": "she is",
        "we're": "we are", "they're": "they are", "you're": "you are",
        "i'm": "i am", "i've": "i have", "i'll": "i will", "i'd": "i would",
        "we'll": "we will", "you'll": "you will", "they'll": "they will", "it'll": "it will",
        "we've": "we have", "you've": "you have", "they've": "they have",
        "let's": "let us",
    ]

    /// Reverse map from two-word English expansions ("do not", "we are", "can not") to their
    /// canonical and joined contraction forms so split contractions match in both directions.
    static let splitContractions: [String: (norm: String, joined: String)] = {
        var map: [String: (norm: String, joined: String)] = [:]
        for (contracted, expanded) in contractions where expanded.contains(" ") {
            let norm = expanded.replacingOccurrences(of: " ", with: "")
            let joined = contracted.replacingOccurrences(of: "'", with: "")
            map[expanded] = (norm, joined)
        }
        map["can not"] = ("cannot", "cant")
        return map
    }()

    static func splitContractionPair(_ first: String, _ second: String) -> (norm: String, joined: String)? {
        let a = strip(first.precomposedStringWithCompatibilityMapping.lowercased().replacingOccurrences(of: "\u{2019}", with: "'"))
        let b = strip(second.precomposedStringWithCompatibilityMapping.lowercased().replacingOccurrences(of: "\u{2019}", with: "'"))
        guard !a.isEmpty, !b.isEmpty else { return nil }
        return splitContractions["\(a) \(b)"]
    }

    static let numberWords: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
        "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13,
        "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18,
        "nineteen": 19, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60,
        "seventy": 70, "eighty": 80, "ninety": 90,
    ]

    /// Parses a run of English number words starting at the first word.
    /// Returns the numeric value and how many words were consumed, or nil.
    /// Handles "twenty five" -> 25, "two thousand twenty six" -> 2026, "nineteen eighty four" -> 1984.
    static func englishNumberRun(_ words: [String]) -> (value: Int, count: Int)? {
        let cleaned = words.map { strip($0.lowercased().replacingOccurrences(of: "-", with: " ")) }
        var i = 0
        var total = 0
        var current = 0
        var consumed = 0
        var sawNumber = false
        var lastWasUnit = false
        while i < cleaned.count {
            let w = cleaned[i]
            if let v = numberWords[w] {
                if v < 10 && current >= 20 && current < 100 && current % 10 == 0 {
                    // "twenty five" -> 25, "eighty four" -> 84
                    current += v
                } else if sawNumber && total == 0 && current >= 10 && current <= 29 && v >= 10 && v < 100 && !lastWasUnit {
                    // Year-style: "nineteen eighty [four]" -> 1980 (+4), "twenty twenty [six]" -> 2020 (+6),
                    // "nineteen twelve" -> 1912, "twenty fourteen" -> 2014.
                    total = current * 100
                    current = v
                } else if sawNumber && current > 0 && v < 10 && lastWasUnit {
                    break
                } else if sawNumber && current > 0 && current < 10 && v < 100 {
                    break
                } else {
                    current += v
                }
                lastWasUnit = v < 10
                sawNumber = true
            } else if (w == "oh" || w == "o"), sawNumber, total == 0, current >= 10, current <= 29,
                      i + 1 < cleaned.count, let unit = numberWords[cleaned[i + 1]], unit > 0, unit < 10 {
                // Year-style: "nineteen oh four" -> 1904, "twenty oh five" -> 2005.
                total = current * 100
                current = unit
                lastWasUnit = true
                i += 2
                consumed = i
                continue
            } else if w == "hundred", sawNumber {
                current = max(current, 1) * 100
                lastWasUnit = false
            } else if w == "thousand", sawNumber {
                total += max(current, 1) * 1000
                current = 0
                lastWasUnit = false
            } else if w == "and", sawNumber,
                      (current == 0 || (current >= 100 && current % 100 == 0)),
                      i + 1 < cleaned.count,
                      numberWords[cleaned[i + 1]] != nil {
                // "one hundred and five", "two thousand and six" (not "1984 and 2026")
            } else {
                break
            }
            i += 1
            consumed = i
        }
        guard sawNumber else { return nil }
        return (total + current, consumed)
    }
}

// MARK: - Similarity (plan section 7.2)

enum TokenSimilarity {
    /// Similarity in 0...1 between a recognized word and a script token, considering variants.
    static func similarity(_ word: NormalizedWord, _ token: ScriptToken) -> Double {
        let wordForms = [word.norm] + word.variants
        let tokenForms = [token.norm] + token.variants
        var best = 0.0
        for a in wordForms {
            for b in tokenForms {
                best = max(best, similarity(a, b))
                if best == 1 { return 1 }
            }
        }
        return best
    }

    static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return a.isEmpty ? 0 : 1 }
        let ca = Array(a), cb = Array(b)
        let maxLen = max(ca.count, cb.count)
        guard maxLen > 0 else { return 0 }
        return 1 - Double(levenshtein(ca, cb)) / Double(maxLen)
    }

    /// True if the pair counts as a match: exact for short tokens, fuzzy >= fuzzyMin for 4+ characters.
    static func matches(_ word: NormalizedWord, _ token: ScriptToken, tuning: VoiceFollowTuning = .default,
                        cjk: Bool = false) -> Bool {
        let sim = similarity(word, token)
        if sim >= 1 { return true }
        let longest = max(([word.norm] + word.variants).map(\.count).max() ?? 0,
                          ([token.norm] + token.variants).map(\.count).max() ?? 0)
        if cjk {
            // Character-level fallback: compare character sequences with the same threshold.
            let chars = similarity(String(word.characters), token.norm)
            return max(sim, chars) >= tuning.fuzzyMin && longest >= 2
        }
        guard longest >= tuning.fuzzyMinLength else { return false }
        return sim >= tuning.fuzzyMin
    }

    static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }
}
