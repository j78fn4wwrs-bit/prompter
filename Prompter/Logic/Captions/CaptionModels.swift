import Foundation

/// A single timed word segment used to assemble caption cues.
struct CaptionWord: Equatable, Sendable {
    var text: String
    var start: TimeInterval
    var duration: TimeInterval

    var end: TimeInterval { start + max(0, duration) }

    init(text: String, start: TimeInterval, duration: TimeInterval) {
        self.text = text
        self.start = max(0, start)
        self.duration = max(0, duration)
    }
}

/// One timed caption cue (1-2 readable lines).
struct CaptionCue: Equatable, Identifiable, Sendable {
    let id: Int
    var start: TimeInterval
    var end: TimeInterval
    var lines: [String]

    var text: String { lines.joined(separator: "\n") }
}

/// Result of exporting SRT and WebVTT sidecar files alongside a recording.
struct CaptionExportResult: Equatable, Identifiable, Sendable {
    var id: String { srtURL.path }
    let srtURL: URL
    let vttURL: URL
    let cueCount: Int
}

enum CaptionError: Error, Equatable, LocalizedError {
    case onDeviceUnsupported
    case permissionDenied
    case noSpeechDetected
    case recognitionFailed(String)
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .onDeviceUnsupported:
            return "On-device captions aren't available for this language on this device. Your video was saved without captions."
        case .permissionDenied:
            return "On-device captions need Speech Recognition access. Turn it on in Settings to export captions."
        case .noSpeechDetected:
            return "No speech was detected in the recording, so no caption files were created."
        case .recognitionFailed(let detail):
            return "Couldn't generate on-device captions: \(detail)"
        case .exportFailed(let detail):
            return "Couldn't write caption files: \(detail)"
        }
    }
}

/// Pro-gating and default-off helper for on-device captions (Steady Prompter 1.3).
enum CaptionSettings {
    /// Captions are Pro-only and off by default.
    static let defaultEnabled = false

    static func isEffectivelyEnabled(userSetting: Bool, isPro: Bool) -> Bool {
        isPro && userSetting
    }
}
