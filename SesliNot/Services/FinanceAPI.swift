import Foundation

// MARK: - Sunucudan gelen veriler (server/finance.py)

struct FinanceCategoryStat: Decodable, Identifiable, Sendable {
    let category: String
    let amount: Double
    let count: Int
    let previous: Double
    let budget: Double?
    let share: Double
    var id: String { category }
}

struct MerchantStat: Decodable, Identifiable, Sendable {
    let merchant: String
    let amount: Double
    let count: Int
    var id: String { merchant }
}

struct FinanceSummary: Decodable, Sendable {
    let month: String
    let months: [String]
    let total: Double
    let previousTotal: Double
    let previousComparable: Bool
    let income: Double
    let transactionCount: Int
    let coverageFrom: String?
    let coverageTo: String?
    let categories: [FinanceCategoryStat]
    let topMerchants: [MerchantStat]
    let insights: [String]
    let warnings: [String]
    let recurringTotal: Double
    let upcomingInstallments: Double
    let pendingStatements: Int
    let uncategorized: Int
    let sources: [SpendingSource]?     // kart kart / hesap hesap
    let paymentsTotal: Double?
}

/// Ayın harcamalarının hangi karttan / hesaptan yapıldığı.
struct SpendingSource: Decodable, Identifiable, Sendable {
    let label: String
    let type: String          // card | account | manual
    let bank: String?
    let cardLast4: String?
    let amount: Double
    let count: Int
    let share: Double
    var id: String { "\(type)-\(bank ?? "")-\(cardLast4 ?? "")" }

    var symbol: String {
        switch type {
        case "card": "creditcard"
        case "account": "building.columns"
        default: "hand.point.up.left"
        }
    }
}

/// Yapılan bir ödeme: kart borcu, kira, kredi, fatura…
struct Payment: Decodable, Identifiable, Sendable {
    let id: String
    let date: String
    let amount: Double
    let payee: String
    let statementId: String?
    let bank: String?
    let cardLast4: String?
    let method: String?
    let note: String?
    let countsAsExpense: Bool
}

struct PaymentsResponse: Decodable, Sendable {
    let payments: [Payment]
    let total: Double
    let recentMethods: [String]
    let recentPayees: [String]
}

struct FinanceTransaction: Decodable, Identifiable, Sendable {
    let id: UUID
    let date: String
    let description: String
    let merchant: String
    let amount: Double
    let kind: String          // expense | refund | card_payment | income
    let category: String?
    let categorySource: String?
    let installment: String?
    let source: String        // statement | manual
    let statementId: String?

    var canCategorize: Bool { kind == "expense" || kind == "refund" }

    var kindTitle: String {
        switch kind {
        case "refund": "İade"
        case "card_payment": "Kart ödemesi"
        case "income": "Gelen para"
        default: "Harcama"
        }
    }
}

struct FinanceStatement: Decodable, Identifiable, Sendable {
    let id: String
    let filename: String
    let bank: String?
    let kind: String?
    let status: String        // queued | processing | done | failed
    let error: String?
    let transactionCount: Int
    let newCount: Int
    let periodStart: String?
    let periodEnd: String?
    let uploadedAt: String
    // Kredi kartı belgeleri
    let docType: String?          // statement (ekstre) | interim (dönem içi) | account | nil
    let cardLast4: String?
    let cutoffDate: String?
    let dueDate: String?
    let statementTotal: Double?
    let minPayment: Double?
    let supersededCount: Int?

    var isCard: Bool { docType == "statement" || docType == "interim" || kind == "card" }

    var typeTitle: String {
        switch docType {
        case "statement": "Ekstre"
        case "interim": "Dönem içi"
        case "account": "Hesap hareketi"
        default: kind == "card" ? "Kredi kartı" : "Belge"
        }
    }

    var cardTitle: String {
        let name = bank ?? filename
        return cardLast4.map { "\(name) •\($0)" } ?? name
    }

    /// Listede hangi ayın altında görüneceği.
    var groupMonth: String {
        String((cutoffDate ?? periodEnd ?? uploadedAt).prefix(7))
    }
}

