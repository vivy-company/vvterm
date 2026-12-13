import Foundation
import Combine
import os.log

private extension TranscriptionProvider {
    var displayName: String {
        switch self {
        case .system:
            return String(localized: "System (Apple Speech)")
        case .mlxWhisper:
            return String(localized: "MLX Whisper")
        case .mlxParakeet:
            return String(localized: "MLX Parakeet")
        }
    }
}

@MainActor
class AudioService: NSObject, ObservableObject {
    typealias StartupOperation = @MainActor (
        UUID,
        @escaping @MainActor () -> AudioCaptureLifecycleState
    ) async throws -> Void

    enum RecordingState {
        case idle
        case starting(operationID: UUID, provider: TranscriptionProvider)
        case recording(operationID: UUID, provider: TranscriptionProvider)
        case processing(operationID: UUID, provider: TranscriptionProvider)

        var operationID: UUID? {
            switch self {
            case .idle:
                return nil
            case .starting(let operationID, _),
                 .recording(let operationID, _),
                 .processing(let operationID, _):
                return operationID
            }
        }

        var provider: TranscriptionProvider? {
            switch self {
            case .idle:
                return nil
            case .starting(_, let provider),
                 .recording(_, let provider),
                 .processing(_, let provider):
                return provider
            }
        }

        var isRecording: Bool {
            if case .recording = self { return true }
            return false
        }
    }

    let logger = Logger.audio
    @Published var recordingState: RecordingState = .idle
    @Published var transcribedText = ""
    @Published var partialTranscription = ""
    @Published var audioLevel: Float = 0.0
    @Published var recordingDuration: TimeInterval = 0
    @Published var permissionStatus: AudioPermissionManager.PermissionStatus = .notDetermined

    private let permissionManager: AudioPermissionManager
    let speechRecognitionService: SpeechRecognitionService
    let audioCaptureService: AudioCaptureService
    private let mlxWhisperProvider: MLXWhisperProvider
    private let mlxParakeetProvider: MLXParakeetProvider
    private let settingsReader: any VoiceSettingsReading
    private let startupOperation: StartupOperation?

    var isRecording: Bool { recordingState.isRecording }

    init(
        permissionManager: AudioPermissionManager,
        speechRecognitionService: SpeechRecognitionService,
        audioCaptureService: AudioCaptureService,
        mlxWhisperProvider: MLXWhisperProvider,
        mlxParakeetProvider: MLXParakeetProvider,
        settingsReader: any VoiceSettingsReading,
        startupOperation: StartupOperation?
    ) {
        self.permissionManager = permissionManager
        self.speechRecognitionService = speechRecognitionService
        self.audioCaptureService = audioCaptureService
        self.mlxWhisperProvider = mlxWhisperProvider
        self.mlxParakeetProvider = mlxParakeetProvider
        self.settingsReader = settingsReader
        self.startupOperation = startupOperation
        super.init()
        setupBindings()
    }

    // MARK: - Setup

    private func setupBindings() {
        // Permission status
        permissionManager.$permissionStatus
            .assign(to: &$permissionStatus)

        // Speech recognition
        speechRecognitionService.$transcribedText
            .assign(to: &$transcribedText)

        speechRecognitionService.$partialTranscription
            .assign(to: &$partialTranscription)

        // Audio capture
        audioCaptureService.$audioLevel
            .assign(to: &$audioLevel)

        audioCaptureService.$recordingDuration
            .assign(to: &$recordingDuration)
    }

    // MARK: - Permission Handling

    func requestPermissions(includeSpeech: Bool) async -> Bool {
        return await permissionManager.requestPermissions(includeSpeech: includeSpeech)
    }

    func checkPermissions(includeSpeech: Bool) -> Bool {
        permissionManager.checkPermissions(includeSpeech: includeSpeech)
    }

    // MARK: - Recording Control

