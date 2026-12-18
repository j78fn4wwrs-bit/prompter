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
