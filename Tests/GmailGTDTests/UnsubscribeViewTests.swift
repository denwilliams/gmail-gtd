import AppKit
import SwiftUI
import Testing
import GTDCore
@testable import GmailGTD

@Test @MainActor func unsubscribeRenderingShowsOnlyUsableActionsAndNeverOpensURLs() throws {
    let model = AppModel(signedIn: true, settings: CategorisationSettings(), loadJevToken: { nil })
    model.demo = true
    var opened = 0
    func render(header: String?) throws -> NSImage {
        var headers = [["name": "From", "value": "List <list@example.com>"]]
        if let header { headers.append(["name": "List-Unsubscribe", "value": header]) }
        let data = try JSONSerialization.data(withJSONObject: [
            "id": "m", "threadId": "t", "payload": ["headers": headers]
        ])
        let message = try JSONDecoder().decode(GmailMessage.self, from: data)
        let content = VStack(spacing: 0) {
            UnsubscribeView(message: message)
            Color.clear.frame(height: 1)
        }
        .frame(width: 400)
        .environment(model)
        .environment(\.openURL, OpenURLAction { _ in
            opened += 1
            return .handled
        })
        return try #require(ImageRenderer(content: content).nsImage)
    }
    let missing = try render(header: nil)
    let malformed = try render(header: "<javascript:alert(1)>")
    let web = try render(header: "<https://example.com/leave?token=private>")
    let mail = try render(header: "<mailto:leave@example.com?subject=unsubscribe>")
    #expect(missing.size.height == malformed.size.height)
    #expect(web.size.height > missing.size.height)
    #expect(mail.size.height > missing.size.height)
    #expect(opened == 0)
}
