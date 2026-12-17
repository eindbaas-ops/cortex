import CortexDomain
import Foundation

public struct EvidenceItem: Identifiable, Hashable, Codable, Sendable {
    public var link: Link
    public var evidence: Record
    public var id: String { link.id }
    public var supports: Bool { link.relation == .supports }
}

public struct EvidenceBalance: Hashable, Codable, Sendable {
    public var supporting = 0
    public var contradicting = 0
    /// Sum of strength weights (strong 3, moderate 2, weak 1, anecdotal 0).
    public var weightFor = 0
    public var weightAgainst = 0
    /// Evidence that comes from unverified records (e.g. agent suggestions).
    public var unverified = 0

    public init(_ items: [EvidenceItem] = []) {
        for e in items {
            if e.supports { supporting += 1; weightFor += e.link.strength?.weight ?? 1 }
            else { contradicting += 1; weightAgainst += e.link.strength?.weight ?? 1 }
            if !e.evidence.verified { unverified += 1 }
        }
    }
}

public struct HypothesisSummary: Codable, Sendable {
    public var hypothesis: Record
    public var evidence: [EvidenceItem]
    public var balance: EvidenceBalance
}

/// Everything a dossier gathers: the records connected to it, grouped by kind,
/// with the evidence for and against each hypothesis and claim.
public struct DossierSummary: Codable, Sendable {
    public var dossier: Record
    public var members: [String: [Record]]
    public var hypotheses: [HypothesisSummary]
    public var openQuestions: [Record]
    public var unverified: [Record]

    public func records(_ kind: RecordKind) -> [Record] { members[kind.rawValue] ?? [] }
}

public struct DuplicateCandidate: Codable, Sendable {
    public var a: Record
    public var b: Record
    public var score: Double
    public var reason: String
}

extension RecordStore {
    // MARK: Evidence

    /// Evidence bearing on a record: incoming `supports` / `contradicts` links.
    public func evidence(for id: RecordID) throws -> [EvidenceItem] {
        try connections(of: id)
            .filter { !$0.outgoing && $0.link.relation.isEvidence }
            .map { EvidenceItem(link: $0.link, evidence: $0.other) }
            .sorted { ($0.link.strength?.weight ?? 1) > ($1.link.strength?.weight ?? 1) }
    }

    // MARK: Dossiers

    public func dossierSummary(_ id: RecordID) throws -> DossierSummary {
        guard let dossier = try record(id) else { throw StoreError.notFound("No dossier \(id)") }
        var members: [String: [Record]] = [:]
        var seen: Set<RecordID> = [id]
        var direct = try connections(of: id).map(\.other)
        // Sources and annotations reached through the dossier's hypotheses, claims and theories count as well.
        for r in direct where r.kind.weighsEvidence || r.kind == .theory || r.kind == .framework {
            direct += try connections(of: r.id).map(\.other).filter { [.source, .annotation, .finding, .author].contains($0.kind) }
        }
        for r in direct where seen.insert(r.id).inserted { members[r.kind.rawValue, default: []].append(r) }
        let hypotheses = (members[RecordKind.researchHypothesis.rawValue] ?? []) + (members[RecordKind.claim.rawValue] ?? [])
        let summaries = try hypotheses.map { h -> HypothesisSummary in
            let ev = try evidence(for: h.id)
            return HypothesisSummary(hypothesis: h, evidence: ev, balance: EvidenceBalance(ev))
        }
        let all = members.values.flatMap { $0 }
        return DossierSummary(
            dossier: dossier, members: members, hypotheses: summaries,
            openQuestions: all.filter { ($0.kind == .question || $0.epistemic == .unresolved) && !$0.isDone },
            unverified: all.filter { !$0.verified }
        )
    }

    // MARK: Desk (start screen)

    public struct Desk: Sendable {
        public var dossiers: [Record] = []
        public var manuscripts: [Record] = []
        public var inbox: [Record] = []
        public var inboxCount = 0
        public var pendingProposals = 0
        public var unverified = 0
        public var studying: [Record] = []
        public var recent: [Record] = []
        public var totalRecords = 0
        public init() {}
    }

    public func desk() throws -> Desk {
        var d = Desk()
        d.dossiers = try records(Filter(kinds: [.dossier], includeDone: false))
        d.manuscripts = try records(Filter(kinds: [.manuscript])).filter { $0.status != Workflow.published }
        let inboxKinds = Area.inbox.kinds
        d.inbox = try records(Filter(kinds: inboxKinds, includeDone: false))
        d.inboxCount = d.inbox.count
        d.inbox = Array(d.inbox.prefix(6))
        d.pendingProposals = try db.query("SELECT COUNT(*) AS n FROM proposals WHERE status = 'pending'").first?["n"]?.int ?? 0
        d.unverified = try count(where: "verified = 0")
        d.studying = try records(Filter(kinds: [.course, .studyUnit], includeDone: false))
            .filter { $0.status == "In progress" || $0.status == "Studying" }
        let primary = Set(Area.primary.flatMap(\.kinds))
        d.recent = Array(try records(Filter(limit: 60)).filter { primary.contains($0.kind) }.prefix(8))
        d.totalRecords = try count(where: "1 = 1")
        return d
    }

