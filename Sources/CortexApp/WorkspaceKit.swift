import AppKit
import CortexDomain
import CortexStore
import SwiftUI

// MARK: - Bento layout

private struct BentoSpan: LayoutValueKey { static let defaultValue = 1 }

extension View {
    /// How many columns a tile takes in a `BentoLayout` (clamped to the columns available).
    func bentoSpan(_ n: Int) -> some View { layoutValue(key: BentoSpan.self, value: n) }
}

/// Modular panels of different widths, packed into rows of equal height.
/// Three columns on a wide window, two on a medium one, one when narrow.
struct BentoLayout: Layout {
    var spacing: CGFloat = 14
    var minColumnWidth: CGFloat = 300

    private func columns(for width: CGFloat) -> Int {
        max(1, min(3, Int((width + spacing) / (minColumnWidth + spacing))))
    }

    private func rows(_ subviews: Subviews, columns: Int) -> [[(index: Int, span: Int)]] {
        var rows: [[(Int, Int)]] = []
        var row: [(Int, Int)] = []
        var used = 0
        for (i, v) in subviews.enumerated() {
            let span = min(max(v[BentoSpan.self], 1), columns)
            if used + span > columns { rows.append(row); row = []; used = 0 }
            row.append((i, span))
            used += span
        }
        if !row.isEmpty { rows.append(row) }
        return rows.map { $0.map { (index: $0.0, span: $0.1) } }
    }

    private func geometry(width: CGFloat, subviews: Subviews) -> (rows: [[(index: Int, span: Int)]], heights: [CGFloat], colWidth: CGFloat, columns: Int) {
        let cols = columns(for: width)
        let colWidth = (width - spacing * CGFloat(cols - 1)) / CGFloat(cols)
        let packed = rows(subviews, columns: cols)
        let heights = packed.map { row in
            row.map { item in
                let w = colWidth * CGFloat(item.span) + spacing * CGFloat(item.span - 1)
                return subviews[item.index].sizeThatFits(ProposedViewSize(width: w, height: nil)).height
            }.max() ?? 0
        }
        return (rows: packed, heights: heights.map { CGFloat($0) }, colWidth: colWidth, columns: cols)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 900
        let g = geometry(width: width, subviews: subviews)
        let height = g.heights.reduce(0, +) + spacing * CGFloat(max(g.heights.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let g = geometry(width: bounds.width, subviews: subviews)
        var y = bounds.minY
        for (r, row) in g.rows.enumerated() {
            var x = bounds.minX
            for item in row {
                let w = g.colWidth * CGFloat(item.span) + spacing * CGFloat(item.span - 1)
                subviews[item.index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                           proposal: ProposedViewSize(width: w, height: g.heights[r]))
                x += w + spacing
            }
            y += g.heights[r] + spacing
        }
    }
}

// MARK: - Tiles and cards

/// A panel in a bento overview. When it has an action, the whole header opens something deeper.
struct Tile<Content: View>: View {
    let title: String
    var symbol: String? = nil
    var detail: String? = nil
    var action: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).foregroundStyle(.secondary) }
                Text(title.uppercased())
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                if let detail { Text(detail).font(.caption).foregroundStyle(.tertiary) }
                Spacer()
                if let action {
                    Button(action: action) { Image(systemName: "arrow.up.right") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Open")
                }
            }
            content()
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }
}

/// Lifts a card slightly under the pointer, so it reads as something that opens.
struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CardBody(configuration: configuration)
    }

    private struct CardBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hover = false
        var body: some View {
            configuration.label
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(hover ? Theme.accent.opacity(0.55) : Theme.hairline, lineWidth: hover ? 1 : 0.5))
                .opacity(configuration.isPressed ? 0.8 : 1)
                .onHover { hover = $0 }
                .contentShape(RoundedRectangle(cornerRadius: 10))
        }
    }
}

/// A record as a card: what it is, its title, a line of context, and its integrity markers.
struct RecordCard: View {
    @Environment(AppModel.self) private var model
    let record: Record
    var subtitle: String? = nil
    var excerptLines = 0
    var titleSize: CGFloat = 14.5
    var action: (() -> Void)? = nil

