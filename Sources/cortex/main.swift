// `cortex` — command-line access to the same database the app uses.
// It is the integration surface for shell scripts and AI agents; the contract is in docs/AGENTS.md.
import CortexDomain
import CortexNews
import CortexMarkdown
import CortexPublish
import CortexServer
import CortexStore
import CortexWriting
import Foundation

let usage = """
usage: cortex <command> [arguments] [--json]

Read
  search <query…> [--kind k] [--limit n]   Full-text search (supports #tag and kind:<kind>)
  list [kind|--kind k] [--unverified]      List records, optionally of one kind
  show <id>                                Record as Markdown with its connections
  get <id>                                 Record with connections, evidence, attachments (best with --json)
  dossier <id>                             Everything a dossier gathers, grouped by kind
  summary <id>                             Structured research summary of a dossier
  evidence <id>                            Evidence for and against a hypothesis or claim
  duplicates [--threshold 0.6] [--kind k]  Records that may describe the same thing
  history <id>                             Revision history of a record
  deleted                                  Deleted records that can be restored
  desk | dashboard                         Research desk | Strategy & Ventures overview
  kinds | relations                        Vocabularies

Propose (for agents: nothing changes until a person accepts it in the app)
  propose note --title T [--body B] [--kind k] [--field key=value]… [--tag t]… [--link id:relation]… [--epistemic e]
  propose evidence <evidence-id> <claim-id> --relation supports|contradicts [--strength s] [--locator p] [--note n]
  propose link <from-id> <to-id> --relation r
  propose update <id> [--title T] [--body B] [--field key=value]… [--tag t]…
  propose revision <manuscript-id> --body-file revised.md [--title T]
  propose manuscript --title T [--body-file draft.md | --body B] [--field key=value]… [--tag t]… [--link id:relation]…
                                           A new manuscript; accepted, it lands in Publications as a Draft
  propose --json-file proposal.json            (use - for stdin)
      all: --rationale "why" --agent NAME  (or set CORTEX_AGENT)  [--request <request-id>]
  proposals [--status pending|accepted|rejected|all] [--request <id>]
Agent requests (asked from the app's command bar, with the person's current context)
  requests [--status open|answered|closed|all]
  request <id>                             Instruction, workspace, dossier and selected records
  request done <id> [--note "summary"]     Mark answered once your proposals are in

Write (refused when CORTEX_AGENT is set)
  capture <text…>                          Quick capture (e.g. "theory: Agency theory #firm")
  link <from-id> <to-id> [relation] [--strength s] [--locator p] [--note n]
  restore <revision-id>                    Restore an earlier state or a deleted record
  import <folder> [--format markdown|notion] [--kind k] [--link-to id] [--relation r] [--tag t] [--dry-run]
  import-bibtex <file.bib> [--link-to id] [--tag t] [--checked] [--dry-run]   (entries stay unverified unless --checked)
  fixtures load|remove                     The illustrative "The Firm" dossier (#fixture)

Output
  export <folder>                          Everything as Obsidian Markdown (private workspace; not for publishing)
  render <manuscript-id> [--html file] [--markdown file]   Manuscript with citations and bibliography
  publication issues|preview|status <manuscript-id>      Read-only; publishing happens in the app
  receipts <manuscript-id>                 Convergency receipts that confirmed each published revision
Web Composer (authenticated local API; see docs/API.md)
  serve [--port 4310] [--allow-host host:port]   Run the API and the web Composer on 127.0.0.1
  radars [list] | radars import <file.json>   What each radar has waiting; bring in radars and findings (docs/API.md, "Radars")
  composer link [--view hub] [--mode m] [--text t] [--open id] [--article id]   A Composer URL with a one-time pairing code
  composer sessions | composer revoke <id|all>     Paired browsers

Convergency (the public site; n8n carries payloads, Convergency confirms them)
  convergency config [--status-url URL] [--public-url URL]   Show or set where status and articles are read
  convergency reconcile [manuscript-id]    Confirm deliveries still waiting for Convergency
  convergency import                       Import public articles as publication records (no duplicates)

Ids may be shortened to any unique prefix. Database: $CORTEX_DB or ~/Library/Application Support/Cortex/cortex.sqlite
"""

// MARK: Arguments

