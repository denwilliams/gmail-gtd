import Foundation

public struct GmailLabel: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let type: String?
}

struct LabelList: Decodable { let labels: [GmailLabel]? }

public struct ThreadRef: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let snippet: String?
    /// Changes whenever the thread does, so a cached copy can be checked without refetching it.
    public let historyId: String?

    public init(id: String, snippet: String?, historyId: String? = nil) {
        self.id = id
        self.snippet = snippet
        self.historyId = historyId
    }

    private enum CodingKeys: String, CodingKey { case id, snippet, historyId }

    /// Gmail sends snippets HTML-escaped (`&#39;`, `&amp;`), so decode them for display.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        snippet = try c.decodeIfPresent(String.self, forKey: .snippet)?.htmlUnescaped
        historyId = try c.decodeIfPresent(String.self, forKey: .historyId)
    }
}

struct ThreadList: Decodable {
    let threads: [ThreadRef]?
    let nextPageToken: String?
    let resultSizeEstimate: Int?
}

struct GmailProfile: Decodable { let emailAddress: String }

/// One page of a thread listing. Pass `nextPageToken` back to get the next page; nil means the end.
public struct ThreadPage: Sendable {
    public let refs: [ThreadRef]
    public let nextPageToken: String?

    public init(refs: [ThreadRef], nextPageToken: String?) {
        self.refs = refs
        self.nextPageToken = nextPageToken
    }
}

public struct GmailThread: Decodable, Sendable, Identifiable {
    public let id: String
    public let historyId: String?
    public let messages: [GmailMessage]?
}

public struct GmailMessage: Decodable, Sendable, Identifiable {
    public let id: String
    public let threadId: String
    public let labelIds: [String]?
    public let snippet: String?
    public let internalDate: String?
    public let payload: Part?

    public struct Part: Decodable, Sendable {
        public let mimeType: String?
        public let headers: [Header]?
        public let body: Body?
        public let parts: [Part]?
    }
    public struct Header: Decodable, Sendable { public let name: String; public let value: String }
    public struct Body: Decodable, Sendable { public let data: String? }

