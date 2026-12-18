import Foundation
import Observation
import VelaAssistant
#if os(iOS) && canImport(AVFAudio) && canImport(Speech)
import AVFAudio
import Speech
#endif

/// Observable lifecycle state for live Help composer voice dictation.
public enum VoiceDictationState: Equatable, Sendable {
    case idle
    case requestingPermissions
    case listening(onDevice: Bool)
    case failed
}

#if os(iOS) && canImport(AVFAudio) && canImport(Speech)
private enum SpeechCaptureStartResult: Sendable {
    case started(onDevice: Bool)
    case failed(LocalizedStringResource)
}

/// Thread-safe box feeding audio buffers from the CoreAudio tap callback into `SFSpeechAudioBufferRecognitionRequest`.
private final class SpeechRequestBox: @unchecked Sendable {
    let request: SFSpeechAudioBufferRecognitionRequest
    init(_ request: SFSpeechAudioBufferRecognitionRequest) { self.request = request }
}

/// Non-`@MainActor` audio and speech capture session owned exclusively by `@MainActor VoiceDictationController`.
/// Keeping audio setup outside `@MainActor` guarantees Swift 6 never infers `@MainActor` on realtime audio
/// tap callbacks or Speech callbacks and avoids passing non-`Sendable` audio objects across isolation boundaries.
private final class SpeechCaptureSession: @unchecked Sendable {
    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?

    func start(
        locale: Locale,
        onUpdate: @escaping @Sendable @MainActor (String?, Bool, String?) -> Void
    ) -> SpeechCaptureStartResult {
        stop(cancelTask: true)

        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer() else {
            return .failed(LocalizedStringResource(
                "Speech recognition is not supported for this language on this device.",
                comment: "Error banner when SFSpeechRecognizer cannot be initialized for the current locale."
            ))
        }
        guard recognizer.isAvailable else {
            return .failed(LocalizedStringResource(
                "Speech recognition is currently unavailable. Try again shortly or type your question instead.",
                comment: "Error banner when SFSpeechRecognizer reports unavailable."
            ))
        }

        let prefersOnDevice = recognizer.supportsOnDeviceRecognition
        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            return .failed(LocalizedStringResource(
                "Unable to activate the microphone for voice dictation.",
                comment: "Error banner when AVAudioSession activation fails."
            ))
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            deactivateAudioSession()
            return .failed(LocalizedStringResource(
                "Microphone input is unavailable right now.",
                comment: "Error banner when AVAudioEngine input node reports an invalid audio format."
            ))
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = prefersOnDevice
        let requestBox = SpeechRequestBox(request)

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
            requestBox.request.append(buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            deactivateAudioSession()
            return .failed(LocalizedStringResource(
                "Unable to start audio capture for voice dictation.",
                comment: "Error banner when AVAudioEngine fails to start."
            ))
        }

        self.audioEngine = engine
        self.recognitionRequest = request
        self.recognitionTask = recognizer.recognitionTask(with: request) { result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let errorText = error?.localizedDescription
            Task { @MainActor in onUpdate(text, isFinal, errorText) }
        }
        return .started(onDevice: prefersOnDevice)
    }

