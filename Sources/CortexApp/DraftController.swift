import CortexDomain
import CortexStore
import Observation
import SwiftUI

/// Holds the copy of a record being edited and saves every change at once.
///
/// Each save carries the version the editor last saw. If the CLI, an agent or another window
/// saved in between, the store refuses and the editor offers a choice instead of silently
/// overwriting: keep the other change, or keep this one (the other is then kept in history).
@MainActor
@Observable
final class DraftController {
    private(set) var draft: Record
    private(set) var version: Int
    var conflict: Record?
    var lastError: String?
    @ObservationIgnored private let model: AppModel

    init(record: Record, model: AppModel) {
        draft = record
        version = record.version
        self.model = model
    }

    var id: RecordID { draft.id }

    func update(_ new: Record) {
        guard new != draft else { return }
        draft = new
        save()
    }

    func set<T>(_ keyPath: WritableKeyPath<Record, T>, _ value: T) {
        var r = draft
        r[keyPath: keyPath] = value
        update(r)
    }

    func binding<T>(_ keyPath: WritableKeyPath<Record, T>) -> Binding<T> {
        Binding(get: { self.draft[keyPath: keyPath] }, set: { self.set(keyPath, $0) })
    }

    func field(_ key: String) -> Binding<String> {
        Binding(get: { self.draft.fields[key] ?? "" }, set: { v in
            var r = self.draft
            r.fields[key] = v
            self.update(r)
        })
    }

    func save(reason: String? = nil) {
        guard conflict == nil else { return }
        var r = draft
        r.version = version
        do {
            let saved = try model.store.save(r, reason: reason)
            version = saved.version
            if saved.status != draft.status { draft.status = saved.status }
            lastError = nil
        } catch StoreError.conflict(let current) {
            conflict = current
        } catch {
            lastError = "\(error)"
            // A refused change (e.g. a locked manuscript status) is rolled back to the stored state.
            if let stored = try? model.store.record(draft.id) {
                draft = stored
                version = stored.version
            }
        }
    }

    /// Picks up a change made elsewhere when this editor has nothing unsaved.
    func reloadIfChangedElsewhere() {
        guard conflict == nil, let stored = try? model.store.record(draft.id), stored.version != version else { return }
        draft = stored
        version = stored.version
    }

    func keepMine() {
        guard let other = conflict else { return }
        conflict = nil
        version = other.version
        save(reason: "conflict")
    }

    func takeTheirs() {
        guard let other = conflict else { return }
        conflict = nil
        draft = other
        version = other.version
    }
}

/// Banner shown when the record was changed elsewhere while being edited.
struct ConflictBanner: View {
    let controller: DraftController

    var body: some View {
        if let other = controller.conflict {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.arrow.triangle.2.circlepath").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Changed elsewhere").font(.callout.weight(.semibold))
                    Text("Another program saved “\(other.displayTitle)” while you were editing. Your latest change is not saved yet.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Use Theirs") { controller.takeTheirs() }
                Button("Keep Mine") { controller.keepMine() }
                    .buttonStyle(.borderedProminent)
                    .help("Saves your version; theirs is kept in the history")
            }
            .padding(10)
            .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
