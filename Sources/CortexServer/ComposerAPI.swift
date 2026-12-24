import CortexDomain
import CortexNews
import CortexPublish
import CortexStore
import CortexWriting
import Foundation

/// The authenticated CORTEX API and the web Composer it serves.
///
/// Private by design: it listens on the loopback interface, accepts only its own Host names (no DNS
/// rebinding), refuses cross-origin writes, and every `/api/v1` route except pairing needs a session
/// token. It can capture, edit (version-checked), connect, cite, render, ask agents and accept or
/// reject their proposals, and send a Draft manuscript to Review (the same manual step as the app's
/// "Send to Review"). It cannot approve, publish, delete or set any other workflow status: those stay
/// in the CORTEX app. See docs/API.md.
public final class ComposerAPI {
    public struct Config: Sendable {
        public var port: UInt16
        /// Host names (with port) this server answers to besides 127.0.0.1, localhost and [::1].
        public var extraHosts: [String]
        /// Folder holding the web Composer (index.html, app.js, …).
        public var webRoot: URL?
        public init(port: UInt16 = 4310, extraHosts: [String] = [], webRoot: URL? = nil) {
            self.port = port
            self.extraHosts = extraHosts
            self.webRoot = webRoot
        }
        public var allowedHosts: Set<String> {
            Set(["127.0.0.1:\(port)", "localhost:\(port)", "[::1]:\(port)"] + extraHosts)
        }
    }

    public static let version = "1"
    let store: RecordStore
    let config: Config
    let auth: APIAuth
    /// Starts an agent for a request; replaceable in tests.
    public var startAgent: (AgentRequest, RecordStore) -> Bool = { AgentRunner.start($0, store: $1) }

    /// The news stream, opened when it is first needed (docs/API.md, "News hub").
    lazy var news: Result<NewsStore, Error> = Result { try NewsStore(path: NewsStore.path(besideDatabase: store.db.path)) }
    /// Fetches feeds and articles; nil when this server does not go online (tests).
    public var refresher: NewsRefresher?
    let feedJobs = FeedJobs()

    public init(store: RecordStore, config: Config) {
        self.store = store
        self.config = config
        self.auth = APIAuth(store: store)
        store.actor = "composer"
    }

    // MARK: Entry

    public func handle(_ r: HTTPRequest) -> HTTPResponse {
        guard let host = r.headers["host"], config.allowedHosts.contains(host.lowercased()) else {
            return .error(421, "Unknown host")
        }
        if r.method != "GET", r.method != "HEAD", let origin = r.headers["origin"],
           !config.allowedHosts.contains(where: { origin == "http://\($0)" || origin == "https://\($0)" }) {
            return .error(403, "Cross-origin requests are not accepted")
        }
        if r.path == "/" { return HTTPResponse(status: 302, headers: ["Location": "/composer/"]) }
        if r.path == "/composer" { return HTTPResponse(status: 302, headers: ["Location": "/composer/"]) }
        if r.path.hasPrefix("/composer/") { return staticFile(String(r.path.dropFirst("/composer/".count))) }
        guard r.path.hasPrefix("/api/v1/") else { return .error(404, "Not found") }
        let parts = r.path.dropFirst("/api/v1/".count).split(separator: "/").map(String.init)
        do {
            switch (r.method, parts.first ?? "") {
            case ("GET", "health"):
                // `database` lets a client (the CORTEX app) check that this server uses its database.
                return .json(["ok": "true", "api": Self.version, "database": ComposerLinks.databaseID(path: store.db.path)])
            case ("POST", "pair"): return try pair(r)
            default: break
            }
            guard let bearer = r.headers["authorization"], bearer.hasPrefix("Bearer "),
                  auth.session(token: String(bearer.dropFirst(7))) != nil else {
                return .error(401, "Pair this browser with CORTEX first")
            }
            return try route(r, parts)
        } catch StoreError.conflict(let current) {
            return .json(Conflict(error: "Changed elsewhere", current: RecordDTO(current)), status: 409)
        } catch let e as StoreError {
            return .error(422, e.description)
        } catch let e as APIError {
            return .error(e.status, e.message)
        } catch {
            return .error(500, "\(error)")
        }
    }

