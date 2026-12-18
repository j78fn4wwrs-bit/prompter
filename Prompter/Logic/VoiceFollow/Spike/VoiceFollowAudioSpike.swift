#if DEBUG
import AVFoundation
import Foundation
import Speech
import SwiftUI
import UIKit

// M1 day-1 audio spike (plan sections 10.3 and 13). DEBUG builds only, and only shown when the
// app is launched with "-VoiceFollowSpike". It is not reachable from the normal UI.
//
// Question: can AVCaptureAudioDataOutput run alongside AVCaptureMovieFileOutput on the same
// AVCaptureSession while recording, and does on-device recognition return words from those buffers?
// Also checks the camera-off path: an AVAudioEngine input tap feeding on-device recognition.
// Every line is printed with the prefix VF-SPIKE and shown on screen.

@MainActor
final class VoiceFollowSpikeModel: ObservableObject {
    @Published var lines: [String] = []
    @Published var isRunning = false

    nonisolated static var isRequested: Bool {
        ProcessInfo.processInfo.arguments.contains("-VoiceFollowSpike")
    }

    nonisolated func log(_ line: String) {
        print("VF-SPIKE \(line)")
        Task { @MainActor in self.lines.append(line) }
    }

    func run() {
        guard !isRunning else { return }
        isRunning = true
        lines.removeAll()
        Task {
            await runAll()
            isRunning = false
        }
    }

    private func runAll() async {
        #if targetEnvironment(simulator)
        log("environment: SIMULATOR (no real camera; mic is the Mac input if available)")
        #else
        log("environment: DEVICE \(UIDevice.current.model), \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
        #endif

        // Permissions (the spike asks directly; the app itself asks only on first enable, section 10.2).
        // "-VoiceFollowSpikeNoPrompt" skips the permission prompts (for unattended Simulator runs).
        let noPrompt = ProcessInfo.processInfo.arguments.contains("-VoiceFollowSpikeNoPrompt")
        let speech: SFSpeechRecognizerAuthorizationStatus
        let mic: Bool
        let cam: Bool
        if noPrompt {
            speech = SFSpeechRecognizer.authorizationStatus()
            mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            cam = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        } else {
            speech = await withCheckedContinuation { (c: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
                SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
            }
            mic = await AVCaptureDevice.requestAccess(for: .audio)
            cam = await AVCaptureDevice.requestAccess(for: .video)
        }
        log("permissions: speech=\(SpeechPermission(speech).rawValue) mic=\(mic) camera=\(cam)")

        // Runtime locale checks: English and other languages (section 13 M1 definition of done).
        for id in ["en-US", "ja-JP", "zh-TW", "es-MX", "pt-BR", "ko-KR", "ar-SA"] {
            let report = SpeechAvailability.check(candidate: Locale(identifier: id))
            log("locale \(id): \(report.debugSummary)")
        }
        let device = SpeechAvailability.check(candidate: SpeechLocaleResolver.candidate(setting: nil))
        log("device language: \(device.debugSummary)")
        let onDevice = SpeechAvailability.onDeviceSupportedLocales().map { SpeechLocaleResolver.bcp47($0) }
        log("on-device locales (\(onDevice.count)): \(onDevice.joined(separator: ","))")

        await CaptureSpike(log: { [self] line in self.log(line) }).run(seconds: 12)
        await EngineSpike(log: { [self] line in self.log(line) }).run(seconds: 8)
        log("SPIKE DONE")
    }
}

struct VoiceFollowSpikeView: View {
    @StateObject private var model = VoiceFollowSpikeModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Voice-follow audio spike (DEBUG)").font(.headline)
                Spacer()
                Button(model.isRunning ? "Running…" : "Run spike") { model.run() }
                    .disabled(model.isRunning)
                    .buttonStyle(.borderedProminent)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(model.lines.enumerated()), id: \.offset) { i, line in
                            Text(line).font(.system(size: 11, design: .monospaced)).id(i)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: model.lines.count) { _, n in proxy.scrollTo(max(n - 1, 0), anchor: .bottom) }
            }
        }
        .padding()
        .task { model.run() }
    }
}

// MARK: - Case A: capture session with movie output + audio data output

