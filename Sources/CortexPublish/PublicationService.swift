import CortexDomain
import CortexStore
import CortexWriting
import Foundation

public struct PublicationIssue: Hashable, Sendable, Identifiable {
    public enum Severity: String, Sendable { case blocking, warning }
    public var severity: Severity
    public var message: String
    public var id: String { message }
}

public enum PublicationError: Error, CustomStringConvertible, Equatable {
    case notReady([String])
    case notApproved
    case changedSincePreview
    case notConfigured(String)
    case rejected(status: Int, message: String)
    case failed(String)

    public var description: String {
        switch self {
        case .notReady(let m): "Not ready for approval:\n• " + m.joined(separator: "\n• ")
        case .notApproved: "This manuscript has no approved revision waiting to be published. Approve it first."
        case .changedSincePreview: "The publication changed after you previewed it. Review the new preview and approve again."
        case .notConfigured(let m): m
        case .rejected(let status, let m): "The publishing endpoint refused the article (HTTP \(status)). \(m)"
        case .failed(let m): "Publishing failed: \(m)"
        }
    }
}

/// The approval gate and payload builder. Publication content always comes from the approved
/// revision snapshot, never from the live draft, and contains no private records.
public struct PublicationService {
    public let store: RecordStore

    public init(store: RecordStore) { self.store = store }

    public static let slugPattern = try! NSRegularExpression(pattern: "^[a-z0-9]+(-[a-z0-9]+)*$")

