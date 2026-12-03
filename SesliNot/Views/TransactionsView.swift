import SwiftUI

/// İşlem listesi. Bir işleme dokunup kategorisini değiştirince bilgisayar aynı yerdeki
/// diğer işlemleri de o kategoriye alır ve bundan sonra hep öyle sınıflar.
struct TransactionsView: View {
    let filter: TransactionFilter

    @State private var transactions: [FinanceTransaction] = []
    @State private var search = ""
    @State private var isLoading = false
    @State private var error: String?
    @State private var editing: FinanceTransaction?
    @State private var info: String?

    private var grouped: [(day: String, items: [FinanceTransaction])] {
        Dictionary(grouping: transactions, by: \.date)
            .map { ($0.key, $0.value) }
            .sorted { $0.day > $1.day }
    }

    var body: some View {
        List {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let info {
                Label(info, systemImage: "checkmark.circle").foregroundStyle(.green)
            }
            if transactions.isEmpty && !isLoading && error == nil {
                Text("İşlem bulunamadı.").foregroundStyle(.secondary)
            }
            ForEach(grouped, id: \.day) { group in
                Section(FinanceDates.dayTitle(group.day)) {
                    ForEach(group.items) { t in
                        Button { if t.canCategorize { editing = t } } label: {
                            TransactionRow(transaction: t)
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button("Sil", role: .destructive) { Task { await delete(t) } }
                        }
                    }
                }
            }
        }
        .overlay { if isLoading && transactions.isEmpty { ProgressView() } }
        .navigationTitle(filter.category ?? "İşlemler")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Yer ya da açıklama ara")
        .task(id: search) {
            try? await Task.sleep(for: .milliseconds(350))
            await load()
        }
        .refreshable { await load() }
        .sheet(item: $editing) { t in
            CategoryPicker(transaction: t) { category in
                Task { await setCategory(t, category) }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            transactions = try await ExpenseSync.api().financeTransactions(
                month: filter.month, category: filter.category, search: search)
            error = nil
        } catch {
            self.error = errorText(error)
        }
    }

    private func setCategory(_ t: FinanceTransaction, _ category: String) async {
        do {
            let result = try await ExpenseSync.api().updateCategory(transactionID: t.id, category: category)
            info = result.updatedOthers > 0
                ? "\(t.merchant) artık “\(category)”. Aynı yerdeki \(result.updatedOthers) işlem daha güncellendi."
                : "\(t.merchant) artık “\(category)”. Bundan sonra hep böyle sınıflanacak."
            await load()
        } catch {
            self.error = errorText(error)
        }
    }

    private func delete(_ t: FinanceTransaction) async {
        do {
            try await ExpenseSync.api().deleteTransaction(id: t.id)
            transactions.removeAll { $0.id == t.id }
        } catch {
            self.error = errorText(error)
        }
    }
}

struct TransactionRow: View {
    let transaction: FinanceTransaction

    var body: some View {
        let t = transaction
        let isOut = t.kind == "expense" || t.kind == "card_payment"
        HStack(spacing: 12) {
            Image(systemName: t.kind == "expense" ? FinanceCategories.symbol(t.category ?? "")
                  : t.kind == "refund" ? "arrow.uturn.backward" : t.kind == "income" ? "arrow.down.circle" : "creditcard")
                .frame(width: 28)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(t.merchant).lineLimit(1)
                HStack(spacing: 6) {
                    Text(t.kind == "expense" ? (t.category ?? FinanceCategories.uncategorized) : t.kindTitle)
                    if let inst = t.installment { Text("· \(inst) taksit") }
                    if t.source == "manual" { Text("· elle") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Text((isOut ? "" : "+") + Money.format(t.amount, decimals: 2))
                .monospacedDigit()
                .foregroundStyle(isOut ? Color.primary : Color.green)
        }
        .contentShape(Rectangle())
    }
}

struct CategoryPicker: View {
    let transaction: FinanceTransaction
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(transaction.description).font(.footnote).foregroundStyle(.secondary)
                } footer: {
                    Text("Seçtiğin kategori bu yerdeki tüm işlemlere uygulanır ve bundan sonra da kullanılır.")
                }
                ForEach(FinanceCategories.all, id: \.self) { c in
                    Button {
                        onPick(c)
                        dismiss()
                    } label: {
                        HStack {
                            Label(c, systemImage: FinanceCategories.symbol(c))
                            Spacer()
                            if c == transaction.category { Image(systemName: "checkmark") }
                        }
                    }
                }
            }
            .navigationTitle(transaction.merchant)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Vazgeç") { dismiss() } }
            }
        }
    }
}
