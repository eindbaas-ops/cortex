import CortexDomain
import CortexStore
import Foundation
import Security

public enum PublishMode: String, Codable, Sendable, CaseIterable {
    /// Writes the payload to the Outbox folder instead of sending it. The default until an endpoint is set up.
    case dryRun = "dry-run"
    case live

    public var title: String { self == .dryRun ? "Dry run (write to Outbox)" : "Live (send to n8n)" }
}

/// Where and how to publish. The secret (token) is stored in the Keychain, never in the database.
public struct PublisherConfig: Codable, Hashable, Sendable {
    public var mode: PublishMode = .dryRun
    public var endpoint = ""
    /// Header that carries the credential, e.g. `Authorization` (with scheme `Bearer`) or `X-N8N-Key` (no scheme).
    public var authHeader = "Authorization"
    public var authScheme = "Bearer"
    public var maxAttempts = 3
    public var timeout: Double = 30

    public init() {}

    static let settingsKey = "publishing.config"

    public static func load(from store: RecordStore) -> PublisherConfig {
        (try? store.setting(settingsKey)).flatMap { $0?.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode(PublisherConfig.self, from: $0) } ?? PublisherConfig()
    }

    public func save(to store: RecordStore) throws {
        try store.setSetting(Self.settingsKey, String(data: try JSONEncoder().encode(self), encoding: .utf8))
    }

    /// HTTPS, or plain HTTP to this Mac only (for a local n8n or the mock server).
    public var endpointURL: URL? {
        guard let url = URL(string: endpoint.trimmingCharacters(in: .whitespaces)), let host = url.host else { return nil }
        if url.scheme == "https" { return url }
        if url.scheme == "http", ["localhost", "127.0.0.1", "::1"].contains(host) { return url }
        return nil
    }
}

/// Credentials for the publishing webhook, in the login Keychain.
public enum Keychain {
    /// Test builds (bundle id ending in `.test`) keep their credentials apart from the real ones.
    public static var service: String {
        if let s = ProcessInfo.processInfo.environment["CORTEX_KEYCHAIN_SERVICE"], !s.isEmpty { return s }
        return Bundle.main.bundleIdentifier?.hasSuffix(".test") == true ? "local.cortex.publishing.test" : "local.cortex.publishing"
    }

    public static func set(_ secret: String, account: String = "n8n") throws {
        delete(account: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(secret.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked,
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw PublicationError.failed("Keychain error \(status)") }
    }

    public static func get(account: String = "n8n") -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    public static func delete(account: String = "n8n") -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        return SecItemDelete(query as CFDictionary) == errSecSuccess
    }
}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    public init() {}
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw PublicationError.failed("No HTTP response") }
        return (data, http)
    }
}

public struct PublishResult: Sendable {
    public enum Outcome: Sendable, Equatable {
        case dryRun(URL)
        /// Convergency confirmed it stored this revision.
        case published(url: String?)
        /// n8n accepted it, but Convergency has not (yet) confirmed storing it.
        case awaitingConfirmation(String)
        case alreadyPublished
    }
    public var outcome: Outcome
    public var revision: Int
    public var attempts: Int
}

/// Sends an approved manuscript to n8n (or the Outbox in dry-run mode).
///
/// - Requires the SHA-256 of the payload the person saw in the preview; refuses if it differs.
/// - Idempotent: the `Idempotency-Key` header is derived from article, revision and content, and a
///   key that already succeeded is never sent again.
/// - Retries network errors, 429 and 5xx with exponential backoff; other 4xx fail at once.
public final class Publisher {
    /// After n8n answers 2xx: the publication counts as Published only when Convergency confirms it.
    /// 1. With a status client: ask Convergency for the receipt of this idempotency key (`persisted`).
    /// 2. Otherwise: accept a Convergency receipt passed back by n8n, if it matches exactly.
    /// 3. Otherwise: record the delivery as awaiting confirmation; `Reconciler` settles it later.
    func settle(_ id: RecordID, prepared: PreparedPublication, response data: Data, status: Int, attempt: Int) async throws -> PublishResult {
        let p = prepared.payload
        let reconciler = Reconciler(store: store, client: convergency)
        let forwarded = ConvergencyReceipt.parse(data)
        func confirm(_ r: ConvergencyReceipt, persisted: Bool, via: String) throws -> PublishResult {
            try reconciler.confirm(id, receipt: r, persisted: persisted, via: via, title: p.title, slug: p.slug,
                                   abstract: p.abstract, idempotencyKey: p.idempotencyKey)
            return PublishResult(outcome: .published(url: r.url), revision: p.revision, attempts: attempt)
        }
        try store.markAwaitingConfirmation(id, revisionNumber: p.revision, idempotencyKey: p.idempotencyKey, sha256: prepared.sha256)
        try store.addPublicationEvent(PublicationEvent(recordID: id, revisionNumber: p.revision, action: "delivered", mode: config.mode.rawValue,
                                                       idempotencyKey: p.idempotencyKey, payloadSHA256: prepared.sha256,
                                                       httpStatus: status, message: forwarded.map { "n8n returned Convergency receipt \($0.receiptID)" }
                                                           ?? "n8n accepted the request; waiting for Convergency to confirm."))
        if convergency.canCheckStatus {
            if let r = try? await convergency.status(idempotencyKey: p.idempotencyKey),
               r.matches(articleID: p.articleID, revision: p.revision, sha256: prepared.sha256), r.persisted == true {
                return try confirm(r, persisted: true, via: "status endpoint")
            }
        } else if let r = forwarded, r.matches(articleID: p.articleID, revision: p.revision, sha256: prepared.sha256) {
            return try confirm(r, persisted: false, via: "n8n response")
        }
        return PublishResult(outcome: .awaitingConfirmation(
            "n8n accepted revision \(p.revision), but Convergency has not confirmed storing it yet. It stays Approved until it does; check again with Reconcile."),
                             revision: p.revision, attempts: attempt)
    }