struct EndingInstallment: Decodable, Identifiable, Sendable {
    let merchant: String
    let amount: Double
    let total: Int
    var id: String { "\(merchant)-\(amount)-\(total)" }
}

struct CycleSubscription: Decodable, Identifiable, Sendable {
    let merchant: String
    let amount: Double
    let category: String?
    var id: String { merchant }
}

struct CycleCategory: Decodable, Sendable {
    let category: String
    let amount: Double
}

/// Kesilmiş bir kredi kartı ekstresi dönemi.
struct BillingCycle: Decodable, Identifiable, Sendable {
    let statementId: String
    let card: String
    let bank: String?
    let cardLast4: String?
    let periodStart: String?
    let periodEnd: String?
    let dueDate: String?
    let statementTotal: Double?
    let minPayment: Double?
    let spent: Double
    let count: Int
    let topCategories: [CycleCategory]
    let paid: Double?
    let paymentCount: Int?
    let remaining: Double?
    let endingInstallments: [EndingInstallment]?   // bu ekstreyle son taksiti ödenenler
    let carriedInstallments: Double?               // sonraki ekstrelere devam eden taksitler (bu ekstredeki tutar)
    let subscriptions: [CycleSubscription]?        // bu kartta çekilen abonelik / düzenli ödemeler
    var id: String { statementId }

    var isPaid: Bool { (paid ?? 0) > 0 && (remaining ?? 1) <= 0.01 }

    /// "Garanti BBVA •1234 · Kasım ekstresi"
    var title: String {
        guard let end = periodEnd else { return card }
        return "\(card) · \(FinanceDates.monthName(String(end.prefix(7)))) ekstresi"
    }
}

/// Son ekstreden bu yana dönem içi listelerden gelen harcamalar (henüz kesilmemiş dönem).
struct OpenCycle: Decodable, Identifiable, Sendable {
    let card: String
    let bank: String?
    let cardLast4: String?
    let since: String
    let lastDate: String
    let spent: Double
    let count: Int
    let topCategories: [CycleCategory]
    var id: String { card }
}

struct CyclesResponse: Decodable, Sendable {
    let cycles: [BillingCycle]
    let open: [OpenCycle]
}

struct RecurringItem: Decodable, Identifiable, Sendable {
    let merchant: String
    let card: String?
    let category: String?
    let amount: Double
    let averageAmount: Double
    let months: Int
    let lastDate: String
    let nextDate: String
    var id: String { merchant }
}

struct RecurringResponse: Decodable, Sendable {
    let items: [RecurringItem]
    let monthlyTotal: Double
}

struct InstallmentPlan: Decodable, Identifiable, Sendable {
    let merchant: String
    let card: String?
    let category: String?
    let amount: Double
    let paid: Int
    let total: Int
    let remaining: Int
    let remainingAmount: Double
    let lastDate: String
    let endMonth: String
    var id: String { "\(merchant)-\(amount)-\(total)" }
}

struct InstallmentMonth: Decodable, Identifiable, Sendable {
    let month: String
    let amount: Double
    var id: String { month }
}

struct InstallmentsResponse: Decodable, Sendable {
    let plans: [InstallmentPlan]
    let schedule: [InstallmentMonth]
    let totalRemaining: Double
}

struct BudgetItem: Decodable, Sendable {
    let category: String
    let limit: Double
}

private struct TransactionsResponse: Decodable { let transactions: [FinanceTransaction] }
private struct StatementsResponse: Decodable { let statements: [FinanceStatement] }
private struct BudgetsResponse: Decodable { let budgets: [BudgetItem] }

struct CategoryUpdateResponse: Decodable, Sendable {
    let transaction: FinanceTransaction
    let updatedOthers: Int
}

// MARK: - Uç noktalar

extension ServerAPI {
    func financeSummary(month: String?) async throws -> FinanceSummary {
        let query = month.map { [URLQueryItem(name: "month", value: $0)] } ?? []
        return try await decode(send("GET", "/finance/summary", query: query))
    }

