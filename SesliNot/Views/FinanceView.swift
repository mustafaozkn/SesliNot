import SwiftUI
import SwiftData
import Charts

/// "Harcamalar" sekmesi: aylık özet, kategori grafiği, bütçeler, yorumlar, abonelikler ve taksitler.
struct FinanceView: View {
    @State private var store = FinanceStore()
    @State private var showAddExpense = false
    @State private var showStatements = false
    @State private var showBudgets = false
    @State private var paymentDraft: PaymentDraft?
    @State private var path: [TransactionFilter] = []
    @AppStorage("financeMode") private var mode = 0   // 0 = takvim ayı, 1 = ekstre dönemi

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

                Section {
                    Picker("Görünüm", selection: $mode) {
                        Text("Takvim ayı").tag(0)
                        Text("Ekstre dönemi").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                if mode == 1 {
                    CyclesSections(cycles: store.cycles) { paymentDraft = PaymentDraft(cycle: $0) }
                } else if let s = store.summary {
                    headerSection(s)
                    if s.total == 0 && s.transactionCount == 0 {
                        emptySection
                    } else {
                        if let sources = s.sources, !sources.isEmpty { sourcesSection(s, sources) }
                        chartSection(s)
                        if !s.warnings.isEmpty { warningsSection(s) }
                        if !s.insights.isEmpty { insightsSection(s) }
                        categoriesSection(s)
                        if !s.topMerchants.isEmpty { merchantsSection(s) }
                    }
                    paymentsSection(s)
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
                    if mode == 0 { monthMenu }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { showStatements = true } label: {
                            Label("Ekstre yükle / ekstrelerim", systemImage: "doc.text")
                        }
                        Button { paymentDraft = PaymentDraft() } label: {
                            Label("Ödeme ekle", systemImage: "checkmark.seal")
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
                HStack(spacing: 8) {
                    Button { showStatements = true } label: {
                        BarButtonLabel(title: "Ekstre", symbol: "doc.badge.plus")
                    }
                    .buttonStyle(.bordered)
                    Button { paymentDraft = PaymentDraft() } label: {
                        BarButtonLabel(title: "Ödeme", symbol: "checkmark.seal")
                    }
                    .buttonStyle(.bordered)
                    Button { showAddExpense = true } label: {
                        BarButtonLabel(title: "Harcama", symbol: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .controlSize(.regular)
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
        .sheet(item: $paymentDraft, onDismiss: { Task { await store.load() } }) { draft in
            AddPaymentView(cycles: store.cycles?.cycles ?? [],
                           recentMethods: store.payments?.recentMethods ?? [],
                           recentPayees: store.payments?.recentPayees ?? [],
                           preselected: draft.cycle)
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

    private func sourcesSection(_ s: FinanceSummary, _ sources: [SpendingSource]) -> some View {
        Section {
            ForEach(sources) { src in
                NavigationLink(value: filter(for: src, month: s.month)) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: src.symbol).frame(width: 24).foregroundStyle(.tint)
                            Text(src.label).lineLimit(1)
                            Spacer()
                            VStack(alignment: .trailing, spacing: 0) {
                                Text(Money.format(src.amount)).monospacedDigit()
                                Text("%\(Int((src.share * 100).rounded())) · \(src.count) işlem")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        ProgressView(value: max(0, min(src.share, 1)))
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            Text("Kartlara ve hesaplara göre")
        } footer: {
            Text("Takvim ayına göre. Kartın dönem borcunu görmek için üstten “Ekstre dönemi”ni seç.")
        }
    }

    private func filter(for src: SpendingSource, month: String) -> TransactionFilter {
        switch src.type {
        case "manual":
            TransactionFilter(month: month, source: "manual", title: src.label)
        default:
            TransactionFilter(month: month, bank: src.bank, cardLast4: src.cardLast4,
                              doc: src.type, title: "\(src.label) · \(FinanceDates.monthName(month))")
        }
    }

    private func paymentsSection(_ s: FinanceSummary) -> some View {
        let items = store.payments?.payments ?? []
        return Section {
            ForEach(items) { p in
                PaymentRow(payment: p)
                    .swipeActions {
                        Button("Sil", role: .destructive) { Task { await deletePayment(p) } }
                    }
            }
            Button { paymentDraft = PaymentDraft() } label: {
                Label("Ödeme ekle", systemImage: "plus.circle")
            }
        } header: {
            Text("\(FinanceDates.monthName(s.month)) ayında yaptığın ödemeler")
        } footer: {
            if items.isEmpty {
                Text("Kart borcunu, kirayı, krediyi ödeyince buraya yaz: neye, ne kadar, hangi hesaptan. Kart borcunda ekstrenin kalan borcu düşer.")
            } else {
                Text("Toplam \(Money.format(store.payments?.total ?? 0, decimals: 2)). Silmek için sola kaydır.")
            }
        }
    }

    private func deletePayment(_ p: Payment) async {
        do {
            try await ExpenseSync.api().deletePayment(id: p.id)
            await store.load()
        } catch {
            store.error = errorText(error)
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
                            Text(([item.card].compactMap { $0 } + ["\(item.months) aydır", "sonraki ~\(FinanceDates.shortDay(item.nextDate))"])
                                .joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(Money.format(item.amount, decimals: 2)).monospacedDigit()
                    }
                }
            } header: {
                Text("Abonelikler ve düzenli ödemeler")
            } footer: {
                Text("Aylık toplam \(Money.format(r.monthlyTotal)). Her ay aynı yere yapılan ödemeler otomatik bulunur; altında hangi karttan çekildiği yazar.")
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
                            VStack(alignment: .leading, spacing: 0) {
                                Text(p.merchant).lineLimit(1)
                                if let card = p.card {
                                    Label(card, systemImage: "creditcard").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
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

/// "Ekstre dönemi" görünümü: açık dönemler ve kesilmiş ekstreler, kart kart.
struct CyclesSections: View {
    let cycles: CyclesResponse?
    var onPay: (BillingCycle) -> Void = { _ in }

    var body: some View {
        if let cycles, !(cycles.cycles.isEmpty && cycles.open.isEmpty) {
            if !cycles.open.isEmpty {
                Section {
                    ForEach(cycles.open) { o in
                        NavigationLink(value: TransactionFilter(bank: o.bank, cardLast4: o.cardLast4, from: o.since,
                                                                title: "\(o.card) · açık dönem")) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Image(systemName: "creditcard").foregroundStyle(.tint)
                                    Text(o.card).font(.headline)
                                    Spacer()
                                    Text(Money.format(o.spent)).font(.headline).monospacedDigit()
                                }
                                Text("\(FinanceDates.shortDay(o.since))'dan beri · \(o.count) işlem · son: \(FinanceDates.shortDay(o.lastDate))")
                                    .font(.caption).foregroundStyle(.secondary)
                                categoryLine(o.topCategories)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } header: {
                    Text("Açık dönem (ekstresi kesilmedi)")
                } footer: {
                    Text("Dönem içi listelerinden geliyor. Ekstre kesilip yüklenince bu harcamaların yerini ekstre alır.")
                }
            }
            if !cycles.cycles.isEmpty {
                Section {
                    ForEach(cycles.cycles) { c in
                        NavigationLink(value: TransactionFilter(statementID: c.statementId,
                                                                title: "\(c.card) · \(FinanceDates.shortDay(c.periodEnd ?? ""))")) {
                            CycleRow(cycle: c)
                        }
                        .swipeActions(edge: .leading) {
                            if !c.isPaid {
                                Button("Ödedim") { onPay(c) }.tint(.green)
                            }
                        }
                        .contextMenu {
                            Button { onPay(c) } label: { Label("Ödeme ekle", systemImage: "checkmark.seal") }
                        }
                    }
                } header: {
                    Text("Kesilmiş ekstreler")
                } footer: {
                    Text("Ödediğinde ekstreyi sağa kaydırıp “Ödedim”e dokun; kalan borç düşer.")
                }
            }
        } else {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "creditcard").font(.system(size: 36)).foregroundStyle(.secondary)
                    Text("Henüz kredi kartı ekstresi yok").font(.headline)
                    Text("Kartının ekstresini ya da dönem içi işlemlerini paylaşınca burada dönem dönem görünür: ne harcadın, ne kadar borcun var, son ödeme ne zaman.")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
        }
    }
}

@ViewBuilder
func categoryLine(_ cats: [CycleCategory]) -> some View {
    if !cats.isEmpty {
        Text(cats.prefix(3).map { "\($0.category) \(Money.format($0.amount))" }.joined(separator: " · "))
            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
    }
}

struct CycleRow: View {
    let cycle: BillingCycle

    var body: some View {
        let c = cycle
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(c.card).font(.headline).lineLimit(1)
                Spacer()
                Text(Money.format(c.statementTotal ?? c.spent)).font(.headline).monospacedDigit()
            }
            if let a = c.periodStart, let b = c.periodEnd {
                Text("\(FinanceDates.shortDay(a)) – \(FinanceDates.shortDay(b)) · \(c.count) işlem")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if c.isPaid {
                Label("Ödendi · \(Money.format(c.paid ?? 0, decimals: 2))", systemImage: "checkmark.seal.fill")
                    .font(.caption).foregroundStyle(.green)
            } else if let due = c.dueDate {
                let overdue = (FinanceDates.date(due) ?? .distantFuture) < Calendar.current.startOfDay(for: Date())
                HStack(spacing: 8) {
                    Label("Son ödeme \(FinanceDates.shortDay(due))", systemImage: "calendar")
                    if let m = c.minPayment, (c.paid ?? 0) < m { Text("Asgari \(Money.format(m))") }
                }
                .font(.caption)
                .foregroundStyle(overdue ? Color.red : Color.orange)
            }
            if !c.isPaid, let paid = c.paid, paid > 0 {
                Text("Ödenen \(Money.format(paid, decimals: 2)) · kalan \(Money.format(c.remaining ?? 0, decimals: 2))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let ending = c.endingInstallments, !ending.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    Label("Bu ekstreyle biten taksitler", systemImage: "flag.checkered")
                        .font(.caption.weight(.semibold)).foregroundStyle(.green)
                    ForEach(ending) { e in
                        Text("\(e.merchant) · \(e.total)/\(e.total) · \(Money.format(e.amount, decimals: 2))")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .padding(.top, 2)
            }
            if let carried = c.carriedInstallments, carried > 0 {
                Label("Devam eden taksitler: \(Money.format(carried, decimals: 2)) / ay", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let subs = c.subscriptions, !subs.isEmpty {
                Label(subs.map { "\($0.merchant) \(Money.format($0.amount))" }.joined(separator: " · "),
                      systemImage: "play.rectangle")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            categoryLine(c.topCategories)
        }
        .padding(.vertical, 2)
    }
}

/// Alttaki düğmelerin yazısı: tek satır, sığmazsa biraz küçülür.
struct BarButtonLabel: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).imageScale(.small)
            Text(title).lineLimit(1).minimumScaleFactor(0.75)
        }
        .font(.subheadline.weight(.medium))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }
}

struct PaymentDraft: Identifiable {
    let id = UUID()
    var cycle: BillingCycle?
}

struct PaymentRow: View {
    let payment: Payment

    var body: some View {
        let p = payment
        HStack(alignment: .top) {
            Image(systemName: p.statementId != nil || p.bank != nil ? "creditcard" : "checkmark.seal")
                .frame(width: 24).foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.payee).lineLimit(1)
                Text(([FinanceDates.shortDay(p.date)] + [p.method].compactMap { $0 }).joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                if let note = p.note {
                    Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if p.countsAsExpense {
                    Text("Harcamalara da eklendi").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(Money.format(p.amount, decimals: 2)).monospacedDigit()
        }
        .padding(.vertical, 2)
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
    var statementID: String?
    var bank: String?
    var cardLast4: String?
    var from: String?
    var to: String?
    var doc: String?          // card | account
    var source: String?       // manual
    var title: String?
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
