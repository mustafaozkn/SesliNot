import Foundation
import SwiftData
import UserNotifications

/// Telefondan girilen harcamaları bilgisayara gönderir. Gönderilemeyen harcama telefonda bekler
/// ve uygulama açıkken eşitleme döngüsünde yeniden denenir.
@MainActor
enum ExpenseSync {
    private static var context: ModelContext { SharedModelContainer.shared.mainContext }
    private static var uploading: Set<UUID> = []

    /// Harcama bölümü, not düzenleme ayarından bağımsız olarak sunucu adresi + anahtar ister.
    static func api(timeout: TimeInterval = 30) throws -> ServerAPI {
        guard let url = AppSettings.homeServerURL else {
            throw ServerError.notConfigured("Sunucu adresi girilmemiş (Ayarlar).")
        }
        guard let key = KeychainStore.homeServerAPIKey else {
            throw ServerError.notConfigured("API anahtarı girilmemiş (Ayarlar).")
        }
        return ServerAPI(baseURL: url, apiKey: key, timeout: timeout)
    }

    enum AddResult {
        case sent(FinanceTransaction)
        case queued(String)
    }

    /// Harcamayı önce telefona yazar, sonra göndermeyi dener.
    @discardableResult
    static func add(amount: Double, text: String, date: Date = Date(), category: String? = nil,
                    timeout: TimeInterval = 15) async -> AddResult {
        let expense = PendingExpense(amount: amount, text: text, date: date, category: category)
        context.insert(expense)
        try? context.save()
        return await upload(expense, timeout: timeout)
    }

    static func hasPending() -> Bool {
        ((try? context.fetchCount(FetchDescriptor<PendingExpense>())) ?? 0) > 0
    }

    static func pending() -> [PendingExpense] {
        (try? context.fetch(FetchDescriptor<PendingExpense>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
    }

    /// Bekleyen tüm harcamaları göndermeyi dener.
    static func flush() async {
        var sentAny = false
        for expense in pending() {
            if case .sent = await upload(expense) { sentAny = true } else { break }
        }
        if sentAny { await BudgetAlerts.checkCurrentMonth() }
    }

    static func discard(_ expense: PendingExpense) {
        context.delete(expense)
        try? context.save()
    }

    private static func upload(_ expense: PendingExpense, timeout: TimeInterval = 15) async -> AddResult {
        let id = expense.id
        guard !uploading.contains(id) else { return .queued("Gönderiliyor") }
        uploading.insert(id)
        defer { uploading.remove(id) }
        do {
            let api = try api(timeout: timeout)
            let txn = try await api.addExpense(id: id, amount: expense.amount, description: expense.text,
                                               date: FinanceDates.dayString(expense.date),
                                               category: expense.category)
            if expense.modelContext != nil, !expense.isDeleted {
                context.delete(expense)
                try? context.save()
            }
            return .sent(txn)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            if expense.modelContext != nil, !expense.isDeleted {
                expense.lastError = message
                try? context.save()
            }
            return .queued(message)
        }
    }
}

/// Bütçe uyarıları: bir kategori bu ay bütçesinin %80'ine ve %100'üne ulaşınca birer kez bildirim.
@MainActor
enum BudgetAlerts {
    static func checkCurrentMonth() async {
        guard let api = try? ExpenseSync.api(timeout: 15),
              let summary = try? await api.financeSummary(month: FinanceDates.monthString(Date())) else { return }
        await check(summary)
    }

    static func check(_ summary: FinanceSummary) async {
        guard summary.month == FinanceDates.monthString(Date()),
              await ReminderScheduler.isAuthorized() else { return }
        let defaults = UserDefaults.standard
        for stat in summary.categories {
            guard let budget = stat.budget, budget > 0 else { continue }
            let ratio = stat.amount / budget
            let level: Int
            if ratio >= 1 { level = 100 } else if ratio >= 0.8 { level = 80 } else { continue }
            let key = "budgetAlert.\(summary.month).\(stat.category).\(level)"
            guard !defaults.bool(forKey: key) else { continue }
            defaults.set(true, forKey: key)
            if level == 100 { defaults.set(true, forKey: "budgetAlert.\(summary.month).\(stat.category).80") }

            let content = UNMutableNotificationContent()
            content.title = level == 100 ? "Bütçe aşıldı: \(stat.category)" : "Bütçe uyarısı: \(stat.category)"
            content.body = level == 100
                ? "Bu ay \(Money.format(stat.amount)) harcadın, bütçen \(Money.format(budget))."
                : "Bütçenin %\(Int(ratio * 100))'ini kullandın: \(Money.format(stat.amount)) / \(Money.format(budget))."
            content.sound = .default
            let request = UNNotificationRequest(identifier: key, content: content, trigger: nil)
            try? await UNUserNotificationCenter.current().add(request)
        }
    }
}
