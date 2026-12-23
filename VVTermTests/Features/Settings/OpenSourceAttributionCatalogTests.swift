import Foundation
import Testing
@testable import VVTerm

@Suite("Open-source attribution catalog")
struct OpenSourceAttributionCatalogTests {
    @Test("The checked-in manifest has complete, readable documents")
    func checkedInManifest() throws {
        let licenseDirectoryURL = repositoryRoot
            .appendingPathComponent("VVTerm/Resources/OpenSource/Licenses")
        let documents = try OpenSourceAttributionCatalog.load(
            manifestURL: repositoryRoot
                .appendingPathComponent("VVTerm/Resources/OpenSource/Attributions.json"),
            licenseDirectoryURL: licenseDirectoryURL
        )
        let resources = try FileManager.default.contentsOfDirectory(
            at: licenseDirectoryURL,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        ).map(\.lastPathComponent)

        #expect(documents.map(\.attribution.licenseResource).sorted() == resources.sorted())
        #expect(Set(documents.map(\.id)).count == documents.count)
        #expect(documents.allSatisfy { !$0.legalText.isEmpty })
        #expect(documents.allSatisfy { $0.attribution.projectURL.scheme == "https" })
        #expect(documents.contains { $0.id == "ghostty" })
        #expect(documents.contains { $0.id == "openssh" && $0.legalText.contains("Cryspen") })
        #expect(documents.contains { $0.id == "nvidia-parakeet" })
        #expect(documents.contains { $0.id == "nerd-fonts" })
    }

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}
