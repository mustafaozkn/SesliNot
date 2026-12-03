import SwiftUI
import UIKit

struct NoteDetailView: View {
    let note: Note
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .edited
    @State private var confirmDelete = false
    @State private var copied = false

    enum Mode: String, CaseIterable, Identifiable {
        case edited = "Düzenlenmiş"
        case raw = "Ham"
        var id: String { rawValue }
    }

    private var showsEdited: Bool {
        note.editedText != nil && mode == .edited
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if note.editedText != nil {
                    Picker("Görünüm", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }

                if note.status != .edited || !note.uploaded {
                    statusBanner
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(note.title)
                        .font(.title2.bold())
                    Text(note.createdAt.formatted(date: .long, time: .shortened))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if !note.tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(note.tags, id: \.self) { tag in
                                Text("#\(tag)")
                                    .font(.caption)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                            }
                        }
                    }
                }

                DeadlineSection(note: note)

                if showsEdited, let edited = note.editedText {
                    Text(edited)
                    bulletSection("Özet", items: note.summary, icon: "list.bullet")
                    bulletSection("Teknik notlar", items: note.techNotes, icon: "wrench.and.screwdriver")
                } else {
                    Text(note.rawText)
                }
            }
            .padding()
            .textSelection(.enabled)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = note.exportText(edited: showsEdited)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                }
                .accessibilityLabel("Kopyala")

                ShareLink(item: note.exportText(edited: showsEdited)) {
                    Image(systemName: "square.and.arrow.up")
                }

                Menu {
                    if canReprocess {
                        Button {
                            Task { await NoteSync.reprocess(note) }
                        } label: {
                            Label("Yeniden düzenle", systemImage: "wand.and.stars")
                        }
                    }

                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Label("Sil", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .confirmationDialog("Bu not silinsin mi?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Sil", role: .destructive) {
                dismiss()
                // Ekran kapanma animasyonu bitince sil (silinmiş nota erişip çökmesin).
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(500))
                    await NoteSync.delete(note)
                }
            }
            Button("Vazgeç", role: .cancel) {}
        }
    }

    /// Bilgisayara yeniden düzenletmek mümkün mü?
    private var canReprocess: Bool {
        AppSettings.service == .homeServer && note.status != .queued && note.status != .processing
    }

    @ViewBuilder
    private var statusBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            if !note.uploaded && note.status != .local {
                Image(systemName: "arrow.up.circle.fill").foregroundStyle(.gray)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Bilgisayara henüz gönderilmedi").bold()
                    Text("Bağlantı olunca otomatik gönderilecek.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let error = note.lastError {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } else {
                switch note.status {
                case .queued:
                    Image(systemName: "clock.fill").foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Sırada").bold()
                        Text("Bilgisayar sırası gelince düzenleyecek. Uygulamanın açık kalması gerekmez.")
                            .font(.footnote).foregroundStyle(.secondary)
                        if let error = note.lastError {
                            Text("Son deneme: \(error)").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                case .processing:
                    ProgressView()
                    Text("Bilgisayar düzenliyor…")
                case .failed:
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Düzenlenemedi").bold()
                        if let error = note.lastError {
                            Text(error).font(.footnote).foregroundStyle(.secondary)
                        }
                        reprocessButton
                    }
                case .local:
                    Image(systemName: "iphone").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Yalnızca telefonda").bold()
                        Text("“Düzenleme yok” modunda alındı.")
                            .font(.footnote).foregroundStyle(.secondary)
                        if AppSettings.service == .homeServer {
                            reprocessButton
                        }
                    }
                case .edited:
                    EmptyView()
                }
            }
            Spacer(minLength: 0)
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private var reprocessButton: some View {
        Button(note.status == .local ? "Bilgisayara gönder" : "Yeniden düzenle") {
            Task { await NoteSync.reprocess(note) }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    @ViewBuilder
    private func bulletSection(_ title: String, items: [String], icon: String) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: icon)
                    .font(.headline)
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•")
                        Text(item)
                    }
                }
            }
            .padding(.top, 8)
        }
    }
}
