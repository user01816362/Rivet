@preconcurrency import AVFAudio
import Foundation
import Observation
@preconcurrency import Speech

/// Drives live editable voice dictation via `Speech` + `AVFAudio` with dynamic Mach-O/ARM64
/// and project vocabulary biasing, strict on-device enforcement under `networkOptOut`,
/// and zero auto-send behavior.
@MainActor
@Observable
final class VoiceDictationController {
    var transcript: String = ""
    var isRecording: Bool = false
    var statusMessage: String?
    var isOnDeviceEnforced: Bool = false

    @ObservationIgnored private var audioEngine: AVAudioEngine?
    @ObservationIgnored private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?
    @ObservationIgnored private var sessionToken: UInt64 = 0
    @ObservationIgnored private var basePrefixBeforeRecording: String = ""

    static let baseTechnicalVocabulary: [String] = [
        "arm64",
        "arm64e",
        "vmaddr",
        "LC_DYLD_CHAINED_FIXUPS",
        "LC_SEGMENT_64",
        "LC_ENCRYPTION_INFO_64",
        "LC_FUNCTION_STARTS",
        "LC_CODE_SIGNATURE",
        "dSYM",
        "cryptid",
        "ADRP",
        "Mach-O",
        "Info.plist",
        "PrivacyInfo.xcprivacy",
        "FTS5",
        "APFS",
        "entitlements",
        "dyld",
        "Rivet",
        "Atlas"
    ]

    init() {}

    /// Builds a deduplicated, bounded (`<= 100` entries) `contextualStrings` array combining
    /// Rivet's Mach-O/ARM64 vocabulary with active project, binary, and top symbol names.
    static func buildContextualVocabulary(
        projectName: String?,
        binaryNames: [String],
        topSymbols: [String]
    ) -> [String] {
        var seen: Set<String> = []
        var ordered: [String] = []
        ordered.reserveCapacity(100)

        func appendIfNew(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, trimmed.count <= 64, ordered.count < 100 else { return }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                ordered.append(trimmed)
            }
        }

