# Sesli Not + Ev AI Sunucusu: Adım Adım Rehber

Bu rehberin sonunda:
- **Ubuntu bilgisayarın** kendi AI sunucun olur: Qwen modeli ekran kartında (GTX 1660 Super) çalışır, internetten **anahtarla korunan** bir adresle erişilir.
- **iPhone'undaki Sesli Not** konuşmanı yazıya çevirir ve notu bilgisayarına bırakır. **Bilgisayar notları saklar ve kendi sırasıyla düzenler**; telefon sonuçları çeker ve bir kopyasını tutar.
- **Siri / CarPlay**: "Sesli Not'a not ekle" diyerek uygulamayı açmadan not alırsın.
- **Yazılı not** ve **hatırlatıcı bildirimleri** ("her gün akşam 10.30'da ilacımı iç") de var; hatırlatıcıları Siri ile de kurabilirsin.
- Aynı sunucuyu **kendi başka uygulamalarından** da (OpenAI uyumlu API ile) kullanabilirsin.

```
iPhone: Sesli Not ─┐                       Ubuntu bilgisayar
Siri / CarPlay ────┼──► https://ev.xxx.ts.net ──► API sunucusu ──────► Ollama ──► Qwen (GPU)
Başka uygulaman ───┘    (Tailscale Funnel)        │ anahtar kontrolü   (yalnızca içeriden)
                                                   │ not veritabanı + kuyruk
                                                   └ günlük yedek
```

**Bir notun yolculuğu:**
1. Kaydet'e basarsın (ya da Siri'ye söylersin) → not **önce telefona** yazılır, kaybolmaz.
2. 1–2 saniyede bilgisayara gönderilir. İnternet yoksa telefonda "Gönderilecek" olarak bekler, bağlantı gelince gönderilir.
3. Bilgisayar notu **sıraya** alır ve en eskiden başlayarak tek tek düzenler. Telefonun açık kalması gerekmez; Ollama o an çalışmıyorsa bekleyip tekrar dener.
4. Uygulamayı açtığında düzenlenmiş haller telefona gelir.

**Maliyet:** Yazılımların hepsi ücretsiz. Tek gider bilgisayarın elektriği.
**Süre:** Ubuntu tarafı ~1 saat (indirmeler dahil), iPhone tarafı ~30–45 dk.

