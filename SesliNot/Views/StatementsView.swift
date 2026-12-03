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

    private var groups: [(month: String, items: [FinanceStatement])] {
        Dictionary(grouping: statements, by: \.groupMonth)
            .map { ($0.key, $0.value) }
            .sorted { $0.month > $1.month }
    }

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
                    Text("En kolayı: banka uygulamasında ekstreyi ya da dönem içi işlemleri PDF/Excel olarak paylaş ve listeden **Sesli Not**'u seç. Ya da dosyayı “Dosyalar”a kaydedip buradan seç. Banka, kart ve belgenin ekstre mi dönem içi mi olduğu otomatik bulunur (yanlışsa satırı sağa kaydır). Ekstre gelince o dönemin dönem içi kayıtlarının yerini alır; aynı işlem iki kez sayılmaz.")
                }

                if !statements.isEmpty {
                    ForEach(groups, id: \.month) { group in
                        Section(FinanceDates.monthTitle(group.month)) {
                            ForEach(group.items) { st in
                                StatementRow(statement: st)
                                    .swipeActions {
                                        Button("Sil", role: .destructive) { Task { await delete(st) } }
                                        if st.status == "failed" || st.status == "done" {
                                            Button("Yeniden oku") { Task { await reprocess(st) } }
                                                .tint(.blue)
                                        }
                                    }
                                    .swipeActions(edge: .leading) {
                                        if st.isCard && st.status == "done" {
                                            if st.docType == "statement" {
                                                Button("Dönem içi say") { Task { await setType(st, "interim") } }
                                                    .tint(.purple)
                                            } else {
                                                Button("Ekstre say") { Task { await setType(st, "statement") } }
                                                    .tint(.green)
                                            }
                                        }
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

    private func setType(_ st: FinanceStatement, _ docType: String) async {
        do {
            try await ExpenseSync.api().setStatementType(id: st.id, docType: docType)
            await load()
        } catch {
            self.error = errorText(error)
        }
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
                Text(st.cardTitle).font(.headline).lineLimit(1)
                if st.status == "done" {
                    Text(st.typeTitle)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(badgeColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(badgeColor)
                }
                Spacer()
                if st.status == "queued" || st.status == "processing" { ProgressView() }
            }
            if st.bank != nil {
                Text(st.filename).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(detail).font(.subheadline).foregroundStyle(st.status == "failed" ? Color.red : Color.secondary)
            if st.docType == "statement", let due = st.dueDate {
                Text("Son ödeme \(FinanceDates.shortDay(due))" + (st.statementTotal.map { " · dönem borcu \(Money.format($0, decimals: 2))" } ?? ""))
                    .font(.caption).foregroundStyle(.orange)
            }
            if let n = st.supersededCount, n > 0 {
                Label(n >= st.transactionCount ? "Tamamı ekstreye devredildi" : "\(n) işlem ekstreye devredildi",
                      systemImage: "arrow.triangle.merge")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var badgeColor: Color {
        switch statement.docType {
        case "statement": .green
        case "interim": .purple
        default: .gray
        }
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
            if let a = st.periodStart, let b = st.cutoffDate ?? st.periodEnd {
                parts.append("\(FinanceDates.shortDay(a)) – \(FinanceDates.shortDay(b))")
            }
            parts.append("\(st.transactionCount) işlem")
            if st.newCount != st.transactionCount { parts.append("\(st.newCount) yeni") }
            return parts.joined(separator: " · ")
        }
    }
}
