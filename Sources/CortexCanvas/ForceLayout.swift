import CortexDomain
import Foundation

/// Deterministic force-directed placement (Fruchterman–Reingold with gravity).
///
/// Records that already have a position keep it; only new records, and on request every unpinned
/// record, are placed. Starting points come from a hash of the record id, so the same data always
/// produces the same picture.
public enum ForceLayout {
    public struct Options: Sendable {
        public var spacing: Double = 210        // ideal edge length
        public var iterations: Int = 260
        public var gravity: Double = 0.012
        /// Room each record needs on the canvas (a card), so that cards do not overlap.
        public var nodeWidth: Double = 214
        public var nodeHeight: Double = 64
        public init() {}
    }

    /// Returns positions for every id in `ids`.
    /// - Parameters:
    ///   - fixed: ids whose current position must not move (pinned, or already placed).
    public static func place(_ ids: [RecordID], edges: [(RecordID, RecordID)],
                             existing: [RecordID: CanvasPoint], fixed: Set<RecordID>,
                             options: Options = Options()) -> [RecordID: CanvasPoint] {
        guard !ids.isEmpty else { return [:] }
        let index = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        let pairs = edges.compactMap { e -> (Int, Int)? in
            guard let a = index[e.0], let b = index[e.1], a != b else { return nil }
            return (a, b)
        }
        var neighbors = [[Int]](repeating: [], count: ids.count)
        for (a, b) in pairs { neighbors[a].append(b); neighbors[b].append(a) }

        // Starting positions: existing, else near already-placed neighbours, else a seeded spiral.
        var pos = [CanvasPoint](repeating: .zero, count: ids.count)
        var placed = [Bool](repeating: false, count: ids.count)
        for (i, id) in ids.enumerated() {
            if let p = existing[id] { pos[i] = p; placed[i] = true }
        }
        let k = options.spacing
        for (i, id) in ids.enumerated() where !placed[i] {
            let anchors = neighbors[i].filter { placed[$0] }
            let h = seed(id)
            let angle = Double(h % 6283) / 1000
            if anchors.isEmpty {
                let r = k * (1.2 + Double(i).squareRoot() * 0.9)
                pos[i] = CanvasPoint(cos(angle) * r, sin(angle) * r)
            } else {
                let c = anchors.reduce(CanvasPoint.zero) { $0 + pos[$1] } * (1 / Double(anchors.count))
                pos[i] = c + CanvasPoint(cos(angle) * k * 0.6, sin(angle) * k * 0.6)
            }
            placed[i] = true
        }

        let movable = ids.enumerated().map { !fixed.contains($1) }
        guard movable.contains(true) else { return Dictionary(uniqueKeysWithValues: zip(ids, pos)) }

        // Pulling towards the middle keeps a fresh map compact; when adding to an existing map it
        // would drag new records away from what they connect to, so it applies only to fresh maps.
        let gravity = fixed.isEmpty ? options.gravity : 0
        var temperature = k * 1.5
        let cooling = temperature / Double(options.iterations + 1)
        for _ in 0..<options.iterations {
            var disp = [CanvasPoint](repeating: .zero, count: ids.count)
            for i in 0..<ids.count {
                for j in (i + 1)..<ids.count {
                    var d = pos[i] - pos[j]
                    var dist = d.length
                    if dist < 0.01 { d = CanvasPoint(Double(i - j) * 0.1 + 0.05, 0.05); dist = d.length }
                    let force = (k * k) / dist
                    let f = d * (force / dist)
                    disp[i] = disp[i] + f
                    disp[j] = disp[j] - f
                }
            }
            for (a, b) in pairs {
                let d = pos[a] - pos[b]
                let dist = max(d.length, 0.01)
                let f = d * ((dist * dist / k) / dist)
                disp[a] = disp[a] - f
                disp[b] = disp[b] + f
            }
            for i in 0..<ids.count where movable[i] {
                disp[i] = disp[i] - pos[i] * (gravity * k)
                let len = disp[i].length
                if len > 0 { pos[i] = pos[i] + disp[i] * (min(len, temperature) / len) }
            }
            temperature = max(temperature - cooling, 1)
        }
        separate(&pos, movable: movable, width: options.nodeWidth, height: options.nodeHeight)
        return Dictionary(uniqueKeysWithValues: zip(ids, pos))
    }

    /// Pushes overlapping cards apart along the axis where they overlap least.
    static func separate(_ pos: inout [CanvasPoint], movable: [Bool], width: Double, height: Double) {
        let n = pos.count
        for _ in 0..<120 {
            var moved = false
            for i in 0..<n {
                for j in (i + 1)..<n where movable[i] || movable[j] {
                    let dx = pos[j].x - pos[i].x, dy = pos[j].y - pos[i].y
                    let ox = width - abs(dx), oy = height - abs(dy)
                    guard ox > 0, oy > 0 else { continue }
                    moved = true
                    let share = movable[i] && movable[j] ? 0.5 : 1
                    if ox < oy {
                        let push = (ox + 1) * share * (dx >= 0 ? 1 : -1)
                        if movable[j] { pos[j].x += push }
                        if movable[i] { pos[i].x -= push }
                    } else {
                        let push = (oy + 1) * share * (dy >= 0 ? 1 : -1)
                        if movable[j] { pos[j].y += push }
                        if movable[i] { pos[i].y -= push }
                    }
                }
            }
            if !moved { break }
        }
    }

    /// Stable FNV-1a hash (Swift's `hashValue` changes per process).
    static func seed(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }
}
