# Steady Prompter 1.2 (voice-follow): known issues and open checks

Milestone 7 handoff notes for testers. Branch: `feature/1.2-voice-follow-m1`.

## Still needs checking on a physical device

- **Camera recording plus recognition (plan §10.3 A).** Whether `AVCaptureAudioDataOutput` can run next to `AVCaptureMovieFileOutput` on the same capture session, and that recordings still save with audio. This is the M1 device spike Michael runs with `-VoiceFollowSpike`.
- **Live following accuracy.** How well the script follows a real reader, including pace, pauses, ad-libs, skips and repeats, and whether the §7.7 tuning values need changing after device runs.
- **Microphone path with camera off (§10.3 B).** `AVAudioEngine` tap with the `.measurement` audio mode compared with `.default`.
- **Camera on/off switching while listening.** Hand-off between the capture-session source and the engine source without losing position.
- **Interruptions.** Phone calls, Siri, headset plug/unplug and other route changes, and backgrounding then returning. Simulator tests cover the logic only.
- **Permissions.** First-enable prompts for Speech Recognition and Microphone, denial, and the Settings redirect.
- **Locales.** Which languages the device supports on-device, and the zh-TW fallback message.
- **Endurance.** Runs of 30 minutes or more, restarts about every 50 s, battery and heat.
- **iPad and Mac (Designed for iPad).** Split View / Slide Over camera interruptions and layout.
- **VoiceOver.** Whether VoiceOver speech played through the speaker is picked up by the microphone (impact unverified, plan §8).

## Current limits

- **Filler words are English-only.** The skip rule ignores runs made only of common English filler words. Other languages are planned for 1.3, after translator review.
- **On-device only.** If on-device recognition isn't available for the language or device, voice-follow shows a message and the script scrolls at the set speed. There is no network recognition.
- **Voice-follow is Pro.**

## Unwritten fallback (plan §10.3)

- If the device spike shows that dual output doesn't work, the fallback design is `AVAssetWriter` fed by `AVCaptureVideoDataOutput` + `AVCaptureAudioDataOutput`. It is **not written**. In DEBUG only, a placeholder (`assetWriterFallback`) exists; if selected it fails safely and voice-follow drops to manual scroll. Release builds don't contain it.

## DEBUG-only items to remove after Michael's device spike

These exist only in DEBUG builds and are not in Release:

- `-VoiceFollowSpike` (and `-VoiceFollowSpikeNoPrompt`): the M1 audio spike screen.
- `-VoiceFollowDemo`: opens the sample script for Simulator screenshots, with demo states.
- `-PaywallScrollBottom`: scrolls the paywall to the end for screenshots.
- The `assetWriterFallback` placeholder described above.

They will be removed in the M7 cleanup after Michael's device run.
