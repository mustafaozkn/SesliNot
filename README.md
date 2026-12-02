# Sesli Not

Türkçe sesli not uygulaması (iPhone, SwiftUI, iOS 17+) ve notları saklayıp düzenleyen ev AI sunucusu (Ubuntu, FastAPI + Ollama/Qwen).

- **iPhone:** konuşmayı cihaz üzerinde yazıya çevirir, yazılı not ve hatırlatıcı bildirimleri, Siri/CarPlay ile not ve hatırlatıcı.
- **Sunucu:** notları saklar, sıraya alır ve yerel modelle düzenler (başlık, temiz metin, özet, teknik notlar, etiketler). Tailscale Funnel üzerinden anahtarla erişilir; OpenAI uyumlu API da sunar.

## Hızlı başlangıç
- **Xcode:** Welcome penceresi > *Clone Git Repository…* > `https://github.com/mustafaozkn/SesliNot.git` > Team'i seç > ▶︎
- **Ubuntu sunucusu:** `server/` klasörü ve `install.sh`

Adım adım her şey için: [REHBER.md](REHBER.md)

## Klasörler
| Yol | İçerik |
|---|---|
| `SesliNot.xcodeproj` | Xcode projesi (Xcode 16+; klasör senkronize, yeni dosyalar otomatik eklenir) |
| `SesliNot/` | Swift kaynakları, simge, Siri cümleleri |
| `server/` | API sunucusu, anahtar yönetimi, kurulum betiği |
