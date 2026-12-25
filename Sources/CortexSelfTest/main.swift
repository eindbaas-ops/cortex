// Executable test suite. XCTest/Swift Testing ship with Xcode, not the Command Line Tools,
// so CORTEX tests itself: `swift run CortexSelfTest`. Exit code 1 on any failure.
import CortexCanvas
import CortexServer
import CortexDomain
import CortexMarkdown
import CortexNews
import CortexPublish
import CortexStore
import CortexWriting
import Foundation

var failures = 0
var passed = 0

func check(_ condition: @autoclosure () throws -> Bool, _ message: String, line: Int = #line) {
    do {
        if try condition() { passed += 1 } else { failures += 1; print("✗ line \(line): \(message)") }
    } catch {
        failures += 1
        print("✗ line \(line): \(message) — threw \(error)")
    }
}

func test(_ name: String, _ body: () throws -> Void) {
    let before = failures
    do { try body() } catch { failures += 1; print("✗ \(name) threw: \(error)") }
    print(failures == before ? "✓ \(name)" : "✗ \(name)")
}

test("quick capture parses kind, tags, priority and due date") {
    let r = QuickCapture.parse("tender: Grid congestion study #energy #Tender !3 due:2027-01-15\nSee TenderNed #rws")!
    check(r.kind == .tender, "kind")
    check(r.title == "Grid congestion study", "title: \(r.title)")
    check(r.tags == ["energy", "tender", "rws"], "tags: \(r.tags)")
    check(r.priority == 3, "priority")
    check(r.dueDate != nil, "due date")
    check(r.status == "Watching", "default status")
    check(r.body == "See TenderNed #rws", "body")

    let plain = QuickCapture.parse("Just a thought: ports need cheaper inspections")!
    check(plain.kind == .note, "unknown prefix stays a note")
    check(plain.title == "Just a thought: ports need cheaper inspections", "title kept")
    check(QuickCapture.parse("   ") == nil, "empty capture rejected")
    check(QuickCapture.parse("todo: call Dana")!.kind == .action, "alias")
}

test("re-categorising keeps compatible status") {
    var r = Record(kind: .note, title: "x", status: "Developing")
    r.change(kind: .idea)
    check(r.status == "Developing", "kept")
    r.change(kind: .tender)
    check(r.status == "Watching", "reset")
}

test("store saves, tags, searches and deletes") {
    let store = try RecordStore.inMemory()
    var tender = Record(kind: .tender, title: "Offshore wind inspection framework", body: "Drone-based inspection of monopiles",
                        fields: ["buyer": "Rijkswaterstaat"], tags: ["Energy", "#drones"])
    tender = try store.save(tender)
    try store.save(Record(kind: .idea, title: "Inspection-as-a-service", tags: ["drones"]))
    try store.save(Record(kind: .course, title: "Strategic Management", tags: ["mba"]))

    check(try store.record(tender.id)?.tags == ["drones", "energy"], "tags normalised")
    check(try store.record(tender.id)?.fields["buyer"] == "Rijkswaterstaat", "fields")
    check(try store.search("inspect").count == 2, "prefix search")
    check(try store.search("monopile").first?.id == tender.id, "body search")
    check(try store.search("rijkswater").first?.id == tender.id, "field search")
    check(try store.search("inspect kind:idea").count == 1, "kind filter")
    check(try store.search("#drones").count == 2, "tag-only search")
    check(try store.search("inspection #energy").count == 1, "text + tag")
    check(try store.search("\"bad (query").isEmpty, "hostile query is safe")
    check(try store.allTags().first?.name == "drones", "tag counts")

    try store.delete(tender.id)
    check(try store.record(tender.id) == nil, "deleted")
    check(try store.search("monopile").isEmpty, "removed from index")
    check(try store.allTags().contains { $0.name == "energy" } == false, "orphan tag pruned")
}

test("relationships are visible from both ends") {
    let store = try RecordStore.inMemory()
    let objective = try store.save(Record(kind: .objective, title: "Launch first venture"))
    let venture = try store.save(Record(kind: .venture, title: "InspectCo"))
    let link = try store.link(venture.id, to: objective.id, as: .supports)
    check(link != nil, "linked")
    check(try store.link(venture.id, to: objective.id, as: .supports) == nil, "duplicate ignored")
    check(try store.link(venture.id, to: venture.id) == nil, "self link refused")
    check(try store.connections(of: objective.id).first?.label == "supported by", "inverse label")
    check(try store.connections(of: venture.id).first?.label == "supports", "forward label")
    check(try store.unconnected().isEmpty, "both connected")
    try store.delete(venture.id)
    check(try store.connections(of: objective.id).isEmpty, "cascade")
}

test("dashboard surfaces active work and deadlines") {
    let store = try RecordStore.inMemory()
    try store.save(Record(kind: .objective, title: "Active objective"))
    try store.save(Record(kind: .objective, title: "Old objective", status: "Achieved"))
    try store.save(Record(kind: .action, title: "Low", priority: 1))
    try store.save(Record(kind: .action, title: "High", priority: 3))
    try store.save(Record(kind: .action, title: "Done", status: "Done"))
    try store.save(Record(kind: .tender, title: "Due soon", dueDate: Date().addingTimeInterval(86_400 * 5)))
    try store.save(Record(kind: .tender, title: "Due later", dueDate: Date().addingTimeInterval(86_400 * 200)))
    try store.save(Record(title: "Loose thought"))
    let d = try store.dashboard()
    check(d.objectives.map(\.title) == ["Active objective"], "objectives")
    check(d.nextActions.map(\.title) == ["High", "Low"], "actions by urgency: \(d.nextActions.map(\.title))")
    check(d.deadlines.map(\.title) == ["Due soon"], "deadline horizon")
    check(d.inbox.map(\.title) == ["Loose thought"], "inbox")
    check(d.pipeline.count == 2, "pipeline")
}

test("frontmatter round-trips") {
    var fm = Frontmatter()
    fm["title"] = .scalar("Q: what # now?")
    fm["tags"] = .list(["a", "b c"])
    fm["related"] = .list(["[[Other note]]"])
    fm["empty"] = .list([])
    let (parsed, body) = Frontmatter.split(fm.render() + "\nHello")
    check(parsed["title"]?.string == "Q: what # now?", "quoted scalar")
    check(parsed["tags"]?.list == ["a", "b c"], "block list")
    check(parsed["related"]?.list == ["[[Other note]]"], "wikilink list")
    check(parsed["empty"]?.list == [], "empty list")
    check(body == "Hello", "body: \(body)")
    check(Frontmatter.parse("tags: [x, \"y, z\"]")["tags"]?.list == ["x", "y, z"], "inline list")
}

test("markdown export/import round-trips records, tags and links") {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cortex-selftest-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tmp) }

    let source = try RecordStore.inMemory()
    let a = try source.save(Record(kind: .hypothesis, title: "Ports pay for faster inspections", body: "Body with #insight",
                                   status: "Testing", priority: 2, dueDate: QuickCapture.parseDate("2027-03-01"),
                                   fields: ["belief": "Ports value speed: a lot"], tags: ["ports"]))
    let b = try source.save(Record(kind: .experiment, title: "Landing page / smoke test"))
    try source.link(b.id, to: a.id, as: .validates)
    let report = try MarkdownBridge(store: source).export(to: tmp)
    check(report.written == 2, "written")
    let file = tmp.appendingPathComponent("Ventures/Venture Hypotheses/Ports pay for faster inspections.md")
    let text = try String(contentsOf: file, encoding: .utf8)
    check(text.contains("validated by:: [[Landing page smoke test]]"), "wikilink to sanitised file name")

    let target = try RecordStore.inMemory()
    let imported = try MarkdownBridge(store: target).importFolder(tmp)
    check(imported.created == 2 && imported.links == 1, "import report \(imported)")
    let a2 = try target.record(a.id)
    check(a2?.title == a.title && a2?.body == a.body, "title/body: \(String(describing: a2?.body))")
    check(a2?.status == "Testing" && a2?.priority == 2 && a2?.dueDate == a.dueDate, "status/priority/due \(String(describing: a2?.status)) \(String(describing: a2?.priority)) \(String(describing: a2?.dueDate)) vs \(String(describing: a.dueDate))")
    check(a2?.fields["belief"] == "Ports value speed: a lot", "fields")
    check(Set(a2?.tags ?? []) == ["ports", "insight"], "tags \(String(describing: a2?.tags))")
    check(try target.connections(of: a.id).first?.label == "validated by", "relation restored")

    // Re-import is idempotent.
    let again = try MarkdownBridge(store: target).importFolder(tmp)
    check(again.created == 0 && again.updated == 2 && again.links == 0, "idempotent \(again)")

    // Renaming a record moves its file instead of duplicating it.
    var renamed = try source.record(b.id)!
    renamed.title = "Smoke test v2"
    try source.save(renamed)
    let second = try MarkdownBridge(store: source).export(to: tmp)
    check(second.moved == 1, "moved")
    check(!FileManager.default.fileExists(atPath: tmp.appendingPathComponent("Ventures/Experiments/Landing page smoke test.md").path), "old file removed")
}

test("plain Obsidian notes import with folder kind and wikilinks") {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cortex-vault-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tmp) }
    try FileManager.default.createDirectory(at: tmp.appendingPathComponent("Ideas"), withIntermediateDirectories: true)
    try "---\ntags: [ventures]\n---\n# Drone fleet\nLinks to [[Market map|the map]] #robotics\n"
        .write(to: tmp.appendingPathComponent("Ideas/Drone fleet.md"), atomically: true, encoding: .utf8)
    try "Plain note, no frontmatter.".write(to: tmp.appendingPathComponent("Market map.md"), atomically: true, encoding: .utf8)
    let store = try RecordStore.inMemory()
    let report = try MarkdownBridge(store: store).importFolder(tmp)
    check(report.created == 2 && report.links == 1, "report \(report)")
    let idea = try store.search("drone").first
    check(idea?.kind == .idea, "kind from folder")
    check(idea?.body.hasPrefix("Links to") == true, "H1 title stripped")
    check(Set(idea?.tags ?? []) == ["ventures", "robotics"], "tags")
    check(try store.search("market").first?.kind == .note, "default kind")
}


// MARK: - CORTEX 2.0