    var body: some View {
        Button { (action ?? { model.open(record.id) })() } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: record.sourceType?.symbol ?? record.kind.symbol)
                        .foregroundStyle(Theme.areaColor(record.kind.area))
                    Text(record.sourceType?.title ?? record.kind.title)
                    Spacer(minLength: 4)
                    IntegrityMark(record: record)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Text(record.displayTitle)
                    .font(Theme.serif(titleSize, .semibold))
                    .foregroundStyle(record.isDone ? .secondary : .primary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if excerptLines > 0, !record.plainExcerpt.isEmpty {
                    Text(record.plainExcerpt)
                        .font(Theme.serif(12.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(excerptLines)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .buttonStyle(CardButtonStyle())
        .contextMenu { RecordContextMenu(record: record) }
    }
}

/// Small marker for unverified or AI-suggested records.
struct IntegrityMark: View {
    let record: Record
    var body: some View {
        if record.isAgentGenerated {
            Image(systemName: "sparkles").foregroundStyle(.purple).help("AI-suggested: not a verified finding")
        } else if !record.verified {
            Image(systemName: "exclamationmark.shield").foregroundStyle(.orange).help("Unverified: check against the original")
        }
    }
}

/// One compact line for a record inside a tile.
struct RecordLine: View {
    @Environment(AppModel.self) private var model
    let record: Record
    var trailing: String? = nil

    var body: some View {
        Button { model.open(record.id) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: record.sourceType?.symbol ?? record.kind.symbol)
                    .foregroundStyle(Theme.areaColor(record.kind.area))
                    .frame(width: 15)
                Text(record.displayTitle).lineLimit(2).foregroundStyle(.primary).multilineTextAlignment(.leading)
                Spacer(minLength: 6)
                if let trailing { Text(trailing).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
                IntegrityMark(record: record).font(.caption)
            }
            .font(.callout)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { RecordContextMenu(record: record) }
    }
}

/// Evidence for and against, weighted by strength, as one quiet bar.
struct EvidenceBar: View {
    let balance: EvidenceBalance

    var body: some View {
        let total = max(balance.weightFor + balance.weightAgainst, 1)
        HStack(spacing: 8) {
            if balance.supporting + balance.contradicting == 0 {
                Text("No evidence yet").font(.caption).foregroundStyle(.tertiary)
            } else {
                GeometryReader { g in
                    HStack(spacing: 1) {
                        Rectangle().fill(Theme.supports.opacity(0.75))
                            .frame(width: g.size.width * CGFloat(balance.weightFor) / CGFloat(total))
                        Rectangle().fill(Theme.contradicts.opacity(0.75))
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 5)
                Text("\(balance.supporting) for · \(balance.contradicting) against")
                    .font(.caption).foregroundStyle(.secondary).fixedSize()
                if balance.unverified > 0 {
                    Image(systemName: "exclamationmark.shield").font(.caption).foregroundStyle(.orange)
                        .help("\(balance.unverified) piece(s) of evidence from unverified records")
                }
            }
        }
    }
}

// MARK: - Boards

/// A column on a board: a stage of work and the cards in it.
struct BoardColumn<Content: View>: View {
    let title: String
    let count: Int
    var tint: Color = .secondary
    var width: CGFloat = 270
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Circle().fill(tint).frame(width: 7, height: 7)
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text("\(count)").font(.caption).foregroundStyle(.tertiary).monospacedDigit()
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            VStack(alignment: .leading, spacing: 8) { content() }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
        }
        .frame(width: width, alignment: .top)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Columns side by side, scrolling sideways when the window is narrow.
struct Board<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        // One scroll area in both directions. Columns scrolling on their own inside a sideways
        // scroll view (nested NSScrollViews) let a long column push the whole window out of shape.
        // A two-way scroll view centres content smaller than itself, so the content is made at least as large.
        GeometryReader { g in
            ScrollView([.horizontal, .vertical]) {
                HStack(alignment: .top, spacing: 12) { content() }
                    .padding(16)
                    .frame(minWidth: g.size.width, minHeight: g.size.height, alignment: .topLeading)
            }
        }
        // Report a modest ideal size: the split view sizes the window from its columns' ideal
        // sizes, and a scroll view's ideal size is its whole content.
        .frame(minWidth: 200, idealWidth: 600, maxWidth: .infinity, minHeight: 120, idealHeight: 400, maxHeight: .infinity)
    }
}

// MARK: - Page chrome

/// The top of an overview: a small context line and a serif title.
struct PageHeader<Trailing: View>: View {
    let eyebrow: String
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(eyebrow).font(.callout).foregroundStyle(.secondary)
                Text(title).font(Theme.serif(30, .semibold))
            }
            Spacer()
            trailing()
        }
    }
}

extension PageHeader where Trailing == EmptyView {
    init(eyebrow: String, title: String) {
        self.init(eyebrow: eyebrow, title: title) { EmptyView() }
    }
}

/// The quick-capture line used on overviews.
struct CaptureField: View {
    @Environment(AppModel.self) private var model
    var prompt = "Capture a thought, quotation or link…   theory: · q: · hyp: · quote: · source:  #tag"
    @State private var text = ""

    var body: some View {
        HStack {
            Image(systemName: "plus.bubble").foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .onSubmit { if model.capture(text) != nil { text = "" } }
        }
        .padding(11)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }
}

/// Where you are: workspace › record › record. Each step goes back there; nothing is lost on the way.
struct Breadcrumbs: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let w = model.workspace
        let trail = model.trail
        HStack(spacing: 6) {
            Button { model.back(to: trail.count - 1) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.borderless)
                .help("Back (⌘[)")
            crumb(w.title, symbol: w.symbol, current: false) { model.back(to: 0) }
            ForEach(Array(trail.enumerated()), id: \.offset) { i, id in
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                let r = model.record(id)
                crumb(r?.displayTitle ?? "Deleted record", symbol: r.map { $0.sourceType?.symbol ?? $0.kind.symbol },
                      current: i == trail.count - 1) { model.back(to: i + 1) }
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
    }

    private func crumb(_ title: String, symbol: String?, current: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol) }
                Text(title).lineLimit(1).truncationMode(.middle)
            }
            .font(.system(size: 12, weight: current ? .semibold : .regular))
            .frame(maxWidth: 260, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .foregroundStyle(current ? .primary : .secondary)
        .disabled(current)
    }
}

extension Record {
    /// The body as plain prose: headings, quotes, private notes and emphasis marks removed.
    var plainExcerpt: String {
        let text = body
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix(">") && !$0.hasPrefix("%%") && !$0.hasPrefix("|") }
            .joined(separator: " ")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
        return text.count > 600 ? String(text.prefix(600)) + "…" : text
    }

    var sourceByline: String {
        let authors = fields["authors"].map { a in
            a.split(separator: ";").first.map { String($0.split(separator: ",").first ?? $0) } ?? a
        } ?? ""
        return [authors, fields["year"] ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
