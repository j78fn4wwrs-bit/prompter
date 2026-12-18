import Foundation

/// One recognized word with the timing and confidence the engine reported.
struct RecognizedWord: Equatable, Sendable {
    var text: String
    /// 0 means "not provided" (common for partial results); see plan section 7.4.
    var confidence: Float
    var start: TimeInterval
    var duration: TimeInterval

    init(text: String, confidence: Float = 0, start: TimeInterval = 0, duration: TimeInterval = 0) {
        self.text = text
        self.confidence = confidence
        self.start = start
        self.duration = duration
    }
}

/// A partial or final transcript from one recognition task.
/// `words` is the cumulative transcript *within* `taskID` (plan section 6.5).
struct RecognitionEvent: Equatable, Sendable {
    var words: [RecognizedWord]
    var isFinal: Bool
    var taskID: Int

    init(words: [RecognizedWord], isFinal: Bool, taskID: Int) {
        self.words = words
        self.isFinal = isFinal
        self.taskID = taskID
    }

    /// Convenience for fixtures and tests: splits `text` on whitespace.
    init(text: String, isFinal: Bool, taskID: Int) {
        self.init(words: text.split(whereSeparator: { $0.isWhitespace }).map { RecognizedWord(text: String($0)) },
                  isFinal: isFinal, taskID: taskID)
    }
}
