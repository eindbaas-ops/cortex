// Executable test suite. XCTest/Swift Testing ship with Xcode, not the Command Line Tools,
// so CORTEX tests itself: `swift run CortexSelfTest`. Exit code 1 on any failure.
import CortexDomain
import CortexMarkdown
import CortexStore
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
    let file = tmp.appendingPathComponent("Ventures/Hypotheses/Ports pay for faster inspections.md")
    let text = try String(contentsOf: file, encoding: .utf8)
    check(text.contains("validated by:: [[Landing page smoke test]]"), "wikilink to sanitised file name")

    let target = try RecordStore.inMemory()
    let imported = try MarkdownBridge(store: target).importFolder(tmp)
    check(imported.created == 2 && imported.links == 1, "import report \(imported)")
    let a2 = try target.record(a.id)
    check(a2?.title == a.title && a2?.body == a.body, "title/body: \(String(describing: a2?.body))")
    check(a2?.status == "Testing" && a2?.priority == 2 && a2?.dueDate == a.dueDate, "status/priority/due")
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

print("\n\(passed) checks passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
