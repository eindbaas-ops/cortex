import CortexDomain
import CortexStore
import SwiftUI

/// Supporting and contradicting evidence for a hypothesis, claim or question, with strength,
/// location in the source and the limitations noted for each item.
struct EvidencePanel: View {
    @Environment(AppModel.self) private var model
    let claim: Record

    var body: some View {
        let items = model.evidence(claim.id)
        let balance = EvidenceBalance(items)
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader("Evidence", trailing: AnyView(
                Button { model.evidenceTargetID = claim.id } label: { Label("Add Evidence…", systemImage: "plus") }
                    .buttonStyle(.borderless).font(.callout)
            ))
            if items.isEmpty {
                Text("No evidence attached. Link a source, annotation, finding or case that supports or contradicts this \(claim.kind.title.lowercased()).")
                    .font(.callout).foregroundStyle(.tertiary)
            } else {
                Text(summary(balance)).font(.callout).foregroundStyle(.secondary)
                column("Supporting", items.filter(\.supports), Theme.supports, "plus.circle.fill")
                column("Contradicting", items.filter { !$0.supports }, Theme.contradicts, "minus.circle.fill")
            }
        }
    }

    private func summary(_ b: EvidenceBalance) -> String {
        var s = "\(b.supporting) supporting · \(b.contradicting) contradicting"
        if b.unverified > 0 { s += " · \(b.unverified) from unverified records" }
        return s
    }

    @ViewBuilder
    private func column(_ title: String, _ items: [EvidenceItem], _ color: Color, _ symbol: String) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(color)
                ForEach(items) { e in EvidenceRow(item: e, color: color, symbol: symbol) }
            }
        }
    }
}

