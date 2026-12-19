import SwiftUI

/// Presents exported on-device .srt and .vtt caption files with ShareLink export actions,
/// or a clear fallback notice when on-device recognition is unavailable.
struct CaptionExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let result: CaptionExportResult?
    let fallbackMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let result {
                    LensGlassIconTile(systemName: "captions.bubble.fill", size: 60, symbolSize: 28)
                    Text("Captions Ready")
                        .font(.title2.bold())
                        .foregroundStyle(LensGlassColor.label)
                    Text("Generated \(result.cueCount) caption \(result.cueCount == 1 ? "cue" : "cues") on your device. Share or save your SRT and WebVTT files below.")
                        .font(.subheadline)
                        .foregroundStyle(LensGlassColor.secondaryLabel)
                        .multilineTextAlignment(.center)

                    VStack(spacing: 12) {
                        ShareLink(item: result.srtURL) {
                            Label("Share SRT (\(result.srtURL.lastPathComponent))", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(LensGlassButtonStyle(role: .primary, fontSize: 17))
                        .frame(height: 50)

                        ShareLink(item: result.vttURL) {
                            Label("Share WebVTT (\(result.vttURL.lastPathComponent))", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(LensGlassButtonStyle(role: .secondary, fontSize: 17))
                        .frame(height: 50)
                    }
                } else {
                    LensGlassIconTile(systemName: "exclamationmark.triangle.fill", size: 60, symbolSize: 28)
                    Text("Captions Unavailable")
                        .font(.title2.bold())
                        .foregroundStyle(LensGlassColor.label)
                    Text(fallbackMessage ?? CaptionError.onDeviceUnsupported.localizedDescription)
                        .font(.subheadline)
                        .foregroundStyle(LensGlassColor.secondaryLabel)
                        .multilineTextAlignment(.center)
                }
                Spacer()
            }
            .padding(24)
            .background(LensGlassBackground())
            .navigationTitle("On-Device Captions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
