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
                                // Paused: dim only the waveform glyph; the capsule and label stay as in Manual.
                                .opacity(badge.dimmed ? 0.5 : 1.0)
                            Text(badge.label)
                                .font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .foregroundStyle(.white)
                        .background(.black.opacity(0.6), in: Capsule())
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
            GeometryReader { geo in
            VStack {
                if controller.state == .lost {
                    resyncButton
                        .padding(.top, resyncTop(in: geo.size))
                } else if let message = controller.statusMessage,
                          dismissedMessage != message,
                          isBannerState {
                    statusBanner(message: message, showSettings: controller.needsSettingsRedirect && isUnavailable)
                        .padding(.top, 118)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            }
        }
        .onChange(of: controller.state) { _, newState in
            announce(newState)
        }
    }

    private var resyncButton: some View {
        Button(action: onResync) {
            Label("Tap to re-sync", systemImage: "arrow.trianglehead.2.clockwise")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
        }
        .buttonStyle(.borderedProminent)
        // Jim (1.2): white semibold icon and label in both modes. The accent turns yellow in dark mode,
        // so use its light-mode navy in both, since yellow means active/play in 1.0.
        .tint(Color(red: 0x17 / 255.0, green: 0x3A / 255.0, blue: 0x7A / 255.0))
        .foregroundStyle(.white)
        .accessibilityLabel("Voice-follow lost your place")
        .accessibilityHint("Re-syncs to the current line.")
    }

    /// Top offset of the re-sync button (Jim, 1.2): centered in the empty area above the reading line,
    /// with its bottom about 24 pt above the line, clear of the status pill at the trailing edge.
    /// When that space is too small (short screens, landscape), it sits just above the controls panel area.
    private func resyncTop(in size: CGSize) -> CGFloat {
        let buttonHeight: CGFloat = 40
        let gapAboveLine: CGFloat = 24
        let aboveTop = readingLineY - gapAboveLine - buttonHeight
        // Status pill sits at the trailing edge, so the centered button only meets it when the screen is narrow.
        let buttonHalfWidth: CGFloat = 90
        let pillWidth: CGFloat = 84
        let clearOfPill = size.width / 2 + buttonHalfWidth + 6 <= size.width - 14 - pillWidth
        let belowToolbar = aboveTop >= 64
        if clearOfPill && belowToolbar {
            return aboveTop
        }
        // Just above where the controls panel sits at the bottom (panel plus home-indicator inset).
        let controlsReserve: CGFloat = size.width > size.height ? 150 : 250
        return max(readingLineY + gapAboveLine, size.height - controlsReserve - buttonHeight)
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
        case .lost: text = "Voice-follow lost your place."
        case .unavailable: text = controller.statusMessage
        case .fallback: text = controller.statusMessage
        default: text = nil
        }
        if let text {
            AccessibilityNotification.Announcement(text).post()
        }
    }
}
