import CortexDomain
import CortexStore
import Foundation

/// Where CORTEX reads Convergency's state. Kept apart from the n8n webhook: n8n carries payloads,
/// while confirmation always comes from Convergency itself. Moving to the Azure API later only
/// changes these two URLs and the status token.
public struct ConvergencyConfig: Codable, Hashable, Sendable {
    /// The ingestion host, e.g. `https://ingest.example.org`. Status routes live under `/ingest/v1/`.
    public var statusBaseURL = ""
    /// The public site, e.g. `https://convergency.example.org`. Read without credentials.
    public var publicBaseURL = ""
    public var timeout: Double = 20

    public init(statusBaseURL: String = "", publicBaseURL: String = "") {
        self.statusBaseURL = statusBaseURL
        self.publicBaseURL = publicBaseURL
    }

    static let settingsKey = "convergency.config"
    /// Keychain account for the read-only status token (ASTRA_STATUS_TOKEN on the Convergency side).
    public static let keychainAccount = "convergency-status"

    public static func load(from store: RecordStore) -> ConvergencyConfig {
        (try? store.setting(settingsKey)).flatMap { $0?.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode(ConvergencyConfig.self, from: $0) } ?? ConvergencyConfig()
    }

    public func save(to store: RecordStore) throws {
        try store.setSetting(Self.settingsKey, String(data: try JSONEncoder().encode(self), encoding: .utf8))
    }

    static func url(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespaces)), let host = url.host else { return nil }
        if url.scheme == "https" { return url }
        if url.scheme == "http", ["localhost", "127.0.0.1", "::1"].contains(host) { return url }
        return nil
    }

    public var statusURL: URL? { Self.url(statusBaseURL) }
    public var publicURL: URL? { Self.url(publicBaseURL) }
}

/// A receipt as Convergency returns it.
public struct ConvergencyReceipt: Decodable, Hashable, Sendable {
    public var receiptID: String
    public var schema: String
    public var subject: String
    public var revision: Int
    public var payloadSHA256: String
    public var status: String
    public var url: String
    public var receivedAt: String
    /// Only the status routes report this; a POST response leaves it nil.
    public var persisted: Bool?

    enum CodingKeys: String, CodingKey {
        case receiptID = "receipt_id", schema, subject, revision, payloadSHA256 = "payload_sha256", status, url
        case receivedAt = "received_at", persisted
    }

    public static func parse(_ data: Data) -> ConvergencyReceipt? {
        try? JSONDecoder().decode(ConvergencyReceipt.self, from: data)
    }

    /// True when this receipt is for exactly what was sent: same article, revision and bytes.
    public func matches(articleID: String, revision: Int, sha256: String) -> Bool {
        subject == articleID && self.revision == revision && payloadSHA256 == sha256
            && ["published", "duplicate"].contains(status)
    }
}

public struct ConvergencyArticleState: Decodable, Hashable, Sendable {
    public var articleID: String
    public var slug: String
    public var revision: Int
    public var payloadSHA256: String?
    public var url: String
    public var receipts: [ConvergencyReceipt]

    enum CodingKeys: String, CodingKey {
        case articleID = "article_id", slug, revision, payloadSHA256 = "payload_sha256", url, receipts
    }
}

/// Reads Convergency: status routes (authenticated, read-only token) and the public article list.
public struct ConvergencyClient {
    public var config: ConvergencyConfig
    public var transport: HTTPTransport
    public var token: () -> String?

    public init(config: ConvergencyConfig, transport: HTTPTransport = URLSessionTransport(),
                token: @escaping () -> String? = { Keychain.get(account: ConvergencyConfig.keychainAccount) }) {
        self.config = config
        self.transport = transport
        self.token = token
    }

    public var canCheckStatus: Bool { config.statusURL != nil && !(token() ?? "").isEmpty }

