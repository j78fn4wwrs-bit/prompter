import AVFoundation
import Foundation
import Speech

// MARK: - Permission states

/// Speech recognition authorization, mirroring SFSpeechRecognizerAuthorizationStatus.
enum SpeechPermission: String, Equatable, Sendable {
    case notDetermined, denied, restricted, authorized

    init(_ status: SFSpeechRecognizerAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .denied: self = .denied
        case .restricted: self = .restricted
        case .authorized: self = .authorized
        @unknown default: self = .denied
        }
    }
}

/// Microphone permission, mirroring AVAudioApplication.recordPermission.
enum MicrophonePermission: String, Equatable, Sendable {
    case undetermined, denied, granted

    init(_ permission: AVAudioApplication.recordPermission) {
        switch permission {
        case .undetermined: self = .undetermined
        case .denied: self = .denied
        case .granted: self = .granted
        @unknown default: self = .denied
        }
    }
}

// MARK: - Availability result

/// Why voice-follow can't run. Every case means: don't start recognition, keep constant scroll.
enum VoiceFollowUnavailableReason: Equatable, Sendable {
    /// Speech recognition isn't supported on this device at all.
    case deviceNotSupported
    /// The user or a restriction turned Speech Recognition off.
    case speechPermissionDenied
    /// The user or a restriction turned the microphone off.
    case microphonePermissionDenied
    /// No SFSpeechRecognizer exists for the resolved locale.
    case recognizerMissing
    /// The recognizer exists but is temporarily unavailable.
    case recognizerUnavailable
    /// Recognition for this locale would need a network. Voice-follow never uses the network.
    case onDeviceRecognitionUnsupported
}

/// Simple availability result for later UI and gating (plan sections 5.1 and 6.6).
enum VoiceFollowAvailability: Equatable, Sendable {
    /// On-device recognition can run for this locale (permissions are granted).
    case available(localeIdentifier: String)
    /// Voice-follow can run once the user answers the permission prompts (asked on first enable, section 10.2).
    case needsPermission(speech: Bool, microphone: Bool)
    /// Voice-follow must not start.
    case unavailable(VoiceFollowUnavailableReason)

    var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }
}

/// Everything the checks learned, for DEBUG logging and the spike screen.
struct SpeechAvailabilityReport: Equatable, Sendable {
    var speechPermission: SpeechPermission
    var microphonePermission: MicrophonePermission
    /// Locale the user or script asked for (setting, script language, or device language).
    var requestedLocaleIdentifier: String
    /// Supported locale chosen by SpeechLocaleResolver, if any.
    var resolvedLocaleIdentifier: String?
    var recognizerExists: Bool
    var recognizerIsAvailable: Bool
    var supportsOnDeviceRecognition: Bool
    var availability: VoiceFollowAvailability

    var debugSummary: String {
        [
            "requested=\(requestedLocaleIdentifier)",
            "resolved=\(resolvedLocaleIdentifier ?? "none")",
            "speech=\(speechPermission.rawValue)",
            "mic=\(microphonePermission.rawValue)",
            "recognizer=\(recognizerExists)",
            "isAvailable=\(recognizerIsAvailable)",
            "onDevice=\(supportsOnDeviceRecognition)",
            "result=\(availability)",
        ].joined(separator: " ")
    }
}

// MARK: - Locale resolution (plan section 6.4)

enum SpeechLocaleResolver {
    /// Maps a candidate locale onto the supported list.
    /// Matching: exact identifier, else same language and script, else same language.
    /// Chinese exception (sections 6.4 and 14 #4): never cross between Traditional and Simplified.
    /// If a Traditional (zh-Hant / zh-TW) candidate has no Traditional supported locale, return nil.
    static func resolve(candidate: Locale, supported: [Locale]) -> Locale? {
        let supported = supported.sorted { bcp47($0) < bcp47($1) }
        let wanted = bcp47(candidate).lowercased()
        if let exact = supported.first(where: { bcp47($0).lowercased() == wanted }) {
            return exact
        }
        guard let language = candidate.language.languageCode?.identifier else { return nil }
        let sameLanguage = supported.filter { $0.language.languageCode?.identifier == language }
        guard !sameLanguage.isEmpty else { return nil }

        if language == "zh" {
            let wantedScript = chineseScript(candidate)
            let sameScript = sameLanguage.filter { chineseScript($0) == wantedScript }
            if let region = candidate.region?.identifier,
               let regional = sameScript.first(where: { $0.region?.identifier == region }) {
                return regional
            }
            return sameScript.first
        }

        if let script = candidate.language.script?.identifier {
            let sameScript = sameLanguage.filter { $0.language.script?.identifier == script }
            if !sameScript.isEmpty {
                return preferredDefault(language: language, in: sameScript)
            }
        }
        return preferredDefault(language: language, in: sameLanguage)
    }

    static func bcp47(_ locale: Locale) -> String {
        locale.identifier(.bcp47)
    }

    /// "Hant" or "Hans" for a Chinese locale, inferred from script or region.
    static func chineseScript(_ locale: Locale) -> String {
        if let script = locale.language.script?.identifier { return script }
        switch locale.region?.identifier {
        case "TW", "HK", "MO": return "Hant"
        default: return "Hans"
        }
    }

