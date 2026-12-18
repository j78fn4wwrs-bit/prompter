import AVFoundation
import Foundation
import Speech

/// `SFSpeechRecognizer` with on-device recognition only (plan sections 6.1 and 6.5).
///
/// Restarts: proactive at `restartAfter` (50 s), early at a natural pause after 40 s, and reactive
/// when a task ends or errors while listening. At a seam the new request and task are created first,
/// the buffer target is swapped atomically, then the old request gets `endAudio()`. Each task has its
/// own `taskID`; partial results are cumulative within a task.
///
/// Threading (section 5.4): all task state lives on `queue`. `append` may be called from any audio
/// thread; it only forwards buffers to the current request. Events are yielded to an AsyncStream;
/// the owner hops to the main actor.
final class OnDeviceSpeechRecognizer: SpeechRecognizing, @unchecked Sendable {
    let events: AsyncStream<RecognitionEvent>
    private let continuation: AsyncStream<RecognitionEvent>.Continuation
    private let queue = DispatchQueue(label: "prompter.voicefollow.recognizer")
    private let lock = NSLock()
    private let tuning: VoiceFollowTuning

    /// Called (on the recognizer queue) when recognition must stop for good.
    var onFailure: (@Sendable (VoiceFollowRecognitionFailure) -> Void)?

    // Guarded by `lock`: the request that receives new buffers.
    private var bufferTarget: SFSpeechAudioBufferRecognitionRequest?

    // Guarded by `queue`.
    private var locale: Locale?
    private var listening = false
    private var nextTaskID = 0
    private var current: TaskSlot?
    private var retiring: [TaskSlot] = []
    /// Retired tasks kept alive for their final result. Bounded so a task that never reports an end
    /// can't accumulate across restarts (M7 hardening).
    static let maxRetiringTasks = 2
    private var consecutiveFailures = 0
    private var timer: DispatchSourceTimer?
    private let clock: @Sendable () -> TimeInterval

    private final class TaskSlot: @unchecked Sendable {
        let id: Int
        let request: SFSpeechAudioBufferRecognitionRequest
        var task: SFSpeechRecognitionTask?
        let startedAt: TimeInterval
        var lastWordAt: TimeInterval
        var wordCount = 0
        var ended = false

        init(id: Int, request: SFSpeechAudioBufferRecognitionRequest, startedAt: TimeInterval) {
            self.id = id
            self.request = request
            self.startedAt = startedAt
            self.lastWordAt = startedAt
        }
    }

    init(tuning: VoiceFollowTuning = .default,
         clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.tuning = tuning
        self.clock = clock
        var c: AsyncStream<RecognitionEvent>.Continuation!
        events = AsyncStream(bufferingPolicy: .bufferingNewest(64)) { c = $0 }
        continuation = c
    }

    deinit {
        continuation.finish()
    }

    // MARK: SpeechRecognizing

    func start(locale: Locale) throws {
        // Refuse before creating anything if on-device recognition isn't possible.
        guard let recognizer = SFSpeechRecognizer(locale: locale) else {
            throw RecognitionStartError.unavailable(.recognizerMissing)
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw RecognitionStartError.unavailable(.onDeviceRecognitionUnsupported)
        }
        queue.sync {
            // Repeat-proof: a second start tears down any earlier session first.
            if self.listening || self.current != nil || !self.retiring.isEmpty {
                self.tearDownTasks()
            }
            self.locale = locale
            self.listening = true
            self.consecutiveFailures = 0
            self.startTask(restarting: false)
            self.startTimer()
        }
    }

    func stop() {
        queue.sync {
            listening = false
            tearDownTasks()
        }
    }

    /// Ends and cancels the current and retired tasks and stops the restart timer (on queue).
    private func tearDownTasks() {
        timer?.cancel()
        timer = nil
        lock.lock(); bufferTarget = nil; lock.unlock()
        if let current {
            current.request.endAudio()
            current.task?.cancel()
        }
        for slot in retiring {
            slot.request.endAudio()
            slot.task?.cancel()
        }
        current = nil
        retiring.removeAll()
    }

    /// Test hook: number of retired tasks still held.
    var retiringTaskCount: Int {
        queue.sync { retiring.count }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let target = bufferTarget
        lock.unlock()
        target?.append(buffer)
    }