    struct APIError: Error { var status: Int; var message: String }
    static func bad(_ m: String) -> APIError { APIError(status: 400, message: m) }
    static func notFound(_ m: String = "Not found") -> APIError { APIError(status: 404, message: m) }

    private func route(_ r: HTTPRequest, _ p: [String]) throws -> HTTPResponse {
        switch (r.method, p.count, p[0]) {
        case ("GET", 1, "me"): return .json(Me(api: Self.version, agentConfigured: !AgentRunner.command(store).isEmpty))
        case ("GET", 1, "vocabulary"): return .json(Vocabulary())
        case ("GET", 1, "search"): return try search(r)
        case ("GET", 1, "records"): return try recent(r)
        case ("POST", 1, "records"): return try create(r)
        case ("GET", 2, "records"): return try detail(p[1])
        case ("PUT", 2, "records"): return try update(p[1], r)
        case ("GET", 3, "records") where p[2] == "revisions":
            return .json(try store.revisions(of: p[1]).map { RevisionDTO($0) })
        case ("POST", 3, "records") where p[2] == "checkpoint":
            let body = try decode(CheckpointIn.self, r)
            return .json(RevisionDTO(try store.checkpoint(p[1], label: body.label ?? "")), status: 201)
        case ("POST", 3, "records") where p[2] == "ask": return try ask(p[1], r)
        case ("POST", 3, "records") where p[2] == "verify": return try verify(p[1], r)
        case ("POST", 3, "records") where p[2] == "submit-for-review": return try submitForReview(p[1], r)
        case ("GET", 2, "revisions"):
            guard let rev = try store.revision(p[1]) else { throw Self.notFound() }
            return .json(RevisionDTO(rev, body: true))
        case ("POST", 1, "links"): return try link(r)
        case ("GET", 2, "graph"): return try graph(p[1], depth: Int(r.query["depth"] ?? "1") ?? 1)
        case ("GET", 1, "citations"): return try citations(r)
        case ("POST", 1, "render"): return try render(r)
        case ("GET", 1, "filing-targets"): return try filingTargets()
        case ("POST", 1, "agent-requests"): return try agentRequest(r)
        case ("GET", 2, "agent-requests"):
            guard let req = try store.agentRequest(p[1]) else { throw Self.notFound() }
            return .json(RequestDTO(req, proposals: try store.proposals(requestID: req.id).map { ProposalDTO($0, store) }))
        case ("GET", 1, "proposals"):
            let list: [Proposal]
            if let id = r.query["record"] { list = try store.pendingProposals(touching: id) }
            else if let rq = r.query["request"] { list = try store.proposals(requestID: rq) }
            else { list = try store.proposals(status: .pending) }
            return .json(list.map { ProposalDTO($0, store) })
        case ("POST", 3, "proposals") where p[2] == "accept":
            _ = try store.accept(p[1])
            return .json(["accepted": p[1]])
        case ("POST", 3, "proposals") where p[2] == "reject":
            try store.reject(p[1], note: "Rejected in the web Composer")
            return .json(["rejected": p[1]])
        case ("GET", 2, "articles"): return try article(p[1])
        case ("GET", 2, "publication"): return try publication(p[1])
        case ("GET", 1, "slug-suggestion"):
            // The same rule the approval check uses, so Composer never suggests a slug CORTEX would refuse.
            return .json(["slug": PublicationService.suggestSlug(r.query["title"] ?? "")])
        case (_, _, "news"): return try newsRoute(r, Array(p.dropFirst()))
        default:
            return .error(404, "No such route. Publishing, approval and deletion are done in the CORTEX app.")
        }
    }

    // MARK: Pairing

    struct PairIn: Decodable { var code: String; var name: String? }
    struct PairOut: Encodable { var token: String }

    private func pair(_ r: HTTPRequest) throws -> HTTPResponse {
        let p = try decode(PairIn.self, r)
        guard let token = try auth.pair(code: p.code, name: p.name ?? "Browser") else {
            return .error(401, "This pairing link has expired or was already used. Open Composer from CORTEX again.")
        }
        return .json(PairOut(token: token), status: 201)
    }

