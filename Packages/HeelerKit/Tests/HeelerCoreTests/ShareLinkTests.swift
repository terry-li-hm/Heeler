import Foundation
import HeelerCore
import Testing

@Suite("Share link")
struct ShareLinkTests {
    @Test func handoffRoundTripsOnlyTheID() throws {
        let id = UUID()
        let handoff = try #require(ShareLink.handoffURL(for: id))
        #expect(ShareLink.scheme == AgentActivityLink.scheme)
        #expect(handoff.absoluteString == "heeler://share?id=\(id.uuidString)")
        #expect(ShareLink.handoffID(from: handoff) == id)
    }

    @Test func customSchemeAndHostAreMatchedCaseInsensitively() throws {
        let id = UUID()
        let handoff = try #require(ShareLink.handoffURL(for: id, scheme: "heeler-dev"))
        #expect(ShareLink.handoffID(from: handoff, scheme: "HEELER-DEV") == id)
        #expect(ShareLink.handoffID(from: handoff) == nil)
        let uppercase = try #require(URL(string: "HEELER://SHARE?id=\(id.uuidString.lowercased())"))
        #expect(ShareLink.handoffID(from: uppercase) == id)
    }

    @Test(arguments: ["", "invalid scheme", "1heeler", "heeler:", "heeler\n"])
    func rejectsInvalidSchemes(_ scheme: String) {
        #expect(ShareLink.handoffURL(for: UUID(), scheme: scheme) == nil)
    }

    @Test func rejectsMalformedHandoffs() throws {
        let id = UUID().uuidString
        let oversized = String(repeating: "x", count: ShareLink.payloadLimit)
        for raw in [
            "other://share?id=\(id)", "heeler://agent?id=\(id)",
            "heeler://user@share?id=\(id)", "heeler://user:pass@share?id=\(id)",
            "heeler://share:123?id=\(id)", "heeler://share/?id=\(id)",
            "heeler://share?id=\(id)#fragment", "heeler://share?id=\(id)#",
            "heeler://share", "heeler://share?id", "heeler://share?id=",
            "heeler://share?id=\(id)&id=\(id)", "heeler://share?id=\(id)&extra=one",
            "heeler://share?ID=\(id)", "heeler://share?id=not-a-UUID", "heeler://share?id=%20\(id)",
            "heeler://share?id=\(id)%0A", "heeler://share?id=\(id)\(oversized)",
            "heeler://share?id=https://example.com", "heeler://share?url=https://example.com",
        ] {
            let handoff = try #require(URL(string: raw))
            #expect(ShareLink.handoffID(from: handoff) == nil)
        }
        let oversizedScheme = try #require(URL(string: "\(oversized)://share?id=\(id)"))
        #expect(ShareLink.handoffID(from: oversizedScheme, scheme: oversized) == nil)
    }

    @Test func preservesEncodedSpacesInPathQueryAndFragment() throws {
        let raw = "https://example.org/Meeting%20Notes?q=a%20b#sec%201"
        let url = try #require(URL(string: raw, encodingInvalidCharacters: false))
        #expect(ShareLink.validatedURL(from: raw)?.absoluteString == raw)
        #expect(ShareLink.extractHTTPURL(from: url)?.absoluteString == raw)
        #expect(ShareLink.extractHTTPURL(from: "Share <\(raw)>.")?.absoluteString == raw)
    }

    @Test(arguments: [
        "ftp://example.com", "https:///no-host", "https://example.org/Meeting Notes",
        "https://example.org/a?q=a b", "https://example.org/a#sec 1", "https://exa%20mple.org/a",
        "https://user%20name@example.org/a", "https://user:p%20ass@example.org/a",
        "https://example.org/%00", "https://example.org/%09", "https://example.org/%0A",
        "https://example.org/%0D", "https://example.org/%7F", "https://example.org/%5C",
        "https://example.org/%zz", "https://example.org/%C2%A0", "https://example.org/a\u{00A0}b",
    ])
    func rejectsMalformedWebURLs(_ raw: String) {
        #expect(ShareLink.validatedURL(from: raw) == nil)
        if let url = URL(string: raw, encodingInvalidCharacters: false) {
            #expect(ShareLink.extractHTTPURL(from: url) == nil)
        }
    }

    @Test func findsTheFirstValidURLInMultilineText() {
        #expect(ShareLink.extractHTTPURL(from: "   https://example.com/a\t\n")?.absoluteString == "https://example.com/a")
        let prose = "A post\r\n\t<https://bad.test/%0A> (HTTPS://example.com/path_(name)). Then https://other.test"
        #expect(ShareLink.extractHTTPURL(from: prose)?.absoluteString == "HTTPS://example.com/path_(name)")
        #expect(ShareLink.extractHTTPURL(from: "See [https://[::1]/a].")?.absoluteString == "https://[::1]/a")
        #expect(ShareLink.trimProsePunctuation("https://example.com/a[b]{c}(d)]});!?") == "https://example.com/a[b]{c}(d)")
    }