> **Paket içeriği**
> - `SesliNot.xcodeproj`: hazır Xcode projesi (GitHub'dan klonlayınca doğrudan açılır)
> - `SesliNot/`: iPhone uygulamasının Swift dosyaları, simgesi ve Siri cümleleri
> - `server/`: Ubuntu'daki API sunucusu
> - `REHBER.md`: bu dosya

**Komutlar hakkında:** Ubuntu'da **Terminal**'i Ctrl+Alt+T ile açarsın. Her gri kutu ayrı bir komut; tek tek kopyala, yapıştır, Enter'a bas. `sudo` şifre isterse kendi kullanıcı şifreni yaz (yazarken ekranda görünmez, normaldir).

---

# BÖLÜM A: Ubuntu'yu AI sunucusu yapmak

## A1. Sistemi güncelle
```bash
sudo apt update
```
```bash
sudo apt upgrade -y
```
```bash
sudo apt install -y curl unzip
```

## A2. NVIDIA ekran kartı sürücüsü
```bash
nvidia-smi
```
- Bir tablo ve **"GeForce GTX 1660 SUPER"** görüyorsan sürücü kurulu, **A3'e geç**.
- "command not found" ya da hata çıkarsa sürücüyü kur:
```bash
sudo ubuntu-drivers install
```
```bash
sudo reboot
```
Bilgisayar açılınca `nvidia-smi` komutunu tekrar çalıştır, tabloyu görmelisin.

## A3. Ollama'yı kur (modeli çalıştıran program)
```bash
curl -fsSL https://ollama.com/install.sh | sh
```
Ollama bir **sistem servisi** olarak kurulur ve bilgisayar her açıldığında kendiliğinden başlar. Kontrol et:
```bash
systemctl status ollama
```
`active (running)` yazmalı. Çıkmak için `q` tuşuna bas.

## A4. Qwen modelini indir ve dene
```bash
ollama pull qwen3:8b
```
(~5 GB indirir.) Dene:
```bash
ollama run qwen3:8b "Şu cümleyi düzelt: bugün şey markete gittim ekmek aldım aldım" --think=false
```
Model yanıt verirken **ikinci bir terminal** açıp şunu çalıştır:
```bash
ollama ps
```
`PROCESSOR` sütununa bak:
- **100% GPU**: En hızlı durum.
- **"35%/65% CPU/GPU"** gibi bir oran: Model kartın 6 GB belleğine tam sığmıyor. Çalışır ama yavaştır.

Yavaş bulursan küçük modeli de indir (A6'da hangisini kullanacağını seçeceksin):
```bash
ollama pull qwen3:4b
```

> Model adları zamanla değişebilir. https://ollama.com/library adresinde "qwen" arat; ~8B ve ~4B boyutlu en güncel sürümü seç.

## A5. Sunucu dosyalarını bilgisayara koy
1. Bu paketi (`SesliNot.zip`) Ubuntu bilgisayara indir, örneğin `İndirilenler` klasörüne.
2. Zip'i aç ve sunucu klasörünü ev dizinine `sesli-ai` adıyla taşı:
```bash
cd ~/İndirilenler
```
> Ubuntu'n İngilizceyse klasörün adı `~/Downloads` olur.
```bash
unzip SesliNot.zip
```
```bash
mv SesliNot/server ~/sesli-ai
```
```bash
cd ~/sesli-ai && ls
```
`app.py  config.env.example  install.sh  manage_keys.py  prompts.py  requirements.txt` dosyalarını görmelisin.

## A6. Sunucuyu kur
```bash
cd ~/sesli-ai
```
```bash
chmod +x install.sh
```
```bash
./install.sh
```
Betik şunları yapar: Python ortamını kurar, gerekli kütüphaneleri yükler, `config.env` ayar dosyasını oluşturur ve sunucuyu **`sesli-ai`** adlı bir servis olarak başlatır. Bu servis bilgisayar her açıldığında kendiliğinden çalışır.
Sonunda `✓ Sunucu çalışıyor` ve `{"status":"ok","ollama":true,"queue":0}` görmelisin.

Notlar `~/sesli-ai/data/notes.db` dosyasında saklanır; her gün `~/sesli-ai/data/backups/` klasörüne otomatik yedek alınır (son 14 gün).

**Model seçimi:** Varsayılan `qwen3:8b`. Değiştirmek için:
```bash
nano ~/sesli-ai/config.env
```
`DEFAULT_MODEL=qwen3:4b` gibi düzenle. Kaydetmek için Ctrl+O ve Enter, çıkmak için Ctrl+X. Sonra:
```bash
sudo systemctl restart sesli-ai
```

## A7. API anahtarı oluştur
```bash
cd ~/sesli-ai
```
```bash
python3 manage_keys.py add iphone
```
Çıktıdaki `sk-ev-...` ile başlayan anahtarı **hemen kopyala ve bir yere kaydet**. Bir daha gösterilmez, sunucu yalnızca anahtarın özetini saklar. iPhone'a bunu gireceksin.

Daha sonra lazım olabilecek komutlar:
```bash
python3 manage_keys.py list
```
```bash
python3 manage_keys.py revoke iphone
```
(Anahtarı kaybedersen: eskisini `revoke` ile iptal et, `add iphone2` ile yenisini oluştur. Sunucuyu yeniden başlatmak gerekmez.)

## A8. Bilgisayarın içinden test et
Aşağıdaki komutta `ANAHTARIN` yazan yere kendi anahtarını yapıştır. Bu komut notu kaydetmeden, sadece düzenleme kalitesini ve süresini görmek içindir:
```bash
time curl -s http://127.0.0.1:8000/notes/edit -H "Authorization: Bearer ANAHTARIN" -H "Content-Type: application/json" -d '{"text":"ıı bugün şey sabah toplantıda postgres yerine clickhouse kullanalım dedik dedik ama maliyeti tam bilmiyoruz şey bunu araştırmam lazım cuma gününe kadar"}'
```
Düzenlenmiş not `{"title":"...","cleanedText":"...",...}` biçiminde gelmeli. İlk istek, model belleğe yüklendiği için daha uzun sürer; komutu **iki kez** çalıştır, ikinci süre günlük kullanıma yakındır.

**Model karşılaştırması:** Aynı komutu `qwen3:4b` ile de dene (A6'daki gibi `config.env`'de modeli değiştirip `restart`). Kalite ve süreye bakıp birini seç. Notlar sunucuda sırayla düzenlendiği için süre artık Siri'yi etkilemez; kaliteyi öncelikli tutabilirsin.

## A9. Tailscale'i kur
Tailscale, sunucuya internetten güvenli bir **https adresi** vermek için kullanılıyor. Modeme port açmak gerekmez. Yalnızca **bu bilgisayara** kurulur; iPhone'a gerekmez.
```bash
curl -fsSL https://tailscale.com/install.sh | sh
```
```bash
sudo tailscale up
```
Ekrana çıkan bağlantıyı tarayıcıda aç ve bir hesapla giriş yap (Google, GitHub, Apple vb.). Ücretsiz kişisel plan yeterli.

## A10. HTTPS'i ve Funnel'ı aç (internete açma)
1. Tarayıcıda https://login.tailscale.com/admin/dns sayfasını aç:
   - **MagicDNS** açık olsun.
   - **HTTPS Certificates** bölümünde **Enable HTTPS**'e bas.
2. Ubuntu'da:
```bash
sudo tailscale funnel --bg 8000
```
- Komut ilk seferde Funnel'ı etkinleştirmen için bir bağlantı verebilir. Bağlantıyı aç, onayla ve komutu tekrar çalıştır.
- Çıktıda `https://BILGISAYARADI.tailXXXX.ts.net` biçiminde bir adres görürsün. **Bu adresi kaydet**, sunucu adresin bu.
- `--bg` sayesinde Funnel bilgisayar yeniden başlasa da açık kalır.

Kontrol:
```bash
tailscale funnel status
```

## A11. Dışarıdan test et
iPhone'da **Wi-Fi'yi kapat** (mobil veriyle dene), Safari'de şu adresi aç:
```
https://BILGISAYARADI.tailXXXX.ts.net/health
```
`{"status":"ok","ollama":true}` görmelisin. Bu sayfa anahtarsız açılır ama hiçbir bilgi vermez. Diğer tüm adresler anahtar ister.

## A12. Güvenlik duvarı
Sunucu ve Ollama yalnızca bilgisayarın kendisini dinliyor, dışarıdan gelen trafik sadece Funnel üzerinden geçiyor. Yine de bilgisayara dışarıdan gelen tüm bağlantıları kapatalım:
```bash
sudo ufw default deny incoming
```
```bash
sudo ufw default allow outgoing
```
```bash
sudo ufw enable
```
Funnel'ı etkilemez. Bu bilgisayara ev ağından SSH ile bağlanıyorsan önce `sudo ufw allow 22/tcp` komutunu çalıştır.

## A13. Bilgisayar hiç uyumasın
```bash
sudo systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target
```
Ubuntu **Ayarlar > Güç** bölümünde "Otomatik Askıya Alma"yı kapat. Ekranın kararması sorun değil.

**İsteğe bağlı:** BIOS'ta "Restore on AC Power Loss → Power On" ayarını yaparsan elektrik kesilip geldiğinde bilgisayar kendiliğinden açılır. Bütün servisler de kendiliğinden başlar.

## A14. (Yalnızca önceki rehberi uyguladıysan) eski ayarları geri al
Önceki `UBUNTU-OLLAMA.md` rehberini uyguladıysan Ollama'yı yeniden yalnızca içeriden erişilebilir yapalım:
```bash
sudo systemctl revert ollama
```
```bash
sudo tailscale serve reset
```
```bash
sudo tailscale funnel --bg 8000
```
```bash
sudo ufw delete allow in on tailscale0
```

✅ **Bölüm A tamam.** Elinde iki şey olmalı: **sunucu adresi** (`https://...ts.net`) ve **API anahtarı** (`sk-ev-...`).

---

# BÖLÜM B: iPhone uygulaması (Mac'te, Xcode ile)

> Xcode menülerinin adları sürümden sürüme biraz değişebilir. Ekranın burada anlatılandan farklıysa ekran görüntüsünü gönder, birlikte bulalım.

## B1. Doğru programı kullandığından emin ol
- **Xcode** lazım: Mavi zemin üzerinde çekiç simgesi olan, App Store'da yayıncısı **Apple** olan uygulama.
- **Swift Playgrounds** değil. Turuncu kuş simgeli olan bu uygulamada da "App" seçeneği var ama Product Name gibi alanlar çıkmaz ve bizim kurulum adımlarımız orada çalışmaz.
- Xcode'u App Store'dan indir. Birkaç GB ve 20–60 dakika sürebilir. İndirme bitince **Uygulamalar** klasöründen aç.

**Xcode sürümünü kontrol et:** Üst menüde **Xcode > About Xcode**.
- En az **Xcode 15** gerekir.
- iPhone'undaki iOS sürümü yeni ise (iPhone'da Ayarlar > Genel > Hakkında > iOS Sürümü), Xcode'un da güncel olması gerekir. Eski bir Xcode yeni iOS'lu bir telefona uygulama kuramaz.
- App Store Xcode'u kurmana izin vermiyorsa Mac'inin macOS sürümü eski demektir. Önce **Sistem Ayarları > Genel > Yazılım Güncelleme** ile macOS'u güncelle.

## B2. iOS bileşenini kur (çok önemli)
Xcode ilk açılışta hangi platformları indireceğini sorar. Orada **iOS seçilmemişse**, yeni proje ekranında iOS sekmesi hiç görünmez. Senin yaşadığın sorun büyük ihtimalle bu.

1. Xcode açıkken üst menüden **Xcode > Settings…** (kısayol ⌘,).
2. Açılan penceredeki sekmelerden **Components**'i seç (eski sürümlerde adı **Platforms**).
3. Listede **iOS**'u bul:
   - Yanında **Get** ya da indirme simgesi varsa tıkla ve inmesini bekle (birkaç GB).
   - "Installed" yazıyorsa zaten kurulu.
4. Pencereyi kapat. Xcode'u kapatıp yeniden açmak garanti olur.

## B3. Apple ID'ni Xcode'a ekle
1. **Xcode > Settings…** > **Accounts** sekmesi.
2. Sol alttaki **+** > **Apple Account** (veya **Apple ID**) > **Continue**.
3. Apple ID e-postan ve şifrenle giriş yap. Ücretsiz hesap yeterli.
4. Listede adın ve altında **"Personal Team"** görünmeli.

## B3b. Kolay yol: Projeyi GitHub'dan klonla (önerilen)
Uygulama GitHub'da hazır bir Xcode projesi olarak duruyor: **https://github.com/mustafaozkn/SesliNot**
Bu yolla dosya sürüklemen gerekmez ve sonraki güncellemeleri tek tıkla alırsın.

1. Xcode'u aç. **"Welcome to Xcode"** penceresinde **Clone Git Repository…**'ye tıkla.
   - Pencere açık değilse: üst menüde **Integrate > Clone…** (eski sürümlerde **Source Control > Clone…**).
2. Üstteki kutuya şu adresi yapıştır ve **Clone**'a bas:
   `https://github.com/mustafaozkn/SesliNot.git`
3. Kaydedilecek yeri seç (ör. **Belgeler**) ve **Clone**'a bas. Proje kendiliğinden açılır.
   - "Trust and Open" / "Güven" diye sorarsa **Trust and Open**'a bas.
4. **Takımını (Team) seç:** Sol paneldeki mavi **SesliNot** simgesi > **TARGETS > SesliNot** > **Signing & Capabilities** sekmesi > **Team** listesinden adını seç ("… (Personal Team)").
   - "Failed to register bundle identifier" hatası çıkarsa **Bundle Identifier**'ın sonuna bir şey ekle, ör. `com.mustafaozkn.SesliNot2`.
5. Bu kadar. Simge, uygulama adı, iOS 17 alt sınırı, mikrofon ve konuşma tanıma izin metinleri, Türkçe dil ayarı ve Siri cümleleri projede **hazır geliyor**.
   **B4, B5, B6'yı ve Bölüm C'nin C1–C3 adımlarını atla, doğrudan B7'ye geç.**

**Sonraki güncellemeleri almak:** Ben depoya yeni kod gönderdiğimde Xcode'da üst menüden **Integrate > Pull…** (⌥⌘X) > **Pull**. Sonra ▶︎ ile telefona yeniden kur. Yeni eklenen dosyalar da kendiliğinden projeye girer.
- Pull, "uncommitted changes" (kaydedilmemiş değişiklikler) yüzünden durursa: Bu genelde Team seçimidir. **Integrate > Commit…** de, açıklamaya "Team" yaz, **Commit**'e bas, sonra tekrar Pull yap.

> GitHub kullanmak istemiyorsan aşağıdaki B4–B6 adımlarıyla projeyi elle de kurabilirsin.

## B4. Yeni projeyi oluştur
1. Xcode'u aç. **"Welcome to Xcode"** penceresinde **Create New Project…**'e tıkla.
   - Bu pencere açılmadıysa üst menüden **File > New > Project…** (kısayol ⇧⌘N).
   - **File > New > File** ya da **Playground** değil, **Project** olmalı.
2. **Şablon seçme penceresi** açılır:
   - Pencerenin **en üstünde yan yana sekmeler** var: `Multiplatform`, `iOS`, `macOS`, `watchOS`, `tvOS`, `visionOS`.
   - **iOS sekmesine tıkla.** iOS sekmesi yoksa B2'ye dön.
   - Altındaki **Application** başlığı altında **App** simgesine **bir kez** tıkla, mavi çerçeveyle seçilsin.
   - Sağ alttaki **Next** butonuna bas.
3. **"Choose options for your new project"** penceresi açılır. Alanları şöyle doldur:

   | Alan | Ne yazacağın / seçeceğin |
   |---|---|
   | **Product Name** | `SesliNot` (boşluksuz; ekranda görünen ad sonra ayarlanacak) |
   | **Team** | Açılır listeden adın ("… (Personal Team)"). "None" yazıyorsa B3'ü yap. |
   | **Organization Identifier** | `com.mustafa` gibi bir şey (küçük harf, Türkçe karakter yok) |
   | **Bundle Identifier** | Kendiliğinden dolar (`com.mustafa.SesliNot`), dokunma |
   | **Interface** | **SwiftUI** |
   | **Language** | **Swift** |
   | **Testing System** | **None** |
   | **Storage** | **None** |

   Bazı sürümlerde Storage yerine **"Use Core Data"** ya da **"Include Tests"** kutucukları olabilir. Hepsinin işaretini kaldır.
4. **Next** butonuna bas. Projeyi kaydedeceğin yeri seç, örneğin **Masaüstü** ya da **Belgeler**. "Create Git repository on my Mac" kutusu işaretli kalabilir. **Create** butonuna bas.

**Xcode penceresini tanı:**
- **Solda (Navigator):** Proje dosyaların. En üstte mavi **SesliNot** proje simgesi, altında **SesliNot** klasörü. Bu panel görünmüyorsa ⌘1'e bas ya da sol üstteki kenar çubuğu butonuna tıkla.
- **Ortada:** Kod ya da ayar ekranı.
- **Üstte ortada:** Hangi cihaza kurulacağını seçtiğin menü, örneğin "iPhone 16 Pro".
- **Sol üstte:** ▶︎ (Run) ve ■ (Stop) butonları.

> Yanlışlıkla **Multiplatform** sekmesinden App seçtiysen, ya da Product Name penceresi hiç çıkmadan proje açıldıysa: o projeyi kapat (File > Close Project) ve B4'ü baştan yap.

## B5. Hazır dosyaları sil, uygulamanın dosyalarını ekle
**1. Xcode'un oluşturduğu örnek dosyaları sil:**
- Soldaki **SesliNot** klasörünü aç (yanındaki ok).
- **`ContentView.swift`** ve **`SesliNotApp.swift`** dosyalarını seç. İkisini birden seçmek için ⌘ basılı tutarak tıkla.
- Sağ tık > **Delete** > **Move to Trash**.
- `Item.swift` diye bir dosya varsa onu da sil.
- **`Assets.xcassets`** dosyasına dokunma.

**2. Zip'i Mac'te aç:**
- `SesliNot.zip`'e çift tıkla.
- Açılan `SesliNot` klasörünün içinde bir **`SesliNot`** klasörü daha var. İçinde `SesliNotApp.swift`, `Models`, `Services`, `Views`, `Intents` duruyor.

**3. Dosyaları Xcode'a ekle:**
- Finder'da `SesliNotApp.swift` dosyasını ve `Models`, `Services`, `Views` klasörlerini seç (⌘ ile çoklu seçim).
- **`Intents` klasörünü şimdilik seçme**, onu Bölüm C'de ekleyeceğiz.
- Seçtiklerini sürükleyip Xcode'un sol panelindeki **SesliNot** klasörünün **üstüne** bırak.
- Bir seçenek penceresi açılır. Xcode sürümüne göre seçenekler biraz farklıdır; şunları seç:
  - **Copy items if needed** ✓ ya da **Action: Copy files to destination**
  - **Create groups** (ya da "Groups: Create groups")
  - **Targets / Add to targets: SesliNot** ✓
- **Finish** butonuna bas.

Sol panelde şu yapıyı görmelisin:
```
SesliNot (mavi proje simgesi)
└── SesliNot
    ├── Assets.xcassets
    ├── SesliNotApp.swift
    ├── Models
    ├── Services
    └── Views
```

**Kontrol:** ⌘B ile derle. Üstteki durum çubuğunda **"Build Succeeded"** çıkmalı. Hata çıkarsa B9'a bak.

## B6. Uygulama ayarları
1. Sol paneldeki en üstteki **mavi SesliNot proje simgesine** tıkla.
2. Ortadaki ekranın solunda küçük bir liste var: **PROJECT** altında `SesliNot`, **TARGETS** altında `SesliNot`. **TARGETS > SesliNot**'u seç.
   - Bu liste görünmüyorsa ortadaki ekranın sol üst köşesindeki küçük kenar çubuğu simgesine tıkla.
3. Ortadaki ekranın üstünde sekmeler var: **General**, **Signing & Capabilities**, **Resource Tags**, **Info**, **Build Settings**…

**General sekmesi:**
- **Supported Destinations:** Listede iPhone dışında **iPad**, **Mac**, **Apple Vision** satırları varsa her birini seçip altındaki **−** ile kaldır. Sadece **iPhone** kalsın.
- **Minimum Deployments:** **iOS** yanındaki sürümü **17.0** yap.
- **Identity > Display Name:** `Sesli Not` yaz. Telefonda ve Siri'de görünen ad bu olacak.

**Info sekmesi (mikrofon ve konuşma tanıma izinleri):**
1. **Custom iOS Target Properties** tablosunda herhangi bir satırın üstüne gel. Satırın yanında küçük bir **+** belirir, ona tıkla.
2. Yeni satırın **Key** kısmına `Privacy - Microphone` yazmaya başla, listeden **Privacy - Microphone Usage Description**'ı seç.
3. **Value** sütununa çift tıklayıp şunu yaz:
   `Sesli Not, söylediklerini kaydedip yazıya çevirmek için mikrofonu kullanır.`
4. Aynı şekilde bir satır daha ekle: **Privacy - Speech Recognition Usage Description**. Değeri:
   `Konuşmanı yazıya çevirmek için Apple konuşma tanıma kullanılır. Mümkün olduğunda tanıma cihaz üzerinde yapılır.`

Bu iki satır eksik kalırsa uygulama kayıt butonuna basınca **kapanır**.

**Signing & Capabilities sekmesi:**
- **Automatically manage signing** ✓
- **Team:** adın ("Personal Team").
- Kırmızı bir hata görürsen:
  - **"Failed to register bundle identifier" / "not available"**: General'deki Bundle Identifier'ın sonuna bir şey ekle, ör. `com.mustafa.SesliNot2`.
  - **"No devices"**: B7'de iPhone'u bağlayınca kendiliğinden düzelir.

## B7. iPhone'u hazırla (bir kez)
1. iPhone'u **kabloyla** Mac'e bağla ve telefonun kilidini aç.
2. Telefonda **"Bu bilgisayara güvenilsin mi?"** sorulursa **Güven**'e dokun ve telefon şifreni gir.
3. Xcode'da üst ortadaki cihaz menüsüne tıkla. **iOS Device** başlığı altında kendi iPhone'unu seç.
   - Yanında "Preparing…" ya da "Copying shared cache" yazıyorsa bitmesini bekle, ilk seferde birkaç dakika sürebilir.
   - iPhone'un hiç görünmüyorsa **Window > Devices and Simulators** penceresini aç ve telefonun orada görünüp görünmediğine bak.
4. **Geliştirici Modu'nu aç:** iPhone'da **Ayarlar > Gizlilik ve Güvenlik**, en alta in, **Geliştirici Modu**'nu aç. Telefon yeniden başlar; açılınca çıkan uyarıda **Aç**'a dokun ve şifreni gir.
   - Geliştirici Modu seçeneği listede yoksa önce B8'deki gibi bir kez ▶︎ Run dene. Seçenek ondan sonra ortaya çıkar.

## B8. Çalıştır
1. Xcode'da sol üstteki **▶︎** butonuna bas (kısayol ⌘R).
2. Mac **"codesign wants to access key…"** diye şifre sorarsa **Mac'inin giriş şifresini** yaz ve **Always Allow**'a bas. Birkaç kez sorabilir.
3. Telefonda **"Güvenilmeyen Geliştirici"** uyarısı çıkarsa:
   - iPhone'da **Ayarlar > Genel > VPN ve Cihaz Yönetimi**'ne gir.
   - **Geliştirici Uygulaması** altında Apple ID'ne dokun ve **Güven** de.
   - Xcode'da tekrar ▶︎'ya bas.
4. Uygulama telefonda açılır. Xcode'daki ■ ile durdurduktan sonra da telefonda kalır, simgesine dokunarak açabilirsin.

## B9. Derleme hatası çıkarsa
- Hatalar Xcode'un solundaki **⚠︎ / ⓧ** sekmesinde (Issue Navigator, ⌘5) listelenir.
- Hatanın üstüne sağ tıkla > **Copy**, ya da ekran görüntüsü al, ve bana gönder.
- Sık görülenler:
  - **"Cannot find 'X' in scope"**: Bir dosya projeye eklenmemiş. B5'teki ekleme adımını kontrol et; dosyanın sağdaki **File Inspector**'da (⌥⌘1) **Target Membership: SesliNot** ✓ olmalı.
  - **"Invalid redeclaration of 'SesliNotApp'" / "'main' attribute…"**: Xcode'un kendi `SesliNotApp.swift` dosyası silinmemiş. B5'in ilk adımını yap.
  - **"iOS 17.0 or newer"**: B6'daki Minimum Deployments ayarı 17.0 olmalı.

## B10. Uygulamayı sunucuya bağla
Sesli Not'u aç, sağ üstteki ⚙︎ simgesine dokun:
1. **Düzenleme:** Ev sunucusu
2. **Sunucu adresi:** A10'daki `https://...ts.net` adresi
3. **API anahtarı:** A7'deki `sk-ev-...` anahtarı, sonra **Anahtarı kaydet** (anahtar Keychain'de saklanır)
4. **Bağlantıyı test et:** "Sunucu ✓, API anahtarı ✓, Model (Ollama) ✓, Kuyrukta 0 not" görmelisin.

