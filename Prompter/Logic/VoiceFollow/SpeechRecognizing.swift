import AVFoundation
import Foundation

/// Why recognition can't run or had to stop. Every case means constant scroll continues.
enum VoiceFollowRecognitionFailure: Equatable, Sendable {
    case unavailable(VoiceFollowUnavailableReason)
    case audioUnavailable
    case restartFailuresExceeded
    case recognitionError(String)
}

/// Engine-neutral recognition interface (plan section 5.1). Lets tests inject recorded transcripts.
protocol SpeechRecognizing: AnyObject, Sendable {
    /// Partial/final transcripts. Restarts appear as a new `taskID`.
    var events: AsyncStream<RecognitionEvent> { get }
    /// Starts on-device recognition for `locale`. Throws if on-device recognition isn't possible.
    func start(locale: Locale) throws
    func stop()
    /// Appends microphone audio. Called from the audio source's queue (plan section 5.4).
    func append(_ buffer: AVAudioPCMBuffer)
    /// Appends a capture-session audio sample buffer.
    func append(sampleBuffer: CMSampleBuffer)
}

/// Microphone audio delivered to a recognizer.
enum PrompterAudioBuffer: @unchecked Sendable {
    case pcm(AVAudioPCMBuffer)
    case sample(CMSampleBuffer)
}