    private func get(_ url: URL, authenticated: Bool) async throws -> (Data, Int) {
        var request = URLRequest(url: url, timeoutInterval: config.timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if authenticated {
            guard let t = token(), !t.isEmpty else {
                throw PublicationError.notConfigured("No Convergency status token in the Keychain. Add it in Publishing Settings.")
            }
            request.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await transport.send(request)
        return (data, response.statusCode)
    }

    private func statusRoute(_ path: String, query: [URLQueryItem] = []) throws -> URL {
        guard let base = config.statusURL else {
            throw PublicationError.notConfigured("Set the Convergency status URL in Publishing Settings (HTTPS, or HTTP on this Mac).")
        }
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query }
        return c.url!
    }

    /// The receipt stored for an idempotency key, or nil if Convergency never stored it.
    public func status(idempotencyKey: String) async throws -> ConvergencyReceipt? {
        let (data, code) = try await get(try statusRoute("ingest/v1/status", query: [.init(name: "idempotency_key", value: idempotencyKey)]),
                                         authenticated: true)
        switch code {
        case 200: return ConvergencyReceipt.parse(data)
        case 404: return nil
        default: throw PublicationError.rejected(status: code, message: String(data: data.prefix(300), encoding: .utf8) ?? "")
        }
    }

    public func article(_ articleID: String) async throws -> ConvergencyArticleState? {
        let (data, code) = try await get(try statusRoute("ingest/v1/articles/\(articleID)"), authenticated: true)
        switch code {
        case 200: return try JSONDecoder().decode(ConvergencyArticleState.self, from: data)
        case 404: return nil
        default: throw PublicationError.rejected(status: code, message: String(data: data.prefix(300), encoding: .utf8) ?? "")
        }
    }

    /// Every article on the public site (public API; no credentials).
    public func publicArticles() async throws -> [PublicArticle] {
        guard let base = config.publicURL else {
            throw PublicationError.notConfigured("Set the Convergency public site URL in Publishing Settings.")
        }
        let (data, code) = try await get(base.appendingPathComponent("api/articles"), authenticated: false)
        guard code == 200 else { throw PublicationError.rejected(status: code, message: "Could not read the public article list.") }
        struct List: Decodable { var articles: [Card] }
        struct Card: Decodable {
            var id: String, slug: String, title: String, abstract: String?, revision: Int
            var first_published_at: String?, demonstration: Bool?, url: String?
        }
        let root = base.absoluteString.hasSuffix("/") ? String(base.absoluteString.dropLast()) : base.absoluteString
        return try JSONDecoder().decode(List.self, from: data).articles.map {
            PublicArticle(articleID: $0.id, title: $0.title, slug: $0.slug,
                          url: ($0.url ?? "").hasPrefix("/") ? root + ($0.url ?? "") : ($0.url ?? ""),
                          abstract: $0.abstract ?? "", revision: $0.revision, publishedAt: $0.first_published_at ?? "",
                          demonstration: $0.demonstration ?? false)
        }
    }
}

public struct ReconcileOutcome: Sendable, Equatable {
    public enum State: String, Sendable { case confirmed, stillWaiting, notConfigured }
    public var recordID: RecordID
    public var state: State
    public var message: String
}

public struct ImportOutcome: Sendable, Equatable {
    public var created = 0
    public var updated = 0
    public var demonstration = 0
    public var linkedToManuscripts = 0
}

/// Turns Convergency's answers into CORTEX state. A manuscript becomes Published only here,
/// and only on a receipt for exactly the revision and bytes that were sent.
public struct Reconciler {
    public let store: RecordStore
    public var client: ConvergencyClient

    public init(store: RecordStore, client: ConvergencyClient? = nil) {
        self.store = store
        self.client = client ?? ConvergencyClient(config: .load(from: store))
    }

