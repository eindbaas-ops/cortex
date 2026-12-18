import CortexDomain
import Foundation

public struct CanvasPoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    public static let zero = CanvasPoint(0, 0)

    static func + (a: CanvasPoint, b: CanvasPoint) -> CanvasPoint { CanvasPoint(a.x + b.x, a.y + b.y) }
    static func - (a: CanvasPoint, b: CanvasPoint) -> CanvasPoint { CanvasPoint(a.x - b.x, a.y - b.y) }
    static func * (a: CanvasPoint, k: Double) -> CanvasPoint { CanvasPoint(a.x * k, a.y * k) }
    var length: Double { (x * x + y * y).squareRoot() }
}

/// Presentation state of one canvas: what is on it, where, and how it is viewed.
/// Kept in its own file beside the database so that arranging a canvas never touches research
/// records, their versions or their revision history.
public struct CanvasLayout: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version = CanvasLayout.currentVersion
    /// Records placed on the canvas (progressive exploration adds and removes them).
    public var visible: [RecordID] = []
    public var positions: [RecordID: CanvasPoint] = [:]
    /// Positions the user chose by dragging; automatic layout leaves these alone.
    public var pinned: Set<RecordID> = []
    public var filter = AtlasFilter()
    public var zoom: Double = 1
    public var center = CanvasPoint.zero
    public var showInspector = true

    public init() {}

    public var visibleSet: Set<RecordID> { Set(visible) }

    public mutating func show(_ ids: some Sequence<RecordID>) {
        var seen = visibleSet
        for id in ids where seen.insert(id).inserted { visible.append(id) }
    }

    public mutating func hide(_ ids: Set<RecordID>) {
        visible.removeAll { ids.contains($0) }
        for id in ids { positions[id] = nil; pinned.remove(id) }
    }

    /// Drops records that no longer exist (deleted elsewhere, e.g. by the CLI).
    public mutating func prune(to existing: Set<RecordID>) {
        let gone = visibleSet.subtracting(existing)
        if !gone.isEmpty { hide(gone) }
        positions = positions.filter { existing.contains($0.key) }
        pinned = pinned.intersection(existing)
    }
}

/// Reads and writes canvas layouts as JSON files in `<support>/Layouts/`.
public struct CanvasLayoutStore: Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    /// Layouts for the database whose support folder is `supportDirectory`.
    public init(supportDirectory: URL) {
        self.directory = supportDirectory.appendingPathComponent("Layouts", isDirectory: true)
    }

    public func url(for canvas: String) -> URL {
        let safe = canvas.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
        return directory.appendingPathComponent(String(safe) + ".json")
    }

    /// The saved layout, or nil when the canvas has never been arranged or its file is unreadable.
    public func load(_ canvas: String) -> CanvasLayout? {
        guard let data = try? Data(contentsOf: url(for: canvas)),
              let layout = try? JSONDecoder().decode(CanvasLayout.self, from: data),
              layout.version <= CanvasLayout.currentVersion else { return nil }
        return layout
    }

    public func save(_ layout: CanvasLayout, as canvas: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(layout).write(to: url(for: canvas), options: .atomic)
    }

    public func reset(_ canvas: String) throws {
        let u = url(for: canvas)
        if FileManager.default.fileExists(atPath: u.path) { try FileManager.default.removeItem(at: u) }
    }
}
