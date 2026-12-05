import SwiftUI

/// Yapılan bir ödemeyi kaydet: kredi kartı borcu (ekstreye bağlanır, kalan borç düşer)
/// ya da kira, kredi, fatura gibi başka bir şey.
struct AddPaymentView: View {
    @Environment(\.dismiss) private var dismiss
    let cycles: [BillingCycle]
    let recentMethods: [String]
    let recentPayees: [String]

    @State private var statementID: String?       // nil = kart borcu değil, başka bir şey
    @State private var payee = ""
    @State private var amountText = ""
    @State private var date = Date()
    @State private var method = ""
    @State private var note = ""
    @State private var countAsExpense = true
    @State private var category: String?
    @State private var isSaving = false
    @State private var error: String?

    init(cycles: [BillingCycle], recentMethods: [String], recentPayees: [String], preselected: BillingCycle? = nil) {
        // Seçim listesinde her kartın son 3 ekstresi yeter.
        var perCard: [String: Int] = [:]
        let list = cycles.filter { c in
            perCard[c.card, default: 0] += 1
            return perCard[c.card]! <= 3
        }
        self.cycles = list
        self.recentMethods = recentMethods
        self.recentPayees = recentPayees
        let first = preselected ?? list.first { !$0.isPaid && $0.statementTotal != nil }
        _statementID = State(initialValue: first?.statementId)
        if let p = preselected, let debt = p.remaining ?? p.statementTotal, debt > 0 {
            _amountText = State(initialValue: Self.text(debt))
        }
    }

    private var selected: BillingCycle? {
        cycles.first { $0.statementId == statementID }
    }

    private var amount: Double? {
        ExpenseParser.number(from: amountText.trimmingCharacters(in: .whitespaces))
    }

    private var canSave: Bool {
        (amount ?? 0) > 0 && !isSaving && (statementID != nil || !payee.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Ödenen", selection: $statementID) {
                        ForEach(cycles) { c in
                            VStack(alignment: .leading) {
                                Text(c.title)
                                Text(debtLine(c)).font(.caption).foregroundStyle(.secondary)
                            }
                            .tag(String?.some(c.statementId))
                        }
                        Text("Başka bir şey (kira, kredi, fatura…)").tag(String?.none)
                    }
                    .pickerStyle(.navigationLink)

                    if statementID == nil {
                        TextField("Neye ödedin? (ör. Ev kirası)", text: $payee)
                        if !recentPayees.isEmpty {
                            SuggestionChips(items: recentPayees) { payee = $0 }
                        }
                    } else if let c = selected {
                        Text(debtLine(c)).font(.subheadline).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Neye ödedin")
                } footer: {
                    if statementID != nil {
                        Text("Kart borcu ödemesi harcamalara eklenmez; harcamalar zaten ekstrede var. Ekstrenin kalan borcu düşer, tamamı ödenince son ödeme hatırlatması kapanır.")
                    }
                }

                Section("Tutar") {
                    HStack {
                        TextField("Tutar", text: $amountText).keyboardType(.decimalPad)
                        Text("TL").foregroundStyle(.secondary)
                    }
                    if let c = selected {
                        HStack {
                            if let debt = c.remaining ?? c.statementTotal, debt > 0 {
                                Button("Kalanın tamamı") { amountText = Self.text(debt) }
                            }
                            if let m = c.minPayment, m > 0 {
                                Button("Asgari") { amountText = Self.text(m) }
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    DatePicker("Tarih", selection: $date, in: ...Date(), displayedComponents: .date)
                }

                Section {
                    TextField("ör. Halkbank vadesiz hesap", text: $method)
                    if !recentMethods.isEmpty {
                        SuggestionChips(items: recentMethods) { method = $0 }
                    }
                    TextField("Not (isteğe bağlı)", text: $note, axis: .vertical)
                } header: {
                    Text("Nereden ödedin")
                }

                if statementID == nil {
                    Section {
                        Toggle("Harcamalara da ekle", isOn: $countAsExpense)
                        if countAsExpense {
                            Picker("Kategori", selection: $category) {
                                Text("Otomatik").tag(String?.none)
                                ForEach(FinanceCategories.all, id: \.self) { c in
                                    Label(c, systemImage: FinanceCategories.symbol(c)).tag(String?.some(c))
                                }
                            }
                        }
                    } footer: {
                        Text("Kira, aidat, fatura gibi kartla ödenmeyen şeyler harcamadır; açık bırak. Başka bir borcu kapatıyorsan (ör. elden borç) kapat.")
                    }
                }

                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
            }
            .navigationTitle("Ödeme ekle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Vazgeç") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Kaydet") { Task { await save() } }.disabled(!canSave)
                }
            }
        }
    }

    private func debtLine(_ c: BillingCycle) -> String {
        guard let total = c.statementTotal else { return "Dönem borcu bilinmiyor" }
        if c.isPaid { return "Ödendi (\(Money.format(total, decimals: 2)))" }
        var parts = ["Borç \(Money.format(total, decimals: 2))"]
        if let paid = c.paid, paid > 0 {
            parts.append("ödenen \(Money.format(paid, decimals: 2))")
            parts.append("kalan \(Money.format(c.remaining ?? 0, decimals: 2))")
        }
        if let due = c.dueDate { parts.append("son gün \(FinanceDates.shortDay(due))") }
        return parts.joined(separator: " · ")
    }

    private static func text(_ value: Double) -> String {
        value.truncatingRemainder(dividingBy: 1) == 0
            ? String(Int(value))
            : String(format: "%.2f", value).replacingOccurrences(of: ".", with: ",")
    }

    private func save() async {
        guard let amount else { return }
        isSaving = true
        defer { isSaving = false }
        func clean(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        do {
            _ = try await ExpenseSync.api().addPayment(
                id: UUID(), amount: amount, date: FinanceDates.dayString(date),
                payee: statementID == nil ? clean(payee) : nil, statementID: statementID,
                method: clean(method), note: clean(note),
                countAsExpense: statementID == nil && countAsExpense,
                category: statementID == nil && countAsExpense ? category : nil)
            dismiss()
        } catch {
            self.error = errorText(error)
        }
    }
}

/// Daha önce yazılanlardan seçmek için küçük düğmeler.
struct SuggestionChips: View {
    let items: [String]
    let pick: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(items, id: \.self) { item in
                    Button(item) { pick(item) }
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}
