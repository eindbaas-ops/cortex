import CortexDomain
import SwiftUI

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
        .background(Color.accentColor.opacity(0.12), in: Capsule())
        .foregroundStyle(.tint)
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

/// Kind picker grouped by area.
struct KindMenu: View {
    @Binding var kind: RecordKind

    var body: some View {
        Picker("Kind", selection: $kind) {
            ForEach(Area.allCases) { area in
                Section(area.title) {
                    ForEach(area.kinds) { k in Label(k.title, systemImage: k.symbol).tag(k) }
                }
            }
        }
    }
}
