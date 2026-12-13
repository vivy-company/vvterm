import Combine
import Foundation

extension ServerFormOperationController {
    func startConnectionTest(
        server: Server,
        credentials: ServerCredentials,
        snapshot: ServerFormModel.ConnectionSnapshot,
        onDetectedSystem: @escaping @MainActor (RemoteSystemIdentity) -> Void = { _ in }
    ) {
        invalidateCredentialLoading()
        connectionTestTask?.cancel()
        let operationID = makeID()
        phase = .testing(id: operationID, snapshot: snapshot)

        let tester = connectionTester
        connectionTestTask = Task { [weak self] in
            let result = await tester.test(server: server, credentials: credentials)
            guard !Task.isCancelled else { return }
            self?.completeConnectionTest(
                id: operationID,
                snapshot: snapshot,
                result: result,
                onDetectedSystem: onDetectedSystem
            )
        }
    }

    func rejectHostKeyChallenge() {
        guard let challenge = hostKeyChallenge,
              case .testFailed(let snapshot, let failure) = phase else { return }
        hostKeys.reject(challenge)
        phase = .testFailed(
            snapshot: snapshot,
            failure: ServerConnectionTestFailure(
                reason: failure.reason,
                requiresCloudflareOverrides: failure.requiresCloudflareOverrides,
                hostKeyChallenge: nil
            )
        )
    }

    @discardableResult
    func approveHostKeyChallenge() -> Bool {
        guard let challenge = hostKeyChallenge,
              let snapshot = currentTestSnapshot else { return false }
        guard hostKeys.approve(challenge, now: now()) else {
            phase = .testFailed(
                snapshot: snapshot,
                failure: ServerConnectionTestFailure(
                    reason: .hostKeyApprovalExpired,
                    requiresCloudflareOverrides: false,
                    hostKeyChallenge: nil
                )
            )
            return false
        }
        phase = .idle
        return true
    }

    func save(
        mutation: ServerMutation,
        credentials: ServerCredentials,
        systemDetection: ServerSaveSystemDetection,
        wakeOnLANPlan: ServerFormModel.WakeOnLANSavePlan,
        hasProAccess: Bool,
        authorize: @escaping @MainActor () async -> Bool,
        onSaved: @escaping @MainActor (Server) -> Void
    ) {
        guard !isSaving else { return }
        saveTask?.cancel()
        let operationID = makeID()
        phase = .saving(id: operationID)
        let useCase = saveUseCase
        let connectionTester = connectionTester
        let wakeOnLANMACAddressResolver = wakeOnLANMACAddressResolver

        saveTask = Task { [weak self] in
            guard await authorize() else {
                guard self?.isCurrentSave(operationID) == true else { return }
                self?.saveTask = nil
                self?.phase = .idle
                return
            }
            var preparedServer = mutation.server
            if systemDetection == .attempt {
                let result = await connectionTester.test(
                    server: mutation.server,
                    credentials: credentials
                )
                guard !Task.isCancelled else { return }
                guard self?.isCurrentSave(operationID) == true else { return }
                if case .successWithDetectedSystem(let identity) = result {
                    preparedServer.detectedSystemIdentity = identity
                }
            }

            do {
                let configuration: WakeOnLANConfiguration?
                switch wakeOnLANPlan {
                case .clearConfiguration:
                    configuration = nil
                case .configured(let existingConfiguration):
                    configuration = existingConfiguration
                case .resolveAutomatically:
                    let macAddress = try await wakeOnLANMACAddressResolver
                        .resolveMACAddress(
                            for: mutation.server,
                            credentials: credentials
                        )
                    configuration = WakeOnLANConfiguration(
                        macAddress: macAddress
                    )
                }
                preparedServer.wakeOnLANConfiguration = configuration
            } catch is CancellationError {
                return
            } catch {
                guard self?.isCurrentSave(operationID) == true else { return }
                self?.saveTask = nil
                self?.phase = .failed(.wakeOnLANUnavailable)
                return
            }
            guard !Task.isCancelled else { return }
            guard self?.isCurrentSave(operationID) == true else { return }
            let preparedMutation: ServerMutation = switch mutation {
            case .create: .create(preparedServer)
            case .update: .update(preparedServer)
            }
            do {
                let savedServer = try await useCase.execute(
                    preparedMutation,
                    credentials: credentials,
                    hasProAccess: hasProAccess
                )
                guard !Task.isCancelled else { return }
                guard self?.isCurrentSave(operationID) == true else { return }
                self?.saveTask = nil
                self?.phase = .idle
                onSaved(savedServer)
            } catch let error as VVTermError {
                guard !Task.isCancelled else { return }
                guard self?.isCurrentSave(operationID) == true else { return }
                self?.saveTask = nil
                if case .proRequired = error {
                    self?.phase = .requiresUpgrade
                } else {
                    self?.phase = .failed(.operation(message: error.localizedDescription))
                }
            } catch {
                guard !Task.isCancelled else { return }
                guard self?.isCurrentSave(operationID) == true else { return }
                self?.saveTask = nil
                self?.phase = .failed(.operation(message: error.localizedDescription))
            }
        }
    }