    @Test func preservesInteriorApostrophesInProse() {
        let article = "https://example.org/wiki/O'Brien"
        #expect(ShareLink.extractHTTPURL(from: "Please share \(article)")?.absoluteString == article)
        #expect(ShareLink.extractHTTPURL(from: "See '\(article)'")?.absoluteString == article)
        #expect(ShareLink.extractHTTPURL(from: "See '\(article)'.")?.absoluteString == article)
        #expect(ShareLink.extractHTTPURL(from: "See '\(article).'")?.absoluteString == article)
        #expect(ShareLink.extractHTTPURL(from: "Check 'https://example.org/path.'")?.absoluteString == "https://example.org/path")
        #expect(ShareLink.extractHTTPURL(from: "Look at \(article).")?.absoluteString == article)
        #expect(ShareLink.trimProsePunctuation("\(article)'.") == "\(article)'")
        #expect(ShareLink.trimProsePunctuation("\(article)''.", openedWith: "'") == "\(article)'")
    }

    @Test func ignoresNestedLinksAndRejectsControlsInText() {
        #expect(ShareLink.extractHTTPURL(from: "See heeler://share?url=https://example.com") == nil)
        #expect(ShareLink.extractHTTPURL(from: "nothttps://example.com") == nil)
        #expect(ShareLink.extractHTTPURL(from: "Post\u{0} https://example.com") == nil)
        #expect(ShareLink.extractHTTPURL(from: "Post\u{7F} https://example.com") == nil)
        #expect(ShareLink.extractHTTPURL(from: "Post https://example.com/a\\b") == nil)
    }

    @Test func capsTextAndDataAt64KiB() {
        let url = "https://example.com"
        let text = String(repeating: "x", count: 64 * 1024 - url.utf8.count - 1) + " " + url
        #expect(ShareLink.extractHTTPURL(from: text)?.absoluteString == url)
        #expect(ShareLink.extractHTTPURL(from: Data(text.utf8))?.absoluteString == url)
        #expect(ShareLink.extractHTTPURL(from: text + " ") == nil)
        #expect(ShareLink.extractHTTPURL(from: Data((text + " ").utf8)) == nil)
    }

    @Test func capsDirectURLsAt64KiB() throws {
        let prefix = "https://example.org/"
        let raw = prefix + String(repeating: "a", count: ShareLink.payloadLimit - prefix.utf8.count)
        let url = try #require(URL(string: raw, encodingInvalidCharacters: false))
        let oversize = try #require(URL(string: raw + "b", encodingInvalidCharacters: false))
        #expect(ShareLink.extractHTTPURL(from: url)?.absoluteString == raw)
        #expect(ShareLink.extractHTTPURL(from: oversize) == nil)
    }

    @Test func readsFilesOnlyUpToTheLimit() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("attachment")
        #expect(ShareLink.readBoundedData(from: file) == nil)
        try Data().write(to: file)
        #expect(ShareLink.readBoundedData(from: file, limit: 0) == Data())
        #expect(ShareLink.readBoundedData(from: file, limit: -1) == nil)
        let limit = ShareLink.payloadLimit
        for count in [limit, limit + 1, limit * 2] {
            let data = Data(repeating: 0x61, count: count)
            try data.write(to: file)
            #expect(ShareLink.readBoundedData(from: file) == (count == limit ? data : nil))
        }
    }

    @Test func extractsUTF8() {
        let data = Data("A link\nhttps://example.com".utf8)
        #expect(ShareLink.extractHTTPURL(from: data)?.absoluteString == "https://example.com")
    }

    @Test(arguments: [String.Encoding.utf16BigEndian, .utf16LittleEndian])
    func extractsBOMPrefixedUTF16(_ encoding: String.Encoding) throws {
        let text = "A link\nhttps://example.com"
        let bytes = try #require(text.data(using: encoding))
        var data = Data(encoding == .utf16BigEndian ? [0xFE, 0xFF] : [0xFF, 0xFE])
        data.append(bytes)
        #expect(ShareLink.extractHTTPURL(from: data)?.absoluteString == "https://example.com")
        #expect(ShareLink.extractHTTPURL(from: bytes) == nil)
    }

    @Test(arguments: [PropertyListSerialization.PropertyListFormat.xml, .binary])
    func readsPlistStringAndArray(_ format: PropertyListSerialization.PropertyListFormat) throws {
        for value: Any in ["See https://example.com", ["No link", "https://example.com", "https://other.test"]] {
            let data = try PropertyListSerialization.data(fromPropertyList: value, format: format, options: 0)
            #expect(ShareLink.extractHTTPURL(from: data)?.absoluteString == "https://example.com")
        }
    }

    @Test func ignoresTheXMLPlistDTDAndUnsupportedPlistContent() throws {
        let noLink = try PropertyListSerialization.data(fromPropertyList: "No link", format: .xml, options: 0)
        #expect(ShareLink.extractHTTPURL(from: noLink) == nil)
        let dictionary = try PropertyListSerialization.data(
            fromPropertyList: ["link": "https://example.com"], format: .xml, options: 0)
        #expect(ShareLink.extractHTTPURL(from: dictionary) == nil)
        #expect(ShareLink.extractHTTPURL(from: Data("\u{FEFF}  <!-- https://example.com -->".utf8)) == nil)
    }
}

