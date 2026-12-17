// swift-tools-version:5.10
import PackageDescription

// CORTEX — Personal Strategic Operating System.
//
// Module boundaries (each depends only on the ones listed before it):
//   CortexDomain   – pure value types: record kinds, records, links, quick-capture parsing.
//   CortexStore    – SQLite persistence, FTS5 search, tags, relationships, dashboard queries.
//   CortexMarkdown – Obsidian-compatible Markdown import/export (YAML frontmatter + wikilinks).
//   CortexApp      – native SwiftUI macOS interface.
//   cortex         – command-line interface: the integration seam for scripts and AI agents.
//   CortexSelfTest – executable test suite (runs without Xcode).
let package = Package(
    name: "Cortex",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "CortexApp", targets: ["CortexApp"]),
        .executable(name: "cortex", targets: ["cortex"]),
    ],
    targets: [
        .target(name: "CortexDomain"),
        .target(
            name: "CortexStore",
            dependencies: ["CortexDomain"],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(name: "CortexMarkdown", dependencies: ["CortexDomain", "CortexStore"]),
        .executableTarget(name: "CortexApp", dependencies: ["CortexDomain", "CortexStore", "CortexMarkdown"]),
        .executableTarget(name: "cortex", dependencies: ["CortexDomain", "CortexStore", "CortexMarkdown"]),
        .executableTarget(name: "CortexSelfTest", dependencies: ["CortexDomain", "CortexStore", "CortexMarkdown"]),
    ]
)
