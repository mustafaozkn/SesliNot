import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppSettings.serviceKey) private var serviceRaw = EditService.homeServer.rawValue
    @AppStorage(AppSettings.homeServerURLKey) private var homeURL = ""

    @State private var keyInput = ""
    @State private var hasKey = KeychainStore.homeServerAPIKey != nil
    @State private var message: String?
    @State private var isTesting = false

    private var service: EditService { EditService(rawValue: serviceRaw) ?? .homeServer }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Düzenleme", selection: $serviceRaw) {
                        ForEach(EditService.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                } footer: {
                    switch service {
                    case .homeServer:
                        Text("Notlar bilgisayarına gönderilir, orada saklanır ve sırayla düzenlenir. Telefonda da bir kopyası durur.")
                    case .off:
                        Text("Yeni notlar yalnızca telefonda, ham metin olarak kaydedilir. Hiçbir veri gönderilmez.")
                    }
                }

                if service == .homeServer {
                    Section {
                        TextField("https://bilgisayar.tailxxxx.ts.net", text: $homeURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .font(.body.monospaced())
                    } header: {
                        Text("Sunucu adresi")
                    } footer: {
                        Text("Ubuntu'da “tailscale funnel status” komutunun gösterdiği https adresi.")
                    }

                    Section {
                        if hasKey {
                            Label("Anahtar kayıtlı (Keychain)", systemImage: "checkmark.seal.fill")
                                .foregroundStyle(.green)
                        }
                        SecureField(hasKey ? "Yeni anahtarla değiştir" : "sk-ev-… anahtarını yapıştır", text: $keyInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Anahtarı kaydet") { saveKey() }
                            .disabled(keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if hasKey {
                            Button("Anahtarı sil", role: .destructive) {
                                KeychainStore.deleteHomeServerAPIKey()
                                hasKey = false
                                message = "Anahtar silindi."
                            }
                        }
                    } header: {
                        Text("API anahtarı")
                    } footer: {
                        Text("Ubuntu'da “python3 manage_keys.py add iphone” komutunun verdiği anahtar.")
                    }

                    Section {
                        Button {
                            Task { await testConnection() }
                        } label: {
                            HStack {
                                Text("Bağlantıyı test et")
                                if isTesting { Spacer(); ProgressView() }
                            }
                        }
                        .disabled(isTesting)
                    }
                }

                if let message {
                    Section {
                        Text(message).font(.footnote)
                    }
                }

                Section("Siri") {
                    Text("Siri'ye “Sesli Not'a not ekle” de. Siri ne eklemek istediğini sorar, notu kaydedip bilgisayarına gönderir. Arabada CarPlay üzerinden de çalışır.")
                        .font(.footnote)
                }
            }
            .navigationTitle("Ayarlar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Bitti") { dismiss() }
                }
            }
            .onChange(of: serviceRaw) { message = nil }
        }
    }

    private func saveKey() {
        let key = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try KeychainStore.saveHomeServerAPIKey(key)
            hasKey = true
            keyInput = ""
            message = "Anahtar Keychain'e kaydedildi."
        } catch {
            message = error.localizedDescription
        }
    }

    /// Sunucuya ulaşılıyor mu, anahtar doğru mu, Ollama çalışıyor mu?
    @MainActor
    private func testConnection() async {
        isTesting = true
        defer { isTesting = false }
        message = nil
        do {
            let api = try NoteSync.api(timeout: 15)
            let health = try await api.health()
            _ = try await api.changes(since: Int(Int32.max))   // anahtarı doğrular
            var lines = ["Sunucu ✓", "API anahtarı ✓"]
            lines.append(health.ollama ? "Model (Ollama) ✓" : "Model (Ollama) çalışmıyor ✗")
            lines.append("Kuyrukta \(health.queue) not")
            message = lines.joined(separator: "\n")
            await NoteSync.sync()
        } catch {
            message = "Hata: \(error.localizedDescription)"
        }
    }
}