    /// Market-aware default when no exact regional match exists (plan section 6.4):
    /// - English defaults to en-US.
    /// - Spanish (including es-419 Latin America) prefers es-MX, then es-US, then es-CO/es-CL.
    /// - Portuguese prefers pt-BR.
    private static func preferredDefault(language: String, in locales: [Locale]) -> Locale? {
        let preferredByLanguage: [String: [String]] = [
            "en": ["en-us"],
            "es": ["es-mx", "es-us", "es-co", "es-cl"],
            "pt": ["pt-br"],
            "ar": ["ar-sa", "ar-ae"],
        ]
        if let prefs = preferredByLanguage[language] {
            for target in prefs {
                if let match = locales.first(where: { bcp47($0).lowercased() == target }) {
                    return match
                }
            }
        }
        return locales.first
    }

    /// Candidate locale per section 6.4 step 1 and section 14 #5 (default: device language).
    static func candidate(setting: String?, scriptLanguage: String? = nil,
                          preferredLanguages: [String] = Locale.preferredLanguages) -> Locale {
        if let setting, !setting.isEmpty { return Locale(identifier: setting) }
        if let scriptLanguage, !scriptLanguage.isEmpty { return Locale(identifier: scriptLanguage) }
        return Locale(identifier: preferredLanguages.first ?? "en-US")
    }
}

// MARK: - Runtime checks

enum SpeechAvailability {
    /// Reads current permissions without prompting.
    static func currentSpeechPermission() -> SpeechPermission {
        SpeechPermission(SFSpeechRecognizer.authorizationStatus())
    }

    static func currentMicrophonePermission() -> MicrophonePermission {
        MicrophonePermission(AVAudioApplication.shared.recordPermission)
    }

    /// Runs the runtime checks for one candidate locale. Never prompts and never starts recognition.
    static func check(candidate: Locale,
                      speechPermission: SpeechPermission = currentSpeechPermission(),
                      microphonePermission: MicrophonePermission = currentMicrophonePermission(),
                      supportedLocales: [Locale] = Array(SFSpeechRecognizer.supportedLocales())) -> SpeechAvailabilityReport {
        let resolved = SpeechLocaleResolver.resolve(candidate: candidate, supported: supportedLocales)
        let recognizer = resolved.flatMap { SFSpeechRecognizer(locale: $0) }
        return evaluate(requested: candidate,
                        resolved: resolved,
                        recognizerExists: recognizer != nil,
                        recognizerIsAvailable: recognizer?.isAvailable ?? false,
                        supportsOnDeviceRecognition: recognizer?.supportsOnDeviceRecognition ?? false,
                        speechPermission: speechPermission,
                        microphonePermission: microphonePermission)
    }

    /// Pure decision logic, separated so unit tests can cover every branch.
    static func evaluate(requested: Locale,
                         resolved: Locale?,
                         recognizerExists: Bool,
                         recognizerIsAvailable: Bool,
                         supportsOnDeviceRecognition: Bool,
                         speechPermission: SpeechPermission,
                         microphonePermission: MicrophonePermission) -> SpeechAvailabilityReport {
        let availability: VoiceFollowAvailability
        if speechPermission == .restricted {
            availability = .unavailable(.deviceNotSupported)
        } else if speechPermission == .denied {
            availability = .unavailable(.speechPermissionDenied)
        } else if microphonePermission == .denied {
            availability = .unavailable(.microphonePermissionDenied)
        } else if resolved == nil || !recognizerExists {
            availability = .unavailable(.recognizerMissing)
        } else if !supportsOnDeviceRecognition {
            // Checked before isAvailable: a locale that needs the network is never used.
            availability = .unavailable(.onDeviceRecognitionUnsupported)
        } else if !recognizerIsAvailable {
            availability = .unavailable(.recognizerUnavailable)
        } else if speechPermission == .notDetermined || microphonePermission == .undetermined {
            availability = .needsPermission(speech: speechPermission == .notDetermined,
                                            microphone: microphonePermission == .undetermined)
        } else {
            availability = .available(localeIdentifier: SpeechLocaleResolver.bcp47(resolved!))
        }
        return SpeechAvailabilityReport(speechPermission: speechPermission,
                                        microphonePermission: microphonePermission,
                                        requestedLocaleIdentifier: SpeechLocaleResolver.bcp47(requested),
                                        resolvedLocaleIdentifier: resolved.map(SpeechLocaleResolver.bcp47),
                                        recognizerExists: recognizerExists,
                                        recognizerIsAvailable: recognizerIsAvailable,
                                        supportsOnDeviceRecognition: supportsOnDeviceRecognition,
                                        availability: availability)
    }

    /// Locales for the future "Script language" picker: only those that can run on-device (section 6.4).
    static func onDeviceSupportedLocales() -> [Locale] {
        SFSpeechRecognizer.supportedLocales()
            .filter { SFSpeechRecognizer(locale: $0)?.supportsOnDeviceRecognition == true }
            .sorted { SpeechLocaleResolver.bcp47($0) < SpeechLocaleResolver.bcp47($1) }
    }
}

// MARK: - On-device-only request

enum OnDeviceRecognition {
    /// Builds a buffer request that can only run on the device, or nil if the recognizer
    /// can't do on-device recognition. There is no path that returns a network request.
    static func makeRequest(for recognizer: SFSpeechRecognizer) -> SFSpeechAudioBufferRecognitionRequest? {
        guard recognizer.supportsOnDeviceRecognition else { return nil }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        return request
    }

    /// Builds a file-based recognition request that can only run on the device, or nil if the
    /// recognizer can't do on-device recognition. There is no path that returns a network request.
    static func makeURLRequest(for recognizer: SFSpeechRecognizer, url: URL) -> SFSpeechURLRecognitionRequest? {
        guard recognizer.supportsOnDeviceRecognition else { return nil }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        request.addsPunctuation = true
        return request
    }
}
