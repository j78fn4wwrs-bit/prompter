import XCTest
@testable import Prompter

@MainActor
final class ExternalDisplayTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var coordinator: ExternalDisplayCoordinator!

    override func setUp() {
        super.setUp()
        suiteName = "ExternalDisplayTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        coordinator = ExternalDisplayCoordinator(defaults: defaults)
    }

    override func tearDown() {
        coordinator.resetForTesting()
        defaults.removePersistentDomain(forName: suiteName)
        coordinator = nil
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testStateMirroringCopiesAllPrompterFields() {
        coordinator.updatePrompter(
            title: "Launch Keynote",
            text: "Hello everyone. Welcome to the show.",
            offset: 128.5,
            fontSize: 52,
            textHex: "#FFE600",
            backgroundHex: "#101820",
            horizontalMargin: 48,
            readingLineFraction: 0.3,
            isPro: true
        )

        XCTAssertTrue(coordinator.state.isActive)
        XCTAssertTrue(coordinator.state.isProUnlocked)
        XCTAssertFalse(coordinator.state.shouldShowStandby)
        XCTAssertEqual(coordinator.state.scriptTitle, "Launch Keynote")
        XCTAssertEqual(coordinator.state.scriptText, "Hello everyone. Welcome to the show.")
        XCTAssertEqual(coordinator.state.scrollOffset, 128.5, accuracy: 0.001)
        XCTAssertEqual(coordinator.state.fontSize, 52, accuracy: 0.001)
        XCTAssertEqual(coordinator.state.textHex, "#FFE600")
        XCTAssertEqual(coordinator.state.backgroundHex, "#101820")
        XCTAssertEqual(coordinator.state.horizontalMargin, 48, accuracy: 0.001)
        XCTAssertEqual(coordinator.state.readingLineFraction, 0.3, accuracy: 0.001)

        coordinator.updateOffset(250.25, isPro: true)
        XCTAssertEqual(coordinator.state.scrollOffset, 250.25, accuracy: 0.001)
    }

    func testIndependentMirrorFlipDoesNotAffectDeviceMirrorPreference() {
        defaults.set(false, forKey: PrefKey.mirror)
        XCTAssertFalse(coordinator.isMirrorFlipped)

        coordinator.setMirrorFlipped(true, isPro: true)
        XCTAssertTrue(coordinator.isMirrorFlipped)
        XCTAssertTrue(coordinator.state.mirrorFlip)
        XCTAssertTrue(defaults.bool(forKey: PrefKey.externalDisplayMirror))
        // Device mirror preference remains untouched.
        XCTAssertFalse(defaults.bool(forKey: PrefKey.mirror))

        coordinator.setMirrorFlipped(false, isPro: true)
        XCTAssertFalse(coordinator.isMirrorFlipped)
        XCTAssertFalse(coordinator.state.mirrorFlip)
    }

    func testConnectDisconnectLifecycle() {
        XCTAssertFalse(coordinator.isConnected)
        XCTAssertEqual(coordinator.externalScreenCount, 0)

        coordinator.registerScene(id: "scene-1")
        XCTAssertTrue(coordinator.isConnected)
        XCTAssertEqual(coordinator.externalScreenCount, 1)

        coordinator.registerScene(id: "scene-2")
        XCTAssertEqual(coordinator.externalScreenCount, 2)

        coordinator.unregisterScene(id: "scene-1")
        XCTAssertTrue(coordinator.isConnected)
        XCTAssertEqual(coordinator.externalScreenCount, 1)

        coordinator.unregisterScene(id: "scene-2")
        XCTAssertFalse(coordinator.isConnected)
        XCTAssertEqual(coordinator.externalScreenCount, 0)
    }

    func testStandbyFallbackWhenNoScriptActive() {
        XCTAssertTrue(coordinator.state.shouldShowStandby)

        coordinator.updatePrompter(
            title: "Test",
            text: "Active script",
            offset: 20,
            fontSize: 44,
            textHex: "#FFFFFF",
            backgroundHex: "#000000",
            horizontalMargin: 32,
            readingLineFraction: 0.25,
            isPro: true
        )
        XCTAssertFalse(coordinator.state.shouldShowStandby)

        coordinator.clearActiveScript(isPro: true)
        XCTAssertTrue(coordinator.state.shouldShowStandby)
        XCTAssertEqual(coordinator.state.scriptText, "")
        XCTAssertEqual(coordinator.state.scrollOffset, 0)
    }

    func testProGatingBlocksExternalFeedAndMirrorFlipForFreeUsers() {
        coordinator.setMirrorFlipped(true, isPro: false)
        XCTAssertFalse(coordinator.isMirrorFlipped)
        XCTAssertFalse(coordinator.state.mirrorFlip)

        coordinator.updatePrompter(
            title: "Blocked",
            text: "Should not mirror",
            offset: 100,
            fontSize: 44,
            textHex: "#FFFFFF",
            backgroundHex: "#000000",
            horizontalMargin: 32,
            readingLineFraction: 0.25,
            isPro: false
        )
        XCTAssertTrue(coordinator.state.shouldShowStandby)
        XCTAssertFalse(coordinator.state.isActive)
        XCTAssertFalse(coordinator.state.isProUnlocked)

        // Upgrading then downgrading reverts to standby.
        coordinator.updatePrompter(
            title: "Allowed",
            text: "Now active",
            offset: 10,
            fontSize: 44,
            textHex: "#FFFFFF",
            backgroundHex: "#000000",
            horizontalMargin: 32,
            readingLineFraction: 0.25,
            isPro: true
        )
        XCTAssertFalse(coordinator.state.shouldShowStandby)
        coordinator.syncProStatus(false)
        XCTAssertTrue(coordinator.state.shouldShowStandby)
    }
}
