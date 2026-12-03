import Foundation
import Observation

/// Harcamalar ekranının verisi. Tüm hesaplama bilgisayarda yapılır; telefon sonucu gösterir.
@MainActor
@Observable
final class FinanceStore {
    var month: String?            // nil = sunucu en son ayı seçer
    var summary: FinanceSummary?
    var recurring: RecurringResponse?
    var installments: InstallmentsResponse?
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
            let loaded = try await s
            summary = loaded
            month = loaded.month
            recurring = try? await r
            installments = try? await i
            error = nil
            await BudgetAlerts.check(loaded)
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

/// Bir sunucu hatasını kullanıcıya gösterilecek metne çevirir.
func errorText(_ error: Error) -> String {
    (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
}