    // MARK: Records

    struct RecordIn: Decodable {
        var kind: String?
        var title: String?
        var body: String?
        var fields: [String: String]?
        var tags: [String]?
        /// Parse `body` as quick capture (kind prefix, #tags, !priority).
        var quick: Bool?
        var filed: [FileIn]?
        var version: Int?
        var reason: String?
        var mode: String?
    }
    struct FileIn: Decodable { var id: RecordID; var relation: String? }

    private func create(_ r: HTTPRequest) throws -> HTTPResponse {
        let i = try decode(RecordIn.self, r)
        var kind: RecordKind?
        if let k = i.kind {
            guard let parsed = RecordKind(loose: k) else { throw Self.bad("Unknown kind \(k)") }
            kind = parsed
        }
        var rec: Record
        if i.quick == true, let parsed = QuickCapture.parse(i.body ?? "", defaultKind: kind ?? .idea) {
            rec = parsed
            rec.tags = Record.normalise(tags: parsed.tags + (i.tags ?? []))
        } else {
            let k = kind ?? .note
            let body = i.body ?? ""
            let title = (i.title?.isEmpty == false ? i.title! : body.split(separator: "\n").first.map { String($0.prefix(120)) }) ?? ""
            guard !title.isEmpty || !body.isEmpty else { throw Self.bad("Nothing to save") }
            guard k != .publication else { throw Self.bad("Publication records come from Convergency receipts") }
            rec = Record(kind: k, title: title, body: body, fields: i.fields ?? [:], tags: i.tags ?? [])
        }
        if i.mode == "dialogue" { rec.fields["composer"] = "dialogue" }
        rec.origin = "composer"
        // Sources stay unverified until a person checks them against the original.
        rec.verified = rec.kind != .source
        let saved = try store.save(rec)
        try file(saved.id, i.filed ?? [], kind: saved.kind)
        return .json(try detailDTO(saved.id), status: 201)
    }

    private func update(_ id: RecordID, _ r: HTTPRequest) throws -> HTTPResponse {
        let i = try decode(RecordIn.self, r)
        guard var rec = try store.record(id) else { throw Self.notFound() }
        guard let v = i.version else { throw Self.bad("version is required: saves never overwrite a newer change") }
        if rec.version != v { throw StoreError.conflict(current: rec) }
        if i.quick == true, let parsed = QuickCapture.parse(i.body ?? "", defaultKind: rec.kind) {
            rec.title = parsed.title
            rec.body = parsed.body
            rec.priority = parsed.priority
            rec.tags = Record.normalise(tags: parsed.tags + (i.tags ?? []))
        } else {
            if let t = i.title, !t.isEmpty { rec.title = t }
            if let b = i.body { rec.body = b }
            if let f = i.fields { rec.fields = f.merging(rec.fields.filter { $0.key == "composer" }) { a, _ in a } }
            if let t = i.tags { rec.tags = Record.normalise(tags: t) }
        }
        let before = try store.record(id)
        if rec != before {
            let reason = ["conflict", "checkpoint"].contains(i.reason ?? "") ? i.reason : nil
            _ = try store.save(rec, reason: reason)
        }
        try file(id, i.filed ?? [], kind: rec.kind)
        return .json(try detailDTO(id))
    }

    private func file(_ id: RecordID, _ filed: [FileIn], kind: RecordKind) throws {
        for f in filed {
            guard try store.record(f.id) != nil else { throw Self.bad("Unknown record \(f.id)") }
            var rel: Relation = [.theory, .framework, .concept].contains(kind) ? .appliesTo : .partOf
            if let name = f.relation {
                guard let r = Relation(rawValue: name) else { throw Self.bad("Unknown relation \(name)") }
                rel = r
            }
            let exists = try store.connections(of: id).contains { $0.outgoing && $0.other.id == f.id && $0.link.relation == rel }
            if !exists { _ = try store.link(id, to: f.id, as: rel, origin: "composer") }
        }
    }

    private func detail(_ id: RecordID) throws -> HTTPResponse { .json(try detailDTO(id)) }

