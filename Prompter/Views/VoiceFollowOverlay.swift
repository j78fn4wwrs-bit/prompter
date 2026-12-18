import SwiftUI
import UIKit

/// Listening indicator, status banner, and re-sync control (plan section 8).
/// Sits at the edge near the reading line so it never covers script text or the reading line.
struct VoiceFollowOverlay: View {
    @ObservedObject var controller: VoiceFollowController
    let readingLineY: CGFloat
    var onResync: () -> Void
    var onOpenSettings: () -> Void
    /// Set when the user taps the banner's dismiss button; cleared when the message changes.
    @State private var dismissedMessage: String?

    var body: some View {
        ZStack {
            // Compact indicator near the reading line's trailing edge.
            if let badge = indicatorContent {
                VStack {
                    HStack {
                        Spacer()
                        HStack(spacing: 6) {
                            Image(systemName: badge.icon)
                                .font(.caption.weight(.semibold))
                            Text(badge.label)
                                .font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .foregroundStyle(.white)
                        .background(.black.opacity(0.6), in: Capsule())
                        .opacity(badge.dimmed ? 0.65 : 1.0)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(badge.accessibility)
                    }
                    .padding(.trailing, 14)
                    .padding(.top, max(12, readingLineY - 40))
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            // Re-sync button when lost, or permission/unavailable banner.
            VStack {
                if controller.state == .lost {
                    Button(action: onResync) {
                        Label("Tap to Re-sync", systemImage: "arrow.trianglehead.2.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LensGlassColor.accent)
                    .foregroundStyle(.black)
                    .accessibilityLabel("Voice-follow lost your place")
                    .accessibilityHint("Re-syncs to the current line.")
                    .padding(.top, max(54, readingLineY + 18))
                } else if let message = controller.statusMessage,
                          dismissedMessage != message,
                          isBannerState {
                    statusBanner(message: message, showSettings: controller.needsSettingsRedirect && isUnavailable)
                        .padding(.top, 118)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
        }
        .onChange(of: controller.state) { _, newState in
            announce(newState)
        }
    }

    private var isUnavailable: Bool {
        if case .unavailable = controller.state { return true }
        return false
    }

    private var isBannerState: Bool {
        if case .fallback = controller.state { return true }
        return isUnavailable
    }

    private struct IndicatorBadge {
        let icon: String
        let label: String
        let accessibility: String
        let dimmed: Bool
    }

    private var indicatorContent: IndicatorBadge? {
        switch controller.state {
        case .listening:
            if controller.isPausedInSpeech {
                return IndicatorBadge(icon: "waveform", label: "Paused", accessibility: "Voice-follow paused", dimmed: true)
            }
            return IndicatorBadge(icon: "waveform", label: "Listening", accessibility: "Listening", dimmed: false)
        case .manualOverride:
            return IndicatorBadge(icon: "hand.draw", label: "Manual", accessibility: "Manual override", dimmed: false)
        case .lost:
            return IndicatorBadge(icon: "waveform.badge.exclamationmark", label: "Re-sync", accessibility: "Voice-follow lost", dimmed: false)
        default:
            return nil
        }
    }

    private func statusBanner(message: String, showSettings: Bool) -> some View {
        VStack(spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: showSettings ? "mic.slash.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(showSettings ? Color.white : LensGlassColor.yellow)
                    .accessibilityHidden(true)
                Text(message)
                    .font(.footnote)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.white)
                Spacer(minLength: 4)
                Button {
                    dismissedMessage = message
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Dismiss")
            }
            if showSettings {
                Button("Open Settings", action: onOpenSettings)
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(LensGlassColor.accent)
                    .foregroundStyle(.black)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 7)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func announce(_ state: VoiceFollowState) {
        let text: String?
        switch state {
        case .listening: text = "Voice-follow listening"
        case .manualOverride: text = "Manual scroll"
        case .lost: text = "Voice-follow lost your place. Tap to Re-sync."
        case .unavailable: text = controller.statusMessage
        case .fallback: text = controller.statusMessage
        default: text = nil
        }
        if let text {
            AccessibilityNotification.Announcement(text).post()
        }
    }
}
