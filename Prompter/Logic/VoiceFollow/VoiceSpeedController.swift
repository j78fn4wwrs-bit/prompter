import CoreGraphics
import Foundation

/// Maps script token indices to vertical scroll offsets using `PrompterView`'s `lineTops` snapshot
/// (plan section 5.5). Pure value type with no UIKit/SwiftUI dependency.
struct TokenOffsetMap: Equatable, Sendable {
    let tokens: [ScriptToken]
    let lineLengths: [Int: Int]
    let lineTops: [Int: CGFloat]
    let defaultLineHeight: CGFloat
    private let sortedLineIDs: [Int]

    init(tokens: [ScriptToken],
         lines: [ScriptLine],
         lineTops: [Int: CGFloat],
         defaultLineHeight: CGFloat = 60) {
        self.tokens = tokens
        var lengths: [Int: Int] = [:]
        for line in lines { lengths[line.id] = line.text.count }
        self.lineLengths = lengths
        self.lineTops = lineTops
        self.defaultLineHeight = max(1, defaultLineHeight)
        self.sortedLineIDs = lineTops.keys.sorted()
    }

    /// Interpolated vertical offset for token `index` within its line.
    func offset(forToken index: Int) -> CGFloat? {
        guard tokens.indices.contains(index) else { return nil }
        let token = tokens[index]
        guard let top = lineTops[token.lineID] else { return nil }
        let nextTop = nextLineTop(after: token.lineID) ?? (top + defaultLineHeight)
        let height = max(0, nextTop - top)
        let lineLen = lineLengths[token.lineID] ?? 0
        let fraction: CGFloat = lineLen > 0 ? min(max(CGFloat(token.charStart) / CGFloat(lineLen), 0), 1) : 0
        return top + height * fraction
    }

    /// Average points per token near `tokenIndex`, from `lineTops` and tokens per line.
    func pointsPerToken(near tokenIndex: Int) -> Double {
        guard !tokens.isEmpty, !lineTops.isEmpty else { return 12 }
        let clamped = min(max(tokenIndex, 0), tokens.count - 1)
        let centerLine = tokens[clamped].lineID
        // Average over up to 3 lines centered on the current line.
        var totalPts: CGFloat = 0
        var totalTokens = 0
        for lineID in (centerLine - 1)...(centerLine + 1) {
            guard let top = lineTops[lineID] else { continue }
            let count = tokens.filter { $0.lineID == lineID }.count
            guard count > 0 else { continue }
            let height = max(1, (nextLineTop(after: lineID) ?? (top + defaultLineHeight)) - top)
            totalPts += height
            totalTokens += count
        }
        guard totalTokens > 0 else { return 12 }
        return Double(totalPts) / Double(totalTokens)
    }

    /// Line whose top is at or above `offset` (same rule as marker navigation, plan section 5.5).
    func lineID(at offset: CGFloat) -> Int {
        var current = sortedLineIDs.first ?? 0
        for id in sortedLineIDs {
            if let top = lineTops[id], top <= offset + 0.001 {
                current = id
            } else {
                break
            }
        }
        return current
    }

    private func nextLineTop(after lineID: Int) -> CGFloat? {
        guard let idx = sortedLineIDs.firstIndex(of: lineID), idx + 1 < sortedLineIDs.count else {
            return nil
        }
        return lineTops[sortedLineIDs[idx + 1]]
    }
}

/// Turns aligner position and speaking pace into a smooth `ScrollEngine.speedMultiplier`
/// (plan section 7.6). Runs on the main thread once per display frame.
struct VoiceSpeedController: Sendable {
    let tuning: VoiceFollowTuning

    /// Current smoothed speed in points/second.
    private(set) var currentSpeed: Double = 0
    /// Last non-zero steady speed while speaking, held briefly during fallback (section 6.6).
    private(set) var lastSteadySpeed: Double?
    private var fallbackStartedAt: TimeInterval?

