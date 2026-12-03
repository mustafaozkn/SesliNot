import Foundation
import SwiftData
import Observation

/// Eşitleme durumunu ekranda göstermek için.
@MainActor
@Observable
final class SyncStatus {
    static let shared = SyncStatus()
    var isSyncing = false
    var lastError: String?
    var lastSuccess: Date?
}

/// Telefon ↔ bilgisayar eşitlemesi.
/// - Yeni not önce telefona yazılır, hemen bilgisayara gönderilir (gönderilemezse sonra).
/// - Düzenlemeyi bilgisayar kendi sırasıyla yapar; telefon sonuçları çeker.
@MainActor
enum NoteSync {
    private static var context: ModelContext { SharedModelContainer.shared.mainContext }
    private static var uploading: Set<UUID> = []

    private static let seqKey = "lastSyncSeq"
    private static let seqServerKey = "lastSyncServer"

    // MARK: - Yapılandırma

    static func api(timeout: TimeInterval = 30) throws -> ServerAPI {
        guard AppSettings.service == .homeServer else {
            throw ServerError.notConfigured("Düzenleme kapalı (Ayarlar).")
        }
        guard let url = AppSettings.homeServerURL else {
            throw ServerError.notConfigured("Sunucu adresi girilmemiş (Ayarlar).")
        }
        guard let key = KeychainStore.homeServerAPIKey else {
            throw ServerError.notConfigured("API anahtarı girilmemiş (Ayarlar).")
        }
        return ServerAPI(baseURL: url, apiKey: key, timeout: timeout)
    }

    // MARK: - Not oluşturma

    /// Notu telefona kaydeder ve bilgisayara göndermeyi dener. Gönderilemese de not kaybolmaz.
    static func createNote(rawText: String, source: NoteSource, uploadTimeout: TimeInterval = 15) async {
        let localOnly = AppSettings.service == .off
        let note = Note(rawText: rawText, source: source, status: localOnly ? .local : .queued)
        context.insert(note)
        save()
        if !localOnly {
            await upload(note, timeout: uploadTimeout)
        }
    }

    /// Notu bilgisayara gönderir. Başarısızsa hatayı döndürür (not telefonda bekler).
    @discardableResult
    private static func upload(_ note: Note, timeout: TimeInterval = 15) async -> ServerError? {
        let id = note.id
        guard !uploading.contains(id), !note.uploaded else { return nil }
        uploading.insert(id)
        defer { uploading.remove(id) }

        do {
            let api = try api(timeout: timeout)
            let server = try await api.createNote(id: id, rawText: note.rawText,
                                                  createdAt: note.createdAt, source: note.source)
            guard note.modelContext != nil, !note.isDeleted else { return nil }
            note.apply(server)
            save()
            return nil
        } catch {
            let serverError = error as? ServerError ?? .badResponse
            guard note.modelContext != nil, !note.isDeleted else { return serverError }
            note.lastError = "Gönderilemedi: \(serverError.localizedDescription)"
            save()
            return serverError
        }
    }

    // MARK: - Eşitleme

    /// Bekleyen silmeleri ve gönderimleri yapar, sonra bilgisayardaki değişiklikleri çeker.
    static func sync() async {
        let status = SyncStatus.shared
        guard !status.isSyncing, AppSettings.service == .homeServer else { return }
        let api: ServerAPI
        do {
            api = try self.api()
        } catch {
            status.lastError = error.localizedDescription
            return
        }

        status.isSyncing = true
        defer { status.isSyncing = false }

        do {
            try await pushDeletes(api)
            try await pushUploads()
            try await pull(api)
            status.lastError = nil
            status.lastSuccess = Date()
        } catch {
            status.lastError = error.localizedDescription
        }
    }

    private static func pushDeletes(_ api: ServerAPI) async throws {
        let descriptor = FetchDescriptor<Note>(predicate: #Predicate { $0.pendingDelete == true })
        for note in (try? context.fetch(descriptor)) ?? [] {
            if uploading.contains(note.id) { continue }
            if note.uploaded {
                try await api.delete(id: note.id)
            }
            context.delete(note)
            save()
        }
    }

    private static func pushUploads() async throws {
        let local = NoteStatus.local.rawValue
        let descriptor = FetchDescriptor<Note>(
            predicate: #Predicate { $0.uploaded == false && $0.pendingDelete == false && $0.statusRaw != local },
            sortBy: [SortDescriptor(\.createdAt)]
        )
        for note in (try? context.fetch(descriptor)) ?? [] {
            // Sunucuya hiç ulaşılamıyorsa diğerlerini boşuna deneme.
            if let error = await upload(note), error.isConnectivityProblem {
                throw error
            }
        }
    }

    private static func pull(_ api: ServerAPI) async throws {
        // Sunucu adresi değiştiyse baştan eşitle.
        let defaults = UserDefaults.standard
        let serverID = AppSettings.homeServerURL ?? ""
        if defaults.string(forKey: seqServerKey) != serverID {
            defaults.set(0, forKey: seqKey)
            defaults.set(serverID, forKey: seqServerKey)
        }

        var since = defaults.integer(forKey: seqKey)
        while true {
            let page = try await api.changes(since: since)
            for server in page.notes {
                applyFromServer(server)
            }
            save()
            since = page.latest
            defaults.set(since, forKey: seqKey)
            if !page.hasMore { break }
        }
    }

    private static func applyFromServer(_ server: ServerNote) {
        let id = server.id
        let existing = try? context.fetch(FetchDescriptor<Note>(predicate: #Predicate { $0.id == id })).first

        if server.deleted {
            if let existing {
                ReminderScheduler.removeAll(forNote: existing.id, context: context)
                context.delete(existing)
            }
            return
        }
        if let existing {
            guard !existing.pendingDelete else { return }
            existing.apply(server)
        } else {
            // Telefonda yok (ör. uygulama yeniden kuruldu): bilgisayardan geri yükle.
            context.insert(Note(from: server))
        }
    }

    /// Bilgisayarın düzenlemesi beklenen not var mı? (Varsa daha sık kontrol edilir.)
    static func hasPendingWork() -> Bool {
        let descriptor = FetchDescriptor<Note>(predicate: #Predicate { $0.pendingDelete == false })
        return ((try? context.fetch(descriptor)) ?? []).contains { $0.isWaitingForServer }
    }

    // MARK: - Not işlemleri

    /// Notu bilgisayarda yeniden düzenlemeye gönderir.
    static func reprocess(_ note: Note) async {
        if note.status == .local {
            guard AppSettings.service == .homeServer else { return }
            note.status = .queued
            save()
        }
        if !note.uploaded {
            await upload(note)
            return
        }
        do {
            let server = try await api().reprocess(id: note.id)
            note.apply(server)
            save()
        } catch {
            note.lastError = error.localizedDescription
            save()
        }
    }

    /// Notu hemen listeden kaldırır; bilgisayara bildirilemezse sonraki eşitlemede bildirilir.
    static func delete(_ note: Note) async {
        ReminderScheduler.removeAll(forNote: note.id, context: context)
        note.pendingDelete = true
        save()
        // Şu an gönderiliyorsa gönderim bitince sync() sunucudan da siler.
        guard !uploading.contains(note.id) else { return }
        guard note.uploaded else {
            context.delete(note)
            save()
            return
        }
        do {
            try await api().delete(id: note.id)
            context.delete(note)
            save()
        } catch {
            // pendingDelete kalır; sync() tekrar dener.
        }
    }

    private static func save() {
        do {
            try context.save()
        } catch {
            print("Kaydetme hatası: \(error)")
        }
    }
}
