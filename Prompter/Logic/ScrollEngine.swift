import Foundation
import UIKit
import QuartzCore
import Combine

/// Drives smooth scrolling with a CADisplayLink (one step per screen refresh).
/// Also animates marker jumps on the same link, so a jump never fights auto-scroll
/// and the play/pause state is kept.
final class ScrollEngine: NSObject, ObservableObject {
    @Published var offset: CGFloat = 0
    @Published private(set) var isPlaying: Bool = false

    /// Points per second.
    var speed: Double = 60
    var maxOffset: CGFloat = 0

    /// Voice-follow hook (plan section 5.2). When externalDrive is false (the default),
    /// scrolling behaves identically to constant-speed auto-scroll and ignores speedMultiplier.
    var externalDrive: Bool = false
    /// Multiplier applied to speed when externalDrive is true. 0 holds position without pausing.
    var speedMultiplier: Double = 1.0
    /// Called on each display frame while playing under externalDrive, before advancing offset.
    var onFrame: ((CFTimeInterval) -> Void)?

    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0

    // Animated jump / glide state.
    private var jumpFrom: CGFloat = 0
    private var jumpTo: CGFloat = 0
    private var jumpStart: CFTimeInterval = 0
    private var jumpDuration: CFTimeInterval = 0.35
    private(set) var isJumping = false

    func play() {
        if offset >= maxOffset && maxOffset > 0 { offset = 0 }
        isPlaying = true
        startLinkIfNeeded()
        setIdleTimerDisabled(true)
    }

    func pause() {
        isPlaying = false
        if !isJumping { stopLink() }
        setIdleTimerDisabled(false)
    }

    /// Smoothly scrolls to target. Keeps playing if it was playing.
    func jump(to target: CGFloat) {
        jumpFrom = offset
        jumpTo = min(max(0, target), maxOffset)
        jumpStart = 0
        jumpDuration = 0.35
        isJumping = true
        startLinkIfNeeded()
    }

    /// Smoothly glides to target for voice-follow re-sync and confirmed skips (plan section 5.2).
    /// Reuses the eased jump path with a speed cap so it never looks like a snap.
    func glide(to target: CGFloat, maxDuration: CFTimeInterval = 0.6, reduceMotion: Bool = false) {
        let clamped = min(max(0, target), maxOffset)
        let distance = abs(Double(clamped - offset))
        guard distance > 0.5 else { return }
        let cap = reduceMotion ? max(0.15, maxDuration * 0.6) : max(0.15, maxDuration)
        // Cap average speed so short moves are brief and long moves stay smooth, never snapping.
        let minDurationForSmoothness = distance / max(speed * 2.5, 180)
        jumpFrom = offset
        jumpTo = clamped
        jumpStart = 0
        jumpDuration = min(cap, max(0.15, minDurationForSmoothness))
        isJumping = true
        startLinkIfNeeded()
    }

    private func startLinkIfNeeded() {
        guard link == nil else { return }
        lastTimestamp = 0
        let newLink = CADisplayLink(target: self, selector: #selector(step(_:)))
        newLink.add(to: .main, forMode: .common)
        link = newLink
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }

    /// UIApplication is main-actor isolated. The display link runs on the main
    /// thread, but that callback is not a MainActor job, so hop explicitly.
    private func setIdleTimerDisabled(_ disabled: Bool) {
        Task { @MainActor in
            UIApplication.shared.isIdleTimerDisabled = disabled
        }
    }

    func reset() {
        pause()
        isJumping = false
        stopLink()
        offset = 0
    }

    func nudge(by delta: CGFloat) {
        offset = min(max(0, offset + delta), maxOffset)
    }

    @objc private func step(_ displayLink: CADisplayLink) {
        step(at: displayLink.timestamp)
    }

    /// Internal frame stepper so unit tests can drive exact timestamps without a display link.
    func step(at now: CFTimeInterval) {
        if isJumping {
            if jumpStart == 0 { jumpStart = now }
            let t = min(1, (now - jumpStart) / max(jumpDuration, 0.001))
            let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
            offset = jumpFrom + (jumpTo - jumpFrom) * CGFloat(eased)
            lastTimestamp = now
            if t >= 1 {
                isJumping = false
                if !isPlaying { stopLink() }
            }
            return
        }
        guard isPlaying else { stopLink(); return }
        if lastTimestamp == 0 {
            lastTimestamp = now
            return
        }
        let dt = now - lastTimestamp
        lastTimestamp = now
        if externalDrive {
            onFrame?(dt)
            let effectiveSpeed = speed * max(0, speedMultiplier)
            let next = offset + CGFloat(effectiveSpeed * dt)
            if maxOffset > 0 && next >= maxOffset {
                offset = maxOffset
                pause()
            } else {
                offset = next
            }
        } else {
            let next = offset + CGFloat(speed * dt)
            if next >= maxOffset {
                offset = maxOffset
                pause()
            } else {
                offset = next
            }
        }
    }

    deinit {
        link?.invalidate()
    }
}
