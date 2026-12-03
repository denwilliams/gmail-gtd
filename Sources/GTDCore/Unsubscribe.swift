import Foundation

/// A validated external handoff, never a request made by the mail client.
public struct UnsubscribeDestination: Equatable, Sendable {
    public enum Method: Sendable { case web, mailDraft }
    public let method: Method
    public let url: URL
    /// Only the host/address is suitable for confirmation UI; never display/log token-bearing URLs.
    public let displayDestination: String

    private init?(candidate: String) {
        // Foundation may repair malformed URLs. Reject them before asking it to parse.
        guard !candidate.isEmpty, candidate.unicodeScalars.allSatisfy({
            $0.isASCII && $0.value > 32 && $0.value < 127 && !"\\\"<>".unicodeScalars.contains($0)
        }), let decoded = candidate.removingPercentEncoding,
              !decoded.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let components = URLComponents(string: candidate), let url = components.url else { return nil }
        switch components.scheme?.lowercased() {
        case "https":
            guard let host = components.host, Self.isDNSHost(host),
                  components.user == nil, components.password == nil,
                  components.port == nil || components.port == 443,
                  components.fragment == nil else { return nil }
            method = .web
            displayDestination = host.lowercased()
        case "mailto":
            guard components.host == nil, components.fragment == nil,
                  Self.isMailbox(components.path) else { return nil }
            // Do not let a message add other recipients, arbitrary mail headers or attachments.
            var seen: Set<String> = []
            for item in components.queryItems ?? [] {
                let name = item.name.lowercased()
                guard ["subject", "body"].contains(name), seen.insert(name).inserted,
                      item.value != nil else { return nil }
            }
            method = .mailDraft
            displayDestination = components.path
        default: return nil
        }
        self.url = url
    }

    private static func isDNSHost(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.count <= 253, labels.count >= 2,
              let last = labels.last, last.count >= 2,
              last.allSatisfy({ $0.isASCII && $0.isLetter }) else { return false }
        return labels.allSatisfy { label in
            !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-" &&
            label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    private static func isMailbox(_ address: String) -> Bool {
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, isDNSHost(String(parts[1])) else { return false }
        let local = parts[0]
        return !local.isEmpty && local.count <= 64 && local.first != "." && local.last != "." &&
            !local.contains("..") && local.allSatisfy {
                $0.isASCII && ($0.isLetter || $0.isNumber || "._+-".contains($0))
            }
    }

    /// RFC 2369 angle-bracket alternatives. Malformed structure is ignored, not repaired.
    static func parse(_ header: String, allowsWeb: Bool) -> UnsubscribeDestination? {
        let unfolded = header.replacingOccurrences(of: "\r\n[ \t]+", with: " ", options: .regularExpression)
        guard !unfolded.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.subtracting(.init(charactersIn: "\t")).contains($0)
        }) else { return nil }
        var rest = unfolded.trimmingCharacters(in: .whitespaces)
        var destinations: [UnsubscribeDestination] = []
        while !rest.isEmpty {
            guard rest.first == "<", let end = rest.firstIndex(of: ">") else { return nil }
            let candidate = String(rest[rest.index(after: rest.startIndex)..<end])
                .trimmingCharacters(in: .whitespaces)
            if let destination = Self(candidate: candidate), allowsWeb || destination.method != .web {
                destinations.append(destination)
            }
            rest = String(rest[rest.index(after: end)...]).trimmingCharacters(in: .whitespaces)
            if rest.isEmpty { break }
            guard rest.first == "," else { return nil }
            rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
            guard !rest.isEmpty else { return nil }
        }
        return destinations.first { $0.method == .web } ?? destinations.first
    }
}

extension GmailMessage {
    /// Reading/classifying mail only computes availability. No URL is ever opened here.
    public var unsubscribeDestination: UnsubscribeDestination? {
        let headers = payload?.headers ?? []
        let list = headers.filter { $0.name.caseInsensitiveCompare("List-Unsubscribe") == .orderedSame }
        guard list.count == 1 else { return nil }
        // RFC 8058 POST endpoints must not be opened as GET. Even an unrecognised Post value
        // suppresses web handoff conservatively; a separate mailto alternative remains usable.
        let hasPost = headers.contains { $0.name.caseInsensitiveCompare("List-Unsubscribe-Post") == .orderedSame }
        return UnsubscribeDestination.parse(list[0].value, allowsWeb: !hasPost)
    }
}

/// A single-use confirmation snapshot. Only explicit confirmation can invoke the external opener.
public struct UnsubscribeFlow: Sendable {
    public struct Confirmation: Identifiable, Sendable {
        public let id: UUID
        public let destination: UnsubscribeDestination
    }
    public private(set) var pending: Confirmation?
    public init() {}

    public mutating func begin(for message: GmailMessage) {
        pending = message.unsubscribeDestination.map { Confirmation(id: UUID(), destination: $0) }
    }
    public mutating func cancel() { pending = nil }

    public mutating func confirm(_ id: UUID, open: (UnsubscribeDestination) -> Void) {
        guard let confirmation = pending, confirmation.id == id else { return }
        pending = nil
        open(confirmation.destination)
    }
}