final class CaptureSpike: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate,
                          AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    let log: @Sendable (String) -> Void
    private let session = AVCaptureSession()
    private let movieOutput = AVCaptureMovieFileOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let sessionQueue = DispatchQueue(label: "vf.spike.session")
    private let audioQueue = DispatchQueue(label: "vf.spike.audio")
    private let lock = NSLock()
    private var totalBuffers = 0
    private var recordingBuffers = 0
    private var isMovieRecording = false
    private var formats: Set<String> = []
    private var recognizer: SpikeRecognizer?
    private var movieResult: String = "not finished"
    private var runtimeError: String?
    private var observers: [NSObjectProtocol] = []

    init(log: @escaping @Sendable (String) -> Void) { self.log = log }

    func run(seconds: Double) async {
        log("--- Case A: AVCaptureSession + MovieFileOutput + AudioDataOutput ---")
        recognizer = SpikeRecognizer(label: "A", log: log)
        let configured: Bool = await withCheckedContinuation { c in
            sessionQueue.async { c.resume(returning: self.configure()) }
        }
        guard configured else {
            log("A: movie output and audio data output were not both added; skipping capture run")
            return
        }

        observers.append(NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] n in
            let e = n.userInfo?[AVCaptureSessionErrorKey] as? NSError
            self?.runtimeError = e.map { "\($0.domain) \($0.code): \($0.localizedDescription)" } ?? "unknown"
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { [weak self] n in
            self?.log("A: session was interrupted, reason=\(String(describing: n.userInfo?[AVCaptureSessionInterruptionReasonKey]))")
        })
        await withCheckedContinuation { c in
            sessionQueue.async { self.session.startRunning(); c.resume() }
        }
        log("A: session running=\(session.isRunning) interrupted=\(session.isInterrupted)")
        log("A: runtime error so far: \(runtimeError ?? "none")")
        try? await Task.sleep(for: .seconds(1.5))
        log("A: audio buffers before recording = \(counts().total)")

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vf-spike-\(UUID().uuidString).mov")
        await withCheckedContinuation { c in
            sessionQueue.async {
                self.lock.lock(); self.isMovieRecording = true; self.lock.unlock()
                self.movieOutput.startRecording(to: url, recordingDelegate: self)
                c.resume()
            }
        }
        log("A: startRecording requested (speak now)")
        try? await Task.sleep(for: .seconds(seconds))
        await withCheckedContinuation { c in
            sessionQueue.async {
                if self.movieOutput.isRecording { self.movieOutput.stopRecording() }
                c.resume()
            }
        }
        for _ in 0..<30 {
            if movieResult != "not finished" { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        try? await Task.sleep(for: .seconds(1))
        let after = counts()
        log("A: audio buffers total=\(after.total), during recording=\(after.recording), formats=\(after.formats.sorted().joined(separator: " | "))")
        log("A: movie result: \(movieResult)")
        recognizer?.finish()
        try? await Task.sleep(for: .seconds(2))
        recognizer?.report()
        await withCheckedContinuation { c in
            sessionQueue.async { self.session.stopRunning(); c.resume() }
        }
        try? FileManager.default.removeItem(at: url)
    }

    private func configure() -> Bool {
        session.beginConfiguration()
        session.sessionPreset = .high
        var notes: [String] = []
        if let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
           let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) {
            session.addInput(input); notes.append("front camera added")
        } else {
            notes.append("front camera NOT available/added")
        }
        if let mic = AVCaptureDevice.default(for: .audio),
           let input = try? AVCaptureDeviceInput(device: mic), session.canAddInput(input) {
            session.addInput(input); notes.append("mic added (\(mic.localizedName), connected=\(mic.isConnected))")
        } else {
            notes.append("mic NOT available/added")
        }
        let canMovie = session.canAddOutput(movieOutput)
        if canMovie { session.addOutput(movieOutput) }
        notes.append("movie output canAdd=\(canMovie)")
        let movieAttached = session.outputs.contains { $0 === movieOutput }
        let canAudio = session.canAddOutput(audioOutput)
        if canAudio {
            session.addOutput(audioOutput)
            audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
        }
        notes.append("audio data output canAdd=\(canAudio) (movie output already attached: \(movieAttached))")
        session.commitConfiguration()
        let outputs = session.outputs.map { String(describing: type(of: $0)) }.joined(separator: ",")
        let inputs = session.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device.localizedName }.joined(separator: ",")
        log("A: \(notes.joined(separator: "; "))")
        let inputDetail = session.inputs.map { i -> String in
            let ports = i.ports.map { "\($0.mediaType.rawValue)" }.joined(separator: "+")
            return "\(type(of: i)) ports=\(ports)"
        }.joined(separator: ", ")
        log("A: inputs=[\(inputDetail)] outputs=[\(outputs)]")
        if let c = audioOutput.connection(with: .audio) {
            log("A: audio data connection active=\(c.isActive) enabled=\(c.isEnabled)")
        } else {
            log("A: audio data output has NO audio connection")
        }
        return canMovie && canAudio
    }

    private func setMovieResult(_ text: String) {
        lock.lock(); movieResult = text; lock.unlock()
    }

    private func counts() -> (total: Int, recording: Int, formats: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        return (totalBuffers, recordingBuffers, formats)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        lock.lock()
        totalBuffers += 1
        if isMovieRecording { recordingBuffers += 1 }
        if let fmt = CMSampleBufferGetFormatDescription(sampleBuffer),
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt)?.pointee {
            formats.insert("\(Int(asbd.mSampleRate))Hz ch=\(asbd.mChannelsPerFrame) fmt=\(asbd.mFormatID) flags=\(asbd.mFormatFlags)")
        }
        lock.unlock()
        recognizer?.append(sampleBuffer)
    }

    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]) {
        let media = connections.map { c in c.inputPorts.map { $0.mediaType.rawValue }.joined(separator: "+") }.joined(separator: ",")
        log("A: movie recording started; connection ports=[\(media)]")
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        lock.lock(); isMovieRecording = false; lock.unlock()
        let ok = error == nil || ((error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false)
        let size = (try? FileManager.default.attributesOfItem(atPath: outputFileURL.path)[.size] as? Int) ?? 0
        let errorText = error?.localizedDescription ?? "none"
        Task {
            let asset = AVURLAsset(url: outputFileURL)
            let audio = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            let video = (try? await asset.loadTracks(withMediaType: .video)) ?? []
            let duration = (try? await asset.load(.duration).seconds) ?? 0
            var audioDur = "-"
            if let track = audio.first, let range = try? await track.load(.timeRange) {
                audioDur = String(format: "%.2fs", range.duration.seconds)
            }
            self.setMovieResult("finishedOK=\(ok) error=\(errorText) duration=\(String(format: "%.2f", duration))s videoTracks=\(video.count) audioTracks=\(audio.count) audioDuration=\(audioDur) bytes=\(size)")
        }
    }
}

