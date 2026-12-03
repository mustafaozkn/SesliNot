import SwiftUI
import SwiftData

struct NoteListView: View {
    @Query(filter: #Predicate<Note> { $0.pendingDelete == false },
           sort: \Note.createdAt, order: .reverse)
    private var notes: [Note]
    @State private var searchText = ""
    private var sync = SyncStatus.shared

    private var filtered: [Note] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return notes }
        return notes.filter { $0.matches(query) }
    }

    var body: some View {
        Group {
            if notes.isEmpty {
                ContentUnavailableView(
                    "Henüz not yok",
                    systemImage: "mic",
                    description: Text("Aşağıdaki butona basıp konuşmaya başla ya da Siri'ye “Sesli Not'a not ekle” de.")
                )
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                List {
                    if let error = sync.lastError, AppSettings.service == .homeServer {
                        Label(error, systemImage: "exclamationmark.icloud")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    ForEach(filtered) { note in
                        NavigationLink(value: note) {
                            NoteRow(note: note)
                        }
                    }
                    .onDelete { offsets in
                        let items = offsets.map { filtered[$0] }
                        Task {
                            for note in items { await NoteSync.delete(note) }
                        }
                    }
                }
                .listStyle(.plain)
                .refreshable {
                    await NoteSync.sync()
                }
            }
        }
        .searchable(text: $searchText, prompt: "Notlarda ara")
    }
}

struct NoteRow: View {
    let note: Note

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(note.title)
                .font(.headline)
                .lineLimit(2)
            Text(note.editedText ?? note.rawText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            HStack(spacing: 8) {
                Text(note.createdAt, format: .dateTime.day().month().hour().minute())
                if note.source == .siri {
                    Image(systemName: "waveform")
                        .accessibilityLabel("Siri ile eklendi")
                }
                StatusBadge(note: note)
                DeadlineBadge(note: note)
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

struct StatusBadge: View {
    let note: Note

    var body: some View {
        if !note.uploaded && note.status != .local {
            badge("Gönderilecek", systemImage: "arrow.up.circle", color: .gray)
        } else {
            switch note.status {
            case .edited, .local:
                EmptyView()
            case .queued:
                badge("Sırada", systemImage: "clock", color: .blue)
            case .processing:
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text("Düzenleniyor")
                }
            case .failed:
                badge("Düzenlenemedi", systemImage: "exclamationmark.triangle", color: .orange)
            }
        }
    }

    private func badge(_ text: String, systemImage: String, color: Color) -> some View {
        Label(text, systemImage: systemImage)
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}
