import Foundation

/// Segments timed recognized words into readable, non-overlapping 1-2 line caption cues.
enum CaptionTrackBuilder {
    struct Options: Equatable, Sendable {
        var maxCharsPerLine: Int = 42
        var maxLinesPerCue: Int = 2
        var minCueDuration: TimeInterval = 0.6
        var maxCueDuration: TimeInterval = 6.0
        var pauseBreakThreshold: TimeInterval = 0.8

        static let `default` = Options()
    }

    /// Converts live RecognitionEvent words into CaptionWords.
    static func words(from event: RecognitionEvent) -> [CaptionWord] {
        event.words.compactMap { word in
            let trimmed = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return CaptionWord(text: trimmed, start: word.start, duration: word.duration)
        }
    }

    /// Builds strictly monotonic, non-overlapping 1-2 line cues from timed words.
    static func buildCues(from rawWords: [CaptionWord], options: Options = .default) -> [CaptionCue] {
        let cleaned: [CaptionWord] = rawWords
            .compactMap { w in
                let trimmed = w.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                return CaptionWord(text: trimmed, start: max(0, w.start), duration: max(0, w.duration))
            }
            .sorted { a, b in
                if a.start != b.start { return a.start < b.start }
                return a.end < b.end
            }

        guard !cleaned.isEmpty else { return [] }

        let maxLine = max(12, options.maxCharsPerLine)
        let maxLines = max(1, options.maxLinesPerCue)
        let maxTotalChars = maxLine * maxLines

        struct RawGroup {
            var words: [CaptionWord]
            var start: TimeInterval
            var end: TimeInterval
        }

        var groups: [RawGroup] = []
        var currentWords: [CaptionWord] = []
        var currentChars = 0

        func flushCurrent() {
            guard let first = currentWords.first, let last = currentWords.last else { return }
            let start = first.start
            let rawEnd = max(last.end, start + 0.1)
            groups.append(RawGroup(words: currentWords, start: start, end: rawEnd))
            currentWords.removeAll(keepingCapacity: true)
            currentChars = 0
        }

        for word in cleaned {
            if let prev = currentWords.last, let first = currentWords.first {
                let gap = word.start - prev.end
                let projectedDuration = max(word.end, word.start) - first.start
                let projectedChars = currentChars + 1 + word.text.count
                let endsSentence = prev.text.last.map { ".!?".contains($0) } ?? false

                if gap >= options.pauseBreakThreshold
                    || projectedDuration > options.maxCueDuration
                    || projectedChars > maxTotalChars
                    || (endsSentence && currentChars >= maxLine / 2) {
                    flushCurrent()
                }
            }
            if currentWords.isEmpty {
                currentChars = word.text.count
            } else {
                currentChars += 1 + word.text.count
            }
            currentWords.append(word)
        }
        flushCurrent()

        var cues: [CaptionCue] = []
        cues.reserveCapacity(groups.count)

        for (index, group) in groups.enumerated() {
            let wrapped = wrapLines(words: group.words.map(\.text), maxCharsPerLine: maxLine, maxLines: maxLines)
            var start = group.start
            if let prev = cues.last, start < prev.end {
                start = prev.end
            }
            var end = max(group.end, start + options.minCueDuration)
            if index + 1 < groups.count {
                let nextStart = groups[index + 1].start
                if nextStart > start {
                    end = min(end, nextStart)
                }
            }
            if end <= start {
                end = start + 0.05
            }
            cues.append(CaptionCue(id: index + 1, start: start, end: end, lines: wrapped))
        }

        for i in 1..<cues.count {
            if cues[i].start < cues[i - 1].end {
                let midpoint = (cues[i - 1].start + cues[i].end) / 2
                let boundary = max(cues[i - 1].start + 0.05, min(cues[i - 1].end, midpoint))
                cues[i - 1].end = boundary
                cues[i].start = boundary
                if cues[i].end <= cues[i].start {
                    cues[i].end = cues[i].start + 0.05
                }
            }
        }

        return cues
    }

    private static func wrapLines(words: [String], maxCharsPerLine: Int, maxLines: Int) -> [String] {
        guard !words.isEmpty else { return [] }
        let joined = words.joined(separator: " ")
        if joined.count <= maxCharsPerLine || maxLines == 1 {
            return [joined]
        }
        var lines: [String] = []
        var current = ""
        for word in words {
            if current.isEmpty {
                current = word
            } else if current.count + 1 + word.count <= maxCharsPerLine {
                current += " " + word
            } else if lines.count + 1 < maxLines {
                lines.append(current)
                current = word
            } else {
                current += " " + word
            }
        }
        if !current.isEmpty {
            lines.append(current)
        }
        return lines
    }
}