    /// Records a confirmed publication: receipt, Published status, and the public publication record.
    @discardableResult
    public func confirm(_ id: RecordID, receipt r: ConvergencyReceipt, persisted: Bool, via: String, title: String,
                        slug: String, abstract: String, idempotencyKey: String) throws -> Record {
        try store.markPublished(id, revisionNumber: r.revision, publicURL: r.url)
        try store.addReceipt(PublicationReceipt(receiptID: r.receiptID, recordID: id, articleID: r.subject, revision: r.revision,
                                                payloadSHA256: r.payloadSHA256, status: r.status, url: r.url,
                                                receivedAt: r.receivedAt, persisted: persisted, via: via))
        let state = try store.publicationState(id)
        let pub = try store.upsertPublication(PublicArticle(articleID: r.subject, title: title, slug: slug, url: r.url,
                                                            abstract: abstract, revision: r.revision,
                                                            publishedAt: ISO8601DateFormatter().string(from: state.firstPublishedAt ?? Date()),
                                                            receiptID: r.receiptID, confirmed: true),
                                              manuscriptID: id).record
        try store.addPublicationEvent(PublicationEvent(recordID: id, revisionNumber: r.revision, action: "published", mode: "live",
                                                       idempotencyKey: idempotencyKey, payloadSHA256: r.payloadSHA256,
                                                       message: "Confirmed by Convergency (\(via)): receipt \(r.receiptID), live at \(r.url)"))
        return pub
    }

    /// Asks Convergency whether a manuscript waiting for confirmation was stored.
    public func reconcile(_ id: RecordID) async throws -> ReconcileOutcome {
        let s = try store.publicationState(id)
        guard let key = s.pendingKey, let sha = s.pendingSHA256, let revision = s.pendingRevision else {
            return ReconcileOutcome(recordID: id, state: .confirmed, message: "Nothing is waiting for confirmation.")
        }
        guard client.canCheckStatus else {
            return ReconcileOutcome(recordID: id, state: .notConfigured,
                                    message: "Set the Convergency status URL and token to confirm publication.")
        }
        guard let r = try await client.status(idempotencyKey: key) else {
            return ReconcileOutcome(recordID: id, state: .stillWaiting,
                                    message: "Convergency has not stored revision \(revision) yet. Resending is safe: the idempotency key is the same.")
        }
        guard r.matches(articleID: id, revision: revision, sha256: sha), r.persisted == true else {
            return ReconcileOutcome(recordID: id, state: .stillWaiting,
                                    message: "Convergency's receipt \(r.receiptID) does not match what was sent (revision \(r.revision), persisted \(r.persisted ?? false)).")
        }
        guard let m = try store.record(id) else { throw StoreError.notFound("No manuscript \(id)") }
        let approved = try s.approvedRevisionID.flatMap { try store.revision($0) }
        try confirm(id, receipt: r, persisted: true, via: "status endpoint", title: approved?.title ?? m.title,
                    slug: approved?.fields["slug"] ?? m.fields["slug"] ?? "", abstract: approved?.fields["abstract"] ?? m.fields["abstract"] ?? "",
                    idempotencyKey: key)
        return ReconcileOutcome(recordID: id, state: .confirmed, message: "Confirmed: receipt \(r.receiptID), live at \(r.url).")
    }

    public func reconcileAll() async throws -> [ReconcileOutcome] {
        var out: [ReconcileOutcome] = []
        for s in try store.awaitingConfirmation() { out.append(try await reconcile(s.recordID)) }
        return out
    }

    /// Imports the public article list as publication records, matched by article id, so a second
    /// import updates instead of duplicating. Demonstration articles keep the `demonstration` tag.
    public func importPublicArticles() async throws -> ImportOutcome {
        var o = ImportOutcome()
        let previousActor = store.actor
        store.actor = "import:convergency"
        defer { store.actor = previousActor }
        for a in try await client.publicArticles() {
            let manuscript = try store.record(a.articleID).flatMap { $0.kind == .manuscript ? $0.id : nil }
            let (_, created) = try store.upsertPublication(a, manuscriptID: manuscript, origin: "import:convergency")
            if created { o.created += 1 } else { o.updated += 1 }
            if a.demonstration { o.demonstration += 1 }
            if manuscript != nil { o.linkedToManuscripts += 1 }
        }
        return o
    }
}