        for term in baseTechnicalVocabulary {
            appendIfNew(term)
        }
        if let projectName {
            appendIfNew(projectName)
        }
        for name in binaryNames.prefix(24) {
            appendIfNew((name as NSString).lastPathComponent)
        }
        for symbol in topSymbols.prefix(56) {
            appendIfNew(symbol)
        }
        return ordered
    }

    /// Requests Speech + Microphone authorization cleanly and starts live partial transcription.
    /// Streams editable text into `transcript` and NEVER auto-sends.
    func startRecording(
        networkOptOut: Bool,
        projectName: String?,
        binaryNames: [String],
        topSymbols: [String]
    ) async {
        guard !isRecording else { return }

        sessionToken &+= 1
        let activeToken = sessionToken
        statusMessage = nil

        let speechStatus = await Self.requestSpeechAuthorization()
        guard activeToken == sessionToken else { return }
        guard speechStatus == .authorized else {
            statusMessage = Self.speechAuthorizationMessage(for: speechStatus)
            isRecording = false
            return
        }

        let micGranted = await AVAudioApplication.requestRecordPermission()
        guard activeToken == sessionToken else { return }
        guard micGranted else {
            statusMessage = "Microphone permission is denied. Enable microphone access in Settings or type your draft below."
            isRecording = false
            return
        }

        guard let recognizer = SFSpeechRecognizer(locale: Locale.current) else {
            statusMessage = "Speech recognizer is unavailable for the current locale. Type or edit your draft below."
            isRecording = false
            return
        }
        guard recognizer.isAvailable else {
            statusMessage = "Speech recognition service is temporarily unavailable. Type or edit your draft below."
            isRecording = false
            return
        }

        let supportsOnDevice = recognizer.supportsOnDeviceRecognition
        if networkOptOut && !supportsOnDevice {
            isOnDeviceEnforced = true
            statusMessage = "Project Network Opt-Out is enabled and on-device speech recognition is unavailable for this locale. Type your draft manually."
            isRecording = false
            return
        }

        let useOnDevice = networkOptOut || supportsOnDevice
        isOnDeviceEnforced = useOnDevice

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = useOnDevice
        request.contextualStrings = Self.buildContextualVocabulary(
            projectName: projectName,
            binaryNames: binaryNames,
            topSymbols: topSymbols
        )

        let engine = AVAudioEngine()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try session.setActive(true, options: [.notifyOthersOnDeactivation])

            let inputNode = engine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                try? session.setActive(false, options: [.notifyOthersOnDeactivation])
                statusMessage = "No active microphone audio format is available on this device. Edit your draft manually."
                isRecording = false
                return
            }

            Self.installAudioTap(on: inputNode, format: format, request: request)
            engine.prepare()
            try engine.start()
        } catch {
            Self.teardownAudio(engine: engine, request: request, task: nil)
            statusMessage = "Unable to start microphone capture: \(error.localizedDescription)"
            isRecording = false
            return
        }

        basePrefixBeforeRecording = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        audioEngine = engine
        recognitionRequest = request
        isRecording = true
        statusMessage = useOnDevice
            ? "Listening on-device — transcript stays editable and never auto-sends."
            : "Listening — transcript stays editable and never auto-sends."

        recognitionTask = Self.startRecognitionTask(
            recognizer: recognizer,
            request: request
        ) { [weak self] partialText, isFinal, errorMessage in
            Task { @MainActor [weak self] in
                guard let self, self.sessionToken == activeToken else { return }
                if let partialText {
                    if self.basePrefixBeforeRecording.isEmpty {
                        self.transcript = partialText
                    } else if partialText.isEmpty {
                        self.transcript = self.basePrefixBeforeRecording
                    } else {
                        self.transcript = "\(self.basePrefixBeforeRecording) \(partialText)"
                    }
                }
                if isFinal {
                    self.stopRecording(preserveStatus: false)
                    self.statusMessage = "Dictation paused — review or edit before inserting into composer."
                } else if let errorMessage, self.isRecording {
                    self.stopRecording(preserveStatus: false)
                    self.statusMessage = "Dictation stopped: \(errorMessage)"
                }
            }
        }
    }

    /// Stops live audio capture and speech recognition cleanly without discarding the edited `transcript`.
    func stopRecording(preserveStatus: Bool = true) {
        sessionToken &+= 1
        let engine = audioEngine
        let request = recognitionRequest
        let task = recognitionTask
        audioEngine = nil
        recognitionRequest = nil
        recognitionTask = nil

        Self.teardownAudio(engine: engine, request: request, task: task)
        isRecording = false
        if !preserveStatus {
            statusMessage = nil
        } else if !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            statusMessage = "Recording stopped — edit transcript and tap Insert when ready."
        }
    }

    /// Stops recording and clears `transcript` and `statusMessage`.
    func reset() {
        stopRecording(preserveStatus: false)
        transcript = ""
        basePrefixBeforeRecording = ""
        statusMessage = nil
        isOnDeviceEnforced = false
    }

    // MARK: - Nonisolated Speech & CoreAudio Helpers

    private nonisolated static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    private struct UncheckedSpeechRequestBox: @unchecked Sendable {
        let request: SFSpeechAudioBufferRecognitionRequest
    }

    private nonisolated static func installAudioTap(
        on inputNode: AVAudioInputNode,
        format: AVAudioFormat,
        request: SFSpeechAudioBufferRecognitionRequest
    ) {
        let requestBox = UncheckedSpeechRequestBox(request: request)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
            requestBox.request.append(buffer)
        }
    }

    private nonisolated static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onEvent: @escaping @Sendable (String?, Bool, String?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let errorMessage = error?.localizedDescription
            onEvent(text, isFinal, errorMessage)
        }
    }

    private nonisolated static func teardownAudio(
        engine: AVAudioEngine?,
        request: SFSpeechAudioBufferRecognitionRequest?,
        task: SFSpeechRecognitionTask?
    ) {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            if engine.isRunning {
                engine.stop()
            }
        }
        request?.endAudio()
        task?.cancel()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    private static func speechAuthorizationMessage(
        for status: SFSpeechRecognizerAuthorizationStatus
    ) -> String {
        switch status {
        case .denied:
            return "Speech Recognition permission was denied. Enable it in Settings or type your draft below."
        case .restricted:
            return "Speech Recognition is restricted on this device. Type or edit your draft below."
        case .notDetermined:
            return "Speech Recognition permission has not been granted yet."
        case .authorized:
            return ""
        @unknown default:
            return "Speech Recognition is unavailable."
        }
    }
}
