import AVFoundation
import Foundation

/// How voice-follow gets microphone audio while the camera capture session is in use (plan section 10.3).
enum CaptureAudioStrategy: String, Sendable {
    /// Plan section 10.3 A: add AVCaptureAudioDataOutput next to AVCaptureMovieFileOutput.
    case dualOutput
    #if DEBUG
    /// Plan section 10.3 fallback placeholder: only selectable in DEBUG until the device spike finishes.
    case assetWriterFallback
    #endif
}

/// A source of microphone buffers for recognition (plan section 5.1).
/// Audio callbacks arrive on the source's own queue and only forward buffers (section 5.4).
protocol PrompterAudioSource: AnyObject, Sendable {
    func start(handler: @escaping @Sendable (PrompterAudioBuffer) -> Void) throws
    func stop()
}

enum AudioSourceError: Error, Equatable {
    case cannotAddAudioOutput
    /// The section 10.3 fallback is selected in DEBUG but not implemented yet (only needed if the device spike fails).
    case fallbackNotImplemented
    case audioInputUnavailable
    case engineStartFailed(String)
}

/// Picks the audio source. In Release only dualOutput exists; in DEBUG changing captureStrategy
/// is the one-line swap to the section 10.3 fallback placeholder.
enum PrompterAudioSourceFactory {
    /// One-line swap point (DEBUG only until implemented): set to .assetWriterFallback if the device spike fails.
    static let captureStrategy: CaptureAudioStrategy = .dualOutput

    /// Camera mode on: audio from the camera's capture session.
    static func makeCaptureSource(session: AVCaptureSession,
                                  sessionQueue: DispatchQueue,
                                  strategy: CaptureAudioStrategy = captureStrategy) -> PrompterAudioSource {
        switch strategy {
        case .dualOutput:
            return CaptureSessionAudioSource(session: session, sessionQueue: sessionQueue)
        #if DEBUG
        case .assetWriterFallback:
            return AssetWriterAudioSource(session: session, sessionQueue: sessionQueue)
        #endif
        }
    }

    /// Camera mode off: AVAudioEngine input tap (section 10.3 B).
    static func makeEngineSource() -> PrompterAudioSource {
        EngineAudioSource()
    }
}

/// Adds an AVCaptureAudioDataOutput to an existing capture session (which keeps its movie output)
/// and forwards audio sample buffers. Does not start or stop the session itself.
final class CaptureSessionAudioSource: NSObject, PrompterAudioSource, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session: AVCaptureSession
    private let sessionQueue: DispatchQueue
    private let audioQueue = DispatchQueue(label: "prompter.voicefollow.captureaudio")
    private let output = AVCaptureAudioDataOutput()
    private let lock = NSLock()
    private var handler: (@Sendable (PrompterAudioBuffer) -> Void)?
    private var added = false

    init(session: AVCaptureSession, sessionQueue: DispatchQueue) {
        self.session = session
        self.sessionQueue = sessionQueue
    }

    func start(handler: @escaping @Sendable (PrompterAudioBuffer) -> Void) throws {
        lock.lock(); self.handler = handler; lock.unlock()
        var ok = true
        sessionQueue.sync {
            guard !added else { return }
            session.beginConfiguration()
            if session.canAddOutput(output) {
                session.addOutput(output)
                output.setSampleBufferDelegate(self, queue: audioQueue)
                added = true
            } else {
                ok = false
            }
            session.commitConfiguration()
        }
        if !ok { throw AudioSourceError.cannotAddAudioOutput }
    }

    func stop() {
        lock.lock(); handler = nil; lock.unlock()
        sessionQueue.sync {
            guard added else { return }
            session.beginConfiguration()
            output.setSampleBufferDelegate(nil, queue: nil)
            session.removeOutput(output)
            session.commitConfiguration()
            added = false
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        lock.lock(); let current = handler; lock.unlock()
        current?(.sample(sampleBuffer))
    }
}

#if DEBUG
/// Section 10.3 fallback placeholder (DEBUG only): AVAssetWriter fed by AVCaptureVideoDataOutput +
/// AVCaptureAudioDataOutput. Not implemented yet because the dual-output result is pending Michael's
/// device spike. If reached, VoiceFollowController catches the error and drops to manual scroll.
final class AssetWriterAudioSource: PrompterAudioSource, @unchecked Sendable {
    init(session: AVCaptureSession, sessionQueue: DispatchQueue) {}

    func start(handler: @escaping @Sendable (PrompterAudioBuffer) -> Void) throws {
        throw AudioSourceError.fallbackNotImplemented
    }

    func stop() {}
}
#endif

/// Camera mode off: tap on AVAudioEngine's input node (plan section 10.3 B).
final class EngineAudioSource: PrompterAudioSource, @unchecked Sendable {
    private let engine = AVAudioEngine()
    private var tapped = false

    func start(handler: @escaping @Sendable (PrompterAudioBuffer) -> Void) throws {
        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(.record, mode: .measurement)
            try audioSession.setActive(true)
        } catch {
            throw AudioSourceError.engineStartFailed(error.localizedDescription)
        }
        let input = engine.inputNode
        // Repeat-proof: installing a second tap on the same bus raises an exception.
        if tapped {
            input.removeTap(onBus: 0)
            tapped = false
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw AudioSourceError.audioInputUnavailable
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            handler(.pcm(buffer))
        }
        tapped = true
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            tapped = false
            throw AudioSourceError.engineStartFailed(error.localizedDescription)
        }
    }

    func stop() {
        if tapped {
            engine.inputNode.removeTap(onBus: 0)
            tapped = false
        }
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