// MARK: - Case B: AVAudioEngine input tap (camera mode off)

final class EngineSpike: @unchecked Sendable {
    let log: @Sendable (String) -> Void
    init(log: @escaping @Sendable (String) -> Void) { self.log = log }

    func run(seconds: Double) async {
        log("--- Case B: AVAudioEngine input tap ---")
        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(.record, mode: .measurement)
            try audioSession.setActive(true)
        } catch {
            log("B: audio session setup failed: \(error.localizedDescription)")
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        log("B: input format \(Int(format.sampleRate))Hz ch=\(format.channelCount)")
        guard format.sampleRate > 0, format.channelCount > 0 else {
            log("B: no usable input format; skipping")
            try? audioSession.setActive(false)
            return
        }
        let recognizer = SpikeRecognizer(label: "B", log: log)
        let counter = Counter()
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            counter.add()
            recognizer.append(buffer)
        }
        do {
            try engine.start()
            log("B: engine started (speak now)")
        } catch {
            log("B: engine start failed: \(error.localizedDescription)")
        }
        try? await Task.sleep(for: .seconds(seconds))
        input.removeTap(onBus: 0)
        engine.stop()
        recognizer.finish()
        try? await Task.sleep(for: .seconds(2))
        log("B: tap buffers=\(counter.value)")
        recognizer.report()
        try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func add() { lock.lock(); n += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    }
}

// MARK: - On-device recognition logger

/// Feeds buffers to SFSpeechRecognizer with requiresOnDeviceRecognition = true. Never falls back to network.
final class SpikeRecognizer: @unchecked Sendable {
    let label: String
    let log: @Sendable (String) -> Void
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var appended = 0
    private var partials = 0
    private var lastText = ""
    private var finalText = ""
    private var errors: [String] = []
    private var started = false

    init(label: String, log: @escaping @Sendable (String) -> Void) {
        self.label = label
        self.log = log
    }

    /// Caller holds lock.
    private func startIfNeeded() {
        guard !started else { return }
        started = true
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")) else {
            log("\(label): en-US recognizer missing"); return
        }
        guard let request = OnDeviceRecognition.makeRequest(for: recognizer) else {
            log("\(label): on-device recognition NOT supported for en-US; not starting, no network fallback")
            return
        }
        self.request = request
        log("\(label): recognition started, requiresOnDeviceRecognition=\(request.requiresOnDeviceRecognition), recognizer.isAvailable=\(recognizer.isAvailable)")
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            self.lock.lock()
            if let result {
                self.partials += 1
                self.lastText = result.bestTranscription.formattedString
                if result.isFinal { self.finalText = self.lastText }
            }
            if let error { self.errors.append(error.localizedDescription) }
            self.lock.unlock()
            if let result {
                self.log("\(self.label): \(result.isFinal ? "FINAL" : "partial"): \(result.bestTranscription.formattedString)")
            }
        }
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        lock.lock(); defer { lock.unlock() }
        startIfNeeded()
        guard let request else { return }
        request.appendAudioSampleBuffer(sampleBuffer)
        appended += 1
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        startIfNeeded()
        guard let request else { return }
        request.append(buffer)
        appended += 1
    }

    func finish() {
        lock.lock(); defer { lock.unlock() }
        request?.endAudio()
    }

    func report() {
        lock.lock(); defer { lock.unlock() }
        log("\(label): recognition summary appended=\(appended) results=\(partials) last=\"\(lastText)\" final=\"\(finalText)\" errors=\(errors.isEmpty ? "none" : errors.joined(separator: "; "))")
    }
}
#endif
