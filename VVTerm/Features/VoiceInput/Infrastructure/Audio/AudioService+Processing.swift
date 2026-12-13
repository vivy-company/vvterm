import Foundation
import Combine
import os.log

extension AudioService {
    static func runStartupSequence(
        lifecycleState: @escaping @MainActor () -> AudioCaptureLifecycleState,
        operationIsCurrent: @escaping @MainActor () -> Bool,
        checkPermissions: @escaping @MainActor () -> Bool,
        requestPermissions: @escaping @MainActor () async -> Bool,
        startServices: @escaping @MainActor () throws -> Void
    ) async throws {
        try validateStartup(
            lifecycleState: lifecycleState,
            operationIsCurrent: operationIsCurrent
        )

        let hasPermissions = checkPermissions()
        try validateStartup(
            lifecycleState: lifecycleState,
            operationIsCurrent: operationIsCurrent
        )
        if !hasPermissions {
            let granted = await requestPermissions()
            try validateStartup(
                lifecycleState: lifecycleState,
                operationIsCurrent: operationIsCurrent
            )
            guard granted else { throw RecordingError.permissionDenied }
        }

        try validateStartup(
            lifecycleState: lifecycleState,
            operationIsCurrent: operationIsCurrent
        )
        try startServices()
        try validateStartup(
            lifecycleState: lifecycleState,
            operationIsCurrent: operationIsCurrent
        )
    }

    static func runProcessingSequence(
        operationIsCurrent: @escaping @MainActor () -> Bool,
        transcribe: @escaping @MainActor () async throws -> String,
        fallback: @escaping @MainActor (Error) async -> String?
    ) async -> String? {
        do {
            let text = try await transcribe()
            guard operationIsCurrent(), !Task.isCancelled else { return nil }
            return text
        } catch {
            guard operationIsCurrent(), !Task.isCancelled else { return nil }
            let fallbackText = await fallback(error)
            guard operationIsCurrent(), !Task.isCancelled else { return nil }
            return fallbackText
        }
    }

    private static func validateStartup(
        lifecycleState: @MainActor () -> AudioCaptureLifecycleState,
        operationIsCurrent: @MainActor () -> Bool
    ) throws {
        try Task.checkCancellation()
        guard operationIsCurrent() else { throw CancellationError() }
        guard lifecycleState().allowsCapture else {
            throw RecordingError.inactiveLifecycle
        }
    }

    // MARK: - Errors

    enum RecordingError: LocalizedError {
        case permissionDenied
        case speechRecognitionUnavailable
        case recordingFailed
        case inactiveLifecycle
        case inputUnavailable
        case mlxUnavailable

        var errorDescription: String? {
            switch self {
            case .permissionDenied:
                return String(localized: "Microphone permission is required. The microphone will be automatically requested when recording starts.")
            case .speechRecognitionUnavailable:
                return String(localized: "Speech recognition is not available. Please enable Siri in System Settings > Siri & Spotlight.")
            case .recordingFailed:
                return String(localized: "Failed to start recording. Please check microphone permissions in System Settings > Privacy & Security > Microphone.")
            case .inactiveLifecycle:
                return String(localized: "Voice recording is only available while VVTerm is active.")
            case .inputUnavailable:
                return String(localized: "Audio input is temporarily unavailable. Please check the current microphone or audio route and try again.")
            case .mlxUnavailable:
                return MLXAudioSupport.unavailableDescription
            }
        }
    }

    // MARK: - Provider Resolution

    func resolveProvider(for settings: VoiceSettings) -> TranscriptionProvider {
        switch settings.provider {
        case .system:
            return .system
        case .mlxWhisper:
            return TranscriptionProviderResolutionPolicy.resolve(
                requested: settings.provider,
                mlxSupported: MLXWhisperProvider.isSupported,
                requestedModelAvailable: MLXModelManager.isModelAvailable(
                    kind: .whisper,
                    modelId: settings.whisperModelID
                )
            )
        case .mlxParakeet:
            return TranscriptionProviderResolutionPolicy.resolve(
                requested: settings.provider,
                mlxSupported: MLXParakeetProvider.isSupported,
                requestedModelAvailable: MLXModelManager.isModelAvailable(
                    kind: .parakeetTDT,
                    modelId: settings.parakeetModelID
                )
            )
        }
    }

    // MARK: - Apple Speech

    func startAppleSpeech(lifecycleState: () -> AudioCaptureLifecycleState) throws {
        guard speechRecognitionService.isAvailable else {
            throw RecordingError.speechRecognitionUnavailable
        }

        audioCaptureService.bufferHandler = { [weak speechRecognitionService] buffer in
            speechRecognitionService?.appendAudioBuffer(buffer)
        }

        try speechRecognitionService.startRecognition()
        guard lifecycleState().allowsCapture else {
            throw RecordingError.inactiveLifecycle
        }
        try audioCaptureService.start(lifecycleState: lifecycleState)
    }

    // MARK: - MLX

    func startMLXCapture(lifecycleState: () -> AudioCaptureLifecycleState) throws {
        audioCaptureService.bufferHandler = nil
        try audioCaptureService.start(lifecycleState: lifecycleState)
    }

    func recordingError(for error: Error) -> RecordingError {
        if let recordingError = error as? RecordingError {
            return recordingError
        }
        guard let captureError = error as? AudioCaptureService.RecordingError else {
            return .recordingFailed
        }
        switch captureError {
        case .inactiveLifecycle:
            return .inactiveLifecycle
        case .inputUnavailable:
            return .inputUnavailable
        case .converterUnavailable:
            return .recordingFailed
        }
    }

    func processingIsCurrent(_ operationID: UUID) -> Bool {
        guard case .processing(let currentID, _) = recordingState else { return false }
        return currentID == operationID
    }

    func finishProcessing(_ operationID: UUID) -> Bool {
        guard processingIsCurrent(operationID), !Task.isCancelled else {
            cancelProcessingIfCurrent(operationID)
            return false
        }
        recordingState = .idle
        return true
    }

    func cancelProcessingIfCurrent(_ operationID: UUID) {
        if processingIsCurrent(operationID) {
            recordingState = .idle
        }
    }

    func fallbackToAppleSpeech(
        samples: [Float],
        operationID: UUID
    ) async -> String? {
        guard !samples.isEmpty else { return nil }
        guard speechRecognitionService.isAvailable else { return nil }
        guard processingIsCurrent(operationID), !Task.isCancelled else { return nil }

        let hasPermissions = checkPermissions(includeSpeech: true)
        if !hasPermissions {
            let granted = await requestPermissions(includeSpeech: true)
            guard granted else { return nil }
            guard processingIsCurrent(operationID), !Task.isCancelled else { return nil }
        }

        do {
            guard processingIsCurrent(operationID), !Task.isCancelled else { return nil }
            let text = try await speechRecognitionService.transcribe(
                samples: samples,
                sampleRate: audioCaptureService.sampleRate
            )
            guard processingIsCurrent(operationID), !Task.isCancelled else { return nil }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            logger.error("Apple Speech fallback failed: \(error.localizedDescription)")
            return nil
        }
    }
}