@Suite("Share link handoff store")
struct ShareLinkHandoffStoreTests {
    private let now = Date(timeIntervalSince1970: 1_000)

    @Test func consumesOnlyOnceAndCanRemoveUnusedHandoffs() throws {
        let secrets = VolatileSecretStore()
        let store = ShareLinkHandoffStore(secrets: secrets)
        let url = try sampleURL()
        let id = try store.stage(url, now: now)
        #expect(store.consume(id: id, now: now)?.absoluteString == url.absoluteString)
        #expect(store.consume(id: id, now: now) == nil)

        let unused = try store.stage(url, now: now)
        store.remove(id: unused)
        #expect(store.consume(id: unused, now: now) == nil)
        #expect(try secrets.readAll().isEmpty)
    }

    @Test(arguments: [ShareLinkHandoffStore.defaultTTL + 1, -ShareLinkHandoffStore.maxClockSkew - 1])
    func rejectsAndRemovesExpiredOrTooFarFutureHandoffs(_ age: TimeInterval) throws {
        let secrets = VolatileSecretStore()
        let store = ShareLinkHandoffStore(secrets: secrets)
        let id = try store.stage(sampleURL(), now: now)
        #expect(store.consume(id: id, now: now.addingTimeInterval(age)) == nil)
        #expect(try secrets.read(account: id.uuidString) == nil)
    }

    @Test(arguments: [ShareLinkHandoffStore.defaultTTL, -ShareLinkHandoffStore.maxClockSkew])
    func acceptsFreshnessBoundaries(_ age: TimeInterval) throws {
        let store = ShareLinkHandoffStore(secrets: VolatileSecretStore())
        let url = try sampleURL()
        let id = try store.stage(url, now: now)
        #expect(store.consume(id: id, now: now.addingTimeInterval(age)) == url)
    }

    @Test func stagingAndConsumingPruneExpiredAndCorruptEntries() throws {
        let secrets = VolatileSecretStore()
        let store = ShareLinkHandoffStore(secrets: secrets, ttl: 10)
        let url = try sampleURL()
        let expired = try store.stage(url, now: now.addingTimeInterval(-11))
        let corrupt = UUID()
        try secrets.write(Data("not JSON".utf8), account: corrupt.uuidString)
        let fresh = try store.stage(url, now: now)
        #expect(try secrets.read(account: expired.uuidString) == nil)
        #expect(try secrets.read(account: corrupt.uuidString) == nil)

        let later = try store.stage(url, now: now.addingTimeInterval(8))
        try secrets.write(Data("not JSON".utf8), account: corrupt.uuidString)
        #expect(store.consume(id: later, now: now.addingTimeInterval(11)) == url)
        #expect(try secrets.read(account: fresh.uuidString) == nil)
        #expect(try secrets.read(account: corrupt.uuidString) == nil)
    }

    @Test func evictsTheOldestHandoffAndBreaksTiesByAccount() throws {
        let secrets = VolatileSecretStore()
        let store = ShareLinkHandoffStore(secrets: secrets)
        let url = try sampleURL()
        let limit = ShareLinkHandoffStore.maxPendingEntries
        let initial = try (0..<limit).map { offset in
            try store.stage(url, now: now.addingTimeInterval(Double(offset / 2)))
        }
        let evicted = try #require(initial.prefix(2).map(\.uuidString).min())
        let latest = try store.stage(url, now: now.addingTimeInterval(Double(limit)))
        let remaining = try secrets.readAll()
        #expect(remaining.count == limit)
        #expect(Set(remaining.keys) == Set(initial.map(\.uuidString)).subtracting([evicted]).union([latest.uuidString]))
    }

    @Test func rejectsNonHTTPAndOversizeURLsOnStage() throws {
        let store = ShareLinkHandoffStore(secrets: VolatileSecretStore())
        let oversize = "https://example.org/" + String(repeating: "x", count: ShareLink.payloadLimit)
        for raw in ["file:///tmp/example", oversize] {
            let url = try #require(URL(string: raw))
            #expect(throws: ShareLinkHandoffStoreError.invalidURL) { try store.stage(url, now: now) }
        }
    }

    @Test func rejectsAndRemovesCorruptOrProseOnlyRecords() throws {
        let secrets = VolatileSecretStore()
        let store = ShareLinkHandoffStore(secrets: secrets)
        for raw in [
            "not JSON",
            #"{"v":1,"url":"See https://example.org/a","createdAt":1000}"#,
            #"{"v":2,"url":"https://example.org/a","createdAt":1000}"#,
        ] {
            let id = UUID()
            try secrets.write(Data(raw.utf8), account: id.uuidString)
            #expect(store.consume(id: id, now: now) == nil)
            #expect(try secrets.read(account: id.uuidString) == nil)
        }
    }

    private func sampleURL() throws -> URL {
        try #require(URL(string: "https://example.org/Meeting%20Notes?q=a%20b#sec%201"))
    }
}
