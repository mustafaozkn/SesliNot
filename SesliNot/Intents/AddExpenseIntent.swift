import AppIntents
import Foundation

/// Siri: "Sesli Not'a harcama ekle" → "Ne harcadın?" → "markete 450 lira" → kaydedilir.
/// İnternet yoksa telefonda bekler, uygulama açılınca bilgisayara gönderilir.
struct AddExpenseIntent: AppIntent {
    static let title: LocalizedStringResource = "Harcama ekle"
    static let description = IntentDescription("Söylediğin harcamayı kaydeder. Örnek: markete 450 lira.")
    static let openAppWhenRun: Bool = false

    @Parameter(
        title: "Harcama",
        requestValueDialog: IntentDialog("Ne harcadın? Örneğin: markete 450 lira.")
    )
    var text: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let parsed = ExpenseParser.parse(text)
        guard let amount = parsed.amount else {
            throw $text.needsValueError("Tutarı anlayamadım. Nereye kaç lira harcadığını söyler misin?")
        }
        let description = parsed.description.isEmpty ? "Harcama" : parsed.description

        let result = await ExpenseSync.add(amount: amount, text: description, date: parsed.date, timeout: 10)
        let amountText = Money.format(amount, decimals: amount.truncatingRemainder(dividingBy: 1) == 0 ? 0 : 2)
        switch result {
        case .sent(let txn):
            await BudgetAlerts.checkCurrentMonth()
            let category = txn.category.map { " (\($0))" } ?? ""
            return .result(dialog: IntentDialog(stringLiteral: "\(description)\(category), \(amountText) kaydedildi."))
        case .queued:
            return .result(dialog: IntentDialog(stringLiteral: "\(description), \(amountText) telefona kaydedildi. Bilgisayara sonra gönderilecek."))
        }
    }
}
