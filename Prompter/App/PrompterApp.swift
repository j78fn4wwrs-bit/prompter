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
}
