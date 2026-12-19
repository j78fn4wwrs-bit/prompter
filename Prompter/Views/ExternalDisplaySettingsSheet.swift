import SwiftUI

/// Settings sheet for External Display / AirPlay and On-Device Captions (Steady Prompter 1.3).
struct ExternalDisplaySettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: ProStore
    @ObservedObject var coordinator: ExternalDisplayCoordinator
    @AppStorage(PrefKey.captionsEnabled) private var captionsEnabled: Bool = CaptionSettings.defaultEnabled
    var onRequirePro: (ProFeature) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Label {
                            Text("Connection Status")
                        } icon: {
                            Image(systemName: coordinator.isConnected ? "display" : "airplayvideo")
                                .foregroundStyle(coordinator.isConnected ? LensGlassColor.connected : LensGlassColor.secondaryLabel)
                        }
                        Spacer()
                        Text(coordinator.isConnected
                             ? (coordinator.externalScreenCount > 1 ? "\(coordinator.externalScreenCount) Displays Connected" : "Connected")
                             : "Not Connected")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(coordinator.isConnected ? LensGlassColor.connected : LensGlassColor.secondaryLabel)
                    }

                    HStack {
                        Label("AirPlay Display", systemImage: "airplayvideo")
                        Spacer()
                        if store.isPro {
                            AirPlayRoutePicker(tintColor: UIColor(LensGlassColor.accent), activeTintColor: UIColor(LensGlassColor.yellow))
                                .frame(width: 36, height: 36)
                                .accessibilityLabel("Choose AirPlay display")
                        } else {
                            Button {
                                dismiss()
                                onRequirePro(.externalDisplay)
                            } label: {
                                Label("Pro", systemImage: "lock.fill")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    if store.isPro {
                        Toggle(isOn: Binding(
                            get: { coordinator.isMirrorFlipped },
                            set: { coordinator.setMirrorFlipped($0, isPro: store.isPro) }
                        )) {
                            Label("External Display Mirror Flip", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                        }
                    } else {
                        Button {
                            dismiss()
                            onRequirePro(.externalDisplay)
                        } label: {
                            HStack {
                                Label("External Display Mirror Flip", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                                Spacer()
                                Label("Pro", systemImage: "lock.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(LensGlassColor.secondaryLabel)
                            }
                        }
                    }
                } header: {
                    Text("External Display & AirPlay")
                } footer: {
                    Text("Mirror flip on the external display is independent from your device screen, ideal for beam-splitter teleprompter rigs.")
                }

                Section {
                    if store.isPro {
                        Toggle(isOn: $captionsEnabled) {
                            Label("On-Device Captions", systemImage: "captions.bubble")
                        }
                    } else {
                        Button {
                            dismiss()
                            onRequirePro(.captions)
                        } label: {
                            HStack {
                                Label("On-Device Captions", systemImage: "captions.bubble")
                                Spacer()
                                Label("Pro", systemImage: "lock.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(LensGlassColor.secondaryLabel)
                            }
                        }
                    }
                } header: {
                    Text("Recording Captions")
                } footer: {
                    Text("Generates .srt and .vtt caption files on your device after recording. Audio never leaves your device.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(LensGlassBackground())
            .navigationTitle("Display & Captions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
