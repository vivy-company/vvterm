import AVFoundation
import Testing
@testable import VVTerm

@MainActor
final class FailingAudioCaptureHardware: AudioCaptureHardware {
    enum StartError: Error {
        case failed
    }

    enum Event: Equatable {
        case sessionActivated
        case sessionDeactivated
        case tapInstalled
        case tapRemoved
        case enginePrepared
        case engineStartAttempted
        case engineStopped
    }

    let inputFormat: AVAudioFormat
    private(set) var events: [Event] = []

    init(inputFormat: AVAudioFormat) {
        self.inputFormat = inputFormat
    }

    func activateAudioSession() throws {
        events.append(.sessionActivated)
    }

    func deactivateAudioSession() {
        events.append(.sessionDeactivated)
    }

    func installTap(
        bufferSize _: AVAudioFrameCount,
        format _: AVAudioFormat,
        handler _: @escaping @MainActor (AVAudioPCMBuffer) -> Void
    ) throws {
        events.append(.tapInstalled)
    }

    func removeTap() {
        events.append(.tapRemoved)
    }

    func prepare() {
        events.append(.enginePrepared)
    }

    func start() throws {
        events.append(.engineStartAttempted)
        throw StartError.failed
    }

    func stop() {
        events.append(.engineStopped)
    }
}

@MainActor
final class TapFailingAudioCaptureHardware: AudioCaptureHardware {
    enum InstallError: Error {
        case failed
    }

    enum Event: Equatable {
        case sessionActivated
        case sessionDeactivated
        case tapInstallAttempted
        case engineStopped
    }

    let inputFormat: AVAudioFormat
    private(set) var events: [Event] = []

    init(inputFormat: AVAudioFormat) {
        self.inputFormat = inputFormat
    }

    func activateAudioSession() throws {
        events.append(.sessionActivated)
    }

    func deactivateAudioSession() {
        events.append(.sessionDeactivated)
    }

    func installTap(
        bufferSize _: AVAudioFrameCount,
        format _: AVAudioFormat,
        handler _: @escaping @MainActor (AVAudioPCMBuffer) -> Void
    ) throws {
        events.append(.tapInstallAttempted)
        throw InstallError.failed
    }

    func removeTap() {
        Issue.record("A failed tap installation must not be removed")
    }

    func prepare() {
        Issue.record("The engine must not be prepared after tap installation fails")
    }

    func start() throws {
        Issue.record("The engine must not start after tap installation fails")
    }

    func stop() {
        events.append(.engineStopped)
    }
}

@MainActor
final class EmittingAudioCaptureHardware: AudioCaptureHardware {
    let inputFormat: AVAudioFormat
    private(set) var handler: (@MainActor (AVAudioPCMBuffer) -> Void)?

    init(inputFormat: AVAudioFormat) {
        self.inputFormat = inputFormat
    }

    func activateAudioSession() throws {}
    func deactivateAudioSession() {}

    func installTap(
        bufferSize _: AVAudioFrameCount,
        format _: AVAudioFormat,
        handler: @escaping @MainActor (AVAudioPCMBuffer) -> Void
    ) throws {
        self.handler = handler
    }

    func removeTap() {}
    func prepare() {}
    func start() throws {}
    func stop() {}
}

@MainActor
final class ActivationFailingAudioCaptureHardware: AudioCaptureHardware {
    enum ActivationError: Error {
        case failed
    }

    enum Event: Equatable {
        case activationAttempted
        case sessionDeactivated
    }

    let inputFormat: AVAudioFormat
    private(set) var events: [Event] = []

    init(inputFormat: AVAudioFormat) {
        self.inputFormat = inputFormat
    }

    func activateAudioSession() throws {
        events.append(.activationAttempted)
        throw ActivationError.failed
    }

    func deactivateAudioSession() {
        events.append(.sessionDeactivated)
    }

    func installTap(
        bufferSize _: AVAudioFrameCount,
        format _: AVAudioFormat,
        handler _: @escaping @MainActor (AVAudioPCMBuffer) -> Void
    ) throws {
        Issue.record("Tap installation must not run after session activation fails")
    }

    func removeTap() {}
    func prepare() {}
    func start() throws {}
    func stop() {}
}