    func cancel() {
        credentialLoadTask?.cancel()
        credentialLoadTask = nil
        connectionTestTask?.cancel()
        connectionTestTask = nil
        saveTask?.cancel()
        saveTask = nil
        phase = .idle
    }

    func replaceCredentialLoad(
        unexpectedFailure: @escaping (String) -> ServerFormOperationFailure,
        operation: @escaping @MainActor (
            _ operationID: UUID,
            _ loader: any ServerFormCredentialLoading
        ) async throws -> Void
    ) {
        credentialLoadTask?.cancel()
        let operationID = makeID()
        phase = .loadingCredentials(id: operationID)
        let loader = credentialLoader
        credentialLoadTask = Task { [weak self] in
            do {
                try await operation(operationID, loader)
            } catch is CancellationError {
                return
            } catch {
                self?.failCredentialLoad(
                    operationID,
                    failure: unexpectedFailure(error.localizedDescription)
                )
            }
        }
    }

    func loadStoredKey(
        _ entry: SSHKeyEntry,
        operationID: UUID,
        loader: any ServerFormCredentialLoading,
        onLoaded: @escaping @MainActor (ServerFormStoredKeyLoad) -> Void
    ) async throws {
        let result = try await loader.loadStoredKey(entry)
        guard !Task.isCancelled else { return }
        guard isCurrentCredentialLoad(operationID) else { return }
        selectedStoredKeyID = result.id
        onLoaded(result)
        finishCredentialLoad(operationID)
    }

    func finishCredentialLoad(_ id: UUID) {
        guard isCurrentCredentialLoad(id) else { return }
        credentialLoadTask = nil
        phase = .idle
    }

    func failCredentialLoad(
        _ id: UUID,
        failure: ServerFormOperationFailure
    ) {
        guard isCurrentCredentialLoad(id) else { return }
        credentialLoadTask = nil
        phase = .failed(failure)
    }

    func isCurrentCredentialLoad(_ id: UUID) -> Bool {
        guard case .loadingCredentials(let currentID) = phase else { return false }
        return currentID == id
    }

    private var currentTestSnapshot: ServerFormModel.ConnectionSnapshot? {
        switch phase {
        case .testing(_, let snapshot), .testSucceeded(let snapshot), .testFailed(let snapshot, _):
            return snapshot
        default:
            return nil
        }
    }

    private func completeConnectionTest(
        id: UUID,
        snapshot: ServerFormModel.ConnectionSnapshot,
        result: ServerConnectionTestResult,
        onDetectedSystem: @MainActor (RemoteSystemIdentity) -> Void
    ) {
        guard case .testing(let currentID, let currentSnapshot) = phase,
              currentID == id,
              currentSnapshot == snapshot else { return }
        connectionTestTask = nil
        switch result {
        case .success:
            phase = .testSucceeded(snapshot: snapshot)
        case .successWithDetectedSystem(let identity):
            onDetectedSystem(identity)
            phase = .testSucceeded(snapshot: snapshot)
        case .failure(let failure):
            phase = .testFailed(snapshot: snapshot, failure: failure)
        case .cancelled:
            phase = .idle
        }
    }

    private func isCurrentSave(_ id: UUID) -> Bool {
        guard case .saving(let currentID) = phase else { return false }
        return currentID == id
    }
}