    init(tuning: VoiceFollowTuning = .default) {
        self.tuning = tuning
    }

    mutating func reset() {
        currentSpeed = 0
        lastSteadySpeed = nil
        fallbackStartedAt = nil
    }

    /// Computes the next `ScrollEngine.speedMultiplier` for a display frame of duration `dt`.
    mutating func update(dt: TimeInterval,
                         now: TimeInterval,
                         isPlaying: Bool,
                         isPausedByUser: Bool,
                         isLost: Bool,
                         isFallback: Bool,
                         adlibSlow: Bool,
                         lastWordTime: TimeInterval?,
                         recentMatches: [(index: Int, time: TimeInterval)],
                         pos: Int,
                         currentOffset: CGFloat,
                         userSpeed: Double,
                         offsetMap: TokenOffsetMap) -> Double {
        let clampedDT = min(max(dt, 0), 0.25)
        let baseline = max(userSpeed, 1)

        guard isPlaying, !isPausedByUser else {
            currentSpeed = 0
            fallbackStartedAt = nil
            return 0
        }

        if isFallback {
            // Hold last steady speed for fallbackHold (2 s), then ease to userSpeed (section 6.6).
            if fallbackStartedAt == nil { fallbackStartedAt = now }
            let elapsed = now - (fallbackStartedAt ?? now)
            let desired = elapsed < tuning.fallbackHold ? (lastSteadySpeed ?? userSpeed) : userSpeed
            let v = smooth(toward: min(desired, tuning.absoluteMaxSpeed), dt: clampedDT)
            return v / baseline
        }
        fallbackStartedAt = nil

        let speaking = lastWordTime.map { (now - $0) < tuning.pauseGap } ?? false
        let paceSpeed = estimatedPaceSpeed(recentMatches: recentMatches, pos: pos, userSpeed: userSpeed, offsetMap: offsetMap)

        var correction = 0.0
        if pos >= 0, let targetOffset = offsetMap.offset(forToken: pos) {
            let error = Double(targetOffset - currentOffset)
            let maxCorrection = max(userSpeed * 1.5, 120)
            correction = min(max(tuning.Kp * error, -maxCorrection), maxCorrection)
        }

        var desired = speaking ? max(0, paceSpeed + correction) : 0
        if adlibSlow { desired *= 0.5 }
        if isLost { desired = 0 }
        desired = min(desired, tuning.maxSpeedFactor * userSpeed, tuning.absoluteMaxSpeed)

        let v = smooth(toward: desired, dt: clampedDT)
        if speaking && !isLost && v > 0 {
            lastSteadySpeed = v
        }
        return v / baseline
    }

    private func estimatedPaceSpeed(recentMatches: [(index: Int, time: TimeInterval)],
                                    pos: Int,
                                    userSpeed: Double,
                                    offsetMap: TokenOffsetMap) -> Double {
        guard let first = recentMatches.first, let last = recentMatches.last else {
            return userSpeed
        }
        let elapsed = last.time - first.time
        let tokenSpan = last.index - first.index
        guard elapsed >= 0.5, tokenSpan > 0 else {
            return userSpeed
        }
        let rawWPS = Double(tokenSpan) / elapsed
        let wps = min(max(rawWPS, tuning.minWPS), tuning.maxWPS)
        return wps * offsetMap.pointsPerToken(near: pos)
    }

    private mutating func smooth(toward desired: Double, dt: TimeInterval) -> Double {
        guard dt > 0 else { return currentSpeed }
        let alpha = 1 - exp(-dt / max(tuning.tau, 0.001))
        var next = currentSpeed + (desired - currentSpeed) * alpha
        let maxDelta = tuning.maxAccel * dt
        next = min(max(next, currentSpeed - maxDelta), currentSpeed + maxDelta)
        next = max(0, next)
        currentSpeed = next
        return next
    }
}
