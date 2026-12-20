import CortexStore
import CryptoKit
import Foundation

/// Who may use the API. A browser pairs once with a short-lived, single-use code (shown by CORTEX
/// or `cortex composer link`) and receives a session token; only token hashes are stored, in the
/// database's settings, so any process sharing the database can issue codes and check tokens.
public struct APIAuth {
    public struct Session: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var hash: String
        public var createdAt: Date
        public var lastUsedAt: Date?
    }

    struct Pairing: Codable { var hash: String; var expires: Date }

    static let sessionsKey = "api.sessions"
    static let pairingKey = "api.pairing"
    let store: RecordStore

    public init(store: RecordStore) { self.store = store }

    static func sha(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }

    static func random(_ bytes: Int) -> String {
        var g = SystemRandomNumberGenerator()
        return (0..<bytes).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
    }

    private func load<T: Decodable>(_ key: String) -> [T] {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return ((try? store.setting(key)) ?? nil).flatMap { $0.data(using: .utf8) }.flatMap { try? dec.decode([T].self, from: $0) } ?? []
    }

    private func save<T: Encodable>(_ items: [T], _ key: String) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try store.setSetting(key, String(data: try enc.encode(items), encoding: .utf8))
    }

    /// A single-use code, valid for `ttl` seconds, to put in a Composer link.
    public func pairingCode(ttl: TimeInterval = 300) throws -> String {
        let code = Self.random(16)
        var codes: [Pairing] = load(Self.pairingKey).filter { $0.expires > Date() }
        codes.append(Pairing(hash: Self.sha(code), expires: Date().addingTimeInterval(ttl)))
        try save(codes, Self.pairingKey)
        return code
    }

    /// Exchanges a valid code for a new session token (returned once, never stored).
    public func pair(code: String, name: String) throws -> String? {
        let all: [Pairing] = load(Self.pairingKey)
        let h = Self.sha(code)
        guard all.contains(where: { $0.hash == h && $0.expires > Date() }) else { return nil }
        try save(all.filter { $0.hash != h && $0.expires > Date() }, Self.pairingKey)
        let token = "ctx_" + Self.random(32)
        var sessions: [Session] = load(Self.sessionsKey)
        sessions.append(Session(id: Self.random(6), name: String(name.prefix(80)), hash: Self.sha(token), createdAt: Date()))
        try save(sessions, Self.sessionsKey)
        return token
    }

    public func session(token: String) -> Session? {
        guard token.hasPrefix("ctx_") else { return nil }
        let h = Self.sha(token)
        var sessions: [Session] = load(Self.sessionsKey)
        guard let i = sessions.firstIndex(where: { $0.hash == h }) else { return nil }
        if sessions[i].lastUsedAt.map({ Date().timeIntervalSince($0) > 300 }) ?? true {
            sessions[i].lastUsedAt = Date()
            try? save(sessions, Self.sessionsKey)
        }
        return sessions[i]
    }

    public func sessions() -> [Session] { load(Self.sessionsKey) }

    @discardableResult
    public func revoke(_ id: String) throws -> Bool {
        let all: [Session] = load(Self.sessionsKey)
        let kept = all.filter { $0.id != id && id != "all" }
        try save(kept, Self.sessionsKey)
        return kept.count != all.count
    }
}
