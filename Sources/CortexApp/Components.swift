import AppKit
import CortexDomain
import SwiftUI

enum Theme {
    /// A restrained oxblood accent that reads well in light and dark appearance.
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.85, green: 0.60, blue: 0.46, alpha: 1)
            : NSColor(red: 0.53, green: 0.22, blue: 0.13, alpha: 1)
    })
    /// One quiet hue per area, used on the canvas to tell kinds of record apart.
    static func areaColor(_ area: Area) -> Color {
        switch area {
        case .research: accent
        case .library: Color(nsColor: .systemBrown)
        case .atlas: Color(nsColor: .systemTeal)
        case .education: Color(nsColor: .systemGreen)
        case .writing: Color(nsColor: .systemIndigo)
        case .inbox: Color(nsColor: .systemGray)
        case .strategy, .opportunities, .ventures, .knowledge: Color(nsColor: .systemOrange)
        }
    }

    /// Surface of panels and cards, a step off the window background in both appearances.
    static let panel = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.045)
            : NSColor(white: 1, alpha: 0.85)
    })
    static let hairline = Color(nsColor: .separatorColor)

    static let supports = Color(nsColor: .systemGreen)
    static let contradicts = Color(nsColor: .systemRed)

    static func serif(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }

    static var serifNSFont: NSFont { serifNSFont(size: 17) }
    static func serifNSFont(size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size)
        return base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }
}

/// Small uppercase section heading used throughout inspectors.
struct SectionHeader: View {
    let title: String
    var trailing: AnyView?

    init(_ title: String, trailing: AnyView? = nil) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
            Spacer()
            trailing
        }
    }
}

struct EpistemicBadge: View {
    let epistemic: Epistemic

    var body: some View {
        Label(epistemic.title, systemImage: epistemic.symbol)
            .font(.caption)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(.quaternary.opacity(0.6), in: Capsule())
            .foregroundStyle(.secondary)
    }
}

/// Marks records that are not confirmed by a person (agent suggestions, unchecked fixtures).
struct VerificationBadge: View {
    let record: Record

    var body: some View {
        if record.isAgentGenerated {
            Label("AI-suggested · \(record.origin.replacingOccurrences(of: "agent:", with: ""))", systemImage: "sparkles")
                .badgeStyle(.purple)
                .help("Created by an agent and accepted for review. Not a verified finding until you mark it verified.")
        } else if !record.verified {
            Label("Unverified", systemImage: "exclamationmark.shield")
                .badgeStyle(.orange)
                .help("Check this record against the original before relying on or citing it.")
        }
    }
}

extension View {
    func badgeStyle(_ color: Color) -> some View {
        self.font(.caption.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }
}

struct StatusPill: View {
    let status: String

    var body: some View {
        Text(status)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }

    private var color: Color {
        switch status {
        case Workflow.approved: .green
        case Workflow.published: Theme.accent
        case Workflow.review, Workflow.revised: .orange
        default: .secondary
        }
    }
}

struct StrengthMark: View {
    let strength: EvidenceStrength?

    var body: some View {
        let w = strength?.weight ?? 1
        HStack(spacing: 2) {
            ForEach(0..<3, id: \.self) { i in
                Capsule().frame(width: 3, height: 9).opacity(i < w ? 0.9 : 0.18)
            }
        }
        .help(strength?.title ?? "Strength not rated")
    }
}

struct PriorityMark: View {
    let priority: Int

    var body: some View {
        if priority > 0 {
            Text(String(repeating: "!", count: priority))
                .font(.caption.bold())
                .foregroundStyle(priority == 3 ? .red : priority == 2 ? .orange : .secondary)
                .help(["", "Low", "Medium", "High"][priority] + " priority")
        }
    }
}

struct DueLabel: View {
    let date: Date
    var done = false

    var body: some View {
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()),
                                                   to: Calendar.current.startOfDay(for: date)).day ?? 0
        let text: String = switch days {
        case ..<(-1): "\(-days)d overdue"
        case -1: "yesterday"
        case 0: "today"
        case 1: "tomorrow"
        case 2...14: "in \(days)d"
        default: date.formatted(.dateTime.day().month(.abbreviated).year())
        }
        Label(text, systemImage: "calendar")
            .labelStyle(.titleAndIcon)
            .foregroundStyle(done ? Color.secondary : days < 0 ? .red : days <= 7 ? .orange : .secondary)
    }
}

struct TagChip: View {
    let tag: String
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 4) {
            Text("#" + tag)
            if let onRemove {
                Button(action: onRemove) { Image(systemName: "xmark").font(.caption2.bold()) }
                    .buttonStyle(.plain)
            }
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Theme.accent.opacity(0.10), in: Capsule())
        .foregroundStyle(Theme.accent)
    }
}

/// Wraps children onto multiple lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            for (index, x) in row.items {
                subviews[index].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + row.y), proposal: .unspecified)
            }
        }
    }

    private struct Row { var items: [(Int, CGFloat)] = []; var y: CGFloat = 0; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows = [Row()]
        for (i, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if rows[rows.count - 1].width + size.width > width, !rows[rows.count - 1].items.isEmpty {
                let last = rows[rows.count - 1]
                rows.append(Row(y: last.y + last.height + spacing))
            }
            let x = rows[rows.count - 1].items.isEmpty ? 0 : rows[rows.count - 1].width + spacing
            rows[rows.count - 1].items.append((i, x))
            rows[rows.count - 1].width = x + size.width
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows
    }
}

/// Kind picker grouped by area; the secondary workspace comes last.
struct KindMenu: View {
    @Binding var kind: RecordKind

    var body: some View {
        Picker("Kind", selection: $kind) {
            ForEach(Area.allCases) { area in
                Section(area.isSecondary ? "Strategy & Ventures · \(area.title)" : area.title) {
                    ForEach(area.kinds) { k in Label(k.title, systemImage: k.symbol).tag(k) }
                }
            }
        }
    }
}

/// One line per record in lists and pickers.
struct RecordRow: View {
    let record: Record
    var showKind = true

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: record.sourceType?.symbol ?? record.kind.symbol)
                .foregroundStyle(record.isDone ? Color.secondary : Theme.accent)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if record.pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.orange) }
                    Text(record.displayTitle)
                        .fontWeight(.medium)
                        .foregroundStyle(record.isDone ? .secondary : .primary)
                        .lineLimit(2)
                    PriorityMark(priority: record.priority)
                }
                HStack(spacing: 6) {
                    if showKind { Text(record.kind.title) }
                    if record.kind == .source { Text(sourceLine) }
                    Text(record.status)
                    if let due = record.dueDate { DueLabel(date: due, done: record.isDone) }
                    if record.isAgentGenerated { Image(systemName: "sparkles").foregroundStyle(.purple).help("AI-suggested") }
                    else if !record.verified { Image(systemName: "exclamationmark.shield").foregroundStyle(.orange).help("Unverified") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                if !record.tags.isEmpty {
                    Text(record.tags.map { "#" + $0 }.joined(separator: " "))
                        .font(.caption2)
                        .foregroundStyle(Theme.accent.opacity(0.85))
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private var sourceLine: String {
        let authors = record.fields["authors"].map { a in
            a.split(separator: ";").first.map { String($0.split(separator: ",").first ?? $0) } ?? a
        } ?? ""
        let year = record.fields["year"] ?? ""
        return [authors, year].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