func scratchDir(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("cortex-\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

test("migration v1 → v2 keeps records, ids, tags, links and search, and backs up first") {
    let dir = try scratchDir("migrate")
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appendingPathComponent("cortex.sqlite").path
    do { // a database exactly as CORTEX 1.0 left it
        let db = try SQLiteDatabase(path: path)
        try db.executeScript("""
        CREATE TABLE records (id TEXT PRIMARY KEY, kind TEXT NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL DEFAULT '',
            status TEXT NOT NULL DEFAULT '', priority INTEGER NOT NULL DEFAULT 0, due_date REAL, fields TEXT NOT NULL DEFAULT '{}',
            pinned INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL, updated_at REAL NOT NULL);
        CREATE TABLE tags (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE COLLATE NOCASE);
        CREATE TABLE record_tags (record_id TEXT NOT NULL REFERENCES records(id) ON DELETE CASCADE,
            tag_id INTEGER NOT NULL REFERENCES tags(id) ON DELETE CASCADE, PRIMARY KEY (record_id, tag_id));
        CREATE TABLE links (id TEXT PRIMARY KEY, from_id TEXT NOT NULL REFERENCES records(id) ON DELETE CASCADE,
            to_id TEXT NOT NULL REFERENCES records(id) ON DELETE CASCADE, relation TEXT NOT NULL, created_at REAL NOT NULL,
            UNIQUE (from_id, to_id, relation));
        CREATE VIRTUAL TABLE records_fts USING fts5(record_id UNINDEXED, title, body, extra, tokenize = 'unicode61 remove_diacritics 2');
        INSERT INTO records VALUES ('v1-venture', 'venture', 'Inspection drones', 'Old body', 'Exploring', 2, NULL, '{"stage":"seed"}', 1, 1000, 2000);
        INSERT INTO records VALUES ('v1-hyp', 'hypothesis', 'Ports pay per km', '', 'Untested', 0, NULL, '{}', 0, 1000, 2000);
        INSERT INTO records VALUES ('v1-insight', 'insight', 'Coordination costs fall', 'An insight', '', 0, NULL, '{}', 0, 1000, 2000);
        INSERT INTO tags VALUES (1, 'ports');
        INSERT INTO record_tags VALUES ('v1-hyp', 1);
        INSERT INTO links VALUES ('l1', 'v1-hyp', 'v1-venture', 'partOf', 1500);
        PRAGMA user_version = 1;
        """)
    }
    let store = try RecordStore(path: path)
    check(store.migrationBackup != nil && FileManager.default.fileExists(atPath: store.migrationBackup!.path), "backup written")
    check(try SQLiteDatabase(path: store.migrationBackup!.path).query("PRAGMA user_version").first?["user_version"]?.int == 1, "backup is the v1 file")
    check(try store.db.query("PRAGMA user_version").first?["user_version"]?.int == RecordStore.schemaVersion, "schema version")
    let v = try store.record("v1-venture")
    check(v?.kind == .venture && v?.title == "Inspection drones" && v?.pinned == true && v?.fields["stage"] == "seed", "venture intact")
    check(v?.kind.area.isSecondary == true, "legacy kinds live in the secondary workspace")
    let h = try store.record("v1-hyp")
    check(h?.tags == ["ports"] && h?.kind == .hypothesis, "tags intact")
    check(try store.connections(of: "v1-hyp").first?.other.id == "v1-venture", "link intact")
    check(try store.search("coordination").first?.id == "v1-insight", "search rebuilt")
    check(try store.record("v1-insight")?.verified == true, "existing records count as the owner's own")
    check(h?.version ?? 0 > 0, "version assigned")
    // Re-opening does not migrate or back up again.
    let again = try RecordStore(path: path)
    check(again.migrationBackup == nil, "no second backup")
}

test("concurrent edits: a stale save is refused instead of overwriting") {
    let store = try RecordStore.inMemory()
    let original = try store.save(Record(kind: .theory, title: "Transaction cost economics"))
    var cli = original
    cli.body = "Edited from the CLI"
    let cliSaved = try store.save(cli)
    var ui = original // still holds the old version
    ui.body = "Edited in the app"
    do {
        _ = try store.save(ui)
        check(false, "stale save should conflict")
    } catch StoreError.conflict(let current) {
        check(current.body == "Edited from the CLI", "conflict returns the newer copy")
    }
    check(try store.record(original.id)?.body == "Edited from the CLI", "newer change kept")
    var resolved = ui
    resolved.version = cliSaved.version
    _ = try store.save(resolved, reason: "conflict")
    check(try store.record(original.id)?.body == "Edited in the app", "keep-mine after reading the newer version")
    check(try store.revisions(of: original.id).contains { $0.body == "Edited from the CLI" }, "the overwritten text stays in history")
}

test("revision history, restore and undelete") {
    let store = try RecordStore.inMemory()
    store.revisionInterval = 0
    var m = try store.save(Record(kind: .manuscript, title: "Essay", body: "First draft"))
    m.body = "Second draft"
    m = try store.save(m)
    _ = try store.checkpoint(m.id, label: "before cuts")
    m.body = "Third draft"
    m = try store.save(m)
    let revs = try store.revisions(of: m.id)
    check(revs.contains { $0.body == "First draft" }, "autosave snapshot")
    let named = revs.first { $0.label == "before cuts" }
    check(named?.body == "Second draft", "named version")
    let restored = try store.restore(named!.id)
    check(restored.body == "Second draft", "restore")
    check(try store.revisions(of: m.id).contains { $0.reason == "before-restore" && $0.body == "Third draft" }, "restore is undoable")

    let a = try store.save(Record(kind: .theory, title: "Agency theory"))
    let b = try store.save(Record(kind: .researchHypothesis, title: "AI lowers monitoring costs"))
    try store.link(a.id, to: b.id, as: .informs)
    try store.delete(a.id)
    check(try store.record(a.id) == nil, "deleted")
    let gone = try store.deletedRecords().first { $0.recordID == a.id }
    check(gone != nil, "listed as deleted")
    _ = try store.restore(gone!.id)
    check(try store.record(a.id)?.title == "Agency theory", "undeleted")
    check(try store.connections(of: a.id).contains { $0.other.id == b.id && $0.link.relation == .informs }, "links restored")
}

test("manuscript workflow cannot be skipped by editing") {
    let store = try RecordStore.inMemory()
    var m = try store.save(Record(kind: .manuscript, title: "Draft", body: "Text"))
    check(m.status == Workflow.draft, "starts as draft")
    m.status = Workflow.published
    check((try? store.save(m)) == nil, "cannot set Published directly")
    m = try store.record(m.id)!
    m.status = Workflow.review
    m = try store.save(m)
    _ = try store.markApproved(m.id)
    m = try store.record(m.id)!
    check(m.status == Workflow.approved, "approved through workflow")
    m.body = "Text, changed after approval"
    m = try store.save(m)
    check(m.status == Workflow.review, "editing approved text sends it back to review")
}

test("research model: epistemic defaults, evidence with strength and dossier summary") {
    let store = try RecordStore.inMemory()
    let theory = try store.save(Record(kind: .theory, title: "Transaction cost economics"))
    check(theory.epistemic == .establishedTheory, "theory is established theory by default")
    check(try store.save(Record(kind: .researchHypothesis, title: "H")).epistemic == .hypothesis, "hypothesis default")
    check(try store.save(Record(kind: .note, title: "n")).epistemic == nil, "notes unclassified")
    let dossier = try store.save(Record(kind: .dossier, title: "The Firm"))
    let h = try store.save(Record(kind: .researchHypothesis, title: "AI shifts make-or-buy toward make"))
    let src = try store.save(Record(kind: .source, title: "Paper", fields: ["sourceType": "paper", "authors": "Doe, J.", "year": "2020"]))
    let counter = try store.save(Record(kind: .counterargument, title: "Integration costs persist"))
    try store.link(h.id, to: dossier.id, as: .partOf)
    try store.link(theory.id, to: dossier.id, as: .appliesTo)
    try store.link(src.id, to: h.id, as: .supports, strength: .strong, locator: "p. 12", note: "Survey of 200 firms; self-reported")
    try store.link(counter.id, to: h.id, as: .contradicts, strength: .moderate)
    let ev = try store.evidence(for: h.id)
    check(ev.count == 2, "two evidence items")
    let support = ev.first { $0.supports }
    check(support?.link.strength == .strong && support?.link.locator == "p. 12" && support?.link.note.contains("self-reported") == true, "strength, page and limitations kept")
    let balance = EvidenceBalance(ev)
    check(balance.supporting == 1 && balance.contradicting == 1, "balance")
    let summary = try store.dossierSummary(dossier.id)
    check(summary.hypotheses.first?.hypothesis.id == h.id, "hypothesis in dossier")
    check(summary.records(.theory).first?.id == theory.id, "theory in dossier")
}

test("agent proposals change nothing until a person accepts") {
    let store = try RecordStore.inMemory()
    let h = try store.save(Record(kind: .researchHypothesis, title: "H1"))
    let note = try store.propose(Proposal(agent: "research-bot", action: .createRecord,
                                          payload: ProposalPayload(kind: "finding", title: "Firms insource analytics", body: "Summary",
                                                                   links: [ProposedLink(to: h.id, relation: "supports")]),
                                          rationale: "From a report the user shared"))
    check(try store.count(kind: .finding) == 0, "nothing created yet")
    check(try store.proposals().count == 1, "pending")
    let createdID = try store.accept(note.id)
    let created = try store.record(createdID)
    check(created?.origin == "agent:research-bot" && created?.verified == false, "accepted record is marked AI-suggested and unverified")
    check(try store.evidence(for: h.id).count == 1, "its link was applied")
    check(try store.proposals().isEmpty, "no longer pending")

    let m = try store.save(Record(kind: .manuscript, title: "Essay", body: "Original"))
    let rev = try store.propose(Proposal(agent: "editor-bot", action: .reviseManuscript, targetID: m.id,
                                         payload: ProposalPayload(body: "Tightened")))
    try store.reject(rev.id, note: "Keep my voice")
    check(try store.record(m.id)?.body == "Original", "rejected revision not applied")
    check((try? store.propose(Proposal(agent: "x", action: .createRecord, payload: ProposalPayload(kind: "manuscript", title: "Auto")))) == nil,
          "create_record cannot make a manuscript")
}

test("agents may propose a manuscript, which lands as a Draft only") {
    let store = try RecordStore.inMemory()
    let dossier = try store.save(Record(kind: .dossier, title: "AI in firms"))
    let before = try store.count(kind: .manuscript)
    let p = try store.propose(Proposal(agent: "writer-bot", action: .createManuscript,
                                       payload: ProposalPayload(title: "Make, buy or prompt", body: "Draft text",
                                                                fields: ["abstract": "Short", "slug": "make-buy-or-prompt"],
                                                                links: [ProposedLink(to: dossier.id, relation: "partOf")]),
                                       rationale: "From the dossier"))
    check(try store.count(kind: .manuscript) == before, "nothing created before acceptance")
    let id = try store.accept(p.id)
    let m = try store.record(id)
    check(m?.kind == .manuscript, "a manuscript")
    check(m?.status == Workflow.draft, "lands as Draft: \(m?.status ?? "-")")
    check(m?.origin == "agent:writer-bot" && m?.verified == false, "marked as agent-written")
    check(m?.fields["slug"] == "make-buy-or-prompt" && m?.fields["abstract"] == "Short", "fields kept")
    check(try store.links().contains { $0.fromID == id && $0.toID == dossier.id && $0.relation == .partOf }, "filed under the dossier")
    check(try store.publicationState(id).approvedRevisionID == nil, "no approved revision")
    // Whatever the payload says, it never starts further along the workflow.
    let sneaky = try store.propose(Proposal(agent: "x", action: .createManuscript,
                                            payload: ProposalPayload(title: "Pre-approved?", fields: ["status": Workflow.approved])))
    check(try store.record(try store.accept(sneaky.id))?.status == Workflow.draft, "a status field does not move it past Draft")
    check((try? store.propose(Proposal(agent: "x", action: .createManuscript, payload: ProposalPayload(title: " ")))) == nil, "needs a title")
    check((try? store.propose(Proposal(agent: "x", action: .createManuscript, payload: ProposalPayload(kind: "note", title: "T")))) == nil,
          "kind other than manuscript refused")
    check((try? store.propose(Proposal(agent: "x", action: .createManuscript,
                                       payload: ProposalPayload(title: "T", links: [ProposedLink(to: "missing", relation: "partOf")])))) == nil,
          "unknown link target refused")
}

test("citations resolve only to library sources and the bibliography uses stored metadata") {
    let groups = Citations.parse("As argued [@coase1937nature, p. 390; @williamson1985economic] and [@simon1947administrative].")
    check(groups.count == 2 && groups[0].refs.count == 2 && groups[0].refs[0].locator == "p. 390", "parse")
    check(groups[1].refs.first?.key == "simon1947administrative", "second group")
    let store = try RecordStore.inMemory()
    _ = try store.save(Record(kind: .source, title: "The nature of the firm",
                              fields: ["sourceType": "paper", "authors": "Coase, Ronald H.", "year": "1937", "container": "Economica", "citekey": "coase1937nature"]))
    let m = try store.save(Record(kind: .manuscript, title: "Essay",
                                  body: "Firms exist [@coase1937nature, p. 390]. Unknown [@nobody2020].\n%% private reminder %%\nSee [[Some note]]."))
    let r = try ManuscriptRenderer(store: store).render(m)
    check(r.bodyHTML.contains("Coase, 1937, p. 390") || r.bodyHTML.contains("Coase 1937, p. 390"), "author-date: \(r.bodyHTML)")
    check(r.unresolvedKeys == ["nobody2020"], "unknown key reported, not invented")
    check(r.bibliography.count == 1 && r.bibliography[0].formatted.contains("Economica"), "bibliography from metadata")
    check(!r.bodyHTML.contains("private reminder") && !r.resolvedMarkdown.contains("private reminder"), "private comments stripped")
    check(!r.bodyHTML.contains("[[") && r.bodyHTML.contains("Some note"), "wikilinks become plain text")
    check(Citekey.suggest(authors: "Williamson, Oliver E.", year: "1985", title: "The Economic Institutions of Capitalism") == "williamson1985economic", "citekey")
}

test("markdown renders safely with tables, figures and outline") {
    var html = MarkdownHTML()
    html.imageSource = { $0 == "attachment:fig1" ? "media/fig.png" : nil }
    let out = html.render("## Make or buy\n\n| A | B |\n|---|---|\n| 1 | <script>x</script> |\n\n![Value chain](attachment:fig1)\n\n- *one*\n- **two**")
    check(out.contains("<table>") && out.contains("&lt;script&gt;"), "tables escaped")
    check(out.contains("<figure>") && out.contains("Figure 1."), "figure numbered")
    check(out.contains("<em>one</em>") && out.contains("<strong>two</strong>"), "inline")
    let outline = Outline.items("# T\n\nintro\n\n## A\none two\n\n### B\nthree")
    check(outline.map(\.title) == ["T", "A", "B"] && outline[1].words == 2, "outline")
    check(TextDiff.summary(TextDiff.lines(from: "a\nb\nc", to: "a\nc\nd")) == (1, 1), "diff")
}

func preparedFixture() throws -> (RecordStore, RecordID, URL) {
    let dir = try scratchDir("publish")
    let store = try RecordStore(path: dir.appendingPathComponent("cortex.sqlite").path)
    let src = try store.save(Record(kind: .source, title: "The nature of the firm",
                                    fields: ["sourceType": "paper", "authors": "Coase, Ronald H.", "year": "1937", "citekey": "coase1937nature"],
                                    verified: false))
    let h = try store.save(Record(kind: .researchHypothesis, title: "SECRET-HYPOTHESIS unpublished idea"))
    let note = try store.save(Record(kind: .note, title: "SECRET-NOTE"))
    let pdf = try store.addAttachment(data: Data("%PDF-1.4 SECRET-PDF".utf8), filename: "paper.pdf", to: src.id)
    _ = pdf
    var m = try store.save(Record(kind: .manuscript, title: "Make, Buy or Prompt?",
                                  body: "## Intro\nFirms exist [@coase1937nature].\n%% SECRET-COMMENT %%\nSee [[SECRET-HYPOTHESIS unpublished idea]].\n\n![Chain](attachment:IMG)",
                                  fields: ["abstract": "An essay.", "slug": "make-buy-or-prompt"]))
    try store.link(m.id, to: h.id, as: .related)
    try store.link(note.id, to: m.id, as: .informs)
    let img = try store.addAttachment(data: Data([0x89, 0x50, 0x4E, 0x47]), filename: "chain.png", to: m.id)
    m.body = m.body.replacingOccurrences(of: "attachment:IMG", with: "attachment:\(img.id)")
    m = try store.save(m)
    return (store, m.id, dir)
}

test("publication requires review, verified sources and approval") {
    let (store, id, dir) = try preparedFixture()
    defer { try? FileManager.default.removeItem(at: dir) }
    let service = PublicationService(store: store)
    check(try service.issues(for: store.record(id)!).contains { $0.severity == .blocking }, "unverified cited source blocks")
    check((try? service.approve(id)) == nil, "cannot approve a draft")
    var src = try store.source(citekey: "coase1937nature")!
    src.verified = true
    _ = try store.save(src)
    try service.submitForReview(id)
    _ = try service.approve(id)
    check(try store.record(id)?.status == Workflow.approved, "approved")
}

test("publication payload contains only the approved article") {
    let (store, id, dir) = try preparedFixture()
    defer { try? FileManager.default.removeItem(at: dir) }
    var src = try store.source(citekey: "coase1937nature")!
    src.verified = true
    _ = try store.save(src)
    let service = PublicationService(store: store)
    try service.submitForReview(id)
    _ = try service.approve(id)
    var m = try store.record(id)!
    m.fields["abstract"] = "Changed after approval"
    _ = try store.save(m)
    check(try store.record(id)?.status == Workflow.review, "metadata edit returns to review")
    _ = try service.approve(id)
    let p = try service.prepare(id)
    let json = String(data: p.json, encoding: .utf8)!
    for secret in ["SECRET-NOTE", "SECRET-COMMENT", "SECRET-PDF", "[[", "paper.pdf", "Bearer"] {
        check(!json.contains(secret), "payload leaks \(secret)")
    }
    check(!json.contains("SECRET-HYPOTHESIS unpublished idea\"") || p.payload.contentMarkdown.contains("SECRET-HYPOTHESIS"), "only the visible label of an inline link remains")
    check(p.payload.bibliography.count == 1 && p.payload.media.count == 1 && p.payload.media[0].filename == "chain.png", "references and used figures only")
    check(p.payload.revision == 1 && p.payload.articleID == id && p.payload.idempotencyKey.hasPrefix("cortex:\(id):r1:"), "versioned identity")
    check(p.payload.abstract == "Changed after approval", "approved metadata")
    let again = try service.prepare(id)
    check(again.sha256 == p.sha256, "deterministic payload")
}

final class MockTransport: HTTPTransport, @unchecked Sendable {
    var statuses: [Int]
    var requests: [URLRequest] = []
    init(_ statuses: [Int]) { self.statuses = statuses }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let status = statuses.isEmpty ? 200 : statuses.removeFirst()
        let body = status == 200 ? #"{"url":"https://journal.example/make-buy-or-prompt"}"# : "busy"
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

/// n8n in front of Convergency. POSTs are "stored" (keyed by idempotency key) and answered with an
/// acknowledgement, or with Convergency's receipt when `forwardReceipts`. GETs answer the status
/// routes and the public article list.
final class ConvergencyMock: HTTPTransport, @unchecked Sendable {
    var failFirst: [Int]
    var forwardReceipts: Bool
    var tamper: Bool
    var posts: [URLRequest] = []
    var gets: [URLRequest] = []
    var stored: [String: [String: Any]] = [:]
    var publicArticles: [(id: String, slug: String, revision: Int, demo: Bool)] = []
    init(failFirst: [Int] = [], forwardReceipts: Bool = false, tamper: Bool = false) {
        self.failFirst = failFirst
        self.forwardReceipts = forwardReceipts
        self.tamper = tamper
    }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        func reply(_ code: Int, _ obj: Any) -> (Data, HTTPURLResponse) {
            (try! JSONSerialization.data(withJSONObject: obj),
             HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
        if request.httpMethod == "POST" {
            posts.append(request)
            if !failFirst.isEmpty { return reply(failFirst.removeFirst(), ["error": "busy"]) }
            let body = request.httpBody!
            let p = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            let key = request.value(forHTTPHeaderField: "Idempotency-Key")!
            let receipt: [String: Any] = ["receipt_id": "rcpt_" + String(repeating: "a", count: 24), "schema": "cortex.publication/v1",
                                          "subject": p["article_id"]!, "revision": p["revision"]!,
                                          "payload_sha256": tamper ? "0000" : sha256Hex(body), "status": "published",
                                          "url": "https://site.example/journal/\(p["slug"]!)", "received_at": "2026-12-20T10:00:00Z"]
            stored[key] = receipt
            return forwardReceipts ? reply(201, receipt) : reply(200, ["ok": true, "executionId": "n8n-1"])
        }
        gets.append(request)
        let url = request.url!
        if url.path.hasSuffix("/api/articles") {
            return reply(200, ["articles": publicArticles.map {
                ["id": $0.id, "slug": $0.slug, "title": $0.slug, "abstract": "", "revision": $0.revision,
                 "first_published_at": "2026-12-01T00:00:00Z", "demonstration": $0.demo, "url": "/journal/\($0.slug)"] as [String: Any]
            }])
        }
        let key = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "idempotency_key" }?.value ?? ""
        guard var r = stored[key] else { return reply(404, ["error": "not_found"]) }
        r["persisted"] = true
        return reply(200, r)
    }
}

func runAsync(_ work: @escaping () async throws -> Void) throws {
    var failure: Error?
    let done = DispatchSemaphore(value: 0)
    Task { do { try await work() } catch { failure = error }; done.signal() }
    done.wait()
    if let failure { throw failure }
}

test("publishing: dry run, explicit hash, retries and idempotency") {
    let (store, id, dir) = try preparedFixture()
    defer { try? FileManager.default.removeItem(at: dir) }
    var src = try store.source(citekey: "coase1937nature")!
    src.verified = true
    _ = try store.save(src)
    let service = PublicationService(store: store)
    try service.submitForReview(id)
    _ = try service.approve(id)
    let prepared = try service.prepare(id)

    try runAsync {
        let dry = Publisher(store: store, config: PublisherConfig(), transport: MockTransport([]), secret: { nil })
        let r = try await dry.publish(id, confirmedSHA256: prepared.sha256)
        if case .dryRun(let url) = r.outcome { check(FileManager.default.fileExists(atPath: url.path), "outbox file") } else { check(false, "dry run") }
        check(try store.record(id)?.status == Workflow.approved, "dry run does not publish")

        var live = PublisherConfig()
        live.mode = .live
        live.endpoint = "https://n8n.example/webhook/cortex"
        // n8n that only acknowledges, in front of a Convergency that stores what it receives.
        let net = ConvergencyMock(failFirst: [503, 429])
        let noStatus = ConvergencyClient(config: ConvergencyConfig(), transport: net, token: { nil })
        let pub = Publisher(store: store, config: live, transport: net, secret: { "s3cret" }, convergency: noStatus)
        pub.sleep = { _ in }
        do {
            _ = try await pub.publish(id, confirmedSHA256: "not-what-was-previewed")
            check(false, "hash mismatch must refuse")
        } catch PublicationError.changedSincePreview {}
        check(net.posts.isEmpty, "nothing sent without matching approval")
        let result = try await pub.publish(id, confirmedSHA256: prepared.sha256)
        if case .awaitingConfirmation = result.outcome {} else { check(false, "an n8n acknowledgement alone is not publication") }
        check(result.attempts == 3, "retried to success")
        check(try store.record(id)?.status == Workflow.approved, "stays Approved until Convergency confirms")
        check(try store.awaitingConfirmation().map(\.recordID) == [id], "listed as awaiting confirmation")
        let req = net.posts.last!
        check(req.value(forHTTPHeaderField: "Authorization") == "Bearer s3cret", "auth header")
        check(req.value(forHTTPHeaderField: "Idempotency-Key") == prepared.payload.idempotencyKey, "idempotency header")
        check(Set(net.posts.map { $0.value(forHTTPHeaderField: "Idempotency-Key")! }).count == 1, "same key on every retry")
        check(!String(data: req.httpBody!, encoding: .utf8)!.contains("s3cret"), "credential not in body")

        // Reconcile with Convergency's status route (read-only token).
        let status = ConvergencyClient(config: ConvergencyConfig(statusBaseURL: "https://ingest.example", publicBaseURL: "https://site.example"),
                                       transport: net, token: { "status-token" })
        let unknown = try await Reconciler(store: store, client: ConvergencyClient(config: status.config, transport: ConvergencyMock(), token: { "status-token" })).reconcile(id)
        let waitingStatus = try store.record(id)?.status
        check(unknown.state == .stillWaiting && waitingStatus == Workflow.approved, "unknown to Convergency: still waiting")
        let settled = try await Reconciler(store: store, client: status).reconcile(id)
        check(settled.state == .confirmed, "reconciled")
        check(net.gets.last?.value(forHTTPHeaderField: "Authorization") == "Bearer status-token", "status call uses the status token")
        check(try store.record(id)?.status == Workflow.published, "published")
        check(try store.awaitingConfirmation().isEmpty, "nothing left waiting")
        let receipt = try store.receipts(of: id).first
        check(receipt?.persisted == true && receipt?.revision == 1 && receipt?.via == "status endpoint", "receipt stored")
        let publication = try store.publicationRecord(articleID: id)
        check(publication?.status == Publications.live && publication?.fields["url"] == "https://site.example/journal/make-buy-or-prompt",
              "publication record mirrors the live article")
        check(try store.connections(of: publication!.id).contains { $0.other.id == id && $0.link.relation == .derivesFrom },
              "publication linked to its manuscript")
        let repeatResult = try await pub.publish(id, confirmedSHA256: prepared.sha256)
        check(repeatResult.outcome == .alreadyPublished && net.posts.count == 3, "not sent twice")
        check(try service.prepare(id).sha256 == prepared.sha256, "a published revision's payload stays identical")

        var plain = live
        plain.endpoint = "http://example.com/hook"
        check(plain.endpointURL == nil, "plain http refused for remote hosts")
        plain.endpoint = "http://localhost:5678/webhook/x"
        check(plain.endpointURL != nil, "http allowed for localhost")

        var m = try store.record(id)!
        m.body += "\n\nA new paragraph."
        _ = try store.save(m)
        check(try store.record(id)?.status == Workflow.revised, "editing published text starts a revision")
        try service.submitForReview(id)
        _ = try service.approve(id)
        let second = try service.prepare(id)
        check(second.payload.revision == 2, "next revision number")
        let failing = Publisher(store: store, config: live, transport: MockTransport([400]), secret: { "s3cret" })
        do {
            _ = try await failing.publish(id, confirmedSHA256: try service.prepare(id).sha256)
            check(false, "4xx fails")
        } catch PublicationError.rejected(let status, _) { check(status == 400, "rejected status") }
        check(try store.publicationEvents(of: id).contains { $0.action == "failed" }, "failure recorded")

        // A receipt passed back by n8n confirms only if it matches what was sent.
        let lying = ConvergencyMock(forwardReceipts: true, tamper: true)
        let r2bad = try await Publisher(store: store, config: live, transport: lying, secret: { "s3cret" },
                                        convergency: ConvergencyClient(config: ConvergencyConfig(), transport: lying, token: { nil }))
            .publish(id, confirmedSHA256: second.sha256)
        if case .awaitingConfirmation = r2bad.outcome {} else { check(false, "a mismatched receipt confirms nothing") }
        let honest = ConvergencyMock(forwardReceipts: true)
        let r2 = try await Publisher(store: store, config: live, transport: honest, secret: { "s3cret" },
                                     convergency: ConvergencyClient(config: ConvergencyConfig(), transport: honest, token: { nil }))
            .publish(id, confirmedSHA256: second.sha256)
        check(r2.outcome == .published(url: "https://site.example/journal/make-buy-or-prompt"), "matching forwarded receipt confirms")
        let onePublication = try store.records(kind: .publication).count == 1
        let liveRevision = try store.publicationRecord(articleID: id)?.fields["revision"]
        check(onePublication && liveRevision == "2", "revision 2 updates the same publication record")

        // Import the public article list: no duplicates, demonstration content stays marked.
        let site = ConvergencyMock()
        site.publicArticles = [(id, "make-buy-or-prompt", 2, false), ("demo-coordination", "coordination-without-hierarchy", 1, true)]
        let importer = Reconciler(store: store, client: ConvergencyClient(config: status.config, transport: site, token: { nil }))
        let first = try await importer.importPublicArticles()
        check(first.created == 1 && first.updated == 1 && first.demonstration == 1 && first.linkedToManuscripts == 1, "import outcome")
        let again = try await importer.importPublicArticles()
        let publicationCount = try store.records(kind: .publication).count
        check(again.created == 0 && publicationCount == 2, "re-import does not duplicate")
        let demo = try store.publicationRecord(articleID: "demo-coordination")
        check(demo?.tags.contains("demonstration") == true && demo?.fields["demonstration"] == "yes", "demonstration marked")

    }
}

test("grid views: filter, sort, group and saved views") {
    let store = try RecordStore.inMemory()
    let a = try store.save(Record(kind: .theory, title: "Transaction cost economics", status: "Applied", tags: ["firm"]))
    let b = try store.save(Record(kind: .theory, title: "Agency theory", status: "Studying", tags: ["firm", "governance"]))
    let c = try store.save(Record(kind: .theory, title: "Resource-based view", status: "Studying"))
    var f = a.fields; f["originator"] = "Williamson"
    var a2 = a; a2.fields = f; _ = try store.save(a2)
    try store.link(b.id, to: a.id, as: .derivesFrom)
    let engine = ViewEngine(links: { (try? store.connections(of: $0)) ?? [] })
    let all = try store.records(kind: .theory)
    var v = SavedView(name: "Firm", columns: ["title", "status", "f:originator", "l:derivesFrom"],
                      filters: [.init(column: "tags", op: .equals, value: "firm")], sort: [.init(column: "title")])
    check(engine.apply(all, v).map(\.title) == ["Agency theory", "Transaction cost economics"], "tag filter and title sort")
    v.filters = [.init(column: "f:originator", op: .contains, value: "william")]
    check(engine.apply(all, v).map(\.id) == [a.id], "field filter")
    v.filters = [.init(column: "l:derivesFrom", op: .isNotEmpty)]
    check(Set(engine.apply(all, v).map(\.id)) == [a.id, b.id], "linked-record filter sees both ends")
    v.filters = []
    let groups = engine.group(engine.apply(all, v), by: "status", kinds: [.theory])
    check(groups.map(\.key) == ["Studying", "Applied"], "status groups follow the workflow")
    check(groups.first?.records.map(\.id) == [b.id, c.id], "group contents keep the sort")
    check(engine.group(all, by: "tags", kinds: [.theory]).map(\.key) == ["firm", "governance", ""], "a record appears under each tag; untagged last")
    try store.setSavedViews([v], scope: "kind.theory")
    check(try store.savedViews(scope: "kind.theory") == [v], "saved views persist")
    check(try store.savedViews(scope: "kind.source").isEmpty, "views are per scope")
    check(GridColumn(id: "l:supports") == .links(.supports) && GridColumn(id: "f:year") == .field("year"), "column ids")
}

test("bulk edit: preview first, apply in one transaction, history kept") {
    let store = try RecordStore.inMemory()
    let x = try store.save(Record(kind: .question, title: "Q1"))
    let y = try store.save(Record(kind: .question, title: "Q2", status: "Answered"))
    let m = try store.save(Record(kind: .manuscript, title: "Draft"))
    let changes = try store.preview(.setStatus("Answered"), on: [x, y, m])
    check(changes.map { $0.skipped == nil } == [true, false, false], "only real changes apply; manuscripts and no-ops skipped")
    check(try store.apply(.setStatus("Answered"), to: changes) == 1, "one changed")
    let xStatus = try store.record(x.id)?.status
    let xHistory = try store.revisions(of: x.id)
    check(xStatus == "Answered" && xHistory.contains { $0.reason.hasPrefix("bulk edit") }, "change saved with a revision")
    let manuscript = try store.preview(.setStatus(Workflow.published), on: [m]).first
    check(manuscript?.skipped != nil, "publication cannot be set in bulk")
    // A record changed elsewhere after the preview cancels the whole edit.
    let stale = try store.preview(.addTag("rq"), on: [try store.record(x.id)!, try store.record(y.id)!])
    var moved = try store.record(y.id)!; moved.title = "Q2 (edited elsewhere)"; _ = try store.save(moved)
    do { _ = try store.apply(.addTag("rq"), to: stale); check(false, "stale preview must be refused") } catch {}
    check(try store.record(x.id)?.tags.isEmpty == true, "nothing applied from a stale preview")
    let d = try store.save(Record(kind: .dossier, title: "Dossier"))
    let linked = try store.apply(.link(to: d.id, relation: .partOf), to: try store.preview(.link(to: d.id, relation: .partOf), on: [try store.record(x.id)!]))
    let dossierLinks = try store.connections(of: d.id).count
    check(linked == 1 && dossierLinks == 1, "bulk connect")
    check(try store.preview(.link(to: d.id, relation: .partOf), on: [try store.record(x.id)!]).first?.skipped != nil, "already connected is skipped")
}

test("agent requests carry context; proposals answer them beside the records") {
    let store = try RecordStore.inMemory()
    let d = try store.save(Record(kind: .dossier, title: "The Firm"))
    let h = try store.save(Record(kind: .researchHypothesis, title: "H1"))
    let req = try store.createAgentRequest(AgentRequest(instruction: "Find evidence for H1",
                                                        context: AgentContext(workspace: "Research", view: "All", dossier: d, selection: [h])))
    check(try store.agentRequest(String(req.id.prefix(8)))?.context.selection.first?.id == h.id, "request found by prefix with its selection")
    check(try store.agentRequest(req.id)?.context.dossier?.title == "The Firm", "dossier in context")
    let src = try store.save(Record(kind: .source, title: "A paper"))
    let p = try store.propose(Proposal(agent: "researcher", action: .addEvidence,
                                       payload: ProposalPayload(from: src.id, to: h.id, relation: "supports", strength: "moderate"),
                                       rationale: "Reports the predicted shift", requestID: req.id))
    check(try store.proposals(requestID: req.id).map(\.id) == [p.id], "proposal tied to its request")
    check(try store.pendingProposals(touching: h.id).map(\.id) == [p.id], "shown beside the hypothesis")
    check(try store.pendingProposals(touching: d.id).isEmpty, "not beside unrelated records")
    check(try store.evidence(for: h.id).isEmpty, "nothing changes before acceptance")
    try store.setAgentRequest(req.id, status: .answered, agent: "researcher", note: "1 source")
    check(try store.agentRequests(status: .answered).first?.note == "1 source", "answered with a note")
}

test("new kinds: convergence points, theses, publications, newsletter editions") {
    let store = try RecordStore.inMemory()
    check(RecordKind(loose: "thesis") == .investmentThesis && RecordKind(loose: "cp") == .convergencePoint, "aliases")
    check(RecordKind.investmentThesis.weighsEvidence && RecordKind.investmentThesis.defaultEpistemic == .hypothesis, "thesis weighs evidence")
    check(RecordKind.publication.area == .writing && RecordKind.newsletterEdition.statuses.contains("Sent"), "writing kinds")
    let cp = try store.save(Record(kind: .convergencePoint, title: "AI × outsourcing"))
    let ed = try store.save(Record(kind: .newsletterEdition, title: "Edition 1"))
    let (pub, created) = try store.upsertPublication(PublicArticle(articleID: "art-1", title: "Article", slug: "article", url: "https://x/journal/article", revision: 1))
    let (again, createdAgain) = try store.upsertPublication(PublicArticle(articleID: "art-1", title: "Article", revision: 2))
    check(created && !createdAgain && pub.id == again.id && again.fields["revision"] == "2", "publications match by article id")
    try store.link(pub.id, to: ed.id, as: .partOf)
    try store.link(pub.id, to: cp.id, as: .appliesTo)
    check(try store.connections(of: ed.id).contains { $0.other.id == pub.id }, "publication in a newsletter edition")
}

test("example dossier loads, is consistent and removes cleanly") {
    let store = try RecordStore.inMemory()
    let dossier = try ResearchFixtures.load(into: store)
    let s = try store.dossierSummary(dossier.id)
    check(s.records(.framework).count + s.records(.theory).count >= 13, "13 frameworks")
    check(try store.records(kind: .source).allSatisfy { !$0.verified }, "fixture sources are unverified placeholders")
    check(try PublicationService(store: store).issues(for: store.record(ResearchFixtures.manuscriptID)!).contains { $0.severity == .blocking },
          "fixture manuscript cannot be approved until sources are checked")
    check(try store.duplicateCandidates().isEmpty, "no duplicates in fixtures")
    _ = try ResearchFixtures.load(into: store)
    check(try store.records(kind: .dossier).count == 1, "loading twice does not duplicate")
    let removed = try ResearchFixtures.remove(from: store)
    let left = try store.records()
    check(removed > 20 && left.isEmpty, "removed \(removed)")
}

test("imports: Notion export, BibTeX and dry-run") {
    let dir = try scratchDir("notion")
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = dir.appendingPathComponent("The Firm 0123456789abcdef0123456789abcdef.md")
    try """
    # The Firm

    Type: Dossier
    Tags: thesis, ou

    Working on [Transaction costs](The%20Firm/Transaction%20costs%20fedcba9876543210fedcba9876543210.md).
    """.write(to: root, atomically: true, encoding: .utf8)
    try FileManager.default.createDirectory(at: dir.appendingPathComponent("The Firm"), withIntermediateDirectories: true)
    try """
    # Transaction costs

    Type: Theory
    Authors: Williamson

    Asset specificity matters.
    """.write(to: dir.appendingPathComponent("The Firm/Transaction costs fedcba9876543210fedcba9876543210.md"), atomically: true, encoding: .utf8)
    check(MarkdownBridge.looksLikeNotion(dir), "detected as Notion")
    let store = try RecordStore.inMemory()
    let preview = try NotionImporter(store: store).importExport(dir, options: .init(dryRun: true))
    let afterPreview = try store.records()
    check(preview.created == 2 && afterPreview.isEmpty, "dry run writes nothing")
    let report = try NotionImporter(store: store).importExport(dir)
    check(report.created == 2, "created \(report)")
    let theory = try store.records(kind: .theory).first
    check(theory?.title == "Transaction costs" && theory?.body.contains("Asset specificity") == true, "theory imported")
    let dossier = try store.records(kind: .dossier).first
    check(dossier.map { Set($0.tags) == ["thesis", "ou"] } == true, "tags from properties")
    check(try store.connections(of: theory!.id).contains { $0.other.id == dossier?.id }, "pages connected")
    let again = try NotionImporter(store: store).importExport(dir)
    check(again.created == 0 && again.updated == 2, "re-import updates")

    let bib = dir.appendingPathComponent("library.bib")
    try """
    @article{coase1937nature,
      author = {Coase, Ronald H.},
      title = {The Nature of the {Firm}},
      journal = {Economica},
      year = {1937},
      volume = {4}, number = {16}, pages = {386--405},
      doi = {10.1111/j.1468-0335.1937.tb00002.x}
    }
    @book{williamson1985economic, author = {Williamson, Oliver E.}, title = {The Economic Institutions of Capitalism}, publisher = {Free Press}, year = 1985}
    """.write(to: bib, atomically: true, encoding: .utf8)
    let b = try BibTeX.importFile(bib, into: store)
    check(b.created == 2, "bib created")
    let coase = try store.source(citekey: "coase1937nature")
    check(coase?.title == "The Nature of the Firm" && coase?.fields["doi"] == "10.1111/j.1468-0335.1937.tb00002.x" && coase?.verified == false, "fields; unverified until checked")
    check(try BibTeX.importFile(bib, into: store).created == 0, "no duplicates on re-import")
}

test("duplicate detection and URL capture") {
    let store = try RecordStore.inMemory()
    _ = try store.save(Record(kind: .source, title: "The Nature of the Firm", fields: ["doi": "10.1/x"]))
    _ = try store.save(Record(kind: .source, title: "Nature of the firm (Coase)", fields: ["doi": "10.1/X"]))
    _ = try store.save(Record(kind: .theory, title: "Resource based view of the firm"))
    _ = try store.save(Record(kind: .theory, title: "Resource-based view of the firm"))
    let d = try store.duplicateCandidates()
    check(d.count == 2, "found \(d.map(\.reason))")
    let link = QuickCapture.parse("https://example.org/paper #ai")!
    check(link.kind == .weblink && link.fields["url"] == "https://example.org/paper" && link.tags == ["ai"], "URL capture")
    check(QuickCapture.parse("hyp: AI lowers coordination costs")!.kind == .researchHypothesis, "hyp alias")
    check(QuickCapture.parse("theory: Resource dependence")!.kind == .theory, "theory alias")
}

// MARK: - Knowledge Atlas canvas

/// A small atlas: a theory hub with sources, a hypothesis, a dossier and one isolated note.
func atlasFixture() throws -> (RecordStore, [String: RecordID], URL) {
    let dir = try scratchDir("atlas")
    let store = try RecordStore(path: dir.appendingPathComponent("cortex.sqlite").path)
    var ids: [String: RecordID] = [:]
    func add(_ key: String, _ kind: RecordKind, _ title: String) throws {
        ids[key] = try store.save(Record(kind: kind, title: title)).id
    }
    try add("tce", .theory, "Transaction cost economics")
    try add("kbv", .theory, "Knowledge-based view")
    try add("will", .author, "Williamson")
    try add("s1", .source, "Source one")
    try add("s2", .source, "Source two")
    try add("h1", .researchHypothesis, "H1")
    try add("dos", .dossier, "The Firm")
    try add("lone", .note, "Unconnected note")
    try store.link(ids["tce"]!, to: ids["will"]!, as: .authoredBy)
    try store.link(ids["s1"]!, to: ids["h1"]!, as: .supports, strength: .moderate, locator: "p. 12")
    try store.link(ids["s2"]!, to: ids["h1"]!, as: .contradicts)
    try store.link(ids["tce"]!, to: ids["dos"]!, as: .appliesTo)
    try store.link(ids["kbv"]!, to: ids["dos"]!, as: .appliesTo)
    try store.link(ids["h1"]!, to: ids["dos"]!, as: .partOf)
    try store.link(ids["tce"]!, to: ids["h1"]!, as: .informs)
    return (store, ids, dir)
}

test("atlas graph reads every stored record and relationship, in both directions") {
    let (store, ids, dir) = try atlasFixture()
    defer { try? FileManager.default.removeItem(at: dir) }
    let g = try AtlasGraph.load(from: store)
    check(g.nodes.count == 8, "all records are nodes (\(g.nodes.count))")
    check(g.edges.count == 7, "all links are edges (\(g.edges.count))")
    check(g.neighbors(of: ids["h1"]!) == Set([ids["s1"]!, ids["s2"]!, ids["dos"]!, ids["tce"]!]), "neighbours both ways")
    check(g.edges.first { $0.relation == .supports }?.locator == "p. 12", "locator kept on the edge")
    check(g.edges.first { $0.relation == .supports }?.strength == .moderate, "evidence strength kept")
    let evidenceOnly = AtlasFilter(relations: Set(RelationFamily.evidence.relations))
    check(g.neighbors(of: ids["h1"]!, filter: evidenceOnly) == [ids["s1"]!], "relation filter follows only evidence")
    let atlasOnly = AtlasFilter(areas: [.atlas])
    check(g.neighbors(of: ids["tce"]!, filter: atlasOnly) == [ids["will"]!], "area filter keeps atlas records")
    check(RelationFamily(.contradicts) == .conflict && RelationFamily(.cites) == .citation, "relation families")
}

test("progressive exploration: a readable start, expand, collapse and focus") {
    let (store, ids, dir) = try atlasFixture()
    defer { try? FileManager.default.removeItem(at: dir) }
    let g = try AtlasGraph.load(from: store)
    let start = AtlasExploration.initialSet(g, filter: .all, limit: 4)
    check(start.count == 4, "start respects the limit (\(start.count))")
    check(start.first == ids["tce"], "most-connected atlas entity first")
    check(!start.contains(ids["lone"]!), "unconnected records are not in the start")
    var layout = CanvasLayout()
    layout.show([ids["h1"]!])
    let hidden = AtlasExploration.hiddenNeighbors(of: ids["h1"]!, in: g, visible: layout.visibleSet, filter: .all)
    check(hidden.count == 4, "four neighbours to expand (\(hidden.count))")
    layout.show(hidden)
    layout.pinned.insert(ids["s2"]!)
    let collapsible = AtlasExploration.collapsible(ids["h1"]!, in: g, layout: layout)
    check(collapsible == [ids["s1"]!], "collapse keeps pinned records and records with other visible links (\(collapsible.count))")
    layout.hide(collapsible)
    check(!layout.visibleSet.contains(ids["s1"]!) && layout.positions[ids["s1"]!] == nil, "hidden records leave the canvas")
    let focus = AtlasExploration.focus(on: ids["dos"]!, in: g, filter: .all)
    check(focus.first == ids["dos"] && Set(focus) == Set([ids["dos"]!, ids["tce"]!, ids["kbv"]!, ids["h1"]!]), "focus is the record and its neighbours")
    let empty = AtlasExploration.initialSet(AtlasGraph(records: [], links: []), filter: .all)
    check(empty.isEmpty, "empty database, empty canvas")
}

test("force layout is deterministic, keeps fixed records still and spreads the rest") {
    let ids = (0..<12).map { "n\($0)" }
    let edges = (1..<12).map { ("n0", "n\($0)") }
    let a = ForceLayout.place(ids, edges: edges, existing: [:], fixed: [])
    let b = ForceLayout.place(ids, edges: edges, existing: [:], fixed: [])
    check(a == b, "same data, same picture")
    check(a.values.allSatisfy { $0.x.isFinite && $0.y.isFinite }, "finite positions")
    var minDist = Double.infinity
    for i in ids { for j in ids where i < j { minDist = min(minDist, ((a[i]!.x - a[j]!.x) * (a[i]!.x - a[j]!.x) + (a[i]!.y - a[j]!.y) * (a[i]!.y - a[j]!.y)).squareRoot()) } }
    check(minDist > 60, "records do not pile up (closest pair \(Int(minDist)))")
    var existing = a
    existing["n0"] = CanvasPoint(5000, 5000)
    let c = ForceLayout.place(ids + ["new"], edges: edges + [("n0", "new")], existing: existing, fixed: Set(ids))
    check(c["n0"] == CanvasPoint(5000, 5000) && c["n3"] == a["n3"], "fixed records do not move")
    let d = ((c["new"]!.x - 5000) * (c["new"]!.x - 5000) + (c["new"]!.y - 5000) * (c["new"]!.y - 5000)).squareRoot()
    check(d < 1500, "a new record is placed near what it connects to (\(Int(d)))")
}

test("canvas layout is stored apart from research content and survives deletions") {
    let (store, ids, dir) = try atlasFixture()
    defer { try? FileManager.default.removeItem(at: dir) }
    let before = try store.records().map { "\($0.id)@\($0.version)" }.sorted()
    let linksBefore = try store.links().count
    let layouts = CanvasLayoutStore(supportDirectory: store.supportDirectory)
    check(layouts.load("atlas") == nil, "no layout before the canvas is arranged")
    var layout = CanvasLayout()
    let g = try AtlasGraph.load(from: store)
    layout.show(AtlasExploration.initialSet(g, filter: .all))
    layout.positions = ForceLayout.place(layout.visible, edges: g.edges.map { ($0.from, $0.to) }, existing: [:], fixed: [])
    layout.pinned = [ids["tce"]!]
    layout.zoom = 0.8
    layout.filter = AtlasFilter(areas: [.atlas, .research], unverifiedOnly: true)
    try layouts.save(layout, as: "atlas")
    check(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Layouts/atlas.json").path), "Layouts/atlas.json beside the database")
    check(layouts.load("atlas") == layout, "layout round-trips (positions, pins, zoom, filter)")
    let after = try store.records().map { "\($0.id)@\($0.version)" }.sorted()
    let linksAfter = try store.links().count
    check(before == after && linksAfter == linksBefore, "arranging the canvas changes no record, version or link")
    try store.delete(ids["tce"]!)
    var loaded = layouts.load("atlas")!
    loaded.prune(to: Set(try store.records().map(\.id)))
    check(!loaded.visibleSet.contains(ids["tce"]!) && loaded.positions[ids["tce"]!] == nil && loaded.pinned.isEmpty,
          "records deleted elsewhere drop off the canvas")
    try "{ not json".write(to: layouts.url(for: "atlas"), atomically: true, encoding: .utf8)
    check(layouts.load("atlas") == nil, "an unreadable layout file falls back to a fresh canvas")
    check(layouts.url(for: "../evil").lastPathComponent == "___evil.json", "canvas names cannot leave the Layouts folder")
}

if let hook = ProcessInfo.processInfo.environment["CORTEX_TEST_N8N_URL"],
   let token = ProcessInfo.processInfo.environment["CORTEX_TEST_N8N_TOKEN"] {
    // Optional integration test against a running `scripts/mock-n8n.py --fail-first 1`.
    test("live publishing over HTTP to the mock n8n webhook") {
        let (store, id, dir) = try preparedFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        var src = try store.source(citekey: "coase1937nature")!
        src.verified = true
        _ = try store.save(src)
        let service = PublicationService(store: store)
        try service.submitForReview(id)
        _ = try service.approve(id)
        let prepared = try service.prepare(id)
        var config = PublisherConfig()
        config.mode = .live
        config.endpoint = hook
        try runAsync {
            let wrong = Publisher(store: store, config: config, secret: { "wrong-token" })
            do {
                _ = try await wrong.publish(id, confirmedSHA256: prepared.sha256)
                check(false, "wrong token must be rejected")
            } catch PublicationError.rejected(let status, _) { check(status == 401, "401 for a wrong token") }
            let pub = Publisher(store: store, config: config, secret: { token })
            pub.sleep = { _ in }
            let r = try await pub.publish(id, confirmedSHA256: prepared.sha256)
            check(r.attempts == 2, "retried after the simulated outage (attempts \(r.attempts))")
            if case .published(let url) = r.outcome { check(url?.hasSuffix("/journal/make-buy-or-prompt") == true, "public url \(String(describing: url))") }
            else { check(false, "published") }
            check(try store.record(id)?.status == Workflow.published, "status published")
            let again = try await pub.publish(id, confirmedSHA256: prepared.sha256)
            check(again.outcome == .alreadyPublished, "not sent twice")
        }
    }
}


test("composer API: hosts, origins, pairing, saves without overwriting, no publishing route") {
    let dir = try scratchDir("composer-api")
    let store = try RecordStore(path: dir.appendingPathComponent("cortex.sqlite").path)
    let web = dir.appendingPathComponent("web")
    try FileManager.default.createDirectory(at: web, withIntermediateDirectories: true)
    try Data("<!doctype html><title>t</title>".utf8).write(to: web.appendingPathComponent("index.html"))
    try Data("secret".utf8).write(to: dir.appendingPathComponent("outside.txt"))
    let api = ComposerAPI(store: store, config: .init(port: 4310, webRoot: web))
    var started: [AgentRequest] = []
    api.startAgent = { req, _ in started.append(req); return false }
    let host = "127.0.0.1:4310"
    func call(_ method: String, _ path: String, _ body: Any? = nil, token: String? = nil,
              headers: [String: String] = [:], query: [String: String] = [:]) -> (Int, [String: Any]) {
        var h = ["Host": host]
        if let token { h["Authorization"] = "Bearer " + token }
        if body != nil { h["Content-Type"] = "application/json" }
        for (k, v) in headers { h[k] = v }
        let data = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        let res = api.handle(HTTPRequest(method: method, path: path, query: query, headers: h, body: data))
        let obj = (try? JSONSerialization.jsonObject(with: res.body)) as? [String: Any] ?? [:]
        return (res.status, obj)
    }

    // Requests for another host name (DNS rebinding) and cross-site writes are refused.
    check(call("GET", "/api/v1/health", headers: ["Host": "evil.example:4310"]).0 == 421, "unknown host refused")
    check(call("POST", "/api/v1/pair", ["code": "x"], headers: ["Origin": "https://evil.example"]).0 == 403, "cross-origin write refused")
    check(call("GET", "/api/v1/me").0 == 401, "no token, no access")

    // Health names the database, so the app can tell when another process (with another database) holds the port.
    let health = call("GET", "/api/v1/health").1
    check(health["database"] as? String == ComposerLinks.databaseID(path: store.db.path), "health names this database")
    check(ComposerLinks.databaseID(path: store.db.path) != ComposerLinks.databaseID(path: "/tmp/other.sqlite"), "different databases differ")

    // Pairing codes work once.
    let auth = APIAuth(store: store)
    let code = try auth.pairingCode()
    let (ps, pb) = call("POST", "/api/v1/pair", ["code": code, "name": "test"])
    let token = pb["token"] as? String ?? ""
    check(ps == 201 && token.hasPrefix("ctx_"), "paired")
    check(call("POST", "/api/v1/pair", ["code": code]).0 == 401, "a pairing code works only once")
    check(call("GET", "/api/v1/me", token: token).0 == 200, "token accepted")
    check(call("GET", "/api/v1/me", token: "ctx_" + String(repeating: "0", count: 64)).0 == 401, "unknown token refused")
    let expired = try auth.pairingCode(ttl: -1)
    check(call("POST", "/api/v1/pair", ["code": expired]).0 == 401, "expired code refused")

    // Quick capture: parsed, filed, and saving the same text again changes nothing.
    let cp = try store.save(Record(kind: .convergencePoint, title: "Test convergence point"))
    let (cs, cb) = call("POST", "/api/v1/records", ["quick": true, "body": "idea: Web capture test #t !2",
                                                    "filed": [["id": cp.id, "relation": "partOf"]]], token: token)
    let rec = cb["record"] as? [String: Any] ?? [:]
    let id = rec["id"] as? String ?? ""
    check(cs == 201 && rec["kind"] as? String == "idea" && rec["title"] as? String == "Web capture test", "quick capture parsed")
    check(try store.record(id)?.origin == "composer", "origin is composer")
    check(try store.links().contains { $0.fromID == id && $0.toID == cp.id && $0.relation == .partOf }, "filed under the convergence point")
    let v1 = rec["version"] as? Int ?? 0
    let (ss, sb) = call("PUT", "/api/v1/records/\(id)", ["version": v1, "quick": true, "body": "idea: Web capture test #t !2"], token: token)
    check(ss == 200 && ((sb["record"] as? [String: Any])?["version"] as? Int) == v1, "same text saves nothing new")

    // A change made elsewhere is never overwritten silently.
    var other = try store.record(id)!
    other.body = "Changed in the CLI"
    _ = try store.save(other)
    let (xs, xb) = call("PUT", "/api/v1/records/\(id)", ["version": v1, "title": "Mine", "body": "Mine"], token: token)
    check(xs == 409 && ((xb["current"] as? [String: Any])?["body"] as? String) == "Changed in the CLI", "stale save is a conflict")
    let cur = try store.record(id)!.version
    check(call("PUT", "/api/v1/records/\(id)", ["version": cur, "title": "Mine", "body": "Mine", "reason": "conflict"], token: token).0 == 200, "keep mine")
    check(try store.revisions(of: id).contains { $0.body == "Changed in the CLI" }, "the other version stays in the history")

    // Sources from Composer start unverified; publications cannot be made here.
    let (_, sb2) = call("POST", "/api/v1/records", ["kind": "source", "title": "Web source", "fields": ["url": "https://example.org"]], token: token)
    check(((sb2["record"] as? [String: Any])?["verified"] as? Bool) == false, "captured source is unverified")
    check(call("POST", "/api/v1/records", ["kind": "publication", "title": "x"], token: token).0 == 400, "publication records refused")

    // Agent requests carry the record as context; the agent only proposes.
    let (rs, _) = call("POST", "/api/v1/agent-requests", ["instruction": "Find evidence", "recordIDs": [id], "mode": "quick"], token: token)
    check(rs == 201 && started.count == 1 && started[0].context.selection.map(\.id) == [id], "agent request with context")

    // The slug rule is shared: /vocabulary carries approval's pattern, and the suggestion is the app's own.
    let vocab = call("GET", "/api/v1/vocabulary", token: token).1
    check(vocab["slugPattern"] as? String == PublicationService.slugPattern.pattern, "vocabulary carries the approval slug rule")
    let (sgs, sg) = call("GET", "/api/v1/slug-suggestion", token: token, query: ["title": "Make, Buy — or Prompt? (2026)"])
    let suggested = sg["slug"] as? String ?? ""
    check(sgs == 200 && suggested == PublicationService.suggestSlug("Make, Buy — or Prompt? (2026)"), "suggestion matches the app: \(suggested)")
    check(PublicationService.slugPattern.firstMatch(in: suggested, range: NSRange(suggested.startIndex..., in: suggested)) != nil,
          "the suggestion passes the rule")

    // Send to Review: Draft → Review only, version-checked, never further.
    let (ms, mb) = call("POST", "/api/v1/records", ["kind": "manuscript", "title": "Composer essay", "body": "Text",
                                                    "fields": ["slug": "Bad Slug"]], token: token)
    let man = mb["record"] as? [String: Any] ?? [:]
    let mid = man["id"] as? String ?? ""
    let mv = man["version"] as? Int ?? 0
    check(ms == 201 && man["status"] as? String == Workflow.draft, "a Composer manuscript starts as Draft")
    let pubState = call("GET", "/api/v1/publication/\(mid)", token: token).1
    let issueTexts = (pubState["issues"] as? [[String: Any]] ?? []).compactMap { $0["message"] as? String }
    check(pubState["status"] as? String == Workflow.draft && issueTexts.contains { $0.contains("slug may only") }, "status strip data: status and slug issue")
    check(call("POST", "/api/v1/records/\(mid)/submit-for-review", ["version": mv - 1], token: token).0 == 409, "stale version refused")
    check(call("POST", "/api/v1/records/\(mid)/submit-for-review", [:], token: token).0 == 400, "version required")
    check(try store.record(mid)?.status == Workflow.draft, "still a Draft after refusals")
    let (rvs, rvb) = call("POST", "/api/v1/records/\(mid)/submit-for-review", ["version": mv], token: token)
    let reviewed = rvb["record"] as? [String: Any] ?? [:]
    check(rvs == 200 && reviewed["status"] as? String == Workflow.review, "sent to Review")
    check(try store.record(mid)?.status == Workflow.review, "stored as Review")
    check(try store.publicationState(mid).approvedRevisionID == nil, "sending to Review approves nothing")
    let rv = reviewed["version"] as? Int ?? 0
    check(call("POST", "/api/v1/records/\(mid)/submit-for-review", ["version": rv], token: token).0 == 422, "only a Draft can be sent")
    check(try store.record(mid)?.status == Workflow.review, "a second send changes nothing")
    check(call("POST", "/api/v1/records/\(id)/submit-for-review", ["version": try store.record(id)!.version], token: token).0 == 400,
          "not a manuscript")
    // An approved manuscript cannot be pushed back (or anywhere) from Composer.
    var fixed = try store.record(mid)!
    fixed.fields = ["slug": "composer-essay", "abstract": "A short abstract."]
    fixed = try store.save(fixed)
    _ = try PublicationService(store: store).approve(mid)
    let approvedVersion = try store.record(mid)!.version
    check(call("POST", "/api/v1/records/\(mid)/submit-for-review", ["version": approvedVersion], token: token).0 == 422, "approved stays approved")
    check(try store.record(mid)?.status == Workflow.approved, "still Approved")

    // Nothing publishes, approves or deletes through this API.
    for (m, path) in [("POST", "/api/v1/publish"), ("DELETE", "/api/v1/records/\(id)"), ("POST", "/api/v1/records/\(id)/approve"), ("POST", "/api/v1/records/\(id)/publish"),
                      ("PUT", "/api/v1/publication/\(id)")] {
        check(call(m, path, [:], token: token).0 == 404, "no route for \(m) \(path)")
    }
    check(try store.record(id) != nil, "record still there")

    // Static files: served from the web root only.
    check(call("GET", "/composer/index.html").0 == 200, "composer page served")
    check(call("GET", "/composer/../outside.txt").0 == 404, "no path traversal")
    check(call("GET", "/composer/%2e%2e/outside.txt").0 == 404, "no encoded path traversal")

    // Revoking signs the browser out.
    try auth.revoke("all")
    check(call("GET", "/api/v1/me", token: token).0 == 401, "revoked token refused")
}

test("writes through another connection are noticed (the app refreshes after Composer saves)") {
    let dir = try scratchDir("external-change")
    let path = dir.appendingPathComponent("cortex.sqlite").path
    let app = try RecordStore(path: path)
    let composer = try RecordStore(path: path)
    let before = app.externalChangeToken()
    check(before != nil, "token readable")
    _ = try app.save(Record(kind: .note, title: "Own write"))
    check(app.externalChangeToken() == before, "own writes do not count as external")
    _ = try composer.save(Record(kind: .note, title: "From Composer"))
    check(app.externalChangeToken() != before, "another connection's write changes the token")
}

test("news: RSS, Atom, news pages and the model list become items; markup never survives") {
    let base = URL(string: "https://example.org/feed")!
    let rss = """

    <?xml version="1.0"?><rss xmlns:media="http://search.yahoo.com/mrss/" xmlns:content="http://purl.org/rss/1.0/modules/content/"><channel><title>Site</title>
    <item><title>One &amp;amp; two</title><link>/a?utm_source=rss</link><pubDate>Wed, 23 Dec 2026 10:00:00 +0100</pubDate>
    <description><![CDATA[<p>Text <script>alert(1)</script><img src="https://example.org/i.png"> here</p>]]></description></item>
    <item><title>No link</title></item><item><title>Bad</title><link>javascript:alert(1)</link></item></channel></rss>
    """
    let f = try FeedReader.parse(Data(rss.utf8), kind: .feed, url: base)
    check(f.title == "Site" && f.items.count == 1, "unusable links left out: \(f.items.map(\.url))")
    check(f.items[0].title == "One & two" && f.items[0].summary == "Text here", "plain text: \(f.items[0])")
    check(f.items[0].url == "https://example.org/a?utm_source=rss" && f.items[0].image == "https://example.org/i.png", "addresses resolved")
    check(f.items[0].published == ISO8601DateFormatter().date(from: "2026-12-23T09:00:00Z"), "date")

    let atom = """
    <feed xmlns="http://www.w3.org/2005/Atom"><title>A</title><author><name>Feed owner</name></author>
    <entry><title type="html">T</title><link rel="self" href="/no"/><link href="https://example.org/b"/><updated>2026-12-23T09:00:00Z</updated>
    <author><name>Ada</name><uri>https://example.org/ada</uri></author>
    <content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml">Nested <b>markup</b></div></content></entry></feed>
    """
    let a = try FeedReader.parse(Data(atom.utf8), kind: .feed, url: base).items[0]
    check(a.url == "https://example.org/b" && a.author == "Ada" && a.summary == "Nested markup", "atom: \(a)")

    let page = """
    <article><h2>News</h2><time>Dec 21, 2026</time><a href="/cat">Cat</a><a href="/x"><h3>A real headline here</h3><p>Lead text</p></a></article>
    """
    let p = try FeedReader.parse(Data(page.utf8), kind: .page, url: base).items[0]
    check(p.title == "A real headline here" && p.url == "https://example.org/x" && p.published != nil, "page card: \(p)")

    let models = #"{"data":[{"id":"o/m:free","canonical_slug":"o/m-1","name":"O: M (free)","created":1797888342},{"id":"o/m","canonical_slug":"o/m-1","name":"O: M","created":1797888342,"context_length":200000,"pricing":{"prompt":"0.000002","completion":"0.00001","overrides":[]}},{"id":"~o/latest","name":"Latest","created":1797888342}]}"#
    let m = try FeedReader.parse(Data(models.utf8), kind: .models, url: base).items
    check(m.count == 1 && m[0].title == "O: M" && m[0].summary.contains("$2.00 in, $10.00 out"), "one release per model: \(m)")
    check((try? FeedReader.parse(Data("<html>nope</html>".utf8), kind: .feed, url: base)) == nil, "a web page is not a feed")
}

test("news: articles are reduced to their text") {
    let para = String(repeating: "A sentence with enough words to count as reading. ", count: 8)
    let html = """
    <html><head><meta property="og:title" content="It&#x27;s here"><meta name="author" content="Ada"></head><body><nav><p>Menu menu</p></nav>
    <article><p>Teaser</p></article><article><h2>Part</h2><p>\(para)</p><p>\(para)Again <a href="#">link</a></p><script>x()</script><ul><li><a href="/">Only a link in a menu list</a></li></ul></article></body></html>
    """
    let a = ReadableArticle(html: html, url: URL(string: "https://example.org/")!)
    check(a.title == "It's here" && a.author == "Ada", "details")
    check(a.text.hasPrefix("## Part\n\nA sentence") && !a.text.contains("Menu") && !a.text.contains("x()") && !a.text.contains("Only a link"), "text: \(a.text.prefix(80))")
}

test("news: only public web addresses are fetched") {
    for ok in ["https://example.org/a", "http://sub.example.co.uk"] { check(NewsFetcher.isPublic(URL(string: ok)!), ok) }
    for bad in ["http://127.0.0.1:4310/", "http://localhost/", "http://192.168.1.1/", "http://[::1]/", "http://printer.local/", "http://router/", "http://0x7f.1/",
                "http://2130706433/", "http://127.1/", "file:///etc/passwd", "http://u:p@example.org/", "http://localhost./"] {
        check(!NewsFetcher.isPublic(URL(string: bad)!), bad)
    }
}

test("news: one item per page, one story across outlets, old news leaves unless kept") {
    let news = try NewsStore(path: ":memory:")
    let now = Date()
    func item(_ url: String, _ title: String, _ age: Double = 0) -> ParsedItem {
        var i = ParsedItem(); i.url = url; i.title = title; i.published = now.addingTimeInterval(-age * 86_400); return i
    }
    let (a, b) = (NewsStore.id(for: "https://openai.com/news/rss.xml"), NewsStore.id(for: "https://the-decoder.com/feed/"))
    check(try news.feeds().count > 15, "starter sources")
    check(try news.ingest([item("https://www.example.org/x/?utm_source=a", "Acme launches Falcon 4.1 model"), item("https://example.org/old", "Old", 90)], feedID: a) == 1, "old news skipped")
    check(try news.ingest([item("http://example.org/x#top", "Same page")], feedID: b) == 0, "same page once")
    try news.ingest([item("https://b.org/1", "Falcon 4.1 model launches at Acme"), item("https://b.org/2", "Acme launches Falcon 4.2 model"),
                     item("https://b.org/3", "Acme launches Falcon 4.1 model", 10)], feedID: b)
    let by = Dictionary(uniqueKeysWithValues: try news.items().map { ($0.url, $0.story) })
    let first = by["https://www.example.org/x/?utm_source=a"]
    check(by["https://b.org/1"] == first, "same story")
    check(by["https://b.org/2"] != first && by["https://b.org/3"] != first, "another version or another week is other news")
    try news.set(NewsStore.id(for: "https://b.org/1"), recordID: "kept")
    try news.prune(now: now.addingTimeInterval(60 * 86_400))
    check(try news.items().map(\.url) == ["https://b.org/1"], "kept items stay")
    try news.update(feed: b, title: nil, topic: nil, enabled: false)
    check(try news.items().isEmpty, "switched-off sources leave the stream")
}

test("channel texts use your own words, fit, and open the right window") {
    let body = "> Someone else's words [@a2026]\n\n%% private %%\n\nMy **own** view of [this](https://x.org) and [[Note|that]] [@a2026, p. 3].\n\n## Head\n\n" + String(repeating: "More of my thinking goes here. ", count: 40)
    let x = Channel.x.prepare(title: "T", abstract: "", body: body, publicURL: "https://site.org/p")
    check(x == "My own view of this and that.\n\nhttps://site.org/p", "x: \(x)")
    for c in Channel.allCases {
        let t = c.prepare(title: "T", abstract: String(repeating: "A long abstract sentence. ", count: 200), body: body, publicURL: "https://site.org/p")
        check(c.limit.map { t.count <= $0 } ?? true, "\(c.title) fits: \(t.count)")
        check(!t.contains("private") && !t.contains("[@"), "\(c.title) holds nothing private")
    }
    check(Channel.x.composeURL("a & b?\né")?.absoluteString == "https://x.com/intent/post?text=a%20%26%20b%3F%0A%C3%A9", "encoded: \(Channel.x.composeURL("a & b?\né")?.absoluteString ?? "")")
}

test("radars: whole words, tenders, jobs, and corrections that move a closing date") {
    let m = WordMatcher(Radar(id: "r", name: "R", strong: "AI consultant, informatiebeheer*", words: "AI, software, data", without: "schoonmaak*"))
    check(m.match(title: "We maintain data", text: "") == nil, "one ordinary word is not enough, and AI is not in maintain")
    check(m.match(title: "Software for data", text: "")?.matched == ["software", "data"], "two ordinary words are")
    check(m.match(title: "Informatiebeheersysteem", text: "")?.matched == ["informatiebeheer"], "a star finds longer words")
    check(m.match(title: "Senior AI Consultant", text: "")!.score > m.match(title: "Role", text: "an AI consultant")!.score, "the title counts more")
    check(m.match(title: "AI consultant", text: "voor schoonmaakdiensten") == nil, "left out")

    func notice(_ id: Int, _ type: String, _ day: String, _ closes: String?) -> String {
        "{\"publicatieId\":\"\(id)\",\"publicatieDatum\":\"\(day)\",\"aanbestedingNaam\":\"Platform iPaaS\",\"opdrachtgeverNaam\":\"School\",\"kenmerk\":77,\"typePublicatie\":{\"code\":\"\(type)\",\"omschrijving\":\"x\"},"
            + "\"sluitingsDatum\":\(closes.map { "\"\($0)\"" } ?? "null"),\"link\":{\"href\":\"https://www.tenderned.nl/aankondigingen/overzicht/\(id)\"}}"
    }
    func tenders(_ n: String...) throws -> [ParsedItem] {
        try FeedReader.parse(Data("{\"content\":[\(n.joined(separator: ","))]}".utf8), kind: .tenders, url: URL(string: "https://www.tenderned.nl/x")!).items
    }
    let iso = { (d: Date) in String(ISO8601DateFormatter().string(from: d).prefix(10)) }
    let now = Date(), day = 86_400.0
    let first = try tenders(notice(1, "AAO", iso(now - 5 * day), iso(now + 20 * day) + "T10:00:00"), notice(2, "AGO", iso(now), nil))
    check(first.count == 1 && first[0].deadline != nil, "awards are left out, closing dates are read")
    let winter = try tenders(notice(3, "AAO", "2026-12-20", "2027-01-29T10:00:00"))
    check(winter[0].deadline == ISO8601DateFormatter().date(from: "2027-01-29T09:00:00Z"), "closing hours are Dutch time")

    let news = try NewsStore(path: ":memory:")
    let pack = """
    {"radars":[{"id":"tender","name":"Tender","strong":["iPaaS"],"feeds":[{"url":"https://www.tenderned.nl/x","title":"TenderNed","kind":"tenders"}],
      "findings":[{"url":"https://example.org/a","title":"Researched","why":"Because","next":"Call","deadline":"\(iso(now + 9 * day))"}]}]}
    """
    let counts = try news.importRadars(Data(pack.utf8))
    check(counts.radars == 1 && counts.findings == 1 && counts.newFeeds.count == 1, "import")
    check(try news.importRadars(Data(pack.utf8)).newFeeds.isEmpty && news.signals().count == 1, "importing again changes nothing")
    let feed = NewsStore.id(for: "https://www.tenderned.nl/x")
    try news.ingest(first, feedID: feed, now: now - 3600)
    try news.scanRadars()
    try news.scanRadars()
    check(try news.items().isEmpty, "a radar's own sources stay out of News")
    var s = try news.signals()
    check(s.count == 2 && s[0].title == "Researched" && s[1].matched == ["iPaaS"], "researched first, live once: \(s.map(\.title))")
    try news.ingest(try tenders(notice(9, "REC", iso(now), iso(now + 40 * day) + "T10:00:00")), feedID: feed)
    try news.scanRadars()
    s = try news.signals()
    check(s.count == 2 && s[1].movedFrom == first[0].deadline && s[1].deadline! > first[0].deadline!, "a correction moves the date instead of adding a finding")
    try news.decide(s[0].id, .dismissed)
    _ = try news.importRadars(Data(pack.utf8))
    check(try news.signal(s[0].id)?.state == .dismissed, "a decision survives a new import")
    check((try? news.importRadars(Data("{\"radars\":[{\"id\":\"x\",\"name\":\"X\",\"feeds\":[{\"url\":\"http://localhost:1\",\"title\":\"\"}]}]}".utf8))) == nil, "no sources on this Mac")
    try news.prune(now: now + 60 * day)
    check(try news.signals().map(\.state) == [.dismissed], "undecided finds leave with their news")

    let job = "{\"jobs\":[{\"title\":\"Engineer\",\"jobUrl\":\"https://jobs.ashbyhq.com/acme/1\",\"location\":\"Spain\",\"secondaryLocations\":[{\"location\":\"Netherlands\"}],\"isRemote\":true,\"publishedAt\":\"2026-12-01T10:00:00.000+00:00\"}]}"
    let jobs = try FeedReader.parse(Data(job.utf8), kind: .jobs, url: URL(string: "https://api.ashbyhq.com/posting-api/job-board/acme")!).items
    check(jobs.first?.summary.hasPrefix("Remote · Netherlands, Spain") == true && jobs.first?.published != nil, "jobs: \(jobs.first?.summary ?? "")")
    let shop = "<h3><a href=\"/te-koop/111155/x\">Hosting te koop</a></h3><span>Aangeboden sinds 2 december 2026</span><ul><li>Brabant</li></ul><h3><a href=\"/over-ons\">Over ons</a></h3>"
    let sale = try FeedReader.parse(Data(shop.utf8), kind: .page, url: URL(string: "https://example.org/")!).items
    check(sale.count == 1 && sale[0].url == "https://example.org/te-koop/111155/x" && sale[0].published == FeedDate.parse("2026-12-02"), "listings")
    check(NewsStore.id(for: "http://arxiv.org/abs/2612.31632v1") == NewsStore.id(for: "https://arxiv.org/abs/2612.31632"), "one paper, not one per revision")
}

test("news hub API: bookmark, write on it, map; nothing can be published") {
    let store = try RecordStore.inMemory()
    let api = ComposerAPI(store: store, config: .init(port: 4310))
    let auth = APIAuth(store: store)
    let token = try auth.pair(code: try auth.pairingCode(), name: "t")!
    func call(_ method: String, _ path: String, _ body: [String: Any]? = nil, signedIn: Bool = true) -> (Int, Any?) {
        var h = ["Host": "127.0.0.1:4310"]
        if signedIn { h["Authorization"] = "Bearer " + token }
        if body != nil { h["Content-Type"] = "application/json" }
        let r = api.handle(HTTPRequest(method: method, path: "/api/v1/" + path, headers: h, body: body.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()))
        return (r.status, r.jsonObject)
    }
    let news = try api.newsStore()
    var i = ParsedItem()
    i.url = "https://news.example.org/story?utm_medium=x"; i.title = "Regulators question model audits"; i.published = Date()
    i.summary = "Regulators in three countries asked how audits of AI models are carried out, and by whom."
    try news.ingest([i], feedID: NewsStore.id(for: "https://the-decoder.com/feed/"))
    let id = NewsStore.id(for: i.url)

    check(call("GET", "news", signedIn: false).0 == 401, "needs a paired browser")
    check(((call("GET", "news").1 as? [String: Any])?["items"] as? [Any])?.count == 1, "stream")
    check(call("POST", "news/refresh", [:]).0 == 503, "this server is offline")
    let rec = (call("POST", "news/items/\(id)/keep", [:]).1 as? [String: Any])?["recordID"] as? String ?? ""
    check(try store.record(rec)?.kind == .weblink, "bookmark is a Link")
    check((call("POST", "news/items/\(id)/keep", [:]).1 as? [String: Any])?["recordID"] as? String == rec, "kept once")

    let d = call("POST", "news/items/\(id)/draft", [:]).1 as? [String: Any]
    let source = try store.record(rec)!, m = try store.record(d?["manuscript"] as? String ?? "")
    check(d?["source"] as? String == rec && source.kind == .source && !source.verified, "the bookmark became an unverified source")
    check(m?.status == Workflow.draft && m?.body.contains("[@\(source.fields["citekey"] ?? "?")]") == true, "draft quotes and cites it: \(m?.body ?? "")")
    check(try store.connections(of: rec).contains { $0.other.id == m?.id && $0.link.relation == .cites }, "linked")
    check((call("POST", "news/items/\(id)/draft", [:]).1 as? [String: Any])?["manuscript"] as? String == m?.id, "asking again reopens it")
    check(call("POST", "news/items/\(id)/unkeep", [:]).0 == 422, "a cited source is not put away from here")

    // A page saved elsewhere (the clipper) is found by its address and keeps its details.
    let clip = try store.save(Record(kind: .source, title: "Clipped", body: "> My quotation", fields: ["url": "http://www.example.net/p/", "citekey": "mine2026", "authors": "Doe, J."]))
    let pasted = (call("POST", "news/draft", ["recordID": clip.id]).1 as? [String: Any])?["source"] as? String
    let after = try store.record(clip.id)!
    check(pasted == clip.id && after.body == clip.body && after.fields["citekey"] == "mine2026" && after.fields["authors"] == "Doe, J.", "clip untouched")

    // Bookmarked in the hub first, clipped afterwards: writing uses the clip, not a second source.
    var j = ParsedItem()
    j.url = "https://later.example.org/q"; j.title = "Bookmarked, then clipped"; j.published = Date()
    try news.ingest([j], feedID: NewsStore.id(for: "https://the-decoder.com/feed/"))
    let later = NewsStore.id(for: j.url)
    _ = call("POST", "news/items/\(later)/keep", [:])
    let clipped = try store.save(Record(kind: .source, title: "Clip", body: "> Mine", fields: ["url": j.url]))
    let used = (call("POST", "news/items/\(later)/draft", [:]).1 as? [String: Any])?["source"] as? String
    check(used == clipped.id, "one source per page")

    // Mapping an article to something that is already there.
    var k = ParsedItem()
    k.url = "https://mapped.example.org/a"; k.title = "To be mapped"; k.published = Date()
    try news.ingest([k], feedID: NewsStore.id(for: "https://the-decoder.com/feed/"))
    let mid = NewsStore.id(for: k.url), theory = try store.save(Record(kind: .theory, title: "Agency"))
    func mapLinks(_ x: Any?) -> [[String: Any]] { (x as? [String: Any])?["links"] as? [[String: Any]] ?? [] }
    check(mapLinks(call("GET", "news/items/\(mid)/links").1).isEmpty, "not mapped yet")
    check(call("POST", "news/items/\(mid)/links", ["to": "nope"]).0 == 404, "unknown node")
    check(try news.item(mid)?.recordID == nil, "a refused connection keeps nothing")
    check(call("POST", "news/items/\(mid)/links", ["to": theory.id, "relation": "fax"]).0 == 400, "unknown relation")
    let made = call("POST", "news/items/\(mid)/links", ["to": theory.id, "relation": "supports"])
    _ = call("POST", "news/items/\(mid)/links", ["to": theory.id, "relation": "supports"])
    let kept = try news.item(mid)?.recordID ?? ""
    let toTheory = try store.connections(of: theory.id)
    check(made.0 == 201 && toTheory.filter { $0.other.id == kept && $0.link.relation == .supports && !$0.outgoing }.count == 1, "article mapped once")
    check(((call("GET", "news").1 as? [String: Any])?["mapped"] as? [String: Int])?[mid] == 1, "the stream says it is mapped")
    check(call("POST", "news/items/\(mid)/links", ["to": kept]).0 == 400, "not to itself")
    check(call("POST", "news/items/\(mid)/unkeep", [:]).0 == 422 && call("POST", "news/saved/\(kept)/archive", [:]).0 == 422, "a mapped bookmark is not put away silently")
    check(call("POST", "news/items/\(id)/links/remove", ["link": try store.connections(of: rec).first { !$0.outgoing }!.link.id]).0 == 404, "a citation is not removed from here")
    check(mapLinks(call("POST", "news/items/\(mid)/links/remove", ["link": mapLinks(made.1).first?["link"] ?? ""]).1).isEmpty, "unmapped")
    check(call("POST", "news/items/\(mid)/unkeep", [:]).0 == 200, "then it can be put away")

    check(((call("GET", "news/saved").1 as? [[String: Any]])?.first { $0["id"] as? String == rec }?["usedIn"] as? [Any])?.count == 1, "saved shows where it is used")
    check(((call("GET", "news/map").1 as? [String: Any])?["edges"] as? [Any])?.count == 3, "map")
    let texts = call("PUT", "news/channels/\(m!.id)/x", ["text": "Hi"]).1 as? [[String: Any]] ?? []
    check(texts.first { $0["id"] as? String == "x" }?["text"] as? String == "Hi" && texts.count == Channel.allCases.count, "channel text kept")
    check(call("PUT", "news/channels/\(m!.id)/fax", ["text": "Hi"]).0 == 400, "unknown channel")
    let sv = try store.record(rec)!.version
    check(call("POST", "records/\(rec)/verify", ["version": sv - 1]).0 == 409, "checking an outdated source is refused")
    check(call("POST", "records/\(rec)/verify", ["version": sv]).0 == 200, "source checked")
    check(try store.record(rec)!.verified, "source is verified")
    check(call("POST", "records/\(m!.id)/verify", ["version": m!.version]).0 == 400, "only sources")
    check(call("POST", "news/channels/\(m!.id)/x/publish", [:]).0 == 404 && call("POST", "news/publish", [:]).0 == 404, "no posting route")
    check(call("POST", "news/feeds", ["url": "http://localhost:4310"]).0 == 400, "no feeds from this Mac")

    // Radars: a finding becomes one record, only when asked.
    let before = try store.records().count
    _ = try news.importRadars(Data("""
    {"radars":[{"id":"t","name":"Tender","findings":[
      {"url":"https://www.tenderned.nl/aankondigingen/overzicht/1","title":"Archive","why":"Fits","next":"Read it","uncertain":"Budget","deadline":"2099-01-12"},
      {"url":"https://example.org/fund","title":"Fund"},{"url":"https://example.org/skip","title":"Skip"}]}]}
    """.utf8))
    let found = try news.signals()
    let listed = ((call("GET", "news/radars").1 as? [String: Any])?["signals"] as? [Any])?.count, unchanged = try store.records().count
    check(listed == 3 && unchanged == before, "findings are not records yet")
    let a1 = call("POST", "news/signals/\(found[0].id)/accept", ["kind": "opportunity"])
    let tender = try store.record((a1.1 as? [String: Any])?["recordID"] as? String ?? "")
    check(a1.0 == 201 && tender?.kind == .tender && tender?.dueDate != nil && tender?.body.contains("**Next step:** Read it") == true, "a tender with its closing date")
    _ = call("POST", "news/signals/\(found[0].id)/accept", ["kind": "opportunity"])
    check(try store.records().count == before + 1, "accepted once")
    check(call("POST", "news/signals/\(found[0].id)/dismiss", [:]).0 == 422, "a record is not dismissed from here")
    let a2 = call("POST", "news/signals/\(found[1].id)/accept", ["kind": "research"])
    check(try store.record((a2.1 as? [String: Any])?["recordID"] as? String ?? "")?.kind == .research, "research")
    check(call("POST", "news/signals/\(found[2].id)/accept", ["kind": "dismissed"]).0 == 400, "only two ways to accept")
    check((call("POST", "news/signals/\(found[2].id)/dismiss", [:]).1 as? [String: Any])?["state"] as? String == "dismissed", "dismiss")
    check((call("POST", "news/signals/\(found[2].id)/restore", [:]).1 as? [String: Any])?["state"] as? String == "new", "put back")
    let own = call("POST", "news/radars", ["name": "Mine", "strong": "one,\ntwo"]).1 as? [String: Any]
    check(own?["strong"] as? String == "one, two" && call("POST", "news/radars", ["name": " "]).0 == 400, "your own radar")
    let gone = call("POST", "news/radars/\(own?["id"] as? String ?? "")/remove", [:]).0
    check(try news.radars().count == 1, "removed")
    check(gone == 200, "removal answered")
}

print("\n\(passed) checks passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