let booleanFlags: Set<String> = ["json", "dry-run", "unverified", "help", "checked"]
var positional: [String] = []
var options: [String: [String]] = [:]
do {
    var it = CommandLine.arguments.dropFirst().makeIterator()
    while let arg = it.next() {
        if arg.hasPrefix("--"), arg.count > 2 {
            let name = String(arg.dropFirst(2))
            if booleanFlags.contains(name) { options[name, default: []].append("true") }
            else { options[name, default: []].append(it.next() ?? "") }
        } else {
            positional.append(arg)
        }
    }
}
func opt(_ name: String) -> String? { options[name]?.last }
func flag(_ name: String) -> Bool { options[name] != nil }
let json = flag("json")
let agent = opt("agent") ?? ProcessInfo.processInfo.environment["CORTEX_AGENT"]

func fail(_ message: String) -> Never {
    if json {
        print(jsonString(["error": message]))
    } else {
        FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    }
    exit(1)
}

func jsonString<T: Encodable>(_ value: T) -> String {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    enc.dateEncodingStrategy = .iso8601
    return String(data: (try? enc.encode(value)) ?? Data("{}".utf8), encoding: .utf8)!
}

func line(_ r: Record) -> String {
    let due = r.dueDate.map { "  due " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""
    let tags = r.tags.isEmpty ? "" : "  " + r.tags.map { "#" + $0 }.joined(separator: " ")
    let flags = (r.verified ? "" : "  [unverified]") + (r.isAgentGenerated ? "  [\(r.origin)]" : "")
    return "\(r.id.count == 36 ? String(r.id.prefix(8)) : r.id)  [\(r.kind.title)] \(r.displayTitle)  (\(r.status))\(due)\(tags)\(flags)"
}

func emit(_ records: [Record]) {
    if json { print(jsonString(records)) } else { records.forEach { print(line($0)) } }
}

func requireHuman(_ command: String) {
    if agent != nil { fail("`\(command)` changes the database directly and is not available to agents. Use `cortex propose …` instead.") }
}

guard let command = positional.first, !flag("help") || positional.count > 0 else { print(usage); exit(0) }
let rest = Array(positional.dropFirst())

/// Runs async work from this synchronous script.
func blocking<T>(_ work: @escaping () async throws -> T) throws -> T {
    var result: Result<T, Error>?
    let done = DispatchSemaphore(value: 0)
    Task { do { result = .success(try await work()) } catch { result = .failure(error) }; done.signal() }
    done.wait()
    return try result!.get()
}

/// Small views of records for JSON output.
struct Ref: Encodable {
    let id: String, kind: String, title: String, status: String, verified: Bool, origin: String
    init(_ r: Record) { id = r.id; kind = r.kind.rawValue; title = r.title; status = r.status; verified = r.verified; origin = r.origin }
}

struct EvidenceRef: Encodable {
    let link_id: String, relation: String, strength: String?, locator: String, note: String, link_origin: String, evidence: Ref
    init(_ e: EvidenceItem) {
        link_id = e.link.id; relation = e.link.relation.rawValue; strength = e.link.strength?.rawValue
        locator = e.link.locator; note = e.link.note; link_origin = e.link.origin; evidence = Ref(e.evidence)
    }
}

do {
    let store = try RecordStore(path: try RecordStore.defaultPath())
    store.actor = agent.map { "agent:\($0)" } ?? "cli"

    func resolve(_ prefix: String?) throws -> Record {
        guard let prefix, !prefix.isEmpty else { fail("missing record id") }
        return try store.resolve(prefix)
    }

    func kindOption() -> RecordKind? {
        guard let k = opt("kind") else { return nil }
        guard let kind = RecordKind(loose: k) else { fail("unknown kind \(k) (see `cortex kinds`)") }
        return kind
    }

    func fieldsOption() -> [String: String]? {
        guard let raw = options["field"] else { return nil }
        var fields: [String: String] = [:]
        for f in raw {
            guard let eq = f.firstIndex(of: "=") else { fail("--field expects key=value, got \(f)") }
            fields[String(f[..<eq])] = String(f[f.index(after: eq)...])
        }
        return fields
    }

    func submit(_ p: Proposal) throws {
        let saved = try store.propose(p)
        if let r = saved.requestID, let req = try store.agentRequest(r), req.status == .open {
            try store.setAgentRequest(r, status: .answered, agent: saved.agent)
        }
        if json { print(jsonString(["proposal_id": saved.id, "status": saved.status.rawValue])) }
        else { print("Proposal \(saved.id.prefix(8)) (\(saved.action.title)) is waiting for review in CORTEX.") }
    }

    switch command {
    // MARK: Read
    case "search":
        emit(try store.search(rest.joined(separator: " "), kinds: kindOption().map { [$0] },
                              limit: opt("limit").flatMap(Int.init) ?? 200))

    case "list":
        var filter = RecordStore.Filter(unverifiedOnly: flag("unverified"))
        if let k = rest.first ?? opt("kind") {
            guard let kind = RecordKind(loose: k) else { fail("unknown kind \(k)") }
            filter.kinds = [kind]
        }
        emit(try store.records(filter))

    case "show":
        let r = try resolve(rest.first)
        if json { emit([r]); break }
        print(MarkdownBridge(store: store).render(r))
        for c in try store.connections(of: r.id) { print("  \(c.label) → \(line(c.other))") }

    case "get":
        let r = try resolve(rest.first)
        struct Conn: Encodable { let link_id, relation, label, direction: String; let strength: String?; let locator, note: String; let other: Ref }
        struct Full: Encodable {
            let record: Record; let connections: [Conn]; let evidence: [EvidenceRef]
            let attachments: [Attachment]; let revisions: Int; let publication: PublicationState?
        }
        let conns = try store.connections(of: r.id).map {
            Conn(link_id: $0.link.id, relation: $0.link.relation.rawValue, label: $0.label, direction: $0.outgoing ? "outgoing" : "incoming",
                 strength: $0.link.strength?.rawValue, locator: $0.link.locator, note: $0.link.note, other: Ref($0.other))
        }
        let full = Full(record: r, connections: conns, evidence: try store.evidence(for: r.id).map(EvidenceRef.init),
                        attachments: try store.attachments(of: r.id), revisions: try store.revisions(of: r.id).count,
                        publication: r.kind == .manuscript ? try store.publicationState(r.id) : nil)
        if json { print(jsonString(full)); break }
        print(line(r))
        conns.forEach { print("  \($0.label) → [\($0.other.kind)] \($0.other.title)") }

    case "dossier", "summary":
        let d = try store.dossierSummary(try resolve(rest.first).id)
        struct Hyp: Encodable { let hypothesis: Ref; let supporting, contradicting: [EvidenceRef]; let balance: EvidenceBalance }
        struct Summary: Encodable {
            let dossier: Ref; let question: String
            let groups: [String: [Ref]]
            let hypotheses: [Hyp]
            let open_questions: [Ref]; let unverified: [Ref]
            let sources: [[String: String]]
            let manuscripts: [[String: String]]
        }
        let hyps = d.hypotheses.map {
            Hyp(hypothesis: Ref($0.hypothesis), supporting: $0.evidence.filter(\.supports).map(EvidenceRef.init),
                contradicting: $0.evidence.filter { !$0.supports }.map(EvidenceRef.init), balance: $0.balance)
        }
        let summary = Summary(
            dossier: Ref(d.dossier), question: d.dossier.fields["question"] ?? "",
            groups: d.members.mapValues { $0.map(Ref.init) }, hypotheses: hyps,
            open_questions: d.openQuestions.map(Ref.init), unverified: d.unverified.map(Ref.init),
            sources: d.records(.source).map { ["id": $0.id, "title": $0.title, "citekey": $0.fields["citekey"] ?? "",
                                               "verified": $0.verified ? "true" : "false"] },
            manuscripts: d.records(.manuscript).map { ["id": $0.id, "title": $0.title, "status": $0.status,
                                                       "words": String(WordCount.count($0.body))] })
        if json { print(jsonString(summary)); break }
        print("\(d.dossier.title)\n\(summary.question)\n")
        for h in hyps {
            print("• \(h.hypothesis.title) (\(h.hypothesis.status)) — for \(h.balance.supporting), against \(h.balance.contradicting)")
            for e in h.supporting { print("    + \(e.evidence.title) [\(e.strength ?? "unrated")]\(e.evidence.verified ? "" : " [unverified]")") }
            for e in h.contradicting { print("    − \(e.evidence.title) [\(e.strength ?? "unrated")]\(e.evidence.verified ? "" : " [unverified]")") }
        }
        for kind in [RecordKind.question, .framework, .source, .finding, .counterargument, .manuscript] where !d.records(kind).isEmpty {
            print("\n\(kind.pluralTitle)")
            d.records(kind).forEach { print("  " + line($0)) }
        }
        if !d.unverified.isEmpty { print("\n\(d.unverified.count) unverified records in this dossier.") }

    case "evidence":
        let r = try resolve(rest.first)
        let items = try store.evidence(for: r.id)
        if json {
            struct Out: Encodable { let claim: Ref; let balance: EvidenceBalance; let evidence: [EvidenceRef] }
            print(jsonString(Out(claim: Ref(r), balance: EvidenceBalance(items), evidence: items.map(EvidenceRef.init))))
            break
        }
        print(line(r))
        for e in items {
            print("  \(e.supports ? "+" : "−") \(e.evidence.displayTitle) [\(e.link.strength?.rawValue ?? "unrated")] \(e.link.locator) \(e.link.note)")
        }

    case "duplicates":
        let found = try store.duplicateCandidates(threshold: opt("threshold").flatMap(Double.init) ?? 0.6,
                                                  kinds: kindOption().map { [$0] })
        if json {
            struct Dup: Encodable { let a: Ref, b: Ref, score: Double, reason: String }
            print(jsonString(found.map { Dup(a: Ref($0.a), b: Ref($0.b), score: $0.score, reason: $0.reason) }))
            break
        }
        for d in found { print("\(String(format: "%.2f", d.score))  \(d.reason)\n   \(line(d.a))\n   \(line(d.b))") }
        if found.isEmpty { print("No likely duplicates.") }

    case "history":
        let r = try resolve(rest.first)
        let revs = try store.revisions(of: r.id)
        if json { print(jsonString(revs)); break }
        for v in revs {
            print("\(v.id.prefix(8))  \(v.createdAt.formatted(date: .abbreviated, time: .shortened))  \(v.reason)\(v.label.isEmpty ? "" : " “\(v.label)”")  \(v.wordCount) words  by \(v.author)")
        }

    case "deleted":
        let revs = try store.deletedRecords()
        if json { print(jsonString(revs)); break }
        for v in revs { print("\(v.id.prefix(8))  [\(v.kind.title)] \(v.title)  deleted \(v.createdAt.formatted())") }

    case "desk":
        let d = try store.desk()
        if json {
            struct DeskOut: Encodable { let dossiers, manuscripts, inbox, studying: [Ref]; let pending_proposals, unverified, total: Int }
            print(jsonString(DeskOut(dossiers: d.dossiers.map(Ref.init), manuscripts: d.manuscripts.map(Ref.init),
                                     inbox: d.inbox.map(Ref.init), studying: d.studying.map(Ref.init),
                                     pending_proposals: d.pendingProposals, unverified: d.unverified, total: d.totalRecords)))
            break
        }
        for (title, records) in [("Dossiers", d.dossiers), ("Manuscripts", d.manuscripts), ("Studying", d.studying), ("Inbox", d.inbox)]
        where !records.isEmpty {
            print("\n\(title)")
            records.forEach { print("  " + line($0)) }
        }
        print("\n\(d.totalRecords) records · \(d.inboxCount) in inbox · \(d.pendingProposals) proposals to review · \(d.unverified) unverified")

    case "dashboard":
        let d = try store.dashboard()
        let sections: [(String, [Record])] = [("Objectives", d.objectives), ("Projects", d.projects),
                                              ("Next actions", d.nextActions), ("Deadlines", d.deadlines),
                                              ("Pipeline", d.pipeline), ("Inbox", d.inbox)]
        for (title, records) in sections where !records.isEmpty {
            print("\n\(title)")
            records.forEach { print("  " + line($0)) }
        }
        print("\n\(d.totalRecords) records")

    case "kinds":
        if json {
            print(jsonString(RecordKind.allCases.map { ["kind": $0.rawValue, "title": $0.title, "area": $0.area.rawValue,
                                                         "statuses": $0.statuses.joined(separator: "|"),
                                                         "fields": $0.fields.map(\.key).joined(separator: ",")] }))
            break
        }
        for area in Area.allCases { print("\(area.title): " + area.kinds.map(\.rawValue).joined(separator: ", ")) }
        print("\nEpistemic: " + Epistemic.allCases.map(\.rawValue).joined(separator: ", "))
        print("Source types: " + SourceType.allCases.map(\.rawValue).joined(separator: ", "))

    case "relations":
        if json { print(jsonString(Relation.allCases.map { ["relation": $0.rawValue, "forward": $0.forward, "inverse": $0.inverse] })); break }
        for r in Relation.allCases { print("\(r.rawValue): \(r.forward) / \(r.inverse)") }
        print("\nEvidence strength: " + EvidenceStrength.allCases.map(\.rawValue).joined(separator: ", "))

    // MARK: Propose
    case "propose":
        guard let agentName = agent, !agentName.isEmpty else { fail("Proposals need an agent name: --agent NAME or CORTEX_AGENT.") }
        let rationale = opt("rationale") ?? ""
        let requestID = try opt("request").map { r -> String in
            guard let req = try store.agentRequest(r) else { fail("no agent request \(r)") }
            return req.id
        }
        if let file = opt("json-file") {
            let data = file == "-" ? FileHandle.standardInput.readDataToEndOfFile() : try Data(contentsOf: URL(fileURLWithPath: file))
            struct Input: Decodable { let action: Proposal.Action; let target_id: String?; let payload: ProposalPayload; let rationale: String? }
            let input = try JSONDecoder().decode(Input.self, from: data)
            try submit(Proposal(agent: agentName, action: input.action, targetID: try input.target_id.map { try resolve($0).id },
                                payload: input.payload, rationale: input.rationale ?? rationale, requestID: requestID))
            break
        }
        guard let sub = rest.first else { fail("propose note|evidence|link|update|revision|manuscript …") }
        let args = Array(rest.dropFirst())
        switch sub {
        case "note", "record":
            guard let title = opt("title") else { fail("propose note needs --title") }
            let links = try (options["link"] ?? []).map { spec -> ProposedLink in
                let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
                return ProposedLink(to: try resolve(parts[0]).id, relation: parts.count > 1 ? parts[1] : "related")
            }
            try submit(Proposal(agent: agentName, action: .createRecord,
                                payload: ProposalPayload(kind: kindOption()?.rawValue ?? "note", title: title, body: opt("body"),
                                                         fields: fieldsOption(), tags: options["tag"], epistemic: opt("epistemic"),
                                                         links: links.isEmpty ? nil : links),
                                rationale: rationale, requestID: requestID))
        case "evidence", "link":
            guard args.count >= 2 else { fail("propose \(sub) <from-id> <to-id> --relation r") }
            let from = try resolve(args[0]), to = try resolve(args[1])
            try submit(Proposal(agent: agentName, action: sub == "evidence" ? .addEvidence : .link,
                                payload: ProposalPayload(from: from.id, to: to.id,
                                                         relation: opt("relation") ?? (sub == "evidence" ? "supports" : "related"),
                                                         strength: opt("strength"), locator: opt("locator"), note: opt("note")),
                                rationale: rationale, requestID: requestID))
        case "update":
            let target = try resolve(args.first)
            try submit(Proposal(agent: agentName, action: .updateRecord, targetID: target.id,
                                payload: ProposalPayload(title: opt("title"), body: opt("body"), fields: fieldsOption(),
                                                         tags: options["tag"], epistemic: opt("epistemic")),
                                rationale: rationale, requestID: requestID))
        case "revision":
            let target = try resolve(args.first)
            let body = try opt("body-file").map { try String(contentsOfFile: $0, encoding: .utf8) } ?? opt("body")
            try submit(Proposal(agent: agentName, action: .reviseManuscript, targetID: target.id,
                                payload: ProposalPayload(title: opt("title"), body: body), rationale: rationale, requestID: requestID))
        case "manuscript":
            guard let title = opt("title") else { fail("propose manuscript needs --title") }
            let body = try opt("body-file").map { try String(contentsOfFile: $0, encoding: .utf8) } ?? opt("body")
            let links = try (options["link"] ?? []).map { spec -> ProposedLink in
                let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
                return ProposedLink(to: try resolve(parts[0]).id, relation: parts.count > 1 ? parts[1] : "partOf")
            }
            try submit(Proposal(agent: agentName, action: .createManuscript,
                                payload: ProposalPayload(title: title, body: body, fields: fieldsOption(), tags: options["tag"],
                                                         links: links.isEmpty ? nil : links),
                                rationale: rationale, requestID: requestID))
        default:
            fail("unknown proposal type \(sub)")
        }

    case "proposals":
        let status = opt("status") ?? "pending"
        var list = try store.proposals(status: status == "all" ? nil : Proposal.Status(rawValue: status))
        if let r = opt("request") { list = list.filter { $0.requestID.map { $0.hasPrefix(r) } ?? false } }
        if json { print(jsonString(list)); break }
        for p in list {
            print("\(p.id.prefix(8))  \(p.status.rawValue)  \(p.action.title)  by \(p.agent)  \(p.payload.title ?? p.targetID ?? "")  — \(p.rationale)")
        }
        if list.isEmpty { print("No \(status) proposals.") }

    case "accept", "reject":
        fail("Proposals are accepted or rejected by a person in the CORTEX app (Review ▸ Agent Proposals).")

    // MARK: Write
    case "capture":
        requireHuman(command)
        guard let r = QuickCapture.parse(rest.joined(separator: " ")) else { fail("nothing to capture") }
        var record = r
        record.origin = "cli"
        let saved = try store.save(record)
        if json { emit([saved]) } else { print(line(saved)) }

    case "link":
        requireHuman(command)
        guard rest.count >= 2 else { fail("link <from-id> <to-id> [relation]") }
        let relation = rest.count > 2 ? (Relation(rawValue: rest[2]) ?? .related) : .related
        let a = try resolve(rest[0]), b = try resolve(rest[1])
        try store.link(a.id, to: b.id, as: relation, strength: opt("strength").flatMap(EvidenceStrength.init(rawValue:)),
                       locator: opt("locator") ?? "", note: opt("note") ?? "")
        print("\(a.displayTitle) — \(relation.forward) → \(b.displayTitle)")

    case "restore":
        requireHuman(command)
        guard let id = rest.first else { fail("restore <revision-id>") }
        let match = try store.db.query("SELECT id FROM revisions WHERE id LIKE ? LIMIT 2", [.text(id + "%")])
        guard match.count == 1, let full = match[0]["id"]?.string else { fail("no unique revision \(id)") }
        let r = try store.restore(full)
        print("Restored: " + line(r))

    case "import":
        requireHuman(command)
        guard let path = rest.first else { fail("import <folder>") }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        var o = MarkdownBridge.ImportOptions(defaultKind: kindOption() ?? .note, tags: options["tag"] ?? [], dryRun: flag("dry-run"))
        if let target = opt("link-to") { o.linkTo = try resolve(target).id }
        if let r = opt("relation") { o.relation = Relation(rawValue: r) ?? .partOf }
        let format = opt("format") ?? (MarkdownBridge.looksLikeNotion(url) ? "notion" : "markdown")
        let report = format == "notion" ? try NotionImporter(store: store).importExport(url, options: o)
            : try MarkdownBridge(store: store).importFolder(url, options: o)
        if json { print(jsonString(["format": format, "created": "\(report.created)", "updated": "\(report.updated)",
                                    "links": "\(report.links)", "dry_run": "\(o.dryRun)"])); break }
        print("\(o.dryRun ? "Would import" : "Imported") (\(format)): \(report.created) new, \(report.updated) updated, \(report.links) links"
              + (report.skipped.isEmpty ? "" : ", skipped \(report.skipped.count)"))
        if o.dryRun { report.titles.prefix(40).forEach { print("  " + $0) } }

    case "import-bibtex":
        requireHuman(command)
        guard let path = rest.first else { fail("import-bibtex <file.bib>") }
        var o = MarkdownBridge.ImportOptions(tags: options["tag"] ?? [], dryRun: flag("dry-run"), sourcesVerified: flag("checked"))
        if let target = opt("link-to") { o.linkTo = try resolve(target).id; o.relation = .related }
        let report = try BibTeX.importFile(URL(fileURLWithPath: (path as NSString).expandingTildeInPath), into: store, options: o)
        print("\(o.dryRun ? "Would import" : "Imported") \(report.created) new and \(report.updated) updated sources.")

    case "fixtures":
        requireHuman(command)
        switch rest.first {
        case "load": print("Loaded: " + line(try ResearchFixtures.load(into: store)))
        case "remove": print("Removed \(try ResearchFixtures.remove(from: store)) fixture records (restorable via `cortex deleted`).")
        default: fail("fixtures load|remove")
        }

    // MARK: Output
    case "export":
        guard let path = rest.first else { fail("export <folder>") }
        let report = try MarkdownBridge(store: store).export(to: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        print("Exported \(report.written) records to \(report.folder.path)")

    case "render":
        let m = try resolve(rest.first)
        guard m.kind == .manuscript else { fail("\(m.displayTitle) is not a manuscript") }
        var renderer = ManuscriptRenderer(store: store)
        renderer.mediaURL = { a in
            (try? Data(contentsOf: store.fileURL(for: a))).map { "data:\(a.mime);base64,\($0.base64EncodedString())" } ?? ""
        }
        let rendered = try renderer.render(m)
        if let out = opt("html") { try HTMLDocument.standalone(rendered).write(toFile: out, atomically: true, encoding: .utf8) }
        if let out = opt("markdown") { try rendered.resolvedMarkdown.write(toFile: out, atomically: true, encoding: .utf8) }
        if opt("html") == nil && opt("markdown") == nil { print(rendered.resolvedMarkdown) }
        if !rendered.unresolvedKeys.isEmpty {
            FileHandle.standardError.write("Unresolved citations: \(rendered.unresolvedKeys.joined(separator: ", "))\n".data(using: .utf8)!)
        }

    case "publication":
        guard rest.count >= 2 else { fail("publication issues|preview|status <manuscript-id>") }
        let m = try resolve(rest[1])
        let service = PublicationService(store: store)
        switch rest[0] {
        case "issues":
            let issues = try service.issues(for: m)
            if json { print(jsonString(issues.map { ["severity": $0.severity.rawValue, "message": $0.message] })); break }
            issues.forEach { print("\($0.severity == .blocking ? "✗" : "!") \($0.message)") }
            if issues.isEmpty { print("Ready for approval.") }
        case "preview":
            let p = try service.prepare(m.id)
            print(p.previewJSON)
            FileHandle.standardError.write("sha256 \(p.sha256)  revision \(p.payload.revision)  \(p.json.count) bytes\n".data(using: .utf8)!)
        case "status":
            let s = try store.publicationState(m.id)
            if json { print(jsonString(s)); break }
            print("\(m.displayTitle): \(m.status); published revision \(s.revisionNumber)\(s.publicURL.map { " at \($0)" } ?? "")")
            for e in try store.publicationEvents(of: m.id) {
                print("  \(e.createdAt.formatted())  \(e.action)  r\(e.revisionNumber)  \(e.mode)  \(e.httpStatus.map(String.init) ?? "")  \(e.message)")
            }
        default:
            fail("publication issues|preview|status <manuscript-id>")
        }

    // MARK: Agent requests
    case "requests":
        let status = opt("status") ?? "open"
        let list = try store.agentRequests(status: status == "all" ? nil : AgentRequest.Status(rawValue: status))
        if json { print(jsonString(list)); break }
        for r in list {
            print("\(r.id.prefix(8))  \(r.status.rawValue)  \(r.context.workspace)  \(r.context.selection.count) selected  — \(r.instruction)")
        }
        if list.isEmpty { print("No \(status) requests.") }

    case "request":
        if rest.first == "done" {
            guard let id = rest.dropFirst().first, let r = try store.agentRequest(id) else { fail("request done <id> [--note text]") }
            try store.setAgentRequest(r.id, status: .answered, agent: agent ?? "", note: opt("note"))
            print(json ? jsonString(["request_id": r.id, "status": "answered"]) : "Request \(r.id.prefix(8)) marked answered.")
            break
        }
        guard let id = rest.first, let r = try store.agentRequest(id) else { fail("request <id>") }
        let records = try store.records(ids: r.context.selection.map(\.id) + (r.context.dossier.map { [$0.id] } ?? []))
        if json {
            struct Out: Encodable { let request: AgentRequest; let records: [Record]; let proposals: [Proposal] }
            print(jsonString(Out(request: r, records: records, proposals: try store.proposals(requestID: r.id))))
            break
        }
        print("Request \(r.id)  (\(r.status.rawValue), \(r.createdAt.formatted()))\n\n\(r.instruction)\n")
        print("Workspace: \(r.context.workspace)\(r.context.view.isEmpty ? "" : " · \(r.context.view)")")
        if let d = r.context.dossier { print("Dossier: \(d.title)  (\(d.id))") }
        if !r.context.trail.isEmpty { print("Path: " + r.context.trail.map(\.title).joined(separator: " › ")) }
        print("Selected:")
        r.context.selection.forEach { print("  \($0.id)  [\($0.kind)] \($0.title)") }
        print("\nAnswer with `cortex propose … --request \(r.id.prefix(8))`; nothing changes until the person accepts.")

    // MARK: Convergency
    case "receipts":
        let m = try resolve(rest.first)
        let list = try store.receipts(of: m.id)
        if json { print(jsonString(list)); break }
        for r in list {
            print("r\(r.revision)  \(r.receiptID)  \(r.status)  persisted \(r.persisted ? "yes" : "unverified")  via \(r.via)  \(r.url)")
        }
        if list.isEmpty { print("No receipts. A manuscript has receipts once Convergency confirms storing it.") }

    case "serve":
        requireHuman("serve")
        let port = opt("port").flatMap { UInt16($0) } ?? ComposerLinks.port(store)
        let host = try ComposerHost(databasePath: try RecordStore.defaultPath(), port: port, extraHosts: options["allow-host"] ?? [])
        if ComposerLinks.webRoot() == nil { print("Note: the web Composer's files were not found; only the API is served.") }
        host.start { error in
            if let error { FileHandle.standardError.write("Could not listen on 127.0.0.1:\(port): \(error)\n".data(using: .utf8)!); exit(1) }
        }
        // Remember an explicit --port so the app and `composer link` use it; never forget a saved one.
        if opt("port") != nil { try store.setSetting(ComposerLinks.portSetting, String(port)) }
        print("CORTEX API and web Composer on http://127.0.0.1:\(port)/composer/")
        print("Pair a browser (link valid 5 minutes, once): \(try ComposerLinks.url(store: store))")
        dispatchMain()

    case "radars":
        // Findings come in undecided, so this is open to agents: only you accept or dismiss them.
        let news = try NewsStore(path: NewsStore.path(besideDatabase: try RecordStore.defaultPath()))
        switch rest.first ?? "list" {
        case "import":
            guard rest.count > 1 else { fail("usage: cortex radars import <file.json>") }
            let r = try news.importRadars(try Data(contentsOf: URL(fileURLWithPath: (rest[1] as NSString).expandingTildeInPath)))
            print("\(r.radars) radars, \(r.findings) findings, \(r.newFeeds.count) new sources. New sources are read at the next refresh.")
        case "list":
            let signals = try news.signals()
            for r in try news.radars() {
                print("\(r.name): \(signals.filter { $0.radar == r.id && $0.state == .new }.count) to look at, \(r.feeds.count) sources")
            }
        default:
            fail("usage: cortex radars list|import <file.json>")
        }

    case "composer":
        switch rest.first ?? "link" {
        case "link":
            requireHuman("composer link")
            var ctx: [(String, String)] = []
            for k in ["view", "mode", "text", "title", "url", "open", "article", "file"] { if let v = opt(k) { ctx.append((k, v)) } }
            print(try ComposerLinks.url(store: store, context: ctx).absoluteString)
        case "sessions":
            let list = APIAuth(store: store).sessions()
            if json {
                struct S: Encodable { let id: String, name: String, created_at: Date, last_used_at: Date? }
                print(jsonString(list.map { S(id: $0.id, name: $0.name, created_at: $0.createdAt, last_used_at: $0.lastUsedAt) }))
            } else if list.isEmpty {
                print("No paired browsers.")
            } else {
                for s in list { print("\(s.id)  \(s.name)  paired \(s.createdAt.formatted())" + (s.lastUsedAt.map { "  last used \($0.formatted())" } ?? "")) }
            }
        case "revoke":
            requireHuman("composer revoke")
            guard rest.count > 1 else { fail("usage: cortex composer revoke <session-id|all>") }
            print(try APIAuth(store: store).revoke(rest[1]) ? "Revoked." : "No such session.")
        default:
            fail("usage: cortex composer link|sessions|revoke")
        }

    case "convergency":
        var config = ConvergencyConfig.load(from: store)
        switch rest.first ?? "config" {
        case "config":
            if opt("status-url") != nil || opt("public-url") != nil {
                requireHuman("convergency config")
                if let u = opt("status-url") { config.statusBaseURL = u }
                if let u = opt("public-url") { config.publicBaseURL = u }
                try config.save(to: store)
            }
            let token = Keychain.get(account: ConvergencyConfig.keychainAccount) != nil
            if json { print(jsonString(["status_url": config.statusBaseURL, "public_url": config.publicBaseURL,
                                        "status_token": token ? "set" : "missing"])); break }
            print("Status URL: \(config.statusBaseURL.isEmpty ? "(not set)" : config.statusBaseURL)\(config.statusURL == nil && !config.statusBaseURL.isEmpty ? "  (refused: use HTTPS, or HTTP on this Mac)" : "")")
            print("Public URL: \(config.publicBaseURL.isEmpty ? "(not set)" : config.publicBaseURL)")
            print("Status token: \(token ? "in the Keychain" : "missing (add it in the app's Publishing Settings)")")
        case "reconcile":
            requireHuman("convergency reconcile")
            let reconciler = Reconciler(store: store)
            let one = rest.count > 1 ? try resolve(rest[1]).id : nil
            let outcomes = try blocking(one != nil ? { [try await reconciler.reconcile(one!)] }
                                                     : { try await reconciler.reconcileAll() })
            if json { print(jsonString(outcomes.map { ["record_id": $0.recordID, "state": $0.state.rawValue, "message": $0.message] })); break }
            outcomes.forEach { print("\($0.recordID.prefix(8))  \($0.state.rawValue)  \($0.message)") }
            if outcomes.isEmpty { print("Nothing is waiting for confirmation.") }
        case "import":
            requireHuman("convergency import")
            let o = try blocking { try await Reconciler(store: store).importPublicArticles() }
            if json { print(jsonString(["created": o.created, "updated": o.updated, "demonstration": o.demonstration,
                                        "linked_to_manuscripts": o.linkedToManuscripts])); break }
            print("Imported public articles: \(o.created) new, \(o.updated) updated, \(o.demonstration) demonstration, \(o.linkedToManuscripts) linked to manuscripts.")
        default:
            fail("convergency config|reconcile|import")
        }

    case "help", "-h":
        print(usage)
    default:
        fail("unknown command \(command)\n\n\(usage)")
    }
} catch {
    fail("error: \(error)")
}
