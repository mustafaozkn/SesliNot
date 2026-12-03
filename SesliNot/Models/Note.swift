import Foundation
import SwiftData

enum NoteStatus: String, Codable {
    case queued       // Bilgisayarda sırada
    case processing   // Bilgisayar şu an düzenliyor
    case edited       // Düzenlendi
    case failed       // Bilgisayar düzenleyemedi (hata mesajı lastError'da)
    case local        // "Düzenleme yok" modunda alındı, sunucuya gönderilmedi
}

enum NoteSource: String, Codable {
    case app
    case siri
}

@Model
final class Note {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    var rawText: String = ""

    var title: String = ""
    var editedText: String?
    var summary: [String] = []
    var techNotes: [String] = []
    var tags: [String] = []

    var statusRaw: String = NoteStatus.queued.rawValue
    var sourceRaw: String = NoteSource.app.rawValue
    var lastError: String?
    var editedAt: Date?

    /// Bilgisayara gönderildi mi? false ise ilk fırsatta gönderilir.
    var uploaded: Bool = false
    /// Silindi ama bilgisayara henüz bildirilemedi (listede görünmez).
    var pendingDelete: Bool = false
    var serverSeq: Int = 0

    /// Bu işin son tarihi (yalnızca telefonda tutulur).
    var deadline: Date?
    /// Son tarihten kaç dakika önce bildirim gelsin (0 = tam son tarihte). Bkz. DeadlineAlert.
    var deadlineAlertMinutes: [Int] = []
    /// İş bitti olarak işaretlendi mi? (Son tarih bildirimleri durur.)
    var isDone: Bool = false

    init(rawText: String, source: NoteSource, status: NoteStatus) {
        self.rawText = rawText
        self.sourceRaw = source.rawValue
        self.statusRaw = status.rawValue
        self.title = Note.fallbackTitle(for: rawText)
    }

    /// Sunucudan gelen ama telefonda olmayan not (ör. uygulama yeniden kurulduysa).
    convenience init(from server: ServerNote) {
        self.init(rawText: server.rawText, source: NoteSource(rawValue: server.source) ?? .app, status: .queued)
        self.id = server.id
        self.createdAt = server.createdAt
        apply(server)
    }

    var status: NoteStatus {
        get { NoteStatus(rawValue: statusRaw) ?? .queued }
        set { statusRaw = newValue.rawValue }
    }

    var source: NoteSource {
        NoteSource(rawValue: sourceRaw) ?? .app
    }

    /// Bilgisayarın düzenlemesi beklenen bir iş var mı?
    var isWaitingForServer: Bool {
        (!uploaded && status != .local) || status == .queued || status == .processing
    }

    /// Düzenlenmiş metin yoksa ham metnin ilk birkaç kelimesi başlık olur.
    static func fallbackTitle(for text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return "Boş not" }
        let head = words.prefix(6).joined(separator: " ")
        return words.count > 6 ? head + "…" : head
    }

    /// Sunucudaki güncel hali telefona yansıtır.
    func apply(_ server: ServerNote) {
        rawText = server.rawText
        status = NoteStatus(rawValue: server.status) ?? .queued
        let serverTitle = server.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        title = serverTitle.isEmpty ? Note.fallbackTitle(for: rawText) : serverTitle
        editedText = server.editedText
        summary = server.summary
        techNotes = server.technicalNotes
        tags = server.tags
        editedAt = server.editedAt
        lastError = server.error
        serverSeq = server.seq
        uploaded = true
    }

    func matches(_ query: String) -> Bool {
        title.localizedStandardContains(query)
            || rawText.localizedStandardContains(query)
            || (editedText?.localizedStandardContains(query) ?? false)
            || tags.contains { $0.localizedStandardContains(query) }
    }

    /// Kopyalama ve paylaşma için düz metin.
    func exportText(edited: Bool) -> String {
        guard edited, let editedText else {
            return "\(title)\n\n\(rawText)"
        }
        var parts = [title, editedText]
        if !summary.isEmpty {
            parts.append("Özet:\n" + summary.map { "• \($0)" }.joined(separator: "\n"))
        }
        if !techNotes.isEmpty {
            parts.append("Teknik notlar:\n" + techNotes.map { "• \($0)" }.joined(separator: "\n"))
        }
        if !tags.isEmpty {
            parts.append(tags.map { "#\($0)" }.joined(separator: " "))
        }
        return parts.joined(separator: "\n\n")
    }
}