    private func detailDTO(_ id: RecordID) throws -> RecordDetail {
        guard let rec = try store.record(id) else { throw Self.notFound() }
        return RecordDetail(record: RecordDTO(rec),
                            connections: try store.connections(of: id).map(ConnectionDTO.init),
                            proposals: try store.pendingProposals(touching: id).map { ProposalDTO($0, store) })
    }

    private func search(_ r: HTTPRequest) throws -> HTTPResponse {
        let q = (r.query["q"] ?? "").trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return .json([Brief]()) }
        let kinds = r.query["kinds"].map { $0.split(separator: ",").compactMap { RecordKind(loose: String($0)) } }
        let limit = min(Int(r.query["limit"] ?? "30") ?? 30, 100)
        return .json(try store.search(q, kinds: kinds?.isEmpty == false ? kinds : nil, limit: limit).map(Brief.init))
    }

    private func recent(_ r: HTTPRequest) throws -> HTTPResponse {
        let kinds = r.query["kinds"].map { $0.split(separator: ",").compactMap { RecordKind(loose: String($0)) } }
        let limit = min(Int(r.query["limit"] ?? "40") ?? 40, 200)
        let all = try store.records(.init(kinds: kinds?.isEmpty == false ? kinds : nil, limit: limit))
        return .json(all.map(Brief.init))
    }

    private func filingTargets() throws -> HTTPResponse {
        let kinds: [RecordKind] = [.convergencePoint, .dossier, .investmentThesis, .manuscript, .newsletterEdition, .question, .researchHypothesis]
        let order = Dictionary(uniqueKeysWithValues: kinds.enumerated().map { ($1, $0) })
        let all = try store.records(.init(kinds: kinds, includeDone: false))
            .sorted { (order[$0.kind] ?? 9, $0.displayTitle) < (order[$1.kind] ?? 9, $1.displayTitle) }
        return .json(all.map(Brief.init))
    }

    // MARK: Connections, canvas, citations

    struct LinkIn: Decodable { var from: RecordID; var to: RecordID; var relation: String; var locator: String?; var note: String? }

    private func link(_ r: HTTPRequest) throws -> HTTPResponse {
        let i = try decode(LinkIn.self, r)
        guard let rel = Relation(rawValue: i.relation) else { throw Self.bad("Unknown relation \(i.relation)") }
        guard try store.record(i.from) != nil, try store.record(i.to) != nil else { throw Self.notFound("Unknown record") }
        guard let l = try store.link(i.from, to: i.to, as: rel, locator: i.locator ?? "", note: i.note ?? "", origin: "composer") else {
            throw Self.bad("A record cannot be connected to itself")
        }
        return .json(["id": l.id], status: 201)
    }

    private func graph(_ id: RecordID, depth: Int) throws -> HTTPResponse {
        guard let root = try store.record(id) else { throw Self.notFound() }
        var nodes: [RecordID: (Record, Int)] = [root.id: (root, 0)]
        var edges: [String: EdgeDTO] = [:]
        var frontier = [root.id]
        for d in 1...max(1, min(depth, 2)) {
            var next: [RecordID] = []
            for n in frontier {
                for c in try store.connections(of: n) {
                    edges[c.link.id] = EdgeDTO(id: c.link.id, from: c.link.fromID, to: c.link.toID, relation: c.link.relation.rawValue,
                                               label: c.link.relation.forward)
                    if nodes[c.other.id] == nil, nodes.count < 120 {
                        nodes[c.other.id] = (c.other, d)
                        next.append(c.other.id)
                    }
                }
            }
            frontier = next
        }
        let kept = Set(nodes.keys)
        return .json(GraphDTO(root: id,
                              nodes: nodes.values.map { GraphNode(record: Brief($0.0), depth: $0.1) }.sorted { $0.depth < $1.depth },
                              edges: edges.values.filter { kept.contains($0.from) && kept.contains($0.to) }.sorted { $0.id < $1.id }))
    }

    private func citations(_ r: HTTPRequest) throws -> HTTPResponse {
        let q = (r.query["q"] ?? "").trimmingCharacters(in: .whitespaces)
        let sources = q.isEmpty ? try store.records(.init(kinds: [.source], limit: 60)) : try store.search(q, kinds: [.source], limit: 40)
        return .json(sources.map { s in
            CitationDTO(source: Brief(s), citekey: s.fields["citekey"] ?? "", inline: Bibliography.inline(s),
                        reference: Bibliography.entry(for: s).formatted)
        })
    }

    struct RenderIn: Decodable { var recordID: RecordID?; var title: String?; var body: String; var fields: [String: String]? }

    private func render(_ r: HTTPRequest) throws -> HTTPResponse {
        let i = try decode(RenderIn.self, r)
        let m = try ManuscriptRenderer(store: store).render(recordID: i.recordID ?? "", title: i.title ?? "", body: i.body, fields: i.fields ?? [:])
        return .json(RenderDTO(html: m.bodyHTML, bibliography: m.bibliography.map(\.formattedHTML), unresolved: m.unresolvedKeys,
                               unverified: m.unverifiedSources.map(Brief.init), words: m.wordCount,
                               outline: Outline.items(i.body).map { OutlineDTO(level: $0.level, title: $0.title, offset: $0.offset) }))
    }

    // MARK: Agents

    struct AskIn: Decodable { var question: String; var version: Int }
    struct AgentIn: Decodable { var instruction: String; var recordIDs: [RecordID]?; var dossierID: RecordID?; var mode: String? }

    /// Research dialogue: adds the question to the record and asks an agent to answer by proposal.
    private func ask(_ id: RecordID, _ r: HTTPRequest) throws -> HTTPResponse {
        let i = try decode(AskIn.self, r)
        let q = i.question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { throw Self.bad("Empty question") }
        guard var rec = try store.record(id) else { throw Self.notFound() }
        if rec.version != i.version { throw StoreError.conflict(current: rec) }
        rec.body += (rec.body.isEmpty ? "" : "\n\n") + "**You:** " + q
        rec = try store.save(rec)
        let filed = try store.connections(of: id).filter(\.outgoing).map(\.other)
        let instruction = """
        Research dialogue “\(rec.displayTitle)” (record \(rec.id)). Answer the last question in it.
        Propose your answer as an update to that record: its current text followed by a new paragraph starting “**Agent (your name):** ”.
        Cite only sources that exist in CORTEX (with their citation keys); say so when the evidence is thin. You may also propose
        evidence links or notes. Question: \(q)
        """
        let ctx = AgentContext(workspace: "Composer", view: "research dialogue",
                               dossier: filed.first { $0.kind == .dossier }, trail: filed, selection: [rec])
        let req = try store.createAgentRequest(AgentRequest(instruction: instruction, context: ctx))
        let started = startAgent(req, store)
        return .json(AskOut(record: try detailDTO(id), request: RequestDTO(req, proposals: [], started: started)), status: 201)
    }

    private func agentRequest(_ r: HTTPRequest) throws -> HTTPResponse {
        let i = try decode(AgentIn.self, r)
        let instruction = i.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty else { throw Self.bad("Empty instruction") }
        let selection = try store.records(ids: i.recordIDs ?? [])
        let dossier = try i.dossierID.flatMap { try store.record($0) }
        let ctx = AgentContext(workspace: "Composer", view: i.mode ?? "", dossier: dossier, selection: selection)
        let req = try store.createAgentRequest(AgentRequest(instruction: instruction, context: ctx))
        return .json(RequestDTO(req, proposals: [], started: startAgent(req, store)), status: 201)
    }

    // MARK: Publications (read-only)

    /// Resolves a Convergency article id (from a private editorial link) to its manuscript.
    private func article(_ articleID: String) throws -> HTTPResponse {
        let pub = try store.publicationRecord(articleID: articleID)
        var manuscript = try store.record(articleID).flatMap { $0.kind == .manuscript ? $0 : nil }
        if manuscript == nil, let pub {
            manuscript = try store.connections(of: pub.id).first { $0.outgoing && $0.link.relation == .derivesFrom && $0.other.kind == .manuscript }?.other
        }
        guard pub != nil || manuscript != nil else { throw Self.notFound("No manuscript or publication for article \(articleID)") }
        return .json(ArticleDTO(articleID: articleID, publication: pub.map(Brief.init), manuscript: manuscript.map(Brief.init)))
    }

    struct SubmitIn: Decodable { var version: Int? }

    /// Draft → Review only. Approval, publishing and every other status change stay in the CORTEX app.
    private func submitForReview(_ id: RecordID, _ r: HTTPRequest) throws -> HTTPResponse {
        let i = try decode(SubmitIn.self, r)
        guard let rec = try store.record(id) else { throw Self.notFound() }
        guard rec.kind == .manuscript else { throw Self.bad("Only manuscripts go to review.") }
        guard let v = i.version else { throw Self.bad("version is required: send the version you last saw") }
        if rec.version != v { throw StoreError.conflict(current: rec) }
        guard rec.status == Workflow.draft else {
            throw APIError(status: 422, message: "Only a Draft can be sent to Review from Composer (this one is \(rec.status)). Approval and publishing happen in the CORTEX app.")
        }
        try PublicationService(store: store).submitForReview(id)
        return .json(try detailDTO(id))
    }

    /// A person has compared a source with the original (the app's "Verified"). Version-checked, so it always
    /// applies to the details that were on their screen.
    private func verify(_ id: RecordID, _ r: HTTPRequest) throws -> HTTPResponse {
        let i = try decode(SubmitIn.self, r)
        guard var rec = try store.record(id) else { throw Self.notFound() }
        guard rec.kind == .source else { throw Self.bad("Only sources are checked here.") }
        guard let v = i.version else { throw Self.bad("version is required: send the version you last saw") }
        if rec.version != v { throw StoreError.conflict(current: rec) }
        rec.verified = true
        _ = try store.save(rec)
        return .json(try detailDTO(id))
    }

    private func publication(_ id: RecordID) throws -> HTTPResponse {
        guard let m = try store.record(id), m.kind == .manuscript else { throw Self.notFound("Not a manuscript") }
        let s = try store.publicationState(id)
        let issues = try PublicationService(store: store).issues(for: m)
        return .json(PublicationDTO(status: m.status, approvedAt: s.approvedAt, revisionNumber: s.revisionNumber, publishedAt: s.publishedAt,
                                    publicURL: s.publicURL, awaitingConfirmation: s.isAwaitingConfirmation,
                                    issues: issues.map { IssueDTO(severity: $0.severity.rawValue, message: $0.message) }))
    }

    // MARK: Static files

    /// Where the Ontology Explorer runs. Also in web/composer/hub.js.
    static let explorerURL = "http://127.0.0.1:8790"

    private func staticFile(_ rel: String) -> HTTPResponse {
        guard let root = config.webRoot?.standardizedFileURL else { return .error(404, "The web Composer is not installed") }
        let name = rel.isEmpty ? "index.html" : rel
        let url = root.appendingPathComponent(name).standardizedFileURL
        guard url.path.hasPrefix(root.path + "/"), let data = try? Data(contentsOf: url) else { return .error(404, "Not found") }
        let types = ["html": "text/html; charset=utf-8", "js": "text/javascript; charset=utf-8", "css": "text/css; charset=utf-8",
                     "svg": "image/svg+xml", "png": "image/png", "webmanifest": "application/manifest+json", "json": "application/json"]
        var h = ["Content-Type": types[url.pathExtension] ?? "application/octet-stream", "Cache-Control": "no-cache"]
        if url.pathExtension == "html" {
            // The hub shows the Ontology Explorer, a separate app on this Mac, in its sidebar.
            let explorer = name == "hub.html" ? " \(Self.explorerURL)" : ""
            h["Content-Security-Policy"] = "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'\(explorer); "
                + (explorer.isEmpty ? "" : "frame-src\(explorer); ")
                + "frame-ancestors 'none'; base-uri 'none'; form-action 'self'"
        }
        return HTTPResponse(status: 200, headers: h, body: data)
    }

    func decode<T: Decodable>(_ t: T.Type, _ r: HTTPRequest) throws -> T {
        guard r.headers["content-type"]?.hasPrefix("application/json") == true else { throw Self.bad("Send JSON") }
        do { return try JSONDecoder().decode(t, from: r.body) } catch { throw Self.bad("Invalid request: \(error)") }
    }
}