    // MARK: Duplicates

    /// Pairs of records that may describe the same thing: equal DOI / ISBN / citation key,
    /// or titles whose significant words overlap by at least `threshold` (Jaccard).
    public func duplicateCandidates(threshold: Double = 0.6, kinds: [RecordKind]? = nil) throws -> [DuplicateCandidate] {
        let all = try records(Filter(kinds: kinds))
        var result: [DuplicateCandidate] = []
        let byKind = Dictionary(grouping: all, by: { $0.kind.area == .inbox ? RecordKind.note : $0.kind })
        for group in byKind.values where group.count > 1 {
            let tokens = group.map { Self.significantWords($0.title) }
            for i in 0..<group.count {
                for j in (i + 1)..<group.count {
                    let a = group[i], b = group[j]
                    if let key = ["doi", "isbn", "citekey"].first(where: { k in
                        let x = a.fields[k]?.lowercased() ?? "", y = b.fields[k]?.lowercased() ?? ""
                        return !x.isEmpty && x == y
                    }) {
                        result.append(DuplicateCandidate(a: a, b: b, score: 1, reason: "same \(key)"))
                        continue
                    }
                    let ta = tokens[i], tb = tokens[j]
                    guard !ta.isEmpty, !tb.isEmpty else { continue }
                    let score = Double(ta.intersection(tb).count) / Double(ta.union(tb).count)
                    if score >= threshold {
                        result.append(DuplicateCandidate(a: a, b: b, score: (score * 100).rounded() / 100, reason: "similar title"))
                    }
                }
            }
        }
        return result.sorted { $0.score > $1.score }
    }

    static let stopWords: Set<String> = ["the", "a", "an", "of", "and", "or", "in", "on", "for", "to", "de", "het", "een",
                                         "van", "en", "theory", "towards", "toward", "with", "by"]

    static func significantWords(_ s: String) -> Set<String> {
        Set(s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count > 1 && !stopWords.contains($0) })
    }

    // MARK: Strategy & Ventures overview (CORTEX 1.0 dashboard)

    public struct Dashboard: Sendable {
        public var objectives: [Record] = []
        public var projects: [Record] = []
        public var nextActions: [Record] = []
        public var deadlines: [Record] = []
        public var inbox: [Record] = []
        public var pipeline: [Record] = []
        public var experiments: [Record] = []
        public var learning: [Record] = []
        public var recent: [Record] = []
        public var totalRecords = 0
        public init() {}
    }

    public func dashboard(now: Date = Date(), horizonDays: Int = 45) throws -> Dashboard {
        var d = Dashboard()
        d.objectives = try records(Filter(kinds: [.objective], includeDone: false))
        d.projects = try records(Filter(kinds: [.project], includeDone: false)).filter { $0.status != "On hold" }
        d.nextActions = try records(Filter(kinds: [.action], includeDone: false))
            .filter { $0.status == "Next" }
            .sorted(by: Self.urgency)
        let horizon = now.addingTimeInterval(Double(horizonDays) * 86_400)
        d.deadlines = try fetch("""
        SELECT * FROM records WHERE due_date IS NOT NULL AND due_date <= ? ORDER BY due_date
        """, [.double(horizon.timeIntervalSince1970)]).filter { !$0.isDone }
        d.inbox = try records(Filter(kinds: [.note], includeDone: false, limit: 12))
        d.pipeline = try records(Filter(kinds: [.opportunity, .tender, .consultation], includeDone: false))
            .sorted(by: Self.urgency)
        d.experiments = try records(Filter(kinds: [.experiment, .hypothesis], includeDone: false))
            .filter { $0.status == "Running" || $0.status == "Testing" }
        d.learning = try records(Filter(kinds: [.course, .certification], includeDone: false))
            .filter { $0.status != "Planned" }
        d.recent = try records(Filter(kinds: Area.secondary.flatMap(\.kinds), limit: 10))
        d.totalRecords = try count(where: "1 = 1")
        return d
    }

    /// Higher priority first, then earliest due date, then most recently touched.
    public static func urgency(_ a: Record, _ b: Record) -> Bool {
        if a.priority != b.priority { return a.priority > b.priority }
        switch (a.dueDate, b.dueDate) {
        case let (x?, y?) where x != y: return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return a.updatedAt > b.updatedAt
        }
    }
}
