import Foundation
import Testing
@testable import GTDCore

private func unsubscribeMessage(_ value: String?, post: String? = nil,
                                name: String = "List-Unsubscribe") throws -> GmailMessage {
    var headers = [["name": "From", "value": "List <list@example.com>"]]
    if let value { headers.append(["name": name, "value": value]) }
    if let post { headers.append(["name": "List-Unsubscribe-Post", "value": post]) }
    let json: [String: Any] = ["id": "message", "threadId": "thread", "payload": [
        "mimeType": "text/plain", "headers": headers,
        "body": ["data": Data("A newsletter".utf8).base64EncodedString()]
    ]]
    return try JSONDecoder().decode(GmailMessage.self, from: JSONSerialization.data(withJSONObject: json))
}

@Test func unsubscribePrefersHTTPSAndPreservesOpaqueTokens() throws {
    let message = try unsubscribeMessage("<mailto:leave@example.com?subject=unsubscribe>,\r\n\t<https://lists.example.com/leave?a=1,2&token=opaque%2Bvalue>", name: "lIsT-UnSuBsCrIbE")
    let destination = try #require(message.unsubscribeDestination)
    #expect(destination.method == .web)
    #expect(destination.displayDestination == "lists.example.com")
    #expect(destination.url.absoluteString == "https://lists.example.com/leave?a=1,2&token=opaque%2Bvalue")
    #expect(!destination.displayDestination.contains("opaque"))
}

@Test func unsubscribeMailDraftPreservesSubjectAndBodyWithoutSending() throws {
    let destination = try #require(unsubscribeMessage("<mailto:leave+list@example.com?subject=Please%20unsubscribe&body=Remove%20me>").unsubscribeDestination)
    #expect(destination.method == .mailDraft)
    #expect(destination.displayDestination == "leave+list@example.com")
    #expect(URLComponents(url: destination.url, resolvingAgainstBaseURL: false)?.queryItems?.count == 2)
}

@Test(arguments: ["List-Unsubscribe=One-Click", "unknown", ""])
func unsubscribeNeverDowngradesPOSTToGET(_ post: String) throws {
    #expect(try unsubscribeMessage("<https://lists.example.com/post>", post: post).unsubscribeDestination == nil)
    let fallback = try #require(unsubscribeMessage("<https://lists.example.com/post>, <mailto:leave@example.com>", post: post).unsubscribeDestination)
    #expect(fallback.method == .mailDraft)
}

@Test(arguments: [
    "", "https://example.com/leave", "<https://example.com/leave", "<https://example.com/leave>,",
    "<https://example.com/leave> trailing", "<javascript:alert(1)>", "<file:///tmp/unsubscribe>",
    "<http://example.com/leave>", "<https:///leave>", "<https://user:password@example.com/leave>",
    "<https://example.com:123/leave>", "<https://example.com/leave#fragment>",
    "<https://localhost/leave>", "<https://127.0.0.1/leave>", "<https://[::1]/leave>",
    "<https://exa_mple.com/leave>", "<https://example.com/bad space>", "<https://example.com/%ZZ>",
    "<https://example.com/%0d%0aInjected>", "<https://example.com\\@evil.com/leave>",
    "<https://example.com/leave>\nInjected", "<<https://example.com/leave>>",
    "<mailto:>", "<mailto:leave>", "<mailto:first@example.com,second@example.com>",
    "<mailto:leave@example.com?bcc=other@example.com>", "<mailto:leave@example.com?attach=file>",
    "<mailto:leave@example.com?subject=ok&Subject=other>",
    "<mailto:leave@example.com?subject=unsubscribe%0D%0ABcc:evil@example.com>",
    "<mailto:leave@example.com?%62cc=evil@example.com>", "<mailto:leave@example.com?body=%00>",
    "<mailto://leave@example.com>", "<mailto:leave@example.com#fragment>"
])
func unsubscribeRejectsMalformedAndUnsupportedMetadata(_ value: String) throws {
    let message = try unsubscribeMessage(value)
    #expect(message.unsubscribeDestination == nil)
    #expect(message.plainText == "A newsletter")
    var flow = UnsubscribeFlow()
    flow.begin(for: message)
    #expect(flow.pending == nil)
    flow.confirm(UUID()) { _ in Issue.record("Unsupported metadata must never open") }
}

@Test func unsubscribeMissingAndDuplicateHeadersAreUnavailable() throws {
    #expect(try unsubscribeMessage(nil).unsubscribeDestination == nil)
    let empty = try JSONDecoder().decode(GmailMessage.self, from: Data(#"{"id":"m","threadId":"t"}"#.utf8))
    #expect(empty.unsubscribeDestination == nil)
    let duplicate = GmailMessage(id: "m", threadId: "t", labelIds: nil, snippet: nil, internalDate: nil,
        payload: .init(mimeType: nil, headers: [
            .init(name: "List-Unsubscribe", value: "<https://example.com/leave>"),
            .init(name: "list-unsubscribe", value: "<https://other.example.com/leave>")
        ], body: nil, parts: nil))
    #expect(duplicate.unsubscribeDestination == nil)
}

@Test func unsubscribeCanSkipUnsupportedAlternatives() throws {
    let message = try unsubscribeMessage("<http://example.com/leave>, <mailto:leave@example.com>, <https://lists.example.com/leave>")
    #expect(message.unsubscribeDestination?.method == .web)
}

@Test func unsubscribeRequiresSingleUseExplicitConfirmationAndHonoursCancellation() throws {
    let message = try unsubscribeMessage("<https://example.com/leave?token=private>")
    var flow = UnsubscribeFlow()
    var opened: [UnsubscribeDestination] = []
    flow.confirm(UUID()) { opened.append($0) }
    #expect(opened.isEmpty)
    flow.begin(for: message)
    let cancelled = try #require(flow.pending)
    #expect(opened.isEmpty) // Even clicking Unsubscribe only prepares confirmation.
    flow.cancel()
    flow.confirm(cancelled.id) { opened.append($0) }
    #expect(opened.isEmpty)
    flow.begin(for: message)
    let active = try #require(flow.pending)
    flow.confirm(cancelled.id) { opened.append($0) }
    #expect(opened.isEmpty) // Stale confirmation cannot open a replacement destination.
    flow.confirm(active.id) { opened.append($0) }
    #expect(opened.count == 1)
    #expect(opened.first == message.unsubscribeDestination)
    #expect(flow.pending == nil)
    flow.confirm(active.id) { opened.append($0) }
    #expect(opened.count == 1)
}

@Test func unsubscribeReadingAndClassifyingOnlyComputeAvailability() async throws {
    let message = try unsubscribeMessage("<https://example.com/leave?token=private>")
    let thread = GmailThread(id: "thread", historyId: nil, messages: [message])
    let categoriser = Categoriser(local: { thread, _, _ in
        #expect(thread.messages?.first?.unsubscribeDestination != nil)
        return TriageSuggestion(bucket: .noise, nextAction: "", summary: "Newsletter", waitingOn: nil)
    }, remote: { _, _, _, _ in
        Issue.record("No remote provider expected")
        return JevClassification(bucket: .noise)
    })
    var flow = UnsubscribeFlow()
    #expect(message.plainText == "A newsletter")
    #expect(message.bulkSignals.contains("has an unsubscribe link"))
    #expect(message.unsubscribeDestination != nil)
    let output = await categoriser.evaluate(thread, me: nil, settings: CategorisationSettings(), token: nil)
    #expect(output.local?.bucket == .noise)
    #expect(flow.pending == nil)
    flow.confirm(UUID()) { _ in Issue.record("Reading/classification cannot grant confirmation") }
}
