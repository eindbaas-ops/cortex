// `cortex` — command-line access to the same database the app uses.
// It is the integration seam for shell scripts, Shortcuts, Raycast and AI agents.
import CortexDomain
import CortexMarkdown
import CortexStore
import Foundation

let usage = """
usage: cortex <command> [arguments]

  capture <text…>            Quick-capture (e.g. "idea: drone fleet #ventures !2 due:2027-02-01")
  search <query…>            Full-text search; supports #tag and kind:<kind>
  list [kind]                List records, optionally of one kind
  show <id>                  Print a record as Markdown
  link <from-id> <to-id> [relation]   Relate two records (\(Relation.allCases.map(\.rawValue).joined(separator: ", ")))
  dashboard                  Active objectives, next actions and deadlines
  export <folder>            Export everything as Obsidian Markdown
  import <folder>            Import a folder of Markdown (an Obsidian vault)
  kinds                      List record kinds
  --json                     (with search/list/show) emit JSON

Database: $CORTEX_DB or ~/Library/Application Support/Cortex/cortex.sqlite
"""

var args = Array(CommandLine.arguments.dropFirst())
let json = args.contains("--json")
args.removeAll { $0 == "--json" }

func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(1)
}

func line(_ r: Record) -> String {
    let due = r.dueDate.map { "  due " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""
    let tags = r.tags.isEmpty ? "" : "  " + r.tags.map { "#" + $0 }.joined(separator: " ")
    return "\(r.id.prefix(8))  [\(r.kind.title)] \(r.title)  (\(r.status))\(due)\(tags)"
}

func emit(_ records: [Record]) {
    if json {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        print(String(data: try! enc.encode(records), encoding: .utf8)!)
    } else {
        records.forEach { print(line($0)) }
    }
}

guard let command = args.first else { print(usage); exit(0) }
let rest = Array(args.dropFirst())

do {
    let store = try RecordStore(path: try RecordStore.defaultPath())

    /// Accepts a full id or a unique prefix (as printed by `list`).
    func resolve(_ prefix: String) throws -> Record {
        if let r = try store.record(prefix) { return r }
        let matches = try store.records().filter { $0.id.hasPrefix(prefix.lowercased()) }
        guard matches.count == 1 else { fail(matches.isEmpty ? "no record \(prefix)" : "ambiguous id \(prefix)") }
        return matches[0]
    }

    switch command {
    case "capture":
        guard let r = QuickCapture.parse(rest.joined(separator: " ")) else { fail("nothing to capture") }
        print(line(try store.save(r)))
    case "search":
        emit(try store.search(rest.joined(separator: " ")))
    case "list":
        if let k = rest.first {
            guard let kind = RecordKind(loose: k) else { fail("unknown kind \(k)") }
            emit(try store.records(kind: kind))
        } else {
            emit(try store.records())
        }
    case "show":
        guard let id = rest.first else { fail("show <id>") }
        let r = try resolve(id)
        if json { emit([r]); break }
        print(MarkdownBridge(store: store).render(r))
        for c in try store.connections(of: r.id) { print("  \(c.label) → \(line(c.other))") }
    case "link":
        guard rest.count >= 2 else { fail("link <from-id> <to-id> [relation]") }
        let relation = rest.count > 2 ? (Relation(rawValue: rest[2]) ?? .related) : .related
        let a = try resolve(rest[0]), b = try resolve(rest[1])
        try store.link(a.id, to: b.id, as: relation)
        print("\(a.title) — \(relation.forward) → \(b.title)")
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
    case "export":
        guard let path = rest.first else { fail("export <folder>") }
        let report = try MarkdownBridge(store: store).export(to: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        print("Exported \(report.written) records to \(report.folder.path)")
    case "import":
        guard let path = rest.first else { fail("import <folder>") }
        let r = try MarkdownBridge(store: store).importFolder(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        print("Imported: \(r.created) new, \(r.updated) updated, \(r.links) links" + (r.skipped.isEmpty ? "" : ", skipped \(r.skipped.count)"))
    case "kinds":
        for area in Area.allCases { print("\(area.title): " + area.kinds.map(\.rawValue).joined(separator: ", ")) }
    case "help", "-h", "--help":
        print(usage)
    default:
        fail("unknown command \(command)\n\n\(usage)")
    }
} catch {
    fail("error: \(error)")
}