struct EvidenceRow: View {
    @Environment(AppModel.self) private var model
    let item: EvidenceItem
    let color: Color
    let symbol: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Button(item.evidence.displayTitle) { model.open(item.evidence.id) }
                        .buttonStyle(.link).lineLimit(2)
                    VerificationBadge(record: item.evidence)
                }
                HStack(spacing: 8) {
                    Text(item.evidence.kind.title)
                    StrengthMark(strength: item.link.strength).foregroundStyle(color)
                    Text(item.link.strength?.title ?? "Unrated")
                    if !item.link.locator.isEmpty { Text(item.link.locator) }
                    if item.link.origin.hasPrefix("agent") { Label("AI-proposed", systemImage: "sparkles").foregroundStyle(.purple) }
                }
                .font(.caption).foregroundStyle(.secondary)
                if !item.link.note.isEmpty {
                    Text(item.link.note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Menu {
                Section("Strength") {
                    ForEach(EvidenceStrength.allCases) { s in
                        Button(s.title) { var l = item.link; l.strength = s; model.perform { try model.store.update(l) } }
                    }
                }
                Button(item.supports ? "Mark as Contradicting" : "Mark as Supporting") {
                    var l = item.link
                    l.relation = item.supports ? .contradicts : .supports
                    model.perform { try model.store.update(l) }
                }
                Divider()
                Button("Remove Evidence", role: .destructive) { model.perform { try model.store.unlink(item.link.id) } }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize()
        }
        .padding(10)
        .background(color.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Attach a piece of evidence to a claim: choose or create the evidence, say whether it supports
/// or contradicts, how strongly, where exactly, and what limits it.
struct AddEvidenceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let claimID: RecordID
    @State private var query = ""
    @State private var selected: RecordID?
    @State private var relation: Relation = .supports
    @State private var strength: EvidenceStrength = .moderate
    @State private var locator = ""
    @State private var note = ""
    @State private var newKind: RecordKind = .annotation

    private static let evidenceKinds: [RecordKind] = [.source, .annotation, .finding, .caseStudy, .counterargument, .quotation, .claim, .research]

    var body: some View {
        let claim = model.record(claimID)
        let candidates: [Record] = {
            _ = model.revision
            let found = query.isEmpty
                ? (try? model.store.records(.init(kinds: Self.evidenceKinds, limit: 80))) ?? []
                : (try? model.store.search(query, limit: 80)) ?? []
            return found.filter { $0.id != claimID }
        }()
        VStack(alignment: .leading, spacing: 14) {
            Text("Evidence for “\(claim?.displayTitle ?? "")”").font(Theme.serif(18, .semibold)).lineLimit(2)
            Picker("", selection: $relation) {
                Text("Supports").tag(Relation.supports)
                Text("Contradicts").tag(Relation.contradicts)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 260)
            TextField("Search sources, annotations, findings, cases…", text: $query).textFieldStyle(.roundedBorder)
            List(candidates, selection: $selected) { r in RecordRow(record: r).tag(r.id) }
                .frame(minHeight: 200)
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                HStack {
                    Text("Or record “\(query)” as a new").foregroundStyle(.secondary)
                    Picker("", selection: $newKind) {
                        ForEach(Self.evidenceKinds, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().frame(width: 170)
                    Button("Create") {
                        if let r = model.perform({ try model.store.save(Record(kind: newKind, title: query)) }) { selected = r.id }
                    }
                }
                .font(.callout)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Strength").foregroundStyle(.secondary)
                    Picker("", selection: $strength) { ForEach(EvidenceStrength.allCases) { Text($0.title).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden()
                }
                GridRow {
                    Text("Where").foregroundStyle(.secondary)
                    TextField("Page, section or timestamp, e.g. p. 112", text: $locator).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Limitations").foregroundStyle(.secondary)
                    TextField("Why it bears on the claim, and what limits it (sample, context, method)", text: $note, axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(2...5)
                }
            }
            HStack {
                Text("Only link evidence you have checked. CORTEX does not suggest citations.").font(.caption).foregroundStyle(.tertiary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add Evidence") {
                    guard let from = selected else { return }
                    model.perform { try model.store.link(from, to: claimID, as: relation, strength: strength, locator: locator, note: note) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).disabled(selected == nil)
            }
        }
        .padding(22)
        .frame(width: 620, height: 640)
    }
}

/// A dossier's contents grouped by role, with the evidence balance of each hypothesis.
struct DossierOverview: View {
    @Environment(AppModel.self) private var model
    let dossierID: RecordID

    var body: some View {
        let s: DossierSummary? = { _ = model.revision; return model.perform { try model.store.dossierSummary(dossierID) } }()
        if let s {
            VStack(alignment: .leading, spacing: 18) {
                if let q = s.dossier.fields["question"], !q.isEmpty {
                    Text(q).font(Theme.serif(17)).italic().foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                group("Research questions", s.records(.question), add: .question)
                hypotheses(s)
                group("Frameworks and theories", s.records(.framework) + s.records(.theory) + s.records(.concept), add: .framework)
                group("Methodology and cases", s.records(.methodology) + s.records(.caseStudy), add: .methodology)
                group("Findings and counterarguments", s.records(.finding) + s.records(.counterargument), add: .finding)
                group("Sources", s.records(.source), add: .source, compact: true)
                group("Manuscripts", s.records(.manuscript), add: nil)
                let atlas = Area.atlas.kinds.filter { ![.theory, .concept, .claim].contains($0) }.flatMap { s.records($0) }
                group("Atlas", atlas, add: nil, compact: true)
                if !s.unverified.isEmpty {
                    Label("\(s.unverified.count) records in this dossier are unverified.", systemImage: "exclamationmark.shield")
                        .font(.callout).foregroundStyle(.orange)
                }
            }
            .padding(18)
            .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func hypotheses(_ s: DossierSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader("Hypotheses and claims", trailing: AnyView(addButton(.researchHypothesis)))
            if s.hypotheses.isEmpty { Text("None yet.").font(.callout).foregroundStyle(.tertiary) }
            ForEach(s.hypotheses, id: \.hypothesis.id) { h in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Button(h.hypothesis.displayTitle) { model.open(h.hypothesis.id) }.buttonStyle(.link)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Text(h.hypothesis.status).font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 3) {
                        Text("+\(h.balance.supporting)").foregroundStyle(Theme.supports)
                        Text("−\(h.balance.contradicting)").foregroundStyle(Theme.contradicts)
                    }
                    .font(.caption.monospacedDigit())
                    .help("\(h.balance.supporting) supporting, \(h.balance.contradicting) contradicting")
                }
            }
        }
    }

    @ViewBuilder
    private func group(_ title: String, _ records: [Record], add kind: RecordKind?, compact: Bool = false) -> some View {
        if !records.isEmpty || kind != nil {
            VStack(alignment: .leading, spacing: 5) {
                SectionHeader(title, trailing: kind.map { AnyView(addButton($0)) })
                if records.isEmpty { Text("None yet.").font(.callout).foregroundStyle(.tertiary) }
                if compact {
                    FlowLayout(spacing: 6) {
                        ForEach(records) { r in
                            Button { model.open(r.id) } label: {
                                Label(r.displayTitle, systemImage: r.sourceType?.symbol ?? r.kind.symbol).lineLimit(1)
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                } else {
                    ForEach(records) { r in
                        HStack {
                            Button { model.open(r.id) } label: {
                                Label(r.displayTitle, systemImage: r.kind.symbol).multilineTextAlignment(.leading)
                            }
                            .buttonStyle(.link)
                            Spacer()
                            Text(r.status).font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
    }

    private func addButton(_ kind: RecordKind) -> some View {
        Button {
            model.perform {
                let r = try model.store.save(Record(kind: kind, title: ""))
                let relation: Relation = [.framework, .theory].contains(kind) ? .appliesTo : .partOf
                try model.store.link(r.id, to: dossierID, as: relation)
                model.open(r.id)
            }
        } label: { Image(systemName: "plus") }
        .buttonStyle(.borderless)
        .help("New \(kind.title.lowercased()) in this dossier")
    }
}

/// Annotations of a source: passages, paraphrases and comments with page references.
struct AnnotationsSection: View {
    @Environment(AppModel.self) private var model
    let source: Record
    @State private var text = ""
    @State private var locator = ""
    @State private var isQuote = true

    var body: some View {
        let annotations = model.connections(source.id).filter { !$0.outgoing && $0.link.relation == .annotates }.map(\.other)
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Annotations")
            ForEach(annotations) { a in
                VStack(alignment: .leading, spacing: 3) {
                    if let q = a.fields["quote"], !q.isEmpty {
                        Text("“\(q)”").font(Theme.serif(14)).italic().fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Button(a.displayTitle) { model.open(a.id) }.buttonStyle(.link)
                        if let l = a.fields["locator"], !l.isEmpty { Text(l).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(Theme.accent.opacity(0.4)).frame(width: 2) }
            }
            HStack(alignment: .top) {
                Picker("", selection: $isQuote) {
                    Text("Quote").tag(true)
                    Text("Note").tag(false)
                }
                .labelsHidden().frame(width: 84)
                TextField(isQuote ? "Exact passage from the source" : "Your paraphrase or comment", text: $text, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...5)
                TextField("p.", text: $locator).textFieldStyle(.roundedBorder).frame(width: 64)
                Button("Add") { add() }.disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func add() {
        let title = String(text.prefix(80)) + (text.count > 80 ? "…" : "")
        var fields = ["locator": locator.isEmpty ? "" : (locator.first?.isNumber == true ? "p. \(locator)" : locator)]
        if isQuote { fields["quote"] = text }
        let annotation = Record(kind: .annotation, title: title, body: isQuote ? "" : text, fields: fields,
                                epistemic: .some(isQuote ? .sourceMaterial : .interpretation))
        model.perform {
            let saved = try model.store.save(annotation)
            try model.store.link(saved.id, to: source.id, as: .annotates)
        }
        text = ""
        locator = ""
    }
}
