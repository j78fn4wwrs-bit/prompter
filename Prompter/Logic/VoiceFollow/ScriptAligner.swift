import Foundation

enum AlignerState: Equatable, Sendable {
    case tracking
    case paused
    case lost
    case manualOverride
}

enum AlignerEvent: Equatable, Sendable {
    case advanced(Int)
    case movedBack(Int)
    case skipped(Int)
    case unmatched(String)
    case lost
    case resynced(Int)
}

/// Pure, deterministic alignment of recognized words to script tokens (plan sections 7.4 and 7.5).
/// No UIKit or Speech imports. `pos` is the index of the last matched script token (-1 before the start).
struct ScriptAligner: Sendable {
    let tokens: [ScriptToken]
    let tuning: VoiceFollowTuning
    let cjk: Bool

    private(set) var pos: Int = -1
    private(set) var state: AlignerState = .tracking
    private(set) var unmatchedRun = 0
    private(set) var lastMatchTime: TimeInterval?
    /// Recent confident matches (token index, time), for the pace estimate.
    private(set) var recentMatches: [(index: Int, time: TimeInterval)] = []
    /// Time the current unmatched run started.
    private(set) var unmatchedSince: TimeInterval?

    // Candidate runs.
    private var backRun: [Int] = []
    private var skipRun: [Int] = []
    /// True when the last fed word matched the very next token.
    private var matchedRunContinues = true

    init(tokens: [ScriptToken], tuning: VoiceFollowTuning = .default, cjk: Bool = false) {
        self.tokens = tokens
        self.tuning = tuning
        self.cjk = cjk
    }

    var isLost: Bool { state == .lost }

    /// True when off-script speech has lasted longer than `adlibSlowAfter`.
    func adlibSlow(now: TimeInterval) -> Bool {
        guard let since = unmatchedSince else { return false }
        return now - since > tuning.adlibSlowAfter
    }

    private func matches(_ w: NormalizedWord, _ k: Int) -> Bool {
        TokenSimilarity.matches(w, tokens[k], tuning: tuning, cjk: cjk)
    }

    private func isWeak(_ w: NormalizedWord) -> Bool {
        w.confidence > 0 && w.confidence < tuning.confMin
    }

    @discardableResult
    mutating func feed(_ w: NormalizedWord, at time: TimeInterval) -> AlignerEvent? {
        guard state != .manualOverride, state != .paused else { return nil }
        guard !tokens.isEmpty else { return nil }
        let weak = isWeak(w)
        // Unstable tail words may only nudge; they don't trigger skips or back moves.
        let mayJump = w.stable && !weak

        // 1) Normal forward match within a short window.
        let forwardEnd = min(tokens.count - 1, pos + tuning.forwardWindow)
        if pos + 1 <= forwardEnd {
            for k in (pos + 1)...forwardEnd where matches(w, k) {
                if k == pos + 1 || matchedRunContinues || k <= pos + 2 {
                    // Adjacent, or a small gap from a mis-recognized word.
                    advance(to: k, at: time)
                    matchedRunContinues = true
                    return .advanced(pos)
                }
            }
        }

        // 2) Repeat: going back to re-read earlier text.
        if mayJump {
            let backStart = max(0, pos - tuning.backWindow)
            if backStart <= pos {
                var continued = false
                if let last = backRun.last, last + 1 <= pos, matches(w, last + 1) {
                    backRun.append(last + 1)
                    continued = true
                }
                if !continued {
                    backRun = []
                    // Start a back run only on a word that isn't the expected next word.
                    for k in stride(from: pos, through: backStart, by: -1) where k < pos && matches(w, k) {
                        backRun = [k]
                        break
                    }
                }
                if backRun.count >= tuning.repeatRun {
                    pos = backRun.last!
                    backRun = []
                    skipRun = []
                    matched(at: time)
                    return .movedBack(pos)
                }
            }

            // 3) Skip ahead: look further forward, but require a run.
            let skipStart = pos + tuning.forwardWindow + 1
            let skipEnd = min(tokens.count - 1, pos + tuning.skipWindow)
            if skipStart <= skipEnd {
                var continued = false
                if let last = skipRun.last, last + 1 <= skipEnd, matches(w, last + 1) {
                    skipRun.append(last + 1)
                    continued = true
                }
                if !continued {
                    skipRun = []
                    for k in skipStart...skipEnd where matches(w, k) {
                        skipRun = [k]
                        break
                    }
                }
                if skipRun.count >= tuning.skipRunMin,
                   !isAllFiller(run: skipRun),
                   isUnique(run: skipRun, from: max(0, pos - tuning.backWindow), to: skipEnd) {
                    pos = skipRun.last!
                    skipRun = []
                    backRun = []
                    matched(at: time)
                    return .skipped(pos)
                }
            }
        }

        // 4) No match: ad-lib or mis-recognition. Never moves pos.
        unmatchedRun += 1
        if unmatchedSince == nil { unmatchedSince = time }
        matchedRunContinues = false
        return .unmatched(w.norm)
    }

