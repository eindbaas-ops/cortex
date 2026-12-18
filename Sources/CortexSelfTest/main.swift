// Executable test suite. XCTest/Swift Testing ship with Xcode, not the Command Line Tools,
// so CORTEX tests itself: `swift run CortexSelfTest`. Exit code 1 on any failure.
import CortexCanvas
import CortexDomain
import CortexMarkdown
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
          "agents cannot create manuscripts")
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
        let transport = MockTransport([503, 429, 200])
        let pub = Publisher(store: store, config: live, transport: transport, secret: { "s3cret" })
        pub.sleep = { _ in }
        do {
            _ = try await pub.publish(id, confirmedSHA256: "not-what-was-previewed")
            check(false, "hash mismatch must refuse")
        } catch PublicationError.changedSincePreview {}
        check(transport.requests.isEmpty, "nothing sent without matching approval")
        let result = try await pub.publish(id, confirmedSHA256: prepared.sha256)
        check(result.attempts == 3 && result.outcome == .published(url: "https://journal.example/make-buy-or-prompt"), "retried to success")
        let req = transport.requests.last!
        check(req.value(forHTTPHeaderField: "Authorization") == "Bearer s3cret", "auth header")
        check(req.value(forHTTPHeaderField: "Idempotency-Key") == prepared.payload.idempotencyKey, "idempotency header")
        check(Set(transport.requests.map { $0.value(forHTTPHeaderField: "Idempotency-Key")! }).count == 1, "same key on every retry")
        check(!String(data: req.httpBody!, encoding: .utf8)!.contains("s3cret"), "credential not in body")
        check(try store.record(id)?.status == Workflow.published, "published")
        let repeatResult = try await pub.publish(id, confirmedSHA256: prepared.sha256)
        check(repeatResult.outcome == .alreadyPublished && transport.requests.count == 3, "not sent twice")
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
        check(try service.prepare(id).payload.revision == 2, "next revision number")

        let failing = Publisher(store: store, config: live, transport: MockTransport([400]), secret: { "s3cret" })
        do {
            _ = try await failing.publish(id, confirmedSHA256: try service.prepare(id).sha256)
            check(false, "4xx fails")
        } catch PublicationError.rejected(let status, _) { check(status == 400, "rejected status") }
        check(try store.publicationEvents(of: id).contains { $0.action == "failed" }, "failure recorded")
    }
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

print("\n\(passed) checks passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
