import Foundation

/// Formats and writes standard SRT and WebVTT caption files.
enum CaptionExporter {
    /// Formats cues as SubRip (.srt) text with HH:MM:SS,mmm --> HH:MM:SS,mmm timestamps.
    static func formatSRT(_ cues: [CaptionCue]) -> String {
        guard !cues.isEmpty else { return "" }
        return cues.enumerated().map { idx, cue in
            let number = idx + 1
            let start = formatTimestamp(cue.start, decimalSeparator: ",")
            let end = formatTimestamp(max(cue.end, cue.start), decimalSeparator: ",")
            return "\(number)\n\(start) --> \(end)\n\(cue.text)"
        }.joined(separator: "\n\n") + "\n"
    }

    /// Formats cues as WebVTT (.vtt) text with WEBVTT header and HH:MM:SS.mmm --> HH:MM:SS.mmm timestamps.
    static func formatWebVTT(_ cues: [CaptionCue]) -> String {
        guard !cues.isEmpty else { return "WEBVTT\n" }
        let body = cues.map { cue in
            let start = formatTimestamp(cue.start, decimalSeparator: ".")
            let end = formatTimestamp(max(cue.end, cue.start), decimalSeparator: ".")
            return "\(start) --> \(end)\n\(cue.text)"
        }.joined(separator: "\n\n")
        return "WEBVTT\n\n\(body)\n"
    }

    /// Writes .srt and .vtt sidecar files alongside mediaURL (same directory and base filename).
    static func writeSidecars(cues: [CaptionCue], alongside mediaURL: URL) throws -> CaptionExportResult {
        let baseURL = mediaURL.deletingPathExtension()
        let srtURL = baseURL.appendingPathExtension("srt")
        let vttURL = baseURL.appendingPathExtension("vtt")
        do {
            try formatSRT(cues).write(to: srtURL, atomically: true, encoding: .utf8)
            try formatWebVTT(cues).write(to: vttURL, atomically: true, encoding: .utf8)
        } catch {
            throw CaptionError.exportFailed(error.localizedDescription)
        }
        return CaptionExportResult(srtURL: srtURL, vttURL: vttURL, cueCount: cues.count)
    }

    static func formatTimestamp(_ seconds: TimeInterval, decimalSeparator: String) -> String {
        let clamped = max(0, seconds)
        let totalMilliseconds = Int((clamped * 1000.0).rounded())
        let ms = totalMilliseconds % 1000
        let totalSeconds = totalMilliseconds / 1000
        let secs = totalSeconds % 60
        let totalMinutes = totalSeconds / 60
        let mins = totalMinutes % 60
        let hours = totalMinutes / 60
        return String(format: "%02d:%02d:%02d%@%03d", hours, mins, secs, decimalSeparator, ms)
    }
}