    public static func suggestSlug(_ title: String) -> String {
        String(MarkdownHTML.slug(title).prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// Problems that block approval (and warnings worth reading first).
    public func issues(title: String, body: String, fields: [String: String], recordID: RecordID) throws -> [PublicationIssue] {
        var issues: [PublicationIssue] = []
        func block(_ m: String) { issues.append(.init(severity: .blocking, message: m)) }
        func warn(_ m: String) { issues.append(.init(severity: .warning, message: m)) }
        let rendered = try ManuscriptRenderer(store: store).render(recordID: recordID, title: title, body: body, fields: fields)
        if title.trimmingCharacters(in: .whitespaces).isEmpty { block("The manuscript needs a title.") }
        let slug = fields["slug"] ?? ""
        if slug.isEmpty { block("Set a slug (e.g. \(Self.suggestSlug(title))).") }
        else if Self.slugPattern.firstMatch(in: slug, range: NSRange(slug.startIndex..., in: slug)) == nil {
            block("The slug may only contain lowercase letters, digits and single hyphens.")
        }
        if (fields["abstract"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { block("Write an abstract.") }
        for key in rendered.unresolvedKeys { block("Citation @\(key) matches no source in the library.") }
        for s in rendered.unverifiedSources { block("Cited source “\(s.displayTitle)” is not verified. Check its details, then mark it verified.") }
        for m in rendered.missingFigures { block("Figure “\(m)” is not an image attached to this manuscript.") }
        if rendered.wordCount < 100 { warn("The text is very short (\(rendered.wordCount) words).") }
        if rendered.bibliography.isEmpty { warn("The manuscript cites no sources.") }
        return issues
    }

    public func issues(for m: Record) throws -> [PublicationIssue] {
        try issues(title: m.title, body: m.body, fields: m.fields, recordID: m.id)
    }

    /// Moves a draft into review (a manual status change, allowed at any time).
    public func submitForReview(_ id: RecordID) throws {
        guard var m = try store.record(id) else { throw StoreError.notFound("No manuscript \(id)") }
        m.status = Workflow.review
        try store.save(m)
    }

    /// Approves the manuscript's current text: pins it as a revision that publishing will send.
    @discardableResult
    public func approve(_ id: RecordID) throws -> Revision {
        guard let m = try store.record(id), m.kind == .manuscript else { throw StoreError.notFound("No manuscript \(id)") }
        guard m.status == Workflow.review || m.status == Workflow.revised else {
            throw PublicationError.notReady(["Move the manuscript to Review first (it is \(m.status))."])
        }
        let blocking = try issues(for: m).filter { $0.severity == .blocking }
        guard blocking.isEmpty else { throw PublicationError.notReady(blocking.map(\.message)) }
        let rev = try store.markApproved(id)
        try store.addPublicationEvent(PublicationEvent(recordID: id, revisionNumber: try nextRevisionNumber(id),
                                                       action: "approved", mode: "-", idempotencyKey: "-",
                                                       payloadSHA256: "-", message: "Approved revision \(rev.id.prefix(8))"))
        return rev
    }

    func nextRevisionNumber(_ id: RecordID) throws -> Int {
        let s = try store.publicationState(id)
        if let pub = s.publishedRevisionID, pub == s.approvedRevisionID { return s.revisionNumber }
        return s.revisionNumber + 1
    }

    /// Builds the exact payload for the approved revision.
    public func prepare(_ id: RecordID) throws -> PreparedPublication {
        guard let m = try store.record(id), m.kind == .manuscript else { throw StoreError.notFound("No manuscript \(id)") }
        let state = try store.publicationState(id)
        guard m.status == Workflow.approved || m.status == Workflow.published,
              let revID = state.approvedRevisionID, let rev = try store.revision(revID) else {
            throw PublicationError.notApproved
        }
        // Re-check the approved text: a cited source may have been edited or unverified since.
        let blocking = try issues(title: rev.title, body: rev.body, fields: rev.fields, recordID: id).filter { $0.severity == .blocking }
        guard blocking.isEmpty else { throw PublicationError.notReady(blocking.map(\.message)) }

        let rendered = try ManuscriptRenderer(store: store).render(rev)
        let revision = try nextRevisionNumber(id)
        let media = try rendered.figures.map { a -> PublicMedia in
            let data = try Data(contentsOf: store.fileURL(for: a))
            return PublicMedia(filename: a.filename, mime: a.mime, bytes: data.count, sha256: a.sha256,
                               path: "media/\(a.filename)", dataBase64: data.base64EncodedString())
        }
        let refs = rendered.bibliography.map {
            PublicReference(citekey: $0.citekey, formatted: $0.formatted, formattedHTML: $0.formattedHTML, authors: $0.authors,
                            year: $0.year, title: $0.title, container: $0.container, doi: $0.doi, url: $0.url)
        }
        let keywords = (rev.fields["keywords"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let contentHash = sha256Hex(Data((rev.title + "\u{0}" + rendered.resolvedMarkdown + "\u{0}" + (rev.fields["abstract"] ?? "")
                                          + "\u{0}" + (rev.fields["slug"] ?? "")).utf8))
        let payload = PublicationPayload(
            articleID: m.id, revision: revision, idempotencyKey: "cortex:\(m.id):r\(revision):\(contentHash.prefix(16))",
            title: rev.title, subtitle: rev.fields["subtitle"] ?? "", slug: rev.fields["slug"] ?? "",
            abstract: rev.fields["abstract"] ?? "", byline: rev.fields["byline"] ?? "",
            collection: rev.fields["collection"] ?? "", keywords: keywords, language: rev.fields["language"] ?? "en",
            approvedAt: Date(timeIntervalSince1970: rev.createdAt.timeIntervalSince1970.rounded(.down)),
            // Only later revisions carry the original date, so a revision's payload never changes once prepared.
            firstPublishedAt: revision > 1 ? state.firstPublishedAt.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded(.down)) } : nil,
            wordCount: rendered.wordCount, contentMarkdown: rendered.resolvedMarkdown,
            contentHTML: HTMLDocument.article(rendered), bibliography: refs, media: media)
        let json = try PublicationPayload.encoder.encode(payload)
        return PreparedPublication(payload: payload, json: json, sha256: sha256Hex(json), rendered: rendered, revisionID: revID)
    }
}