    /// Checks "lost": no confident match for `lostAfter` while speech is detected.
    @discardableResult
    mutating func checkLost(now: TimeInterval, speechDetected: Bool) -> Bool {
        guard state == .tracking, speechDetected, let last = lastMatchTime ?? unmatchedSince else { return false }
        if now - last >= tuning.lostAfter {
            state = .lost
            return true
        }
        return false
    }

    // MARK: Re-sync (section 7.5)

    /// Sets the position to just before the first token of `lineID` and clears runs.
    mutating func resync(toLine lineID: Int) {
        if let first = tokens.first(where: { $0.lineID >= lineID }) {
            pos = first.index - 1
        } else {
            pos = tokens.count - 1
        }
        clearRuns()
        if state == .lost || state == .manualOverride { state = .tracking }
    }

    mutating func setManualOverride(_ on: Bool) {
        if on {
            state = .manualOverride
        } else if state == .manualOverride {
            state = .tracking
        }
        clearRuns()
    }

    mutating func setPaused(_ paused: Bool) {
        if paused { state = .paused } else if state == .paused { state = .tracking }
    }

    // MARK: Helpers

    private mutating func advance(to k: Int, at time: TimeInterval) {
        pos = k
        backRun = []
        skipRun = []
        matched(at: time)
    }

    private mutating func matched(at time: TimeInterval) {
        unmatchedRun = 0
        unmatchedSince = nil
        lastMatchTime = time
        recentMatches.append((pos, time))
        recentMatches.removeAll { time - $0.time > tuning.paceWindow }
        if state == .lost { state = .tracking }
    }

    private mutating func clearRuns() {
        backRun = []
        skipRun = []
        unmatchedRun = 0
        unmatchedSince = nil
        matchedRunContinues = true
    }

    /// Common English filler/function words that alone cannot confirm a skip (plan section 7.4).
    static let commonFillerWords: Set<String> = [
        "the", "a", "an", "and", "or", "but", "to", "of", "in", "on", "at", "for", "with",
        "is", "are", "was", "were", "be", "it", "this", "that", "you", "we", "i",
        "so", "um", "uh", "like", "well", "just", "now", "then", "here", "there",
    ]

    /// True if every word in the candidate skip run is common filler (no substantive content word).
    private func isAllFiller(run: [Int]) -> Bool {
        run.allSatisfy { Self.commonFillerWords.contains(tokens[$0].norm) }
    }

    /// The run's token sequence must appear only once within the search range.
    private func isUnique(run: [Int], from: Int, to: Int) -> Bool {
        let pattern = run.map { tokens[$0].norm }
        guard pattern.count <= to - from + 1 else { return true }
        var occurrences = 0
        for start in from...(to - pattern.count + 1) {
            var equal = true
            for (i, p) in pattern.enumerated() where tokens[start + i].norm != p {
                equal = false
                break
            }
            if equal {
                occurrences += 1
                if occurrences > 1 { return false }
            }
        }
        return true
    }
}
