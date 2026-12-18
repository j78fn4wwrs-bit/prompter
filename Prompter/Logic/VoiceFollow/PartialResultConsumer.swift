import Foundation

/// Turns cumulative partial results into aligner input (plan section 7.3).
///
/// Within a task, partial results are cumulative and revisable. A word counts as stable if the result
/// is final or the word appeared in the previous partial at the same index. When a revision changes an
/// already-processed word, the last `reviseWindow` words are re-aligned from a saved snapshot.
/// A new `taskID` (restart seam) resets the comparison, so seam words are not fed twice unless the
/// engine repeats them, which the aligner treats as a repeat candidate only after `repeatRun` words.
struct PartialResultConsumer: Sendable {
    let locale: Locale
    let tuning: VoiceFollowTuning

    private var currentTaskID: Int?
    private var prevPartial: [NormalizedWord] = []
    private var processedCount = 0
    /// Aligner snapshots taken before each processed word, keyed by processed index.
    private var snapshots: [(count: Int, aligner: ScriptAligner)] = []

    init(locale: Locale = Locale(identifier: "en-US"), tuning: VoiceFollowTuning = .default) {
        self.locale = locale
        self.tuning = tuning
    }

    /// Feeds an event into the aligner and returns the aligner events produced.
    mutating func consume(_ event: RecognitionEvent, aligner: inout ScriptAligner, at time: TimeInterval) -> [AlignerEvent] {
        if event.taskID != currentTaskID {
            currentTaskID = event.taskID
            prevPartial = []
            processedCount = 0
            snapshots.removeAll()
        }
        var words = ScriptTokenizer.normalize(words: event.words, locale: locale)
        for i in words.indices {
            words[i].stable = event.isFinal || (i < prevPartial.count && prevPartial[i].norm == words[i].norm)
        }

        var output: [AlignerEvent] = []

        // Revision of an already-processed word: rewind to a snapshot and replay.
        var revisedFrom: Int?
        for i in 0..<min(processedCount, words.count) where i < prevPartial.count && prevPartial[i].norm != words[i].norm {
            revisedFrom = i
            break
        }
        if processedCount > words.count {
            revisedFrom = words.count
        }
        if let revised = revisedFrom {
            let target = max(0, min(revised, processedCount - tuning.reviseWindow))
            if let snapshot = snapshots.last(where: { $0.count <= target }) ?? snapshots.first {
                aligner = snapshot.aligner
                processedCount = snapshot.count
            }
        }

        if processedCount < words.count {
            for i in processedCount..<words.count {
                snapshots.append((processedCount, aligner))
                if let e = aligner.feed(words[i], at: time) { output.append(e) }
                processedCount += 1
            }
        }
        // Keep only recent snapshots.
        let keepFrom = max(0, processedCount - tuning.reviseWindow - 1)
        snapshots.removeAll { $0.count < keepFrom }

        prevPartial = words
        return output
    }
}
