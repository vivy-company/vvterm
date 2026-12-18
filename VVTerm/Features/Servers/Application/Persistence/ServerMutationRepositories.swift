import Foundation

@MainActor
protocol ServerDataMutationJournalStoring {
    func loadServerDataMutationJournal() throws -> ServerDataMutationJournal?
    func storeServerDataMutationJournal(_ journal: ServerDataMutationJournal) throws
    func materializeServerDataMutation(_ plan: ServerDataMutationPlan) throws
    func restorePreviousCollections(_ plan: ServerDataMutationPlan) throws
    func clearServerDataMutationJournal() throws
}

@MainActor
protocol ServerDataMutationEnqueuing {
    func enqueueServerDataMutations(_ mutations: [ServerPendingMutation]) throws
}

@MainActor
protocol ServerMutationCredentialTransacting {
    func prepareServerCredentialTransaction(
        id: UUID,
        previousServer: Server?,
        server: Server,
        credentials: ServerCredentials
    ) throws
    func commitServerCredentialTransaction(
        id: UUID,
        previousServer: Server?,
        server: Server
    ) throws
    func discardServerCredentialTransaction(id: UUID) throws
    func cleanupCredentials(for server: Server) throws
}
