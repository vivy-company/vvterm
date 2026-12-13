import AVFoundation
import Testing
@testable import VVTerm

@MainActor
struct AudioCaptureStartupPolicyTests {
    @Test
    func backgroundApplicationRejectsAudioStartup() {
        let rejection = AudioCaptureStartupPolicy.rejection(
            lifecycle: AudioCaptureLifecycleState(
                applicationIsActive: false,
                sceneIsActive: true
            ),
            sampleRate: 48_000,
            channelCount: 1
        )

        #expect(rejection == .inactiveLifecycle)
    }

    @Test
    func inactiveSceneRejectsAudioStartup() {
        let rejection = AudioCaptureStartupPolicy.rejection(
            lifecycle: AudioCaptureLifecycleState(
                applicationIsActive: true,
                sceneIsActive: false
            ),
            sampleRate: 48_000,
            channelCount: 1
        )

        #expect(rejection == .inactiveLifecycle)
    }

    @Test(arguments: [
        (sampleRate: 0.0, channelCount: 1),
        (sampleRate: 48_000.0, channelCount: 0),
        (sampleRate: Double.nan, channelCount: 1)
    ])
    func unavailableInputFormatRejectsAudioStartup(sampleRate: Double, channelCount: Int) {
        let rejection = AudioCaptureStartupPolicy.rejection(
            lifecycle: AudioCaptureLifecycleState(
                applicationIsActive: true,
                sceneIsActive: true
            ),
            sampleRate: sampleRate,
            channelCount: channelCount
        )

        #expect(rejection == .unavailableInputFormat)
    }

    @Test
    func outputCapacityIsBoundedBeforeIntegerConversion() {
        #expect(
            AudioCaptureStartupPolicy.outputFrameCapacity(
                inputFrameCount: 1_024,
                inputSampleRate: 48_000,
                targetSampleRate: 16_000
            ) == 342
        )
        #expect(
            AudioCaptureStartupPolicy.outputFrameCapacity(
                inputFrameCount: .max,
                inputSampleRate: Double.leastNonzeroMagnitude,
                targetSampleRate: 16_000
            ) == nil
        )
    }

    @Test
    func audioBufferSnapshotReconstructsCapturedFrames() throws {
        let format = try #require(
            AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 48_000,
                channels: 1,
                interleaved: false
            )
        )
        let source = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        source.frameLength = 4
        let sourceSamples = try #require(source.floatChannelData?[0])
        sourceSamples[0] = 0.25
        sourceSamples[1] = -0.5
        sourceSamples[2] = 0.75
        sourceSamples[3] = -1

        let copiedBuffer = try #require(AudioPCMBufferSnapshot(source).makeBuffer())
        let copiedSamples = try #require(copiedBuffer.floatChannelData?[0])

        #expect(copiedBuffer.frameLength == source.frameLength)
        let samples = Array(UnsafeBufferPointer(start: copiedSamples, count: 4))
        #expect(samples == [0.25, -0.5, 0.75, -1])
    }

    @Test
    func partialStartupCleanupReleasesEveryOwnedResourceExactlyOnce() {
        var releases: [String] = []
        let resources = AudioCaptureResources()
        resources.own { releases.append("session") }
        resources.own { releases.append("engine") }
        resources.own { releases.append("tap") }
        let service = AudioCaptureService(captureResources: resources)

        #expect(service.stop().isEmpty)
        #expect(service.stop().isEmpty)
        #expect(releases == ["tap", "engine", "session"])
    }

    @Test
    func cleanupBeforeTapInstallationReleasesOnlyAcquiredResources() {
        var releases: [String] = []
        let resources = AudioCaptureResources()
        resources.own { releases.append("session") }
        resources.own { releases.append("engine") }
        let service = AudioCaptureService(captureResources: resources)

        #expect(service.stop().isEmpty)
        #expect(releases == ["engine", "session"])
    }

    @Test
    func failedEngineStartReleasesRegisteredHardwareResources() throws {
        let inputFormat = try #require(
            AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 48_000,
                channels: 1,
                interleaved: false
            )
        )
        let hardware = FailingAudioCaptureHardware(inputFormat: inputFormat)
        let service = AudioCaptureService(makeHardware: { hardware })

        #expect(throws: FailingAudioCaptureHardware.StartError.self) {
            try service.start(lifecycleState: {
                AudioCaptureLifecycleState(applicationIsActive: true, sceneIsActive: true)
            })
        }
        #expect(hardware.events == [
            .sessionActivated,
            .tapInstalled,
            .enginePrepared,
            .engineStartAttempted,
            .tapRemoved,
            .engineStopped,
            .sessionDeactivated,
        ])
        #expect(service.stop().isEmpty)
        #expect(hardware.events.count == 7)
    }

    @Test
    func failedTapInstallationStopsEngineAndDeactivatesSessionWithoutRemovingTap() throws {
        let inputFormat = try #require(
            AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 48_000,
                channels: 1,
                interleaved: false
            )
        )
        let hardware = TapFailingAudioCaptureHardware(inputFormat: inputFormat)
        let service = AudioCaptureService(makeHardware: { hardware })

        #expect(throws: TapFailingAudioCaptureHardware.InstallError.self) {
            try service.start(lifecycleState: {
                AudioCaptureLifecycleState(applicationIsActive: true, sceneIsActive: true)
            })
        }
        #expect(hardware.events == [
            .sessionActivated,
            .tapInstallAttempted,
            .engineStopped,
            .sessionDeactivated,
        ])
    }

    @Test
    func failedSessionActivationStillDeactivatesPartialSessionState() throws {
        let inputFormat = try #require(
            AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 48_000,
                channels: 1,
                interleaved: false
            )
        )
        let hardware = ActivationFailingAudioCaptureHardware(inputFormat: inputFormat)
        let service = AudioCaptureService(makeHardware: { hardware })

        #expect(throws: ActivationFailingAudioCaptureHardware.ActivationError.self) {
            try service.start(lifecycleState: { activeLifecycle })
        }
        #expect(hardware.events == [.activationAttempted, .sessionDeactivated])
    }

    @Test
    func staleTapCallbackCannotReachAReplacementCapture() throws {
        let inputFormat = try #require(
            AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 48_000,
                channels: 1,
                interleaved: false
            )
        )
        let hardware = EmittingAudioCaptureHardware(inputFormat: inputFormat)
        let service = AudioCaptureService(makeHardware: { hardware })

        try service.start(lifecycleState: { activeLifecycle })
        let staleHandler = try #require(hardware.handler)
        _ = service.stop()

        var deliveredBuffers = 0
        service.bufferHandler = { _ in deliveredBuffers += 1 }
        try service.start(lifecycleState: { activeLifecycle })

        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 16))
        buffer.frameLength = 16
        staleHandler(buffer)

        #expect(deliveredBuffers == 0)
        #expect(service.recordingDuration == 0)
        _ = service.stop()
    }

    private var activeLifecycle: AudioCaptureLifecycleState {
        AudioCaptureLifecycleState(applicationIsActive: true, sceneIsActive: true)
    }
}
