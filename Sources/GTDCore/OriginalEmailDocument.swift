import Foundation

/// A local-only preview. Each rich message is sandboxed so its CSS cannot restyle the
/// thread headers or other messages. This is NOT a sanitizer: WebKit must also disable
/// content JavaScript and enforce the navigation policy in OriginalEmailPreview.
public enum OriginalEmailDocument {
    public static func document(for thread: GmailThread) -> String {
        document(messages: thread.messages ?? [], subject: thread.messages?.last?.subject ?? "", includesHeaders: true)
    }

    /// Body-only document for native per-message headers and confirmed unsubscribe controls.
    public static func document(for message: GmailMessage) -> String {
        document(messages: [message], subject: "", includesHeaders: false)
    }

    private static func document(messages: [GmailMessage], subject: String, includesHeaders: Bool) -> String {
        let messages = messages.enumerated().map { index, message in
            let body: String
            if let html = message.htmlBody, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let isolated = """
                <!doctype html><html><head>\(policy(frames: "'none'"))
                <meta name="color-scheme" content="light">
                <style>
                :root { color-scheme: only light !important; }
                html, body { background: #fff !important; color: #111 !important;
                    min-height: 0 !important; height: auto !important; }
                body { margin: 0; font: 16px -apple-system, sans-serif; overflow-wrap: anywhere; }
                img { max-width: 100%; height: auto; }
                </style></head><body>\(embeddingImages(in: html, message: message))</body></html>
                """
                body = "<iframe title=\"Message \(index + 1)\" sandbox=\"allow-same-origin\" data-email-html=\"\(escape(isolated))\"></iframe>"
            } else {
                body = "<pre>\(escape(message.plainText))</pre>"
            }
            guard includesHeaders else { return body }
            let date = message.date.map { "<p class=\"date\">\(escape($0.formatted()))</p>" } ?? ""
            return "<section><h2>\(escape(message.from))</h2>\(date)\(body)</section>"
        }.joined(separator: "\n")
        return """
        <!doctype html><html><head>\(policy(frames: "'self' about:"))
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="light">
        <style>
        :root { color-scheme: only light; background: #fff; color: #111; }
        body { margin: 0; padding: \(includesHeaders ? "20px" : "0"); font: 16px -apple-system, sans-serif; }
        h1 { font-size: 24px; margin: 0 0 24px; overflow-wrap: anywhere; }
        h2 { font-size: 16px; margin: 0 0 6px; overflow-wrap: anywhere; }
        section { margin-bottom: 28px; }
        .date, .privacy { color: #555; font-size: 13px; }
        .date { margin: 0 0 12px; }
        iframe { display: block; width: 100%; border: 0; }
        pre { white-space: pre-wrap; overflow-wrap: anywhere; font: inherit; margin: 0; }
        </style></head><body>
        \(includesHeaders ? "<h1>\(escape(subject))</h1><p class=\"privacy\">Remote content is blocked for privacy. Use Open in Gmail to view external images.</p>" : "")
        \(messages)
        </body></html>
        """
    }

    private static func embeddingImages(in html: String, message: GmailMessage) -> String {
        // Some inline MIME images arrive with body data; attachmentId-only parts are
        // deliberately not fetched. Raster formats only, and never file or remote URLs.
        var images: [String: String] = [:]
        func collect(_ part: GmailMessage.Part) {
            if let mime = part.mimeType?.lowercased(),
               ["image/png", "image/jpeg", "image/gif", "image/webp"].contains(mime),
               let id = part.headers?.first(where: { $0.name.lowercased() == "content-id" })?.value,
               let encoded = part.body?.data {
                var base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                while base64.count % 4 != 0 { base64 += "=" }
                if let data = Data(base64Encoded: base64) {
                    images[id.trimmingCharacters(in: CharacterSet(charactersIn: "<> \r\n"))] = "data:\(mime);base64,\(data.base64EncodedString())"
                }
            }
            for child in part.parts ?? [] { collect(child) }
        }
        if let payload = message.payload { collect(payload) }
        guard !images.isEmpty else { return html }
        let pattern = #"(?i)cid:([^\s\"'<>]+)"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return html }
        var result = html
        for match in expression.matches(in: html, range: NSRange(html.startIndex..., in: html)).reversed() {
            guard let idRange = Range(match.range(at: 1), in: html),
                  let range = Range(match.range, in: result) else { continue }
            let id = String(html[idRange]).htmlUnescaped
            if let image = images[id.removingPercentEncoding ?? id] { result.replaceSubrange(range, with: image) }
        }
        return result
    }

    private static func policy(frames: String) -> String {
        // The first policy in each document cannot be loosened by policies in email HTML.
        // No network, scripts, forms, plugins, nested frames, fonts or CSS imports. Only
        // inline styles and embedded data images are allowed; no Gmail credentials enter WebKit.
        """
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'none'; style-src 'unsafe-inline'; img-src data:; frame-src \(frames); base-uri 'none'; form-action 'none'">
        """
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
