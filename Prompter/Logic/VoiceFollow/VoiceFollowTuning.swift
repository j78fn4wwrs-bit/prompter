import Foundation

/// All tunable voice-follow constants in one place (plan section 7.7, starting values).
struct VoiceFollowTuning: Equatable, Sendable {
    // Alignment
    var forwardWindow = 6
    var fuzzyMin = 0.75
    var fuzzyMinLength = 4
    var confMin: Float = 0.3
    var skipWindow = 60
    var skipRunMin = 4
    var backWindow = 25
    var repeatRun = 3
    var lostAfter: TimeInterval = 8
    var reviseWindow = 4

    // Speed controller (used from M4)
    var pauseGap: TimeInterval = 0.8
    var adlibSlowAfter: TimeInterval = 2.5
    var paceWindow: TimeInterval = 6
    var minWPS = 0.8
    var maxWPS = 5.0
    var Kp = 1.2
    var tau = 0.35
    var maxAccel = 250.0
    var maxSpeedFactor = 2.5
    var absoluteMaxSpeed = 300.0
    var glideMaxDuration: TimeInterval = 0.6

    // Recognition restarts
    var restartAfter: TimeInterval = 50
    /// Earliest task age at which a natural pause may trigger an early restart.
    var earlyRestartAfter: TimeInterval = 40
    var maxRestartFailures = 3
    var fallbackHold: TimeInterval = 2

    static let `default` = VoiceFollowTuning()
}
