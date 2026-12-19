import SwiftUI

/// Clean, distraction-free prompter feed rendered on an AirPlay or wired external display.
/// Shows Standby when no script is active or when Pro is not unlocked.
struct ExternalDisplayPrompterView: View {
    @ObservedObject var coordinator: ExternalDisplayCoordinator

    var body: some View {
        let state = coordinator.state
        Group {
            if state.shouldShowStandby {
                standbyView(isProUnlocked: state.isProUnlocked)
            } else {
                activePrompterView(state: state)
            }
        }
        .ignoresSafeArea()
    }

    private func activePrompterView(state: ExternalDisplayState) -> some View {
        let lines = ScriptOutline.lines(state.scriptText)
        let textColor = Color(hex: state.textHex)
        let bgColor = Color(hex: state.backgroundHex)
        return GeometryReader { geo in
            let lineY = geo.size.height * state.readingLineFraction
            let margin = max(state.horizontalMargin, geo.size.width * 0.08)
            let textWidth = max(120, geo.size.width - margin * 2)
            let scale = PrompterView.scale(for: geo.size)
            ZStack {
                bgColor
                VStack(alignment: .leading, spacing: state.fontSize * 0.25) {
                    ForEach(lines) { line in
                        let isHeading = line.headingLevel > 0
                        let size = isHeading ? state.fontSize * (line.headingLevel == 1 ? 1.15 : 1.05) : state.fontSize
                        Text(line.text.isEmpty ? " " : line.text)
                            .font(.system(size: size, weight: isHeading ? .heavy : .semibold))
                            .foregroundStyle(isHeading ? Color.orange : textColor)
                            .lineSpacing(state.fontSize * 0.25)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(width: textWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, lineY)
                .offset(y: -state.scrollOffset)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                .clipped()
                .scaleEffect(x: state.mirrorFlip ? -1 : 1, y: 1)

                // Reading line indicator
                HStack(spacing: 0) {
                    Image(systemName: "arrowtriangle.right.fill")
                        .font(.system(size: 18 * scale))
                        .foregroundStyle(Color.red.opacity(0.85))
                    Rectangle()
                        .fill(Color.red.opacity(0.35))
                        .frame(height: max(2, 2 * scale))
                }
                .frame(width: geo.size.width)
                .position(x: geo.size.width / 2, y: lineY)
            }
        }
    }

    private func standbyView(isProUnlocked: Bool) -> some View {
        ZStack {
            Color.black
            VStack(spacing: 20) {
                Image(systemName: "airplayvideo")
                    .font(.system(size: 64, weight: .semibold))
                    .foregroundStyle(LensGlassColor.yellow)
                Text("Steady Prompter")
                    .font(.system(size: 40, weight: .bold))
                    .foregroundStyle(.white)
                Text(isProUnlocked
                     ? "External Display Connected — Open a script to start prompting"
                     : "Upgrade to Steady Prompter Pro to mirror your script on an external display")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 48)
            }
        }
    }
}
