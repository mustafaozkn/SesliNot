import AppIntents

/// Kurulumla birlikte Siri'de otomatik tanımlanan komutlar (kullanıcının ayrıca Kestirme oluşturması gerekmez).
struct SesliNotShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddNoteIntent(),
            phrases: [
                "\(.applicationName)'a not ekle",
                "\(.applicationName) not ekle",
                "\(.applicationName)'ta not al",
                "\(.applicationName) ile not al",
            ],
            shortTitle: "Not ekle",
            systemImageName: "mic.fill"
        )
        AppShortcut(
            intent: AddReminderIntent(),
            phrases: [
                "\(.applicationName)'ta hatırlatıcı kur",
                "\(.applicationName) hatırlatıcı kur",
                "\(.applicationName) ile hatırlatıcı kur",
                "\(.applicationName)'ta hatırlatma kur",
            ],
            shortTitle: "Hatırlatıcı kur",
            systemImageName: "bell"
        )
        AppShortcut(
            intent: AddExpenseIntent(),
            phrases: [
                "\(.applicationName)'a harcama ekle",
                "\(.applicationName) harcama ekle",
                "\(.applicationName) ile harcama ekle",
                "\(.applicationName)'ta harcama gir",
            ],
            shortTitle: "Harcama ekle",
            systemImageName: "turkishlirasign.circle"
        )
    }
}
