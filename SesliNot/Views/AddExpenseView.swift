import SwiftUI

/// Elle harcama ekleme. Üstteki kutuya "markete 450 lira" yazınca (ya da klavyedeki mikrofonla
/// söyleyince) tutar ve açıklama kendiliğinden doldurulur.
struct AddExpenseView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var quickText = ""
    @State private var amountText = ""
    @State private var detail = ""
    @State private var date = Date()
    @State private var category: String? = nil
    @State private var isSaving = false
    @State private var message: String?
    @FocusState private var quickFocused: Bool

    private var amount: Double? {
        ExpenseParser.number(from: amountText.trimmingCharacters(in: .whitespaces))
    }

    private var canSave: Bool {
        (amount ?? 0) > 0 && !detail.trimmingCharacters(in: .whitespaces).isEmpty && !isSaving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("ör. markete 450 lira verdim", text: $quickText, axis: .vertical)
                        .focused($quickFocused)
                        .onChange(of: quickText) { _, text in apply(text) }
                } header: {
                    Text("Hızlı giriş")
                } footer: {
                    Text("Yaz ya da klavyedeki mikrofona dokunup söyle. “dün benzine 1.250 TL” gibi.")
                }

                Section("Ayrıntı") {
                    HStack {
                        TextField("Tutar", text: $amountText)
                            .keyboardType(.decimalPad)
                        Text("TL").foregroundStyle(.secondary)
                    }
                    TextField("Nereye / ne için", text: $detail)
                    DatePicker("Tarih", selection: $date, in: ...Date(), displayedComponents: .date)
                    Picker("Kategori", selection: $category) {
                        Text("Otomatik").tag(String?.none)
                        ForEach(FinanceCategories.all, id: \.self) { c in
                            Label(c, systemImage: FinanceCategories.symbol(c)).tag(String?.some(c))
                        }
                    }
                }

                if let message {
                    Section { Text(message).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Harcama ekle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Vazgeç") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Kaydet") { Task { await save() } }.disabled(!canSave)
                }
            }
            .onAppear { quickFocused = true }
        }
    }

    private func apply(_ text: String) {
        let parsed = ExpenseParser.parse(text)
        if let a = parsed.amount {
            amountText = a.truncatingRemainder(dividingBy: 1) == 0
                ? String(Int(a)) : String(format: "%.2f", a).replacingOccurrences(of: ".", with: ",")
        }
        detail = parsed.description
        date = parsed.date
    }

    private func save() async {
        guard let amount else { return }
        isSaving = true
        defer { isSaving = false }
        let result = await ExpenseSync.add(amount: amount, text: detail.trimmingCharacters(in: .whitespaces),
                                           date: date, category: category)
        switch result {
        case .sent:
            await BudgetAlerts.checkCurrentMonth()
            dismiss()
        case .queued(let reason):
            message = "Telefona kaydedildi, bilgisayara sonra gönderilecek (\(reason))."
            try? await Task.sleep(for: .seconds(1.5))
            dismiss()
        }
    }
}
