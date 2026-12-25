// swift-tools-version:5.10
import PackageDescription

// CORTEX — Research, Thesis & Publication Studio.
//
// Module boundaries (each depends only on the ones listed before it):
//   CortexDomain   – pure value types: record kinds, evidence model, relations, revisions, proposals.
//   CortexStore    – SQLite persistence, migrations, FTS5 search, history, attachments, agent proposals.
//   CortexMarkdown – Obsidian / Notion / BibTeX import and Markdown export.
//   CortexWriting  – manuscripts: citations, bibliography, Markdown → HTML, outline, revision diff.
//   CortexPublish  – approval gate, versioned publication payload, n8n webhook client, Keychain.
//   CortexCanvas   – relationship graph, progressive exploration, force layout and canvas layouts
//                    (presentation state, stored apart from research content).
//   CortexNews     – feeds, the news stream (its own database file), article text, background refresh.
//   CortexServer   – authenticated HTTP API over the same store, and the web Composer (PWA) it serves.
//   CortexApp      – native SwiftUI macOS interface; hosts the server for the web Composer.
//   cortex         – command-line interface: the integration surface for scripts and AI agents.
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
        .target(name: "CortexWriting", dependencies: ["CortexDomain", "CortexStore"]),
        .target(name: "CortexPublish", dependencies: ["CortexDomain", "CortexStore", "CortexWriting"]),
        .target(name: "CortexCanvas", dependencies: ["CortexDomain", "CortexStore"]),
        .target(name: "CortexNews", dependencies: ["CortexDomain", "CortexStore"]),
        .target(name: "CortexServer", dependencies: ["CortexDomain", "CortexStore", "CortexWriting", "CortexPublish", "CortexNews"]),
        .executableTarget(name: "CortexApp",
                          dependencies: ["CortexDomain", "CortexStore", "CortexMarkdown", "CortexWriting", "CortexPublish",
                                         "CortexCanvas", "CortexNews", "CortexServer"]),
        .executableTarget(name: "cortex",
                          dependencies: ["CortexDomain", "CortexStore", "CortexMarkdown", "CortexWriting", "CortexPublish",
                                         "CortexNews", "CortexServer"]),
        .executableTarget(name: "CortexSelfTest",
                          dependencies: ["CortexDomain", "CortexStore", "CortexMarkdown", "CortexWriting", "CortexPublish",
                                         "CortexCanvas", "CortexNews", "CortexServer"]),
    ]
)