## B11. Dene
Ana ekrandaki kırmızı mikrofona bas, mikrofon ve konuşma tanıma izinlerini ver, konuş ve **Durdur ve kaydet**'e bas.

**Test listesi:**
- [ ] Konuşurken metin canlı görünüyor mu?
- [ ] Not listede önce "Sırada" / "Düzenleniyor", sonra düzenlenmiş haliyle geliyor mu?
- [ ] Not alıp uygulamayı **hemen kapat**, 1 dakika sonra aç: not düzenlenmiş olarak geliyor mu? (Düzenlemeyi bilgisayar yaptı.)
- [ ] Detayda Düzenlenmiş/Ham geçişi, kopyala, paylaş, yeniden düzenle ve sil çalışıyor mu?
- [ ] **Uçak modunda** not al: "Gönderilecek" olarak görünüyor mu? Uçak modunu kapatınca gönderilip düzenleniyor mu?
- [ ] Listeyi aşağı çekince (yenile) eşitleniyor mu?

> Kayıt ekranında "çevrimiçi tanıma" yazıyorsa Türkçe konuşma tanıma Apple'ın sunucusunda yapılıyor demektir. Bu durumda internet gerekir; çalışma şekli değişmez.

---

# BÖLÜM C: Siri ve CarPlay

## C1. Intent'i ekle
Zip'teki `Intents` klasörünü B5'teki gibi Xcode'daki **SesliNot** klasörünün üstüne sürükle (Copy items ✓, Create groups, target ✓). ⌘B ile derle.

