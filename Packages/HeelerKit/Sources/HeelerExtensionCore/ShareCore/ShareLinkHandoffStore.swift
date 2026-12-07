import Foundation

package enum ShareLinkHandoffStoreError: Error, Equatable {
    case invalidURL
}

/// Keeps the shared link in the Keychain; only an opaque ID crosses the URL scheme.
package struct ShareLinkHandoffStore: Sendable {
    package static let service = "dev.bybee.heeler.share-handoff"
    package static let defaultTTL: TimeInterval = 5 * 60
    package static let maxClockSkew: TimeInterval = 60
    package static let maxPendingEntries = 8

    // The app is the only consumer. Serialize read/delete even across store instances.
    private static let lock = NSLock()
    private let secrets: any SecretStore
    private let ttl: TimeInterval

    package init(
        secrets: any SecretStore = KeychainSecretStore(
            service: ShareLinkHandoffStore.service,
            accessGroup: NotificationKeyStore.sharedAccessGroup),
        ttl: TimeInterval = ShareLinkHandoffStore.defaultTTL
    ) {
        self.secrets = secrets
        self.ttl = ttl
    }

    package func stage(_ url: URL, now: Date = Date()) throws -> UUID {
        guard let valid = ShareLink.extractHTTPURL(from: url) else { throw ShareLinkHandoffStoreError.invalidURL }
        return try Self.lock.withLock {
            let pending = prune(now: now)
            if pending.count >= Self.maxPendingEntries {
                let oldest = pending.sorted {
                    if $0.createdAt == $1.createdAt { return $0.account < $1.account }
                    return $0.createdAt < $1.createdAt
                }
                for entry in oldest.prefix(pending.count - Self.maxPendingEntries + 1) {
                    try? secrets.removeSecret(account: entry.account)
                }
            }
            let id = UUID()
            let stored = StoredHandoff(v: 1, url: valid.absoluteString, createdAt: now.timeIntervalSince1970)
            try secrets.write(try JSONEncoder().encode(stored), account: id.uuidString)
            return id
        }
    }

    package func consume(id: UUID, now: Date = Date()) -> URL? {
        Self.lock.withLock {
            let data = try? secrets.read(account: id.uuidString)
            let removed: Void? = try? secrets.removeSecret(account: id.uuidString)
            _ = prune(now: now)
            // Do not deliver an entry that may still be replayable.
            guard let data, removed != nil else { return nil }
            return decode(data, now: now)?.url
        }
    }

    package func remove(id: UUID) {
        Self.lock.withLock {
            try? secrets.removeSecret(account: id.uuidString)
        }
    }

    private func prune(now: Date) -> [(account: String, createdAt: TimeInterval)] {
        guard let entries = try? secrets.readAll() else { return [] }
        return entries.compactMap { account, data in
            guard let id = UUID(uuidString: account), id.uuidString == account,
                let entry = decode(data, now: now)
            else {
                try? secrets.removeSecret(account: account)
                return nil
            }
            return (account, entry.createdAt)
        }
    }

    private func decode(_ data: Data, now: Date) -> (url: URL, createdAt: TimeInterval)? {
        guard let stored = try? JSONDecoder().decode(StoredHandoff.self, from: data), stored.v == 1 else { return nil }
        let age = now.timeIntervalSince1970 - stored.createdAt
        guard age >= -Self.maxClockSkew && age <= ttl,
            let url = ShareLink.validatedURL(from: stored.url)
        else { return nil }
        return (url, stored.createdAt)
    }

    private struct StoredHandoff: Codable {
        let v: Int
        let url: String
        let createdAt: TimeInterval
    }
}
