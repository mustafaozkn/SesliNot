import SwiftUI

/// Kategori başına aylık bütçe. %80'e ve %100'e ulaşınca telefon bildirim gönderir.
struct BudgetsView: View {
    let spent: [FinanceCategoryStat]

    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]
    @State private var original: [String: Double] = [:]
    @State private var error: String?
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            Form {
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                Section {
                    ForEach(orderedCategories, id: \.self) { c in
                        HStack {
                            Label {
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(c)
                                    if let s = spent.first(where: { $0.category == c }) {
                                        Text("Bu ay \(Money.format(s.amount))")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            } icon: {
                                Image(systemName: FinanceCategories.symbol(c))
                            }
                            Spacer()
                            TextField("—", text: binding(c))
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 100)
                            Text("TL").foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text("Boş bırakılan kategoride bütçe yok. Bir kategori bütçesinin %80'ine ve tamamına ulaşınca ayda bir kez bildirim gelir.")
                }
            }
            .navigationTitle("Aylık bütçeler")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Vazgeç") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Kaydet") { Task { await save() } }.disabled(isSaving)
                }
            }
            .task { await load() }
        }
    }

    /// Bu ay harcama olan kategoriler önce.
    private var orderedCategories: [String] {
        let used = spent.map(\.category).filter { FinanceCategories.all.contains($0) }
        return used + FinanceCategories.all.filter { !used.contains($0) }
    }

    private func binding(_ category: String) -> Binding<String> {
        Binding(get: { values[category] ?? "" }, set: { values[category] = $0 })
    }

    private func load() async {
        do {
            let budgets = try await ExpenseSync.api().budgets()
            original = Dictionary(uniqueKeysWithValues: budgets.map { ($0.category, $0.limit) })
            values = original.mapValues { String(Int($0)) }
        } catch {
            self.error = errorText(error)
        }
        _ = await ReminderScheduler.requestPermission()
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        var changes: [String: Double?] = [:]
        for c in FinanceCategories.all {
            let text = (values[c] ?? "").trimmingCharacters(in: .whitespaces)
            let new = ExpenseParser.number(from: text).flatMap { $0 > 0 ? $0 : nil }
            if new != original[c] { changes[c] = .some(new) }
        }
        guard !changes.isEmpty else { dismiss(); return }
        do {
            try await ExpenseSync.api().setBudgets(changes)
            dismiss()
        } catch {
            self.error = errorText(error)
        }
    }
}
