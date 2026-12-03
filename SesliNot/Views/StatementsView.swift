import SwiftUI
import UniformTypeIdentifiers

/// Ekstre yükleme ve yüklenen ekstrelerin durumu.
/// Dosya bilgisayara gider; okuma, banka adını bulma ve sınıflama orada yapılır.
struct StatementsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var statements: [FinanceStatement] = []
    @State private var showImporter = false
    @State private var uploading: String?
    @State private var error: String?
    @State private var loaded = false

    static let allowedTypes: [UTType] = {
        var types: [UTType] = [.pdf, .commaSeparatedText, .plainText, .html, .spreadsheet]
        for id in ["org.openxmlformats.spreadsheetml.sheet", "com.microsoft.excel.xls"] {
            if let t = UTType(id) { types.append(t) }
        }
        return types
    }()

    private var isProcessing: Bool {
        statements.contains { $0.status == "queued" || $0.status == "processing" }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        showImporter = true
                    } label: {
                        Label("Dosyalardan ekstre seç", systemImage: "doc.badge.plus")
                    }
                    .disabled(uploading != nil)
                    if let uploading {
                        HStack {
                            ProgressView()
                            Text("\(uploading) gönderiliyor…").font(.subheadline)
                        }
                    }
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                } footer: {
                    Text("En kolayı: banka uygulamasında ekstreyi ya da dönem içi işlemleri PDF/Excel olarak paylaş ve listeden **Sesli Not**'u seç. Ya da dosyayı “Dosyalar”a kaydedip buradan seç. Banka adı otomatik bulunur. Aynı işlemler iki kez sayılmaz.")
                }

                if !statements.isEmpty {
                    Section("Yüklenen ekstreler") {
                        ForEach(statements) { st in
                            StatementRow(statement: st)
                                .swipeActions {
                                    Button("Sil", role: .destructive) { Task { await delete(st) } }
                                    if st.status == "failed" || st.status == "done" {
                                        Button("Yeniden oku") { Task { await reprocess(st) } }
                                            .tint(.blue)
                                    }
                                }
                        }
                    }
                } else if loaded {
                    Text("Henüz ekstre yüklenmedi.").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Ekstreler")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Bitti") { dismiss() } }
            }
            .refreshable { await load() }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: Self.allowedTypes,
                          allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): Task { await upload(urls) }
                case .failure(let err): error = err.localizedDescription
                }
            }
            // Paylaş menüsünden gelen dosyaları hemen gönder.
            .task { await uploadIncoming() }
            .onChange(of: IncomingStatements.shared.files.count) { _, count in
                if count > 0 { Task { await uploadIncoming() } }
            }
            // Ekstre işlenirken birkaç saniyede bir durumu yenile.
            .task(id: isProcessing) {
                await load()
                while isProcessing && !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3))
                    await load()
                }
            }
        }
    }

    private func load() async {
        do {
            statements = try await ExpenseSync.api().statements()
            loaded = true
        } catch {
            self.error = errorText(error)
        }
    }

    private func uploadIncoming() async {
        let urls = IncomingStatements.shared.take()
        guard !urls.isEmpty else { return }
        await upload(urls)
        urls.forEach(IncomingStatements.cleanUp)
    }

    private func upload(_ urls: [URL]) async {
        error = nil
        for url in urls {
            let name = url.lastPathComponent
            uploading = name
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                guard data.count <= 20_000_000 else {
                    error = "\(name) çok büyük (en fazla 20 MB)."
                    continue
                }
                _ = try await ExpenseSync.api(timeout: 120).uploadStatement(filename: name, data: data)
            } catch {
                self.error = "\(name): \(errorText(error))"
            }
        }
        uploading = nil
        await load()
    }

    private func delete(_ st: FinanceStatement) async {
        do {
            try await ExpenseSync.api().deleteStatement(id: st.id)
            statements.removeAll { $0.id == st.id }
        } catch {
            self.error = errorText(error)
        }
    }

    private func reprocess(_ st: FinanceStatement) async {
        do {
            try await ExpenseSync.api().reprocessStatement(id: st.id)
            await load()
        } catch {
            self.error = errorText(error)
        }
    }
}

struct StatementRow: View {
    let statement: FinanceStatement

    var body: some View {
        let st = statement
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: icon).foregroundStyle(color)
                Text(st.bank ?? st.filename).font(.headline).lineLimit(1)
                Spacer()
                if st.status == "queued" || st.status == "processing" { ProgressView() }
            }
            if st.bank != nil {
                Text(st.filename).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(detail).font(.subheadline).foregroundStyle(st.status == "failed" ? Color.red : Color.secondary)
        }
        .padding(.vertical, 2)
    }

    private var icon: String {
        switch statement.status {
        case "done": "checkmark.circle.fill"
        case "failed": "xmark.octagon.fill"
        default: "hourglass"
        }
    }

    private var color: Color {
        switch statement.status {
        case "done": .green
        case "failed": .red
        default: .blue
        }
    }

    private var detail: String {
        let st = statement
        switch st.status {
        case "queued": return "Sırada bekliyor…"
        case "processing": return "Bilgisayar okuyor ve sınıflıyor…"
        case "failed": return st.error ?? "Okunamadı"
        default:
            var parts: [String] = []
            if let kind = st.kind { parts.append(kind == "card" ? "Kredi kartı" : "Hesap hareketi") }
            if let a = st.periodStart, let b = st.periodEnd {
                parts.append("\(FinanceDates.shortDay(a)) – \(FinanceDates.shortDay(b))")
            }
            parts.append("\(st.transactionCount) işlem")
            if st.newCount != st.transactionCount { parts.append("\(st.newCount) yeni") }
            return parts.joined(separator: " · ")
        }
    }
}
