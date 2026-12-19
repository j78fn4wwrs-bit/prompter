import CoreGraphics
import Foundation

/// Immutable snapshot mirrored to an external display / AirPlay screen (Steady Prompter 1.3).
struct ExternalDisplayState: Equatable, Sendable {
    var isActive: Bool = false
    var isProUnlocked: Bool = false
    var scriptTitle: String = ""
    var scriptText: String = ""
    var scrollOffset: CGFloat = 0
    var fontSize: CGFloat = 44
    var textHex: String = "#FFFFFF"
    var backgroundHex: String = "#000000"
    var horizontalMargin: CGFloat = 24
    var readingLineFraction: CGFloat = 0.33
    /// Independent horizontal mirror flip for beam-splitter rigs on the external display.
    var mirrorFlip: Bool = false

    /// Standby is shown whenever no script is active, the script is empty, or Pro is not unlocked.
    var shouldShowStandby: Bool {
        !isProUnlocked || !isActive || scriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
