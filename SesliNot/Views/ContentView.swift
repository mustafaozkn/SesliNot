import SwiftUI

/// Ana ekran: iki sekme — Notlar ve Harcamalar.
struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            NotesTab()
                .tabItem { Label("Notlar", systemImage: "note.text") }
                .tag(0)
            FinanceView()
                .tabItem { Label("Harcamalar", systemImage: "turkishlirasign.circle") }
                .tag(1)
        }
        // Paylaş > Sesli Not ile gelen ekstre: Harcamalar sekmesine geç, Ekstreler ekranı gönderir.
        .onOpenURL { url in
            if IncomingStatements.shared.receive(url) { tab = 1 }
        }
        // Uygulama açıkken bilgisayarla eşitle: bekleyen iş varsa birkaç saniyede bir, yoksa yarım dakikada bir.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await NoteSync.sync()
                if ExpenseSync.hasPending() { await ExpenseSync.flush() }
                let busy = NoteSync.hasPendingWork() || ExpenseSync.hasPending()
                let interval: Duration = busy ? .seconds(4) : .seconds(30)
                try? await Task.sleep(for: interval)
            }
        }
    }
}

/// Notlar sekmesi: üstte not listesi, altta büyük kayıt butonu.
struct NotesTab: View {
    @State private var showRecorder = false
    @State private var showSettings = false
    @State private var showTextNote = false
    @State private var showReminders = false
    @State private var showNewReminder = false

    var body: some View {
        NavigationStack {
            NoteListView()
                .navigationTitle("Sesli Not")
                .navigationDestination(for: Note.self) { note in
                    NoteDetailView(note: note)
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            showReminders = true
                        } label: {
                            Image(systemName: "bell")
                        }
                        .accessibilityLabel("Hatırlatıcılar")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showSettings = true
                        } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("Ayarlar")
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    HStack(spacing: 32) {
                        SmallActionButton(systemImage: "keyboard", label: "Yazarak not ekle") {
                            showTextNote = true
                        }
                        RecordButton { showRecorder = true }
                        SmallActionButton(systemImage: "bell.badge", label: "Hatırlatıcı ekle") {
                            showNewReminder = true
                        }
                    }
                    .padding(.bottom, 8)
                }
        }
        .sheet(isPresented: $showRecorder) {
            RecordingView()
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .sheet(isPresented: $showTextNote) {
            TextNoteView()
        }
        .sheet(isPresented: $showReminders) {
            RemindersView()
        }
        .sheet(isPresented: $showNewReminder) {
            ReminderEditView(reminder: nil)
        }
    }
}

struct RecordButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(Color.red.gradient)
                    .frame(width: 84, height: 84)
                    .shadow(color: .red.opacity(0.35), radius: 10, y: 4)
                Image(systemName: "mic.fill")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Kayda başla")
    }
}

struct SmallActionButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 22, weight: .semibold))
                .frame(width: 56, height: 56)
                .background(.regularMaterial, in: Circle())
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