    func financeTransactions(filter: TransactionFilter, search: String?) async throws -> [FinanceTransaction] {
        var query: [URLQueryItem] = []
        func add(_ name: String, _ value: String?) {
            if let value { query.append(URLQueryItem(name: name, value: value)) }
        }
        add("month", filter.month)
        add("category", filter.category)
        add("statement", filter.statementID)
        add("bank", filter.bank)
        add("card", filter.cardLast4)
        add("from", filter.from)
        add("to", filter.to)
        add("doc", filter.doc)
        add("source", filter.source)
        if let search, !search.isEmpty { query.append(URLQueryItem(name: "q", value: search)) }
        let response: TransactionsResponse = try await decode(send("GET", "/finance/transactions", query: query))
        return response.transactions
    }

    func updateCategory(transactionID: UUID, category: String) async throws -> CategoryUpdateResponse {
        struct Body: Encodable { let category: String }
        return try await decode(send("PATCH", "/finance/transactions/\(transactionID.uuidString)", body: Body(category: category)))
    }

    func deleteTransaction(id: UUID) async throws {
        _ = try await send("DELETE", "/finance/transactions/\(id.uuidString)")
    }

    func addExpense(id: UUID, amount: Double, description: String, date: String, category: String?) async throws -> FinanceTransaction {
        struct Body: Encodable {
            let id: UUID
            let amount: Double
            let description: String
            let date: String
            let category: String?
        }
        let body = Body(id: id, amount: amount, description: description, date: date, category: category)
        return try await decode(send("POST", "/finance/expenses", body: body))
    }

    func statements() async throws -> [FinanceStatement] {
        let response: StatementsResponse = try await decode(send("GET", "/finance/statements"))
        return response.statements
    }

    func uploadStatement(filename: String, data: Data) async throws -> FinanceStatement {
        let boundary = "SesliNot-\(UUID().uuidString)"
        let safeName = filename
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\n".utf8))
        body.append(Data("Content-Type: application/octet-stream\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return try await decode(send("POST", "/finance/statements", rawBody: body,
                                     contentType: "multipart/form-data; boundary=\(boundary)"))
    }

    func setStatementType(id: String, docType: String) async throws {
        struct Body: Encodable { let docType: String }
        _ = try await send("PATCH", "/finance/statements/\(id)", body: Body(docType: docType))
    }

    func cycles() async throws -> CyclesResponse {
        try await decode(send("GET", "/finance/cycles"))
    }

    func deleteStatement(id: String) async throws {
        _ = try await send("DELETE", "/finance/statements/\(id)")
    }

    func reprocessStatement(id: String) async throws {
        _ = try await send("POST", "/finance/statements/\(id)/reprocess")
    }

    func recurring() async throws -> RecurringResponse {
        try await decode(send("GET", "/finance/recurring"))
    }

    func installments() async throws -> InstallmentsResponse {
        try await decode(send("GET", "/finance/installments"))
    }

    func payments(month: String?) async throws -> PaymentsResponse {
        let query = month.map { [URLQueryItem(name: "month", value: $0)] } ?? []
        return try await decode(send("GET", "/finance/payments", query: query))
    }

    func addPayment(id: UUID, amount: Double, date: String, payee: String?, statementID: String?,
                    method: String?, note: String?, countAsExpense: Bool, category: String?) async throws -> Payment {
        struct Body: Encodable {
            let id: UUID
            let amount: Double
            let date: String
            let payee: String?
            let statementId: String?
            let method: String?
            let note: String?
            let countAsExpense: Bool
            let category: String?
        }
        let body = Body(id: id, amount: amount, date: date, payee: payee, statementId: statementID,
                        method: method, note: note, countAsExpense: countAsExpense, category: category)
        return try await decode(send("POST", "/finance/payments", body: body))
    }

    func deletePayment(id: String) async throws {
        _ = try await send("DELETE", "/finance/payments/\(id)")
    }

    func budgets() async throws -> [BudgetItem] {
        let response: BudgetsResponse = try await decode(send("GET", "/finance/budgets"))
        return response.budgets
    }

    /// Değeri nil olan kategorinin bütçesi kaldırılır.
    func setBudgets(_ budgets: [String: Double?]) async throws {
        struct Body: Encodable { let budgets: [String: Double?] }
        _ = try await send("PUT", "/finance/budgets", body: Body(budgets: budgets))
    }
}