## C2. Türkçe dili ekle
Siri cümlelerinin Türkçe tanınması için:
- Mavi proje simgesi > bu sefer **PROJECT** altında **SesliNot**'u seç > **Info** sekmesi > **Localizations** > **+** > **Turkish (tr)** > Finish.

## C3. Siri cümleleri için String Catalog
1. **File > New > File from Template…** > **String Catalog** > adı tam olarak **`AppShortcuts`** olsun > Create.
2. ⌘B ile derle.
3. `AppShortcuts.xcstrings` dosyasını aç, soldaki listede **Turkish**'i seç. Her Siri cümlesinin Türkçe karşılığına **aynı cümleyi** yaz; cümleler zaten Türkçe. "Not ekle" başlığı için de aynısını yap.

> **Hatırlatıcı cümleleri:** `AppShortcuts.xcstrings` içinde "hatırlatıcı kur" cümleleri ve "Hatırlatıcı kur" başlığı da listelenir. Onlara da aynı şekilde aynı Türkçe metni yaz.

## C4. Kur ve dene
1. Xcode'dan ▶︎ ile yeniden kur.
2. iPhone'da **Ayarlar > Siri** bölümünde Siri dilinin **Türkçe** olduğundan emin ol. **Ayarlar > Uygulamalar > Sesli Not > Siri** bölümünde Siri açık olsun.
3. "**Hey Siri, Sesli Not'a not ekle**" de. Siri "Ne eklemek istersin?" diye sorar, notunu söylersin, Siri "Not kaydedildi" der.
   - Komut ilk birkaç dakika tanınmayabilir, sistemin kaydetmesi biraz sürer.
   - Arabada CarPlay bağlıyken de aynı cümle çalışır.

