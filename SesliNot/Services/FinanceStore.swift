import Foundation
import Observation
import UserNotifications

/// Harcamalar ekranının verisi. Tüm hesaplama bilgisayarda yapılır; telefon sonucu gösterir.
@MainActor
@Observable
final class FinanceStore {
    var month: String?            // nil = sunucu en son ayı seçer
    var summary: FinanceSummary?
    var recurring: RecurringResponse?
    var installments: InstallmentsResponse?
    var cycles: CyclesResponse?
    var payments: PaymentsResponse?
    var isLoading = false
    var error: String?

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let api = try ExpenseSync.api()
            async let s = api.financeSummary(month: month)
            async let r = api.recurring()
            async let i = api.installments()
            async let c = api.cycles()
            let loaded = try await s
            summary = loaded
            month = loaded.month
            recurring = try? await r
            installments = try? await i
            cycles = try? await c
            payments = try? await api.payments(month: loaded.month)
            error = nil
            await BudgetAlerts.check(loaded)
            if let cycles { await DueDateReminders.update(cycles.cycles) }
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    func select(month: String) async {
        self.month = month
        await load()
    }

    /// Ay seçici için: sunucunun bildiği aylar + bu ay, yeniden eskiye.
    var monthOptions: [String] {
        var set = Set(summary?.months ?? [])
        set.insert(FinanceDates.monthString(Date()))
        if let month { set.insert(month) }
        return set.sorted(by: >)
    }
}

/// Kredi kartı son ödeme tarihinden 2 gün önce (sabah 10'da) ve son gün bildirim.
@MainActor
enum DueDateReminders {
    private static let prefix = "due-"

    static func update(_ cycles: [BillingCycle]) async {
        guard await ReminderScheduler.isAuthorized() else { return }
        let center = UNUserNotificationCenter.current()
        // Her kartın yalnızca en son ekstresi.
        var latest: [String: BillingCycle] = [:]
        for c in cycles where latest[c.card] == nil { latest[c.card] = c }

        let cal = Calendar.current
        var wanted: [String: (Date, UNMutableNotificationContent)] = [:]
        for c in latest.values where !c.isPaid {
            guard let dueText = c.dueDate,
                  let due = FinanceDates.date(dueText),
                  let dueMorning = cal.date(bySettingHour: 10, minute: 0, second: 0, of: due) else { continue }
            let debt = (c.paid ?? 0) > 0 ? c.remaining : c.statementTotal
            let amount = Money.format(debt ?? c.spent, decimals: 2)
            for daysBefore in [2, 0] {
                guard let fire = cal.date(byAdding: .day, value: -daysBefore, to: dueMorning), fire > Date() else { continue }
                let content = UNMutableNotificationContent()
                content.title = daysBefore == 0 ? "Bugün son ödeme: \(c.card)" : "Kart son ödeme: \(FinanceDates.shortDay(dueText))"
                content.body = daysBefore == 0
                    ? "Ödenecek \(amount)."
                    : "\(c.card) ödenecek \(amount). Son ödeme \(FinanceDates.dayTitle(dueText))."
                content.sound = .default
                // Ödeme girilince tutar değişir; kimliğe ödenen tutarı ekleyince eski bildirim yenisiyle değişir.
                wanted["\(prefix)\(c.statementId)-\(daysBefore)-\(Int(c.paid ?? 0))"] = (fire, content)
            }
        }

        let pending = await center.pendingNotificationRequests()
        let stale = pending.map(\.identifier).filter { $0.hasPrefix(prefix) && wanted[$0] == nil }
        center.removePendingNotificationRequests(withIdentifiers: stale)
        let existing = Set(pending.map(\.identifier))
        for (id, item) in wanted where !existing.contains(id) {
            let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: item.0)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: id, content: item.1, trigger: trigger))
        }
    }
}

/// Bir sunucu hatasını kullanıcıya gösterilecek metne çevirir.
func errorText(_ error: Error) -> String {
    (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
}
