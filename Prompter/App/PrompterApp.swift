import SwiftUI
import SwiftData

@main
struct PrompterApp: App {
    @StateObject private var store = ProStore()

    init() {
        CameraRecorder.purgeLeftoverRecordings()
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if VoiceFollowSpikeModel.isRequested {
                // M1 audio spike only; launch with "-VoiceFollowSpike".
                VoiceFollowSpikeView()
            } else if ProcessInfo.processInfo.arguments.contains("-VoiceFollowDemo") {
                PrompterView(script: Script(title: "Sample Script", text: Script.sampleText))
                    .environmentObject(store)
                    .tint(LensGlassColor.accent)
            } else if let demoView = v13DemoView() {
                demoView
            } else {
                rootView
            }
            #else
            rootView
            #endif
        }
        .modelContainer(for: Script.self)
    }

    private var rootView: some View {
            ScriptListView()
                .environmentObject(store)
                .tint(LensGlassColor.accent)
                .task { await store.start() }
    }

    #if DEBUG
    @MainActor
    private func v13DemoView() -> AnyView? {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-V13Demo"), idx + 1 < args.count else { return nil }
        let mode = args[idx + 1]
        store.debugUnlock = true
        let coordinator = ExternalDisplayCoordinator.shared
        switch mode {
        case "settings":
            coordinator.registerScene(id: "demo-airplay-screen")
            coordinator.setMirrorFlipped(true, isPro: true)
            UserDefaults.standard.set(true, forKey: PrefKey.captionsEnabled)
            return AnyView(
                ExternalDisplaySettingsSheet(coordinator: coordinator) { _ in }
                    .environmentObject(store)
                    .tint(LensGlassColor.accent)
            )
        case "externalPreview":
            coordinator.registerScene(id: "demo-airplay-screen")
            coordinator.setMirrorFlipped(false, isPro: true)
            coordinator.updatePrompter(
                title: "Product Launch Keynote",
                text: Script.sampleText,
                offset: 42,
                fontSize: 44,
                textHex: "#FFFFFF",
                backgroundHex: "#000000",
                horizontalMargin: 32,
                readingLineFraction: 0.25,
                isPro: true
            )
            return AnyView(ExternalDisplayPrompterView(coordinator: coordinator))
        case "externalStandby":
            coordinator.registerScene(id: "demo-airplay-screen")
            coordinator.clearActiveScript(isPro: true)
            return AnyView(ExternalDisplayPrompterView(coordinator: coordinator))
        case "captionsExport":
            let tmp = FileManager.default.temporaryDirectory
            let srt = tmp.appendingPathComponent("keynote-take-1.srt")
            let vtt = tmp.appendingPathComponent("keynote-take-1.vtt")
            let sampleCues = [
                CaptionCue(id: 1, start: 0.0, end: 2.8, lines: ["Welcome to Steady Prompter 1.3."]),
                CaptionCue(id: 2, start: 2.9, end: 6.1, lines: ["Captions are generated completely", "on your device."])
            ]
            try? CaptionExporter.formatSRT(sampleCues).write(to: srt, atomically: true, encoding: .utf8)
            try? CaptionExporter.formatWebVTT(sampleCues).write(to: vtt, atomically: true, encoding: .utf8)
            let result = CaptionExportResult(srtURL: srt, vttURL: vtt, cueCount: sampleCues.count)
            return AnyView(
                CaptionExportSheet(result: result, fallbackMessage: nil)
                    .tint(LensGlassColor.accent)
            )
        case "captionsFallback":
            return AnyView(
                CaptionExportSheet(result: nil, fallbackMessage: CaptionError.onDeviceUnsupported.localizedDescription)
                    .tint(LensGlassColor.accent)
            )
        default:
            return nil
        }
    }
    #endif
}