> **Siri ile alınan notlar:** Siri notu telefona kaydedip birkaç saniyede bilgisayara gönderir ve "Not kaydedildi" der; düzenlemeyi beklemez. Bilgisayar notu sen arabadayken düzenler, uygulamayı açtığında hazır gelir. O an internet yoksa not telefonda bekler, uygulamayı açınca gönderilir.

---

# BÖLÜM D: Sunucuyu kendi başka uygulamalarından kullanmak

Sunucu **OpenAI uyumlu** bir API sunuyor. "OpenAI uyumlu / özel base URL" ayarı olan uygulama ve kütüphaneler şu bilgilerle doğrudan bağlanır:

| Ayar | Değer |
|---|---|
| Base URL | `https://BILGISAYARADI.tailXXXX.ts.net/v1` |
| API key | Bu uygulama için ayrı bir anahtar: `python3 manage_keys.py add diger-app --sadece-sohbet` (`--sadece-sohbet` ile bu anahtar **notlarını göremez**) |
| Model | `default` (config.env'deki model) ya da `ollama list` çıktısındaki bir ad |

**curl ile:**
```bash
curl https://BILGISAYARADI.tailXXXX.ts.net/v1/chat/completions -H "Authorization: Bearer ANAHTAR" -H "Content-Type: application/json" -d '{"model":"default","messages":[{"role":"user","content":"Merhaba"}]}'
```

**Python (openai kütüphanesi) ile:**
```python
from openai import OpenAI
client = OpenAI(base_url="https://BILGISAYARADI.tailXXXX.ts.net/v1", api_key="ANAHTAR")
r = client.chat.completions.create(model="default", messages=[{"role": "user", "content": "Merhaba"}])
print(r.choices[0].message.content)
```

**Hazır not düzenleme:** Başka bir uygulamadan da `POST /notes/edit` adresine `{"text": "..."}` gönderip Sesli Not'taki aynı düzenlemeyi alabilirsin.

> Ekran kartı tek olduğu için istekler sırayla işlenir. Her anahtara dakikada en fazla 60 istek hakkı tanınır; bu sınırı `config.env` dosyasındaki `RATE_PER_MIN` ile değiştirebilirsin.

---

# BÖLÜM E: Bakım

| Ne yapmak istiyorsun | Komut / yer |
|---|---|
| Sunucu günlüğünü görmek | `journalctl -u sesli-ai -n 50` (canlı izlemek için `-f`) |
| Ollama günlüğünü görmek | `journalctl -u ollama -n 50` |
| Sunucuyu yeniden başlatmak | `sudo systemctl restart sesli-ai` |
| Modeli değiştirmek | `~/sesli-ai/config.env` → `DEFAULT_MODEL`, sonra restart |
| Düzenleme talimatlarını değiştirmek | `~/sesli-ai/prompts.py`, sonra restart. **iPhone'u yeniden derlemek gerekmez.** |
| Anahtar iptali / yeni anahtar | `python3 manage_keys.py revoke AD` / `add AD` |
| Ollama'yı güncellemek | A3'teki kurulum komutunu tekrar çalıştır |
| Sunucu kütüphanelerini güncellemek | `cd ~/sesli-ai && ./install.sh` |
| Funnel durumu | `tailscale funnel status` |
| Kuyruk durumu | `curl -s http://127.0.0.1:8000/health` → `"queue"` bekleyen not sayısı |
| Notları elle yedeklemek | `cp ~/sesli-ai/data/notes.db ~/notes-yedek.db` (otomatik yedekler: `~/sesli-ai/data/backups/`) |
| Yedekten geri dönmek | `sudo systemctl stop sesli-ai`, yedeği `~/sesli-ai/data/notes.db` üzerine kopyala, `sudo systemctl start sesli-ai` |

**iPhone – 7 gün kuralı:** Ücretsiz Apple ID ile kurulan uygulama 7 gün sonra açılmaz. Telefonu Mac'e bağlayıp Xcode'dan ▶︎ demen yeterli, **notların silinmez**. Ücretli geliştirici hesabı (yıllık 99 $) bu süreyi 1 yıla çıkarır.
Window > Devices and Simulators > iPhone'un > **Connect via network** ✓ yaparsan, aynı Wi-Fi'deyken kablosuz da kurabilirsin.

**Notlar nerede?** Asıl kayıt **bilgisayarda** (`~/sesli-ai/data/notes.db`, günlük yedekli). iPhone'da da tam bir kopya durur: internetsiz okuyup arayabilirsin. Uygulamayı silip yeniden kurarsan notların bilgisayardan geri gelir. Silinen not her iki yerden de silinir. Sunucu günlüğüne not içeriği yazılmaz.

> Yedekler aynı diskte durur. Disk arızasına karşı `~/sesli-ai/data/backups/` klasörünü ara ara bir USB belleğe veya buluta kopyalaman iyi olur.

---

# BÖLÜM F: Sorun giderme

| Belirti | Olası neden / çözüm |
|---|---|
| Uygulamada "Sunucuya ulaşılamadı" | Bilgisayar kapalı veya uykuda. `tailscale funnel status` ile Funnel'ı kontrol et. Safari'den `/health` adresini dene. Notların kaybolmaz; bağlantı gelince gönderilir. |
| Not uzun süre "Sırada" | `curl -s http://127.0.0.1:8000/health` ile kuyruğa, `journalctl -u sesli-ai -n 50` ile hatalara bak. Ollama kapalıysa sunucu periyodik olarak tekrar dener. |
| Not "Düzenlenemedi" | Detayda hata yazar. Sorunu giderip "Yeniden düzenle"ye bas. |
| "API anahtarı geçersiz" (401) | Anahtar yanlış kopyalanmış ya da iptal edilmiş. A7 ile yeni anahtar üret. |
| "Model bulunamadı" (404) | `config.env`'deki model adı `ollama list` çıktısındakiyle birebir aynı olmalı. |
| "Ollama'ya ulaşılamadı" | Ollama kapalı: `sudo systemctl restart ollama`. |
| "Yanıt yarıda kesildi" | Not çok uzun. `config.env`'de `NUM_CTX=6144` yap (biraz yavaşlatır). |
| `/health` → `"ollama": false` | `systemctl status ollama` |
| `install.sh` sonunda ✗ | `journalctl -u sesli-ai -n 50` çıktısını incele. |
| Siri komutu tanımıyor | C2 ve C3 adımlarını kontrol et. Kestirmeler uygulamasında "Sesli Not" altında "Not ekle" görünüyor mu? |
| Xcode derleme hatası | Hata mesajını olduğu gibi kopyalayıp sor. |

---

# Güvenlik notları
- Sunucu internete açık ama **anahtarsız hiçbir isteği kabul etmez**. Anahtarı kimseyle paylaşma; şüphelenirsen `revoke` ile iptal et.
- Ollama yalnızca bilgisayarın kendisinden erişilebilir; dışarıya hiçbir zaman doğrudan açma.
- Ubuntu'yu ara ara güncelle: `sudo apt update && sudo apt upgrade -y`
- Funnel'ı tamamen kapatmak istersen: `sudo tailscale funnel reset`

---

# BÖLÜM G: Yazılı not ve hatırlatıcılar

## G1. Neler var?
Ana ekranın altında üç buton var:

| Buton | Ne yapar |
|---|---|
| ⌨︎ (sol) | **Yazarak not ekle.** Yazdığın not, sesli notlar gibi bilgisayara gönderilir ve düzenlenir. |
| 🎤 (orta) | Sesli not (eskisi gibi) |
| 🔔 (sağ) | **Yeni hatırlatıcı** |

Sol üstteki 🔔 simgesi **hatırlatıcı listesini** açar. Listede hatırlatıcıları açıp kapatabilir, dokunarak düzenleyebilir, sola kaydırarak silebilirsin.

**Hatırlatıcı nasıl kurulur:** En üstteki kutuya tek cümle yaz, ya da klavyedeki mikrofona basıp söyle. Alanlar kendiliğinden dolar; kontrol et ve **Kaydet**'e bas. Anlaşılan cümle örnekleri:

| Söylediğin | Sonuç |
|---|---|
| her gün akşam 10.30'da ilacımı iç | Her gün 22:30, "İlacımı iç" |
| her sabah vitamin al | Her gün 09:00 |
| her pazartesi sabah 9 haftalık rapor | Her Pazartesi 09:00 |
| cumaları 17:00 mesai bitti | Her Cuma 17:00 |
| yarın saat 10'da toplantı var diye bildirim at | Yarın 10:00, "Toplantı var" |
| 5 aralıkta saat 2'de annemi ara | 5 Aralık 14:00 |
| cuma akşam 8'de maç var | Bu cuma 20:00 |
| bu akşam çöpü çıkar | Bugün 20:00 |
| 20 dakika sonra fırını kapat | 20 dakika sonra |

- Saat söylemezsen ("yarın dişçi") saati sen seçersin.
- Sadece "sabah / öğlen / akşam / gece" dersen sırasıyla 09:00 / 12:00 / 20:00 / 22:00 olur.
- "saat 3" gibi 1–6 arası saatler öğleden sonra sayılır (15:00). Sabahı istiyorsan "sabah 3" ya da "03:00" de.

**Bildirimleri iPhone kendisi gönderir:** Bilgisayar ya da internet gerekmez, uygulama kapalıyken de gelir. Hatırlatıcılar yalnızca telefonda saklanır, bilgisayara gönderilmez.

**İlk seferde:** Hatırlatıcılar ekranı açıldığında iPhone bildirim izni ister; **İzin Ver**'e dokun. Yanlışlıkla reddettiysen: iPhone **Ayarlar > Uygulamalar > Sesli Not > Bildirimler** bölümünden aç.

**Siri ile:** "**Hey Siri, Sesli Not'ta hatırlatıcı kur**" de. Siri "Neyi, ne zaman hatırlatayım?" diye sorar; "her gün akşam on buçukta ilacımı iç" de. Saat söylemediysen Siri ayrıca saati sorar. Siri'nin hatırlatıcı kurabilmesi için bildirim iznini önce uygulamada bir kez vermiş olman gerekir.

## G2. Uygulamayı daha önce kurduysan: dosyaları güncelle
**Projeyi GitHub'dan klonladıysan (B3b):** Sadece **Integrate > Pull…** yap ve ▶︎ ile kur. Aşağıdakilere gerek yok.

**Elle kurduysan:**
Bu sürümde değişen ya da eklenen dosyalar:

| Klasör | Dosya | Durum |
|---|---|---|
| (kök) | `SesliNotApp.swift` | değişti |
| Models | `Reminder.swift` | **yeni** |
| Services | `SpeechTranscriber.swift`, `NoteSync.swift` | değişti |
| Services | `ReminderParser.swift`, `ReminderScheduler.swift` | **yeni** |
| Views | `ContentView.swift` | değişti |
| Views | `TextNoteView.swift`, `RemindersView.swift`, `ReminderEditView.swift` | **yeni** |
| Intents | `SesliNotShortcuts.swift` | değişti |
| Intents | `AddReminderIntent.swift` | **yeni** |

**En kolay yol: hepsini silip yeniden ekle.**
1. Yeni zip'i aç.
2. Xcode'un sol panelinde **SesliNot** klasörünün içindeki `SesliNotApp.swift` dosyasını ve `Models`, `Services`, `Views`, `Intents` klasörlerini ⌘ ile seç. **`Assets.xcassets`** ile (varsa) **`AppShortcuts.xcstrings`** dosyasını seçme.
3. Sağ tık > **Delete** > **Move to Trash**.
4. Zip'ten çıkan `SesliNot/SesliNot` klasöründeki `SesliNotApp.swift` dosyasını ve `Models`, `Services`, `Views`, `Intents` klasörlerini B5'teki gibi Xcode'a sürükle (Copy ✓, Create groups, target SesliNot ✓).
   - Bölüm C'yi henüz yapmadıysan `Intents` klasörünü yine ekleyebilirsin. Siri'nin Türkçe çalışması için C2 ve C3 adımları gerekir.
5. ⌘B ile derle, sonra ▶︎ ile telefona kur.

> Notların kaybolmaz: Notlar telefonun veritabanında ve bilgisayarında durur, Swift dosyalarını değiştirmek onlara dokunmaz.

## G3. Test listesi
- [ ] ⌨︎ ile yazdığın not listeye geliyor ve düzenleniyor mu?
- [ ] Sesli kayıtta 2–3 saniye durup düşündükten sonra devam edince önceki metin **silinmeden** kalıyor mu?
- [ ] 🔔 ile "2 dakika sonra test" yaz, kaydet, uygulamayı kapat: 2 dakika sonra bildirim geliyor mu?
- [ ] "her gün akşam 10.30'da ilacımı iç" yazınca alanlar Her gün / 22:30 / "İlacımı iç" olarak doluyor mu?
- [ ] Siri: "Sesli Not'ta hatırlatıcı kur" çalışıyor mu?

## G4. Son tarih ve nota bağlı hatırlatıcılar
Bir notu aç; başlığın altında **Son tarih ve hatırlatıcılar** kutusu var.

**Son tarih ekle:**
1. **Son tarih ekle**'ye dokun.
2. Kutuya "cuma 17:00", "yarın akşam" ya da "5 aralık saat 12" gibi yaz, ya da tarihi aşağıdan seç. Saat söylemezsen 18:00 olur.
3. **Ne zaman haber verilsin?** bölümünden seç: Son tarihte, 1 saat önce, 3 saat önce, 1 gün önce, 3 gün önce. Varsayılan: son tarihte ve 1 saat önce.
4. **Kaydet**.

- Bildirim "Son tarihe 1 saat kaldı" ya da "Son tarih geldi" başlığıyla ve notun başlığıyla gelir.
- İş bitince **Bu iş bitti**'yi aç. Son tarih bildirimleri ve bu nota bağlı hatırlatıcılar durur. Kapatırsan geri açılır.
- Notta "cuma 17:00'ye kadar bitecek", "yarın teslim" gibi bir ifade varsa uygulama **"Notta son tarih buldum… Ekleyeyim mi?"** diye önerir. Sen dokunmadan hiçbir şey kurulmaz.

**Nota hatırlatıcı ekle:** Aynı kutudaki **Hatırlatıcı ekle**'ye dokun. Metin notun başlığıyla dolu gelir; zamanı seç ya da "yarın sabah 9'da" gibi yaz. İstediğin kadar ekleyebilirsin. Bir hatırlatıcıya dokunarak düzenleyebilir ya da silebilirsin.

**Renkler:** Mavi: zaman var · Turuncu: 24 saatten az kaldı · Kırmızı: süresi geçti · Yeşil: bitti. Not listesinde her notun altında son tarih etiketi görünür.

**Toplu görünüm:** Sol üstteki 🔔'ye dokun. En üstte **Son tarihler** bölümünde bitmemiş işler, en yakın son tarih en üstte olacak şekilde sıralanır. Birine dokununca not açılır.

> Son tarihler ve hatırlatıcılar yalnızca telefonda saklanır. Not silinince ona bağlı hatırlatıcılar ve son tarih bildirimleri de silinir.

---

# BÖLÜM H: Harcamalar (ekstre analizi)

## H1. Neler var?
Uygulamanın altında artık iki sekme var: **Notlar** ve **Harcamalar**.

- **Ekstre yükle:** Bankanın uygulamasından ya da internet şubesinden ekstreyi **PDF, Excel (xlsx/xls) veya CSV** olarak indir. Hangi banka olduğu önemli değil; banka adı ekstreden otomatik bulunur. Kredi kartı ekstresi de hesap hareketi de olur.
- **Aylık analiz:** Bu ay toplam ne harcandı, geçen aya göre fark, kategori grafiği (Market, Yeme-içme, Akaryakıt, Fatura…), en çok harcanan yerler ve kısa yorumlar.
- **Abonelikler ve düzenli ödemeler:** Her ay aynı yere giden ödemeler (Netflix, Turkcell, spor salonu…) otomatik bulunur.
- **Taksitler:** "3/6" gibi taksitli işlemlerden kalan taksitler ve önümüzdeki aylarda ödenecek tutarlar.
- **Uyarılar:** Aynı gün aynı yere iki kez çekilen tutar, normalden çok büyük harcama.
- **Elle / Siri ile harcama:** "markete 450 lira verdim" yaz ya da söyle.
- **Bütçe:** Kategori başına aylık bütçe koy; %80'ine ve tamamına ulaşınca bildirim gelir.

> **Gizlilik:** Ekstre dosyası yalnızca senin bilgisayarına gider (`~/sesli-ai/data/statements/`), oradaki Qwen modeliyle okunur. İnternette başka bir yere gönderilmez. Analiz verisi `~/sesli-ai/data/finance.db` dosyasındadır ve notlar gibi her gün yedeklenir.

## H2. Önce bilgisayardaki sunucuyu güncelle (bir kez)
Ubuntu'da Terminal'i aç ve sırayla çalıştır:

```bash
cd ~ && rm -rf SesliNot-guncel && git clone --depth 1 https://github.com/mustafaozkn/SesliNot.git SesliNot-guncel
```

```bash
cp ~/SesliNot-guncel/server/*.py ~/SesliNot-guncel/server/requirements.txt ~/sesli-ai/
```

```bash
~/sesli-ai/.venv/bin/pip install -r ~/sesli-ai/requirements.txt
```

```bash
sudo systemctl restart sesli-ai
```

```bash
journalctl -u sesli-ai -n 20 --no-pager
```

Son komutta hata görmemelisin. `config.env`, `keys.json` ve notların bu işlemden etkilenmez.

> `git` yoksa: `sudo apt install -y git`

## H3. iPhone uygulamasını güncelle
Xcode'da **Integrate > Pull…** yap, sonra ▶︎ ile telefona kur.

Yeni dosyalar: `Models/PendingExpense.swift`, `Services/FinanceAPI.swift`, `ExpenseParser.swift`, `ExpenseSync.swift`, `FinanceStore.swift`, `Views/FinanceView.swift`, `TransactionsView.swift`, `StatementsView.swift`, `AddExpenseView.swift`, `BudgetsView.swift`, `Intents/AddExpenseIntent.swift`, `Services/IncomingStatements.swift` ve proje klasöründe `Config/Info.plist` (Paylaş menüsü için). Projeyi GitHub'dan klonladıysan bunlar kendiliğinden gelir.

## H4. Kullanım
**Ekstre yükleme:**
1. Banka uygulamasında kredi kartı ekstresini ya da **dönem içi işlemleri** PDF/Excel olarak paylaş (paylaş simgesi: kutudan çıkan ok).
2. Açılan listede **Sesli Not**'a dokun. Uygulama açılır, Harcamalar > Ekstreler ekranına geçer ve dosyayı kendiliğinden bilgisayara gönderir.
   - Listede Sesli Not yoksa: uygulama sırasını sağa kaydır, en sondaki **Diğer**'e dokun ve Sesli Not'u bul. Orada **Düzenle** ile Sesli Not'u öne de alabilirsin.
   - Diğer yol: dosyayı **Dosyalar'a Kaydet**, sonra Sesli Not > **Harcamalar** > **Ekstre yükle** > **Dosyalardan ekstre seç**.
3. Listede "Bilgisayar okuyor ve sınıflıyor…" yazar. Ekran kartında bu birkaç saniye ile birkaç dakika sürer. Bitince banka adı, tarih aralığı ve işlem sayısı görünür.
4. Aynı ekstreyi ikinci kez yüklersen işlemler iki kez sayılmaz.
5. Okunamayan bir ekstrede kırmızı hata görünür. Sola kaydırıp **Yeniden oku** diyebilir ya da bankadan başka biçimde (ör. PDF yerine Excel) indirip deneyebilirsin. Şifreli PDF okunamaz.

**Ekstre ve dönem içi ayrı tutulur:**
- Kartının **dönem içi işlemlerini** istediğin sıklıkla paylaş (ör. haftada bir). Bunlar "Dönem içi" (mor) olarak kaydedilir ve Harcamalar'da hemen görünür.
- Ay sonunda **ekstre** kesilince onu da paylaş. "Ekstre" (yeşil) olarak kaydedilir; o döneme ait dönem içi kayıtların yerini alır. Aynı harcama iki kez sayılmaz.
- Dönem içinde görünüp ekstrede olmayan harcama (iptal edilmiş) kendiliğinden düşer. Kesim tarihine birkaç gün kala yapılan ve ekstrede olmayan harcamalar bir sonraki ekstreye kalmış olabileceği için silinmez.
- Hangisinin ekstre olduğu belgedeki "hesap kesim tarihi", "son ödeme tarihi" ve "dönem borcu" yazılarından anlaşılır. Yanlış anlaşılırsa Ekstreler ekranında satırı **sağa kaydır** > **Ekstre say** / **Dönem içi say**.
- Bir ekstreyi silersen yerini aldığı dönem içi kayıtlar geri gelir.
- Ekstreler ekranında belgeler ay ay listelenir. Aynı bankanın birden fazla kartı varsa kartın son 4 hanesiyle ayrılır.

**Ekstre dönemi görünümü:** Harcamalar ekranının üstündeki **Takvim ayı / Ekstre dönemi** seçicisinden **Ekstre dönemi**'ni seç:
- **Açık dönem:** Son ekstreden bu yana o karta yapılan harcamalar (dönem içi listelerinden).
- **Kesilmiş ekstreler:** Her ekstrenin tarih aralığı, dönem borcu, asgari ödeme ve son ödeme tarihi. Dokununca o ekstrenin işlemleri açılır.
- Her ekstrenin altında: **bu ekstreyle biten taksitler** (son taksiti bu ekstrede olanlar, ör. "Teknosa · 6/6"), **devam eden taksitler** (sonraki ekstrelere geçecek aylık tutar) ve o kartta çekilen **abonelikler**.
- Ana ekrandaki **Abonelikler** ve **Taksitler** listelerinde her satırın altında hangi karttan çekildiği yazar.
- Son ödeme tarihinden **2 gün önce** ve **son gün** sabah 10'da bildirim gelir (bildirim izni verdiysen).

**Kart kart harcama:** Takvim ayı görünümünde **Kartlara ve hesaplara göre** bölümü o ay hangi karttan / hesaptan ne kadar harcadığını gösterir. Dokununca o kartın o ayki işlemleri açılır. Elle ve Siri ile eklenenler ayrı satırda görünür.

**Ödemeler (borcu ödeyince):** Alttaki **Ödeme** düğmesi (ya da Ekstre dönemi görünümünde ekstreyi **sağa kaydır > Ödedim**):
- **Kart borcu:** Listeden ekstreyi seç (ör. "Garanti BBVA · Kasım ekstresi"). **Kalanın tamamı** ya da **Asgari** düğmesi tutarı doldurur, istersen kendin yaz. **Nereden ödedin** kısmına hangi hesaptan ödediğini yaz (ör. "Halkbank vadesiz"); bir kez yazdığın sonra düğme olarak çıkar. Ekstrede "ödenen / kalan" görünür. Tamamı ödenince "Ödendi" yazar ve son ödeme bildirimi kapanır. Kart borcu ödemesi harcama sayılmaz; harcamalar zaten ekstrede.
- **Başka bir şey (kira, kredi, fatura):** "Başka bir şey"i seç, neye ödediğini yaz. **Harcamalara da ekle** açıksa o ayın harcamalarına da eklenir (kira, aidat gibi); başka bir borcu kapatıyorsan kapat.
- Takvim ayı görünümünde **"Aralık ayında yaptığın ödemeler"** bölümü o ay neye, ne kadar, nereden ödediğini listeler. Yanlış girdiysen sola kaydırıp sil.

**Kategori düzeltme:** Bir kategoriye ya da **⋯ > Tüm işlemler**'e gir, yanlış sınıflanmış işleme dokun ve doğru kategoriyi seç. Aynı yerdeki tüm işlemler o kategoriye geçer, sonraki ekstrelerde de öyle sınıflanır.

**Elle harcama:** **Harcama ekle** > üstteki kutuya "dün benzine 1.250 TL" yaz (ya da klavyedeki mikrofonla söyle). Tutar, açıklama ve tarih dolar. Kategori "Otomatik" kalırsa bilgisayar belirler.

**Siri ile:** "**Hey Siri, Sesli Not'a harcama ekle**" → Siri "Ne harcadın?" diye sorar → "markete 450 lira". İnternet yoksa telefona kaydedilir, uygulama açılınca gönderilir.

**Bütçe:** **⋯ > Bütçeler**, istediğin kategorilere aylık tutar yaz, **Kaydet**. Bildirim izni ilk seferde istenir.

**Ay değiştirme:** Sol üstteki ay adına dokun.

## H5. Test listesi
- [ ] H2'deki son komutta hata yok mu?
- [ ] Bir PDF ekstre yükledim; banka adı doğru çıktı ve işlemler geldi mi?
- [ ] Aynı ekstreyi tekrar yükledim; "0 yeni" yazıyor mu?
- [ ] Yanlış kategoriyi düzelttim; aynı yerdeki diğer işlemler de değişti mi?
- [ ] "markete 450 lira" yazınca tutar 450, açıklama "Markete" oldu mu?
- [ ] Siri: "Sesli Not'a harcama ekle" çalışıyor mu?
- [ ] Küçük bir bütçe koyunca bildirim geldi mi?
- [ ] Takvim ayında kartlar ayrı ayrı görünüyor mu?
- [ ] Bir ekstreye ödeme girdim; "ödenen / kalan" doğru mu?

> Bankaların ekstre biçimleri çok farklı. Bir ekstre yanlış ya da eksik okunursa bana hangi banka olduğunu ve hata mesajını yaz (dosyanın kendisini paylaşma).