    func stop(cancelTask: Bool) {
        if let engine = audioEngine {
            if engine.isRunning { engine.stop() }
            engine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        if cancelTask { recognitionTask?.cancel() } else { recognitionTask?.finish() }
        recognitionRequest = nil
        recognitionTask = nil
        audioEngine = nil
        deactivateAudioSession()
    }

    private func deactivateAudioSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
#endif

/// Native iOS 27 Speech + AVFAudio voice dictation controller for the Help composer.
/// Prefers private on-device recognition when supported, requests speech and microphone
/// permissions honestly, streams editable partial transcripts, and tears down audio cleanly.
@MainActor
@Observable
public final class VoiceDictationController {
    public private(set) var state: VoiceDictationState = .idle
    public private(set) var transcript: String = ""
    public private(set) var errorMessage: LocalizedStringResource?
    public private(set) var statusNote: LocalizedStringResource?

    public var isListening: Bool {
        if case .listening = state { return true }
        return false
    }

    public var isRequestingPermissions: Bool { state == .requestingPermissions }

    public var isOnDeviceActive: Bool {
        if case .listening(let onDevice) = state { return onDevice }
        return false
    }

    private var activeSessionID: UUID?
    private var baseDraftPrefix: String = ""
    private var onTextChange: (@MainActor (String) -> Void)?

    #if os(iOS) && canImport(AVFAudio) && canImport(Speech)
    private let captureSession = SpeechCaptureSession()
    #endif

    public init() {}

    public func toggleListening(
        locale: Locale,
        existingDraft: String,
        onTextChange: @escaping @MainActor (String) -> Void
    ) {
        if isListening || isRequestingPermissions {
            stop()
        } else {
            start(locale: locale, existingDraft: existingDraft, onTextChange: onTextChange)
        }
    }

    public func start(
        locale: Locale,
        existingDraft: String = "",
        onTextChange: (@MainActor (String) -> Void)? = nil
    ) {
        stopCapture(cancelTask: true)
        errorMessage = nil
        statusNote = nil
        transcript = ""
        baseDraftPrefix = existingDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        self.onTextChange = onTextChange

        #if os(iOS) && canImport(AVFAudio) && canImport(Speech)
        let sessionID = UUID()
        activeSessionID = sessionID
        state = .requestingPermissions
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.authorizeAndBeginListening(locale: locale, sessionID: sessionID)
        }
        #else
        state = .failed
        errorMessage = LocalizedStringResource(
            "Voice dictation is unavailable on this platform.",
            comment: "Error message shown when Speech/AVFAudio dictation is not available on the current platform."
        )
        #endif
    }

    /// Stops listening while keeping recognized text in the composer for editing before sending.
    public func stop() {
        activeSessionID = nil
        stopCapture(cancelTask: false)
        onTextChange = nil
        statusNote = nil
        if state != .failed { state = .idle }
    }

    /// Immediately cancels dictation and releases all audio hardware and recognition tasks.
    public func cancel() {
        activeSessionID = nil
        stopCapture(cancelTask: true)
        onTextChange = nil
        statusNote = nil
        state = .idle
    }

    public func clearError() {
        errorMessage = nil
        if state == .failed { state = .idle }
    }

    #if os(iOS) && canImport(AVFAudio) && canImport(Speech)
    private func authorizeAndBeginListening(locale: Locale, sessionID: UUID) async {
        let speechStatus = await Self.resolveSpeechAuthorization()
        guard activeSessionID == sessionID else { return }

        switch speechStatus {
        case .authorized:
            break
        case .denied:
            fail(with: LocalizedStringResource(
                "Speech recognition permission was denied. Enable Speech Recognition for Vela in Settings to use voice dictation.",
                comment: "Error banner when user denies speech recognition permission for Help voice dictation."
            ))
            return
        case .restricted:
            fail(with: LocalizedStringResource(
                "Speech recognition is restricted on this device.",
                comment: "Error banner when Speech Recognition is restricted by device policy."
            ))
            return
        case .notDetermined:
            fail(with: LocalizedStringResource(
                "Speech recognition permission was not granted.",
                comment: "Error banner when speech authorization remains undetermined."
            ))
            return
        @unknown default:
            fail(with: LocalizedStringResource(
                "Speech recognition is unavailable on this device.",
                comment: "Fallback error banner for unknown speech authorization status."
            ))
            return
        }

        let micGranted = await Self.resolveMicrophoneAuthorization()
        guard activeSessionID == sessionID else { return }
        guard micGranted else {
            fail(with: LocalizedStringResource(
                "Microphone permission was denied. Enable Microphone access for Vela in Settings to use voice dictation.",
                comment: "Error banner when user denies microphone access for Help voice dictation."
            ))
            return
        }

        let startResult = captureSession.start(locale: locale) { [weak self] text, isFinal, errorText in
            guard let self, self.activeSessionID == sessionID else { return }
            if let text, !text.isEmpty {
                self.transcript = text
                let combined = self.baseDraftPrefix.isEmpty ? text : "\(self.baseDraftPrefix) \(text)"
                self.onTextChange?(combined)
            }
            if let errorText {
                let safeReason = RedactionGuard.redactString(errorText)
                self.fail(with: LocalizedStringResource(
                    "Voice dictation stopped: \(safeReason)",
                    comment: "Error banner when speech recognition stops due to an error. Value is the redacted system error reason."
                ))
            } else if isFinal {
                self.stop()
            }
        }

        switch startResult {
        case .started(let prefersOnDevice):
            state = .listening(onDevice: prefersOnDevice)
            statusNote = prefersOnDevice
                ? LocalizedStringResource(
                    "Listening on device…",
                    comment: "Status indicator while private on-device speech recognition is active."
                )
                : LocalizedStringResource(
                    "Listening (on-device recognition unavailable for this language)…",
                    comment: "Honest status indicator when on-device speech recognition is unsupported for the active locale."
                )
        case .failed(let message):
            fail(with: message)
        }
    }

    private func fail(with message: LocalizedStringResource) {
        activeSessionID = nil
        stopCapture(cancelTask: true)
        onTextChange = nil
        statusNote = nil
        errorMessage = message
        state = .failed
    }

    private nonisolated static func resolveSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current != .notDetermined { return current }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    private nonisolated static func resolveMicrophoneAuthorization() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        case .undetermined: return await AVAudioApplication.requestRecordPermission()
        @unknown default: return false
        }
    }
    #endif

    private func stopCapture(cancelTask: Bool) {
        #if os(iOS) && canImport(AVFAudio) && canImport(Speech)
        captureSession.stop(cancelTask: cancelTask)
        #endif
    }
}
