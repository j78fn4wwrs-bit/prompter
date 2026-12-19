import CoreGraphics
import Foundation
import Combine

/// Coordinates the external display / AirPlay prompter feed and scene lifecycle.
/// Keeps external mirror flip independent from the device screen's mirror setting.
@MainActor
final class ExternalDisplayCoordinator: ObservableObject {
    static let shared = ExternalDisplayCoordinator()

    @Published private(set) var state = ExternalDisplayState()
    @Published private(set) var isConnected: Bool = false
    @Published private(set) var externalScreenCount: Int = 0
    /// Stored preference for independent external-display mirror flip.
    /// Effective mirroring also requires Pro.
    @Published private(set) var isMirrorFlipped: Bool

    private var activeSceneIDs: Set<String> = []
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.isMirrorFlipped = defaults.bool(forKey: PrefKey.externalDisplayMirror)
    }

    // MARK: Scene lifecycle

    func registerScene(id: String) {
        activeSceneIDs.insert(id)
        externalScreenCount = activeSceneIDs.count
        isConnected = !activeSceneIDs.isEmpty
    }

    func unregisterScene(id: String) {
        activeSceneIDs.remove(id)
        externalScreenCount = activeSceneIDs.count
        isConnected = !activeSceneIDs.isEmpty
    }

    // MARK: Pro-gated state mirroring

    /// Mirrors the current prompter presentation to the external display.
    /// Free users cannot feed the external display; it remains in Standby.
    func updatePrompter(title: String,
                        text: String,
                        offset: CGFloat,
                        fontSize: CGFloat,
                        textHex: String,
                        backgroundHex: String,
                        horizontalMargin: CGFloat,
                        readingLineFraction: CGFloat,
                        isPro: Bool) {
        guard isPro else {
            state = ExternalDisplayState(isActive: false, isProUnlocked: false, mirrorFlip: false)
            return
        }
        state = ExternalDisplayState(
            isActive: true,
            isProUnlocked: true,
            scriptTitle: title,
            scriptText: text,
            scrollOffset: max(0, offset),
            fontSize: fontSize,
            textHex: textHex,
            backgroundHex: backgroundHex,
            horizontalMargin: max(0, horizontalMargin),
            readingLineFraction: min(max(readingLineFraction, 0.1), 0.9),
            mirrorFlip: isMirrorFlipped
        )
    }

    /// Lightweight offset-only update called during scrolling.
    func updateOffset(_ offset: CGFloat, isPro: Bool) {
        guard isPro, state.isActive else { return }
        let clamped = max(0, offset)
        if state.scrollOffset != clamped {
            state.scrollOffset = clamped
        }
    }

    /// Sets the independent external-display mirror flip. Returns false if blocked by Pro gating.
    @discardableResult
    func setMirrorFlipped(_ flipped: Bool, isPro: Bool) -> Bool {
        guard isPro else {
            state.mirrorFlip = false
            return false
        }
        isMirrorFlipped = flipped
        defaults.set(flipped, forKey: PrefKey.externalDisplayMirror)
        state.isProUnlocked = true
        state.mirrorFlip = flipped
        return true
    }

    /// Keeps external display in Standby when no script is active.
    func clearActiveScript(isPro: Bool) {
        state = ExternalDisplayState(
            isActive: false,
            isProUnlocked: isPro,
            mirrorFlip: isPro ? isMirrorFlipped : false
        )
    }

    /// Updates Pro entitlement state (e.g., if Pro lapses while prompting).
    func syncProStatus(_ isPro: Bool) {
        if !isPro {
            state = ExternalDisplayState(isActive: false, isProUnlocked: false, mirrorFlip: false)
        } else {
            state.isProUnlocked = true
            state.mirrorFlip = isMirrorFlipped
        }
    }

    /// Resets coordinator state for unit tests.
    func resetForTesting() {
        activeSceneIDs.removeAll()
        externalScreenCount = 0
        isConnected = false
        isMirrorFlipped = false
        defaults.removeObject(forKey: PrefKey.externalDisplayMirror)
        state = ExternalDisplayState()
    }
}
