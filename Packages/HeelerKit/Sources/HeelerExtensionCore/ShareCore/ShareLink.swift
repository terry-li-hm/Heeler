import Foundation

/// The share extension hands the app one web URL, not a command or a draft.
package enum ShareLink: Sendable {
    package static let scheme = AgentActivityLink.scheme
    package static let host = "share"

    package static let payloadLimit = 64 * 1024
    // \x22 is the double-quote delimiter; apostrophes may appear inside a link.
    private static let proseLink = try? NSRegularExpression(
        pattern: #"(?i)(?:^|(?<open>[\s<(\[\x22'{]))(?<link>https?://[^\s<>\x22]+)"#)

    package static func handoffID(from url: URL, scheme: String = ShareLink.scheme) -> UUID? {
        guard url.absoluteString.utf8.count <= payloadLimit, !hasASCIIControl(url.absoluteString),
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.scheme?.lowercased() == scheme.lowercased(), components.host?.lowercased() == host,
            components.user == nil, components.password == nil, components.port == nil,
            components.fragment == nil, components.path.isEmpty,
            let items = components.queryItems, items.count == 1,
            let item = items.first, item.name == "id", let value = item.value, value.utf8.count == 36
        else { return nil }
        return UUID(uuidString: value)
    }

    package static func handoffURL(for id: UUID, scheme: String = ShareLink.scheme) -> URL? {
        // URLComponents requires a valid scheme before setting the property.
        guard scheme.range(of: #"\A[A-Za-z][A-Za-z0-9+.-]*\z"#, options: .regularExpression) != nil else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = [URLQueryItem(name: "id", value: id.uuidString)]
        guard let handoff = components.url, handoffID(from: handoff, scheme: scheme) == id else { return nil }
        return handoff
    }

    package static func extractHTTPURL(from url: URL) -> URL? {
        httpURL(url.absoluteString)
    }

    package static func validatedURL(from raw: String) -> URL? {
        httpURL(raw)
    }

    package static func extractHTTPURL(from text: String) -> URL? {
        guard text.utf8.count <= payloadLimit, !hasASCIIControl(text, allowingProseWhitespace: true) else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = httpURL(trimmed) { return url }

        var first: URL?
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        proseLink?.enumerateMatches(in: trimmed, range: range) { match, _, stop in
            guard let match, let range = Range(match.range(withName: "link"), in: trimmed) else { return }
            let openedWith = Range(match.range(withName: "open"), in: trimmed).flatMap { trimmed[$0].first }
            guard let url = httpURL(trimProsePunctuation(String(trimmed[range]), openedWith: openedWith)) else { return }
            first = url
            stop.pointee = true
        }
        return first
    }

    package static func extractHTTPURL(from data: Data) -> URL? {
        guard data.count <= payloadLimit else { return nil }
        let text = String(data: data, encoding: .utf8)
            ?? ((data.starts(with: [0xFE, 0xFF]) || data.starts(with: [0xFF, 0xFE]))
                ? String(data: data, encoding: .utf16) : nil)
        if let text {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
            // An XML plist's DTD is a web URL too, but is not the shared link.
            if !["<?", "<!DOCTYPE", "<!--", "<plist"].contains(where: { trimmed.hasPrefix($0) }),
                let url = extractHTTPURL(from: trimmed)
            {
                return url
            }
        }
        switch try? PropertyListSerialization.propertyList(from: data, format: nil) {
        case let value as String:
            return extractHTTPURL(from: value)
        case let values as [String]:
            return values.lazy.compactMap { extractHTTPURL(from: $0) }.first
        default:
            return nil
        }
    }

    package static func readBoundedData(from fileURL: URL, limit: Int = ShareLink.payloadLimit) -> Data? {
        guard limit >= 0 else { return nil }
        do {
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            var result = Data()
            // Read one extra byte to distinguish a complete payload from a truncated one.
            let readLimit = limit == Int.max ? limit : limit + 1
            while result.count < readLimit,
                let chunk = try handle.read(upToCount: min(payloadLimit, readLimit - result.count)), !chunk.isEmpty
            {
                result.append(chunk)
            }
            return result.count <= limit ? result : nil
        } catch {
            return nil
        }
    }

    package static func trimProsePunctuation(_ text: String, openedWith: Character? = nil) -> String {
        let pairs: [Character: Character] = ["(": ")", "[": "]", "{": "}"]
        var balances: [Character: Int] = [")": 0, "]": 0, "}": 0]
        var unmatched: Set<String.Index> = []
        for index in text.indices {
            let character = text[index]
            if let closing = pairs[character] {
                balances[closing, default: 0] += 1
            } else if let balance = balances[character] {
                if balance > 0 { balances[character] = balance - 1 } else { unmatched.insert(index) }
            }
        }
        var end = text.endIndex
        var stripClosingQuote = openedWith == "'"
        while end > text.startIndex {
            let last = text.index(before: end)
            if stripClosingQuote, text[last] == "'" {
                stripClosingQuote = false
            } else if !".,;!?".contains(text[last]), !unmatched.contains(last) {
                break
            }
            end = last
        }
        return String(text[..<end])
    }

    private static func httpURL(_ raw: String) -> URL? {
        guard raw.utf8.count <= payloadLimit, !hasUnsafeRawURLCharacter(raw),
            let decoded = raw.removingPercentEncoding, !hasUnsafeDecodedURLCharacter(decoded),
            let url = URL(string: raw, encodingInvalidCharacters: false),
            let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let host = url.host(percentEncoded: false), !host.isEmpty, !containsWhitespace(host),
            !containsWhitespace(url.user(percentEncoded: false) ?? ""),
            !containsWhitespace(url.password(percentEncoded: false) ?? "")
        else { return nil }
        return url
    }

    private static func containsWhitespace(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.properties.isWhitespace }
    }

    private static func hasUnsafeRawURLCharacter(_ text: String) -> Bool {
        hasASCIIControl(text) || text.unicodeScalars.contains { $0 == "\\" || $0.properties.isWhitespace }
    }

    private static func hasUnsafeDecodedURLCharacter(_ text: String) -> Bool {
        hasASCIIControl(text) || text.unicodeScalars.contains { $0 == "\\" || ($0 != " " && $0.properties.isWhitespace) }
    }

    private static func hasASCIIControl(_ text: String, allowingProseWhitespace: Bool = false) -> Bool {
        text.unicodeScalars.contains { scalar in
            if allowingProseWhitespace, scalar == "\n" || scalar == "\r" || scalar == "\t" { return false }
            return scalar.value < 0x20 || scalar.value == 0x7F
        }
    }
}