    public func header(_ name: String) -> String? {
        payload?.headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
    public var subject: String { header("Subject") ?? "(no subject)" }
    public var from: String { header("From") ?? "" }

    /// Who sent it, for display: the name without quote marks, or the address when there is no name.
    public var senderName: String { from.displayName }
    public var date: Date? { internalDate.flatMap { Double($0) }.map { Date(timeIntervalSince1970: $0 / 1000) } }
    public var isUnread: Bool { labelIds?.contains("UNREAD") ?? false }

    /// Signals that a message was sent by a machine to many people: an unsubscribe header, bulk
    /// precedence, or a no-reply sender. Real bulk mail almost always carries at least one.
    public var bulkSignals: [String] {
        var signals: [String] = []
        if header("List-Unsubscribe") != nil { signals.append("has an unsubscribe link") }
        if ["bulk", "list", "junk"].contains(header("Precedence")?.lowercased() ?? "") { signals.append("marked as bulk mail") }
        let sender = from.lowercased()
        if ["noreply", "no-reply", "donotreply", "do-not-reply"].contains(where: sender.contains) {
            signals.append("sent from a no-reply address")
        }
        return signals
    }

    /// The original rich body, kept separate from the text used by summaries/classification.
    public var htmlBody: String? {
        guard let payload else { return nil }
        return Self.find("text/html", in: payload)
    }

    /// Best-effort plain text body: prefers text/plain, falls back to tag-stripped text/html.
    public var plainText: String {
        guard let payload else { return snippet?.htmlUnescaped ?? "" }
        // Marketing mail often leaves HTML entities (&zwnj; padding, &amp;) inside the plain-text part too.
        if let text = Self.find("text/plain", in: payload) { return text.htmlUnescaped.tidied }
        if let html = Self.find("text/html", in: payload) { return Self.stripHTML(html).tidied }
        return snippet?.htmlUnescaped ?? ""
    }

    private static func find(_ mime: String, in part: Part) -> String? {
        if part.mimeType == mime, let data = part.body?.data, let decoded = decodeBase64URL(data) { return decoded }
        for child in part.parts ?? [] { if let hit = find(mime, in: child) { return hit } }
        return nil
    }

    static func decodeBase64URL(_ s: String) -> String? {
        var b64 = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        return Data(base64Encoded: b64).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func stripHTML(_ html: String) -> String {
        html.replacingOccurrences(of: "<(style|script)[^>]*>[\\s\\S]*?</\\1>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .htmlUnescaped
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}


extension String {
    /// Decodes the common named entities plus numeric ones (`&#39;`, `&#x27;`).
    public var htmlUnescaped: String {
        guard contains("&") else { return self }
        let named = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'", "&nbsp;": " ",
                     "&rsquo;": "\u{2019}", "&lsquo;": "\u{2018}", "&rdquo;": "\u{201D}", "&ldquo;": "\u{201C}",
                     "&ndash;": "\u{2013}", "&mdash;": "\u{2014}", "&hellip;": "\u{2026}",
                     "&zwnj;": "", "&zwj;": "", "&shy;": "", "&copy;": "\u{A9}", "&reg;": "\u{AE}", "&trade;": "\u{2122}",
                     "&bull;": "\u{2022}", "&middot;": "\u{B7}", "&laquo;": "\u{AB}", "&raquo;": "\u{BB}",
                     "&euro;": "\u{20AC}", "&pound;": "\u{A3}", "&cent;": "\u{A2}", "&deg;": "\u{B0}",
                     "&times;": "\u{D7}", "&rarr;": "\u{2192}", "&larr;": "\u{2190}",
                     "&emsp;": " ", "&ensp;": " ", "&thinsp;": " "]
        var out = ""
        var rest = self[...]
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            rest = rest[amp...]
            guard let semi = rest.prefix(12).firstIndex(of: ";") else { out.append("&"); rest = rest.dropFirst(); continue }
            let entity = String(rest[...semi])
            var replacement = named[entity.lowercased()]
            if replacement == nil, entity.hasPrefix("&#") {
                let digits = entity.dropFirst(2).dropLast()
                let code = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                replacement = code.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            }
            if let replacement { out += replacement; rest = rest[rest.index(after: semi)...] }
            else { out.append("&"); rest = rest.dropFirst() }
        }
        return out + rest
    }
}


// MARK: - Making real-world mail readable

private let invisibleScalars: Set<Unicode.Scalar> = {
    var set = Set<Unicode.Scalar>()
    for range in [0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2064] { for v in range { set.insert(Unicode.Scalar(v)!) } }
    for v in [0xFEFF, 0x00AD, 0x034F, 0x180E] { set.insert(Unicode.Scalar(v)!) }
    return set
}()

extension String {
    /// Removes the zero-width and invisible characters marketing mail pads itself with, tidies each line,
    /// and collapses runs of blank lines.
    public var tidied: String {
        let visible = String(String.UnicodeScalarView(unicodeScalars.filter { !invisibleScalars.contains($0) }))
        let lines = visible.replacingOccurrences(of: "\u{A0}", with: " ")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.joined(separator: "\n")
            .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let urlPattern = #"https?://[^\s<>"')\]]+"#

    /// Long tracking links swamp the on-device model's small context window and say nothing, so they become "[link]".
    public var modelFriendly: String {
        replacingOccurrences(of: Self.urlPattern, with: "[link]", options: .regularExpression)
    }

    /// For display: URLs become clickable, and long ones are shortened to their domain.
    public var linkified: AttributedString {
        var result = AttributedString()
        var rest = self[...]
        while let range = rest.range(of: Self.urlPattern, options: .regularExpression) {
            result += AttributedString(String(rest[..<range.lowerBound]))
            var url = String(rest[range])
            var trailing = ""
            while let last = url.last, ".,;:!?".contains(last) { trailing = String(last) + trailing; url.removeLast() }
            var piece = AttributedString(url.count > 45 ? Self.shortLabel(for: url) : url)
            piece.link = URL(string: url)
            result += piece + AttributedString(trailing)
            rest = rest[range.upperBound...]
        }
        return result + AttributedString(String(rest))
    }

    private static func shortLabel(for url: String) -> String {
        guard let host = URL(string: url)?.host else { return "link" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) + " \u{2197}" : host + " \u{2197}"
    }
}


extension String {
    /// "\"Ann Lee\" <ann@x.com>" becomes "Ann Lee"; a bare address stays as it is.
    public var displayName: String {
        let name = components(separatedBy: " <").first ?? self
        let trimmed = name.trimmingCharacters(in: CharacterSet(charactersIn: "\"' <>"))
        return trimmed.isEmpty ? self : trimmed
    }
}