    func startRecording(
        operationID: UUID,
        lifecycleState: @escaping @MainActor () -> AudioCaptureLifecycleState
    ) async throws {
        try Task.checkCancellation()
        let settings = settingsReader.currentSettings
        let requestedProvider = settings.provider
        let effectiveProvider = resolveProvider(for: settings)
        if requestedProvider == .mlxWhisper && effectiveProvider == .system {
            logger.warning("MLX Whisper not available; falling back to Apple Speech")
        } else if requestedProvider == .mlxParakeet && effectiveProvider == .system {
            logger.warning("MLX Parakeet not available; falling back to Apple Speech")
        }
        recordingState = .starting(operationID: operationID, provider: effectiveProvider)

        let needsSpeech = effectiveProvider == .system
        do {
            if let startupOperation {
                try await startupOperation(operationID, lifecycleState)
            } else {
                try await Self.runStartupSequence(
                    lifecycleState: lifecycleState,
                    operationIsCurrent: { [weak self] in
                        self?.recordingState.operationID == operationID
                    },
                    checkPermissions: { [weak self] in
                        self?.checkPermissions(includeSpeech: needsSpeech) ?? false
                    },
                    requestPermissions: { [weak self] in
                        await self?.requestPermissions(includeSpeech: needsSpeech) ?? false
                    },
                    startServices: { [weak self] in
                        guard let self else { throw CancellationError() }

                        self.speechRecognitionService.resetTranscriptions()
                        self.audioCaptureService.cancel()

                        switch effectiveProvider {
                        case .system:
                            try self.startAppleSpeech(lifecycleState: lifecycleState)
                        case .mlxWhisper, .mlxParakeet:
                            try self.startMLXCapture(lifecycleState: lifecycleState)
                        }
                    }
                )
            }

            guard recordingState.operationID == operationID else {
                throw CancellationError()
            }
            recordingState = .recording(operationID: operationID, provider: effectiveProvider)
        } catch {
            guard recordingState.operationID == operationID else {
                throw CancellationError()
            }
            recordingState = .idle
            audioCaptureService.cancel()
            speechRecognitionService.cancelRecognition()
            if error is CancellationError {
                throw error
            }
            throw recordingError(for: error)
        }
    }

    func stopRecording(operationID: UUID) async -> String {
        guard case .recording(let currentOperationID, let provider) = recordingState,
              currentOperationID == operationID else { return "" }
        recordingState = .processing(operationID: operationID, provider: provider)

        let samples = audioCaptureService.stop()

        switch provider {
        case .system:
            let finalText = await speechRecognitionService.stopRecognition()
            guard finishProcessing(operationID) else { return "" }
            speechRecognitionService.resetTranscriptions()
            return finalText
        case .mlxWhisper, .mlxParakeet:
            let settings = settingsReader.currentSettings
            let text = await Self.runProcessingSequence(
                operationIsCurrent: { [weak self] in
                    self?.processingIsCurrent(operationID) == true
                },
                transcribe: { [mlxWhisperProvider, mlxParakeetProvider] in
                    switch provider {
                    case .mlxWhisper:
                        return try await mlxWhisperProvider.transcribe(
                            samples: samples,
                            modelID: settings.whisperModelID,
                            languageCode: settings.languageCode
                        )
                    case .mlxParakeet:
                        return try await mlxParakeetProvider.transcribe(
                            samples: samples,
                            modelID: settings.parakeetModelID
                        )
                    case .system:
                        return ""
                    }
                },
                fallback: { [weak self] error in
                    guard let self else { return nil }
                    self.logger.error("\(provider.displayName) failed: \(error.localizedDescription)")
                    return await self.fallbackToAppleSpeech(
                        samples: samples,
                        operationID: operationID
                    )
                }
            )
            guard let text, finishProcessing(operationID) else {
                cancelProcessingIfCurrent(operationID)
                return ""
            }
            transcribedText = text
            return text
        }
    }

    func cancelRecording() {
        recordingState = .idle

        audioCaptureService.cancel()
        speechRecognitionService.cancelRecognition()
        speechRecognitionService.resetTranscriptions()
        transcribedText = ""
        partialTranscription = ""
    }
}
