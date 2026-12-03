import SwiftUI
import SwiftData
import Charts

/// "Harcamalar" sekmesi: aylık özet, kategori grafiği, bütçeler, yorumlar, abonelikler ve taksitler.
struct FinanceView: View {
    @State private var store = FinanceStore()
    @State private var showAddExpense = false
    @State private var showStatements = false
    @State private var showBudgets = false
    @State private var path: [TransactionFilter] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let error = store.error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                PendingExpensesSection()

                if let s = store.summary {
                    headerSection(s)
                    if s.total == 0 && s.transactionCount == 0 {
                        emptySection
                    } else {
                        chartSection(s)
                        if !s.warnings.isEmpty { warningsSection(s) }
                        if !s.insights.isEmpty { insightsSection(s) }
                        categoriesSection(s)
                        if !s.topMerchants.isEmpty { merchantsSection(s) }
                    }
                    recurringSection
                    installmentsSection
                } else if store.isLoading {
                    Section { ProgressView("Yükleniyor…").frame(maxWidth: .infinity) }
                } else if store.error == nil {
                    emptySection
                }
            }
            .navigationTitle("Harcamalar")
            .navigationDestination(for: TransactionFilter.self) { filter in
                TransactionsView(filter: filter)
            }
            .refreshable { await store.load() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    monthMenu
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { showStatements = true } label: {
                            Label("Ekstre yükle / ekstrelerim", systemImage: "doc.text")
                        }
                        Button { showBudgets = true } label: {
                            Label("Bütçeler", systemImage: "gauge.with.dots.needle.50percent")
                        }
                        Button {
                            path.append(TransactionFilter(month: store.month, category: nil))
                        } label: {
                            Label("Tüm işlemler", systemImage: "list.bullet")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Diğer")
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 16) {
                    Button { showStatements = true } label: {
                        Label("Ekstre yükle", systemImage: "doc.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    Button { showAddExpense = true } label: {
                        Label("Harcama ekle", systemImage: "plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(.bar)
            }
        }
        .task { await store.load() }
        .onAppear { if !IncomingStatements.shared.files.isEmpty { showStatements = true } }
        .onChange(of: IncomingStatements.shared.files.count) { _, count in
            if count > 0 { showStatements = true }
        }
        .sheet(isPresented: $showAddExpense, onDismiss: { Task { await store.load() } }) {
            AddExpenseView()
        }
        .sheet(isPresented: $showStatements, onDismiss: { Task { await store.load() } }) {
            StatementsView()
        }
        .sheet(isPresented: $showBudgets, onDismiss: { Task { await store.load() } }) {
            BudgetsView(spent: store.summary?.categories ?? [])
        }
    }

    // MARK: - Bölümler

    private var monthMenu: some View {
        Menu {
            ForEach(store.monthOptions, id: \.self) { m in
                Button(FinanceDates.monthTitle(m)) { Task { await store.select(month: m) } }
            }
        } label: {
            HStack(spacing: 4) {
                Text(store.month.map(FinanceDates.monthTitle) ?? "Ay")
                Image(systemName: "chevron.down").font(.caption)
            }
        }
    }

    private func headerSection(_ s: FinanceSummary) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("Bu ay harcanan").font(.subheadline).foregroundStyle(.secondary)
                Text(Money.format(s.total))
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                if s.previousTotal > 0 {
                    changeLine(s)
                }
                HStack(spacing: 16) {
                    if s.income > 0 {
                        Label(Money.format(s.income), systemImage: "arrow.down.circle")
                            .foregroundStyle(.green)
                    }
                    Label("\(s.transactionCount) işlem", systemImage: "list.bullet")
                        .foregroundStyle(.secondary)
                }
                .font(.footnote)
                if s.pendingStatements > 0 {
                    Label("\(s.pendingStatements) ekstre işleniyor…", systemImage: "hourglass")
                        .font(.footnote).foregroundStyle(.blue)
                }
                if s.uncategorized > 0 {
                    Label("\(s.uncategorized) işlem henüz kategorilenmedi", systemImage: "questionmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func changeLine(_ s: FinanceSummary) -> some View {
        if s.previousComparable {
            let diff = s.total - s.previousTotal
            let pct = s.previousTotal > 0 ? Int((abs(diff) / s.previousTotal * 100).rounded()) : 0
            Label("Geçen aya göre %\(pct) \(diff >= 0 ? "fazla" : "az") (\(Money.format(s.previousTotal)))",
                  systemImage: diff >= 0 ? "arrow.up.right" : "arrow.down.right")
                .font(.footnote)
                .foregroundStyle(diff >= 0 ? Color.red : Color.green)
        } else {
            Text("Geçen ay: \(Money.format(s.previousTotal)) (o ayın verisi eksik, karşılaştırma yapılmadı)")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var emptySection: some View {
        Section {
            VStack(spacing: 10) {
                Image(systemName: "chart.pie").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("Henüz harcama yok").font(.headline)
                Text("Bankanın uygulamasından ekstreni (PDF, Excel ya da CSV) indirip “Ekstre yükle” ile gönder. Ya da harcamayı elle / Siri ile ekle.")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
    }

    private func chartSection(_ s: FinanceSummary) -> some View {
        let top = Array(s.categories.prefix(6))
        let restAmount = s.categories.dropFirst(6).reduce(0) { $0 + $1.amount }
        var slices = top.map { Slice(name: $0.category, amount: $0.amount) }
        if restAmount > 0 { slices.append(Slice(name: "Diğerleri", amount: restAmount)) }
        return Section("Kategoriler") {
            Chart(slices) { item in
                SectorMark(angle: .value("Tutar", item.amount), innerRadius: .ratio(0.62), angularInset: 1.5)
                    .foregroundStyle(by: .value("Kategori", item.name))
                    .cornerRadius(3)
            }
            .chartLegend(position: .bottom, spacing: 12)
            .chartBackground { _ in
                VStack(spacing: 0) {
                    Text(Money.format(s.total)).font(.headline)
                    Text("toplam").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(height: 260)
            .padding(.vertical, 8)
        }
    }

    private func warningsSection(_ s: FinanceSummary) -> some View {
        Section("Dikkat") {
            ForEach(s.warnings, id: \.self) { w in
                Label(w, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.subheadline)
            }
        }
    }

    private func insightsSection(_ s: FinanceSummary) -> some View {
        Section("Yorumlar") {
            ForEach(s.insights, id: \.self) { text in
                Label(text, systemImage: "lightbulb")
                    .font(.subheadline)
            }
        }
    }

    private func categoriesSection(_ s: FinanceSummary) -> some View {
        Section("Kategori ayrıntısı") {
            ForEach(s.categories) { c in
                NavigationLink(value: TransactionFilter(month: s.month, category: c.category)) {
                    CategoryRow(stat: c)
                }
            }
        }
    }

    private func merchantsSection(_ s: FinanceSummary) -> some View {
        Section("En çok harcanan yerler") {
            ForEach(s.topMerchants) { m in
                HStack {
                    VStack(alignment: .leading) {
                        Text(m.merchant).lineLimit(1)
                        Text("\(m.count) işlem").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(Money.format(m.amount)).monospacedDigit()
                }
            }
        }
    }

    @ViewBuilder
    private var recurringSection: some View {
        if let r = store.recurring, !r.items.isEmpty {
            Section {
                ForEach(r.items) { item in
                    HStack {
                        Image(systemName: FinanceCategories.symbol(item.category ?? ""))
                            .frame(width: 24).foregroundStyle(.tint)
                        VStack(alignment: .leading) {
                            Text(item.merchant).lineLimit(1)
                            Text("\(item.months) aydır · sonraki ~\(FinanceDates.shortDay(item.nextDate))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(Money.format(item.amount, decimals: 2)).monospacedDigit()
                    }
                }
            } header: {
                Text("Abonelikler ve düzenli ödemeler")
            } footer: {
                Text("Aylık toplam \(Money.format(r.monthlyTotal)). Her ay aynı yere yapılan ödemeler otomatik bulunur.")
            }
        }
    }

    @ViewBuilder
    private var installmentsSection: some View {
        if let inst = store.installments, !inst.plans.isEmpty {
            Section {
                ForEach(inst.plans) { p in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(p.merchant).lineLimit(1)
                            Spacer()
                            Text("\(Money.format(p.amount, decimals: 2)) / ay").monospacedDigit()
                        }
                        ProgressView(value: Double(p.paid), total: Double(max(p.total, 1)))
                        Text("\(p.paid)/\(p.total) taksit · kalan \(Money.format(p.remainingAmount)) · son taksit \(FinanceDates.shortMonth(p.endMonth))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
                if inst.schedule.count > 1 {
                    Chart(inst.schedule) { m in
                        BarMark(x: .value("Ay", FinanceDates.shortMonth(m.month)), y: .value("Tutar", m.amount))
                            .foregroundStyle(.tint)
                    }
                    .frame(height: 140)
                    .padding(.vertical, 6)
                }
            } header: {
                Text("Taksitler")
            } footer: {
                Text("Önümüzdeki aylarda ödenecek toplam taksit: \(Money.format(inst.totalRemaining)).")
            }
        }
    }
}

private struct Slice: Identifiable {
    let name: String
    let amount: Double
    var id: String { name }
}

struct TransactionFilter: Hashable {
    var month: String?
    var category: String?
}

struct CategoryRow: View {
    let stat: FinanceCategoryStat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: FinanceCategories.symbol(stat.category))
                    .frame(width: 24).foregroundStyle(.tint)
                Text(stat.category)
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    Text(Money.format(stat.amount)).monospacedDigit()
                    Text("%\(Int((stat.share * 100).rounded())) · \(stat.count) işlem")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            if let budget = stat.budget, budget > 0 {
                let ratio = stat.amount / budget
                ProgressView(value: min(ratio, 1))
                    .tint(ratio >= 1 ? .red : ratio >= 0.8 ? .orange : .green)
                Text(ratio >= 1
                     ? "Bütçe aşıldı: \(Money.format(stat.amount - budget)) fazla (bütçe \(Money.format(budget)))"
                     : "Bütçe \(Money.format(budget)) · kalan \(Money.format(budget - stat.amount))")
                    .font(.caption2)
                    .foregroundStyle(ratio >= 1 ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
            }
        }
        .padding(.vertical, 2)
    }
}

/// Henüz bilgisayara gönderilemeyen, telefonda bekleyen harcamalar.
struct PendingExpensesSection: View {
    @Query(sort: \PendingExpense.createdAt) private var pending: [PendingExpense]

    var body: some View {
        if !pending.isEmpty {
            Section {
                ForEach(pending) { e in
                    VStack(alignment: .leading) {
                        HStack {
                            Text(e.text.isEmpty ? "Harcama" : e.text)
                            Spacer()
                            Text(Money.format(e.amount, decimals: 2)).monospacedDigit()
                        }
                        if let err = e.lastError {
                            Text(err).font(.caption).foregroundStyle(.orange)
                        }
                    }
                    .swipeActions {
                        Button("Sil", role: .destructive) { ExpenseSync.discard(e) }
                    }
                }
                Button("Şimdi gönder") { Task { await ExpenseSync.flush() } }
            } header: {
                Text("Gönderilmeyi bekleyen")
            } footer: {
                Text("Bilgisayara ulaşılınca otomatik gönderilir.")
            }
        }
    }
}
