import Foundation
import Testing
@testable import GTDCore

private func previewPart(_ mime: String, _ text: String) -> [String: Any] {
    ["mimeType": mime, "body": ["data": Data(text.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")]]
}

private func previewThread(parts: [[String: Any]], subject: String = "Preview <test>") throws -> GmailThread {
    let messages = parts.enumerated().map { index, part -> [String: Any] in
        var payload = part
        payload["headers"] = [["name": "Subject", "value": subject], ["name": "From", "value": "Sender \(index) <a@example.test>"]]
        return ["id": "m\(index)", "threadId": "t", "payload": payload]
    }
    return try JSONDecoder().decode(GmailThread.self, from: JSONSerialization.data(withJSONObject: ["id": "t", "messages": messages]))
}

@Test func originalPrefersNestedHTMLWithoutChangingModelText() throws {
    let html = "<table><tr><td><b>Rich &amp; formatted</b></td></tr></table>"
    let thread = try previewThread(parts: [["mimeType": "multipart/mixed", "parts": [
        ["mimeType": "multipart/alternative", "parts": [previewPart("text/plain", "Model text"), previewPart("text/html", html)]]
    ]]])
    let message = try #require(thread.messages?.first)
    #expect(message.htmlBody == html)
    #expect(message.plainText == "Model text")
    let document = OriginalEmailDocument.document(for: thread)
    #expect(document.contains("&lt;table&gt;&lt;tr&gt;&lt;td&gt;&lt;b&gt;Rich &amp;amp; formatted"))
    #expect(document.contains("sandbox=\"allow-same-origin\""))
    #expect(!document.contains("Model text"))
}

@Test func originalBodyOnlyDocumentKeepsNativeHeadersAndActionsOutsideHTML() throws {
    let thread = try previewThread(parts: [previewPart("text/html", "<b>Body only</b>")])
    let document = OriginalEmailDocument.document(for: try #require(thread.messages?.first))
    #expect(!document.contains("<h1>"))
    #expect(!document.contains("<h2>"))
    #expect(!document.contains("Sender 0"))
    #expect(document.contains("&lt;b&gt;Body only&lt;/b&gt;"))
    #expect(document.contains("sandbox=\"allow-same-origin\""))
    #expect(document.contains("default-src 'none'; script-src 'none'"))
    #expect(!document.contains("allow-scripts"))
}

@Test func originalPlainTextIsEscapedAndPreservesLines() throws {
    let thread = try previewThread(parts: [previewPart("text/plain", "Hello <script>not executable</script>\n\nSecond line & more")])
    let document = OriginalEmailDocument.document(for: thread)
    #expect(document.contains("<pre>Hello &lt;script&gt;not executable&lt;/script&gt;\n\nSecond line &amp; more</pre>"))
    #expect(document.contains("white-space: pre-wrap"))
    #expect(!document.contains("<iframe"))
    #expect(document.contains("Preview &lt;test&gt;"))
    #expect(document.contains("Sender 0 &lt;a@example.test&gt;"))
}

@Test func originalFallsBackWhenHTMLIsEmptyOrInvalid() throws {
    for htmlPart in [previewPart("text/html", " \n"), ["mimeType": "text/html", "body": ["data": "not!base64"]]] {
        let thread = try previewThread(parts: [["mimeType": "multipart/alternative", "parts": [htmlPart, previewPart("text/plain", "Fallback")]]])
        #expect(OriginalEmailDocument.document(for: thread).contains("<pre>Fallback</pre>"))
    }
}

@Test func originalKeepsMessageOrderAndUsesIsolatedPrivacyPolicy() throws {
    let thread = try previewThread(parts: [previewPart("text/html", "<h3>First</h3>"), previewPart("text/html", "<h3>Second</h3>")])
    let document = OriginalEmailDocument.document(for: thread)
    #expect(try #require(document.range(of: "Sender 0")).lowerBound < #require(document.range(of: "Sender 1")).lowerBound)
    #expect(document.components(separatedBy: "Content-Security-Policy").count == 4) // Parent + two isolated messages.
    #expect(document.contains("default-src 'none'; script-src 'none'; style-src 'unsafe-inline'; img-src data:"))
    #expect(document.contains("base-uri 'none'; form-action 'none'"))
    #expect(document.contains("color-scheme: only light"))
    #expect(document.contains("background: #fff"))
    #expect(!document.contains("allow-scripts"))
}

@Test func originalEmbedsAvailableCIDRasterImagesWithoutFetchingAttachments() throws {
    var image = previewPart("image/png", "synthetic raster bytes")
    image["headers"] = [["name": "Content-ID", "value": "<logo@example.test>"]]
    let thread = try previewThread(parts: [["mimeType": "multipart/related", "parts": [
        previewPart("text/html", "<img src='cid:logo%40example.test'><img src='https://tracker.example.test/pixel'><img src='cid:unfetched'>"),
        image,
        ["mimeType": "image/png", "headers": [["name": "Content-ID", "value": "<unfetched>"]], "body": ["attachmentId": "not-fetched"]]
    ]]])
    let document = OriginalEmailDocument.document(for: thread)
    #expect(document.contains("data:image/png;base64,"))
    #expect(!document.contains("cid:logo"))
    #expect(document.contains("cid:unfetched"))
    #expect(document.contains("https://tracker.example.test/pixel")) // Retained but blocked by CSP, not regex-sanitized.
}
