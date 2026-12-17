import CortexDomain
import PDFKit
import SwiftUI

/// Reads a source's PDF and turns selected passages into annotations with their page number.
struct SourceReader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let attachment: Attachment
    let source: Record
    @State private var pdf = PDFViewBox()
    @State private var comment = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(source.displayTitle).font(Theme.serif(16, .semibold)).lineLimit(1)
                Spacer()
                Button { addAnnotation() } label: { Label("Annotate Selection", systemImage: "highlighter") }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                    .help("Saves the selected passage as an annotation of this source, with its page (⇧⌘A)")
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            HSplitView {
                PDFKitView(url: model.store.fileURL(for: attachment), box: pdf)
                    .frame(minWidth: 520)
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader("Comment for the next annotation")
                    TextField("Optional: why this passage matters", text: $comment, axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(2...6)
                    Divider()
                    ScrollView { AnnotationsSection(source: source) }
                }
                .padding(14)
                .frame(minWidth: 300, idealWidth: 340)
            }
        }
    }

    private func addAnnotation() {
        guard let view = pdf.view, let selection = view.currentSelection, let text = selection.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            model.message = "Select a passage in the PDF first."
            return
        }
        let pageNumber = selection.pages.first.flatMap { page in view.document.map { $0.index(for: page) + 1 } }
        let label = selection.pages.first?.label
        let locator = label.map { "p. \($0)" } ?? pageNumber.map { "PDF p. \($0)" } ?? ""
        let quote = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        let annotation = Record(kind: .annotation, title: String(quote.prefix(80)) + (quote.count > 80 ? "…" : ""),
                                body: comment, fields: ["quote": quote, "locator": locator])
        model.perform {
            let saved = try model.store.save(annotation)
            try model.store.link(saved.id, to: source.id, as: .annotates)
        }
        comment = ""
    }
}

@MainActor
final class PDFViewBox {
    weak var view: PDFView?
}

struct PDFKitView: NSViewRepresentable {
    let url: URL
    let box: PDFViewBox

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = PDFDocument(url: url)
        box.view = view
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document?.documentURL != url { view.document = PDFDocument(url: url) }
        box.view = view
    }
}