// MARK: - Biçimlendirme ve kategoriler

enum Money {
    /// 12345.6 → "12.346 TL" (decimals: 2 → "12.345,60 TL")
    static func format(_ value: Double, decimals: Int = 0) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "tr_TR")
        f.numberStyle = .decimal
        f.minimumFractionDigits = decimals
        f.maximumFractionDigits = decimals
        return (f.string(from: NSNumber(value: value)) ?? String(format: "%.0f", value)) + " TL"
    }
}

enum FinanceDates {
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "tr_TR")
        f.dateFormat = format
        return f
    }

    private static func parse(_ text: String, _ format: String) -> Date? {
        let f = formatter(format)
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.date(from: text)
    }

    /// "2026-11" → "Kasım 2026"
    static func monthTitle(_ month: String) -> String {
        guard let d = parse(month, "yyyy-MM") else { return month }
        return formatter("LLLL yyyy").string(from: d).capitalized(with: Locale(identifier: "tr_TR"))
    }

    /// "2026-11" → "Kasım"
    static func monthName(_ month: String) -> String {
        guard let d = parse(month, "yyyy-MM") else { return month }
        return formatter("LLLL").string(from: d).capitalized(with: Locale(identifier: "tr_TR"))
    }

    /// "2027-03" → "Mar 2027"
    static func shortMonth(_ month: String) -> String {
        guard let d = parse(month, "yyyy-MM") else { return month }
        return formatter("MMM yyyy").string(from: d)
    }

    /// "2026-11-28" → "28 Kasım Cumartesi"
    static func dayTitle(_ day: String) -> String {
        guard let d = parse(day, "yyyy-MM-dd") else { return day }
        return formatter("d MMMM EEEE").string(from: d)
    }

    /// "2026-11-28" → "28 Kas"
    static func shortDay(_ day: String) -> String {
        guard let d = parse(day, "yyyy-MM-dd") else { return day }
        return formatter("d MMM").string(from: d)
    }

    static func date(_ day: String) -> Date? {
        parse(day, "yyyy-MM-dd")
    }

    static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    static func monthString(_ date: Date) -> String {
        String(dayString(date).prefix(7))
    }
}

/// Sunucudaki kategori listesiyle aynı (server/categorizer.py).
enum FinanceCategories {
    static let all = [
        "Market", "Yeme-içme", "Yemek siparişi", "Ulaşım", "Akaryakıt", "Fatura", "Abonelik",
        "Online alışveriş", "Giyim", "Elektronik", "Sağlık", "Kişisel bakım", "Ev", "Eğitim",
        "Eğlence", "Seyahat", "Kira", "Nakit çekim", "Havale/EFT", "Vergi/Harç", "Banka masrafı",
        "Bağış", "Borç taksiti", "Diğer",
    ]
    static let uncategorized = "Kategorisiz"

    static func symbol(_ category: String) -> String {
        switch category {
        case "Market": "cart"
        case "Yeme-içme": "cup.and.saucer"
        case "Yemek siparişi": "takeoutbag.and.cup.and.straw"
        case "Ulaşım": "bus"
        case "Akaryakıt": "fuelpump"
        case "Fatura": "bolt"
        case "Abonelik": "play.rectangle"
        case "Online alışveriş": "shippingbox"
        case "Giyim": "tshirt"
        case "Elektronik": "desktopcomputer"
        case "Sağlık": "cross.case"
        case "Kişisel bakım": "comb"
        case "Ev": "house"
        case "Eğitim": "book"
        case "Eğlence": "ticket"
        case "Seyahat": "airplane"
        case "Kira": "key"
        case "Nakit çekim": "banknote"
        case "Havale/EFT": "arrow.left.arrow.right"
        case "Vergi/Harç": "building.columns"
        case "Banka masrafı": "percent"
        case "Bağış": "heart"
        case "Borç taksiti": "arrow.triangle.2.circlepath"
        case "Diğer": "ellipsis.circle"
        default: "questionmark.circle"
        }
    }
}