    func append(sampleBuffer: CMSampleBuffer) {
        lock.lock()
        let target = bufferTarget
        lock.unlock()
        target?.appendAudioSampleBuffer(sampleBuffer)
    }

    // MARK: Tasks (on queue)

    private func startTask(restarting: Bool) {
        guard listening, let locale else { return }
        guard let recognizer = SFSpeechRecognizer(locale: locale),
              let request = OnDeviceRecognition.makeRequest(for: recognizer) else {
            // Never start a request that could use the network.
            fail(.unavailable(.onDeviceRecognitionUnsupported))
            return
        }
        request.addsPunctuation = false
        let slot = TaskSlot(id: nextTaskID, request: request, startedAt: clock())
        nextTaskID += 1

        // 1) Create the new request and task first.
        slot.task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            let words = result.map { r in
                r.bestTranscription.segments.map {
                    RecognizedWord(text: $0.substring, confidence: $0.confidence,
                                   start: $0.timestamp, duration: $0.duration)
                }
            }
            let isFinal = result?.isFinal ?? false
            let errorText = error?.localizedDescription
            self.queue.async {
                self.handle(slot: slot, words: words, isFinal: isFinal, error: errorText)
            }
        }

        // 2) Swap the buffer target atomically.
        let old = current
        current = slot
        lock.lock(); bufferTarget = request; lock.unlock()

        // 3) End the old request; its final result may still arrive and is forwarded with its own taskID.
        if let old {
            old.request.endAudio()
            retiring.append(old)
        }
        while retiring.count > Self.maxRetiringTasks {
            let stale = retiring.removeFirst()
            stale.task?.cancel()
        }
        _ = restarting
    }

    private func handle(slot: TaskSlot, words: [RecognizedWord]?, isFinal: Bool, error: String?) {
        guard listening else { return }
        if let words, !words.isEmpty || isFinal {
            if words.count > slot.wordCount {
                slot.wordCount = words.count
                slot.lastWordAt = clock()
            }
            consecutiveFailures = 0
            continuation.yield(RecognitionEvent(words: words, isFinal: isFinal, taskID: slot.id))
        }
        let ended = isFinal || error != nil
        guard ended, !slot.ended else { return }
        slot.ended = true
        retiring.removeAll { $0 === slot }

        // A retired task ending is expected after a seam.
        guard slot === current else { return }
        current = nil
        lock.lock(); bufferTarget = nil; lock.unlock()

        if let error, words == nil {
            consecutiveFailures += 1
            if consecutiveFailures >= tuning.maxRestartFailures {
                fail(.restartFailuresExceeded)
                return
            }
            _ = error
        }
        // Reactive restart: the task ended (one-minute limit, final result) while still listening.
        startTask(restarting: true)
    }

    private func startTimer() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.25, repeating: 0.25)
        t.setEventHandler { [weak self] in self?.checkRestart() }
        t.resume()
        timer = t
    }

    private func checkRestart() {
        guard listening, let current else { return }
        let now = clock()
        if RestartPolicy.shouldRestart(taskAge: now - current.startedAt,
                                       silence: now - current.lastWordAt,
                                       tuning: tuning) {
            startTask(restarting: true)
        }
    }

    private func fail(_ failure: VoiceFollowRecognitionFailure) {
        listening = false
        tearDownTasks()
        onFailure?(failure)
        NotificationCenter.default.post(name: VoiceFollowRecognitionFailure.notification, object: self,
                                        userInfo: [VoiceFollowRecognitionFailure.notificationKey: failure])
    }

    /// Current task id, for DEBUG logging and tests.
    var currentTaskID: Int? {
        queue.sync { current?.id }
    }
}

enum RecognitionStartError: Error, Equatable {
    case unavailable(VoiceFollowUnavailableReason)
}

/// Pure restart timing rules (plan section 6.5).
enum RestartPolicy {
    static func shouldRestart(taskAge: TimeInterval, silence: TimeInterval, tuning: VoiceFollowTuning) -> Bool {
        if taskAge >= tuning.restartAfter { return true }
        if taskAge >= tuning.earlyRestartAfter && silence >= tuning.pauseGap { return true }
        return false
    }
}

extension VoiceFollowRecognitionFailure {
    static let notification = Notification.Name("prompter.voicefollow.recognitionFailure")
    static let notificationKey = "failure"
}