    public let store: RecordStore
    public var config: PublisherConfig
    public var transport: HTTPTransport
    public var secret: () -> String?
    public var sleep: (Double) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    public var outbox: URL
    /// Confirms with Convergency itself. Without a status URL and token, only a matching receipt
    /// passed back by n8n can confirm a publication.
    public var convergency: ConvergencyClient

    public init(store: RecordStore, config: PublisherConfig? = nil, transport: HTTPTransport = URLSessionTransport(),
                secret: @escaping () -> String? = { Keychain.get() }, convergency: ConvergencyClient? = nil) {
        self.store = store
        self.convergency = convergency ?? ConvergencyClient(config: .load(from: store), transport: transport)
        self.config = config ?? PublisherConfig.load(from: store)
        self.transport = transport
        self.secret = secret
        outbox = store.supportDirectory.appendingPathComponent("Outbox", isDirectory: true)
    }

    public func publish(_ id: RecordID, confirmedSHA256: String) async throws -> PublishResult {
        let prepared = try PublicationService(store: store).prepare(id)
        guard prepared.sha256 == confirmedSHA256 else { throw PublicationError.changedSincePreview }
        let p = prepared.payload
        func event(_ action: String, status: Int? = nil, _ message: String) throws {
            try store.addPublicationEvent(PublicationEvent(recordID: id, revisionNumber: p.revision, action: action,
                                                           mode: config.mode.rawValue, idempotencyKey: p.idempotencyKey,
                                                           payloadSHA256: prepared.sha256, httpStatus: status, message: message))
        }

        if try store.publishedEvent(idempotencyKey: p.idempotencyKey) != nil {
            try event("skipped", "Already published with this idempotency key; nothing sent.")
            return PublishResult(outcome: .alreadyPublished, revision: p.revision, attempts: 0)
        }

        switch config.mode {
        case .dryRun:
            try FileManager.default.createDirectory(at: outbox, withIntermediateDirectories: true)
            let file = outbox.appendingPathComponent("\(p.slug)-r\(p.revision)-\(prepared.sha256.prefix(8)).json")
            try prepared.json.write(to: file, options: .atomic)
            try event("dry-run", "Written to \(file.path)")
            return PublishResult(outcome: .dryRun(file), revision: p.revision, attempts: 0)

        case .live:
            guard let url = config.endpointURL else {
                throw PublicationError.notConfigured("Set an HTTPS webhook URL in Publishing Settings (plain HTTP only for localhost).")
            }
            guard let token = secret(), !token.isEmpty else {
                throw PublicationError.notConfigured("No webhook credential in the Keychain. Add it in Publishing Settings.")
            }
            var request = URLRequest(url: url, timeoutInterval: config.timeout)
            request.httpMethod = "POST"
            request.httpBody = prepared.json
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(p.idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
            request.setValue(p.schema, forHTTPHeaderField: "X-Cortex-Schema")
            request.setValue(prepared.sha256, forHTTPHeaderField: "X-Cortex-Payload-SHA256")
            let scheme = config.authScheme.trimmingCharacters(in: .whitespaces)
            request.setValue(scheme.isEmpty ? token : "\(scheme) \(token)",
                             forHTTPHeaderField: config.authHeader.isEmpty ? "Authorization" : config.authHeader)

            var lastError = ""
            let attempts = max(1, config.maxAttempts)
            for attempt in 1...attempts {
                do {
                    let (data, response) = try await transport.send(request)
                    let body = String(data: data.prefix(500), encoding: .utf8) ?? ""
                    switch response.statusCode {
                    case 200..<300:
                        return try await settle(id, prepared: prepared, response: data, status: response.statusCode,
                                                attempt: attempt)
                    case 429, 500..<600:
                        lastError = "HTTP \(response.statusCode) \(body)"
                    default:
                        try event("failed", status: response.statusCode, body)
                        throw PublicationError.rejected(status: response.statusCode, message: body)
                    }
                } catch let e as PublicationError {
                    throw e
                } catch {
                    lastError = error.localizedDescription
                }
                if attempt < attempts { await sleep(pow(2, Double(attempt - 1))) }
            }
            try event("failed", "Gave up after \(attempts) attempts: \(lastError)")
            throw PublicationError.failed("\(lastError) (after \(attempts) attempts). It is safe to retry: the endpoint will see the same idempotency key.")
        }
    }
}
