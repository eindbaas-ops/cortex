import CortexDomain
import CryptoKit
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Files kept with records (PDFs of sources, figures of manuscripts). They are copied into
/// `Attachments/<id>/` next to the database; text in PDFs is extracted for search.
extension RecordStore {
    @discardableResult
    public func addAttachment(from url: URL, to recordID: RecordID) throws -> Attachment {
        try addAttachment(data: try Data(contentsOf: url), filename: url.lastPathComponent, to: recordID)
    }

    @discardableResult
    public func addAttachment(data: Data, filename: String, to recordID: RecordID) throws -> Attachment {
        guard let owner = try record(recordID) else { throw StoreError.notFound("No record \(recordID)") }
        let id = UUID().uuidString.lowercased()
        let safeName = filename.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let mime = UTType(filenameExtension: (safeName as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let a = Attachment(id: id, recordID: recordID, filename: safeName, mime: mime, bytes: data.count,
                           sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), createdAt: Date())
        let dir = attachmentsDirectory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(safeName)
        try data.write(to: file, options: .atomic)
        var text: String?
        if a.isPDF { text = PDFDocument(url: file)?.string.map { String($0.prefix(500_000)) } }
        else if mime.hasPrefix("text/") { text = String(data: data.prefix(500_000), encoding: .utf8) }
        try db.transaction {
            try db.execute("""
            INSERT INTO attachments (id, record_id, filename, mime, bytes, sha256, extracted_text, created_at)
            VALUES (?,?,?,?,?,?,?,?)
            """, [.text(a.id), .text(recordID), .text(a.filename), .text(a.mime), .int(Int64(a.bytes)),
                  .text(a.sha256), text.map { .text($0) } ?? .null, .double(a.createdAt.timeIntervalSince1970)])
            try reindex(owner)
        }
        onChange?()
        return a
    }

    public func attachments(of recordID: RecordID) throws -> [Attachment] {
        try db.query("SELECT * FROM attachments WHERE record_id = ? ORDER BY created_at", [.text(recordID)])
            .compactMap(Self.decodeAttachment)
    }

    public func attachment(_ id: String) throws -> Attachment? {
        try db.query("SELECT * FROM attachments WHERE id = ?", [.text(id)]).compactMap(Self.decodeAttachment).first
    }

    public func fileURL(for a: Attachment) -> URL {
        attachmentsDirectory.appendingPathComponent(a.id, isDirectory: true).appendingPathComponent(a.filename)
    }

    public func removeAttachment(_ id: String) throws {
        guard let a = try attachment(id) else { return }
        try db.execute("DELETE FROM attachments WHERE id = ?", [.text(id)])
        try? FileManager.default.removeItem(at: fileURL(for: a).deletingLastPathComponent())
        if let owner = try record(a.recordID) { try reindex(owner) }
        onChange?()
    }

    static func decodeAttachment(_ row: SQLRow) -> Attachment? {
        guard let id = row["id"]?.string, let rid = row["record_id"]?.string else { return nil }
        return Attachment(id: id, recordID: rid, filename: row["filename"]?.string ?? "", mime: row["mime"]?.string ?? "",
                          bytes: row["bytes"]?.int ?? 0, sha256: row["sha256"]?.string ?? "",
                          createdAt: Date(timeIntervalSince1970: row["created_at"]?.double ?? 0))
    }
}
