import Foundation
import Testing
@testable import VVTerm

@MainActor
struct NoticeAppHostTests {
    @Test(arguments: ["private.example", "192.0.2.1", "2001:db8::1"])
    func keyExchangeWarningUsesCurrentPrivacySetting(host: String) {
        let visible = NoticeItem.classicalSSH(host: host, privacyModeEnabled: false) {}
        let hidden = NoticeItem.classicalSSH(host: host, privacyModeEnabled: true) {}
        #expect(visible.message.contains(host))
        #expect(hidden.message == visible.message.replacingOccurrences(of: host, with: SensitiveContentMask.placeholder))
        #expect(!hidden.message.contains(host))
    }
}
