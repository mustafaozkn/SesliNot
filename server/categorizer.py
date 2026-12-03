"""İşlem türü (harcama / iade / kart ödemesi / gelir) ve kategori kuralları."""

from __future__ import annotations

import re

from statement_parser import ascii_fold

CATEGORIES = [
    "Market", "Yeme-içme", "Yemek siparişi", "Ulaşım", "Akaryakıt", "Fatura", "Abonelik",
    "Online alışveriş", "Giyim", "Elektronik", "Sağlık", "Kişisel bakım", "Ev", "Eğitim",
    "Eğlence", "Seyahat", "Kira", "Nakit çekim", "Havale/EFT", "Vergi/Harç", "Banka masrafı",
    "Bağış", "Borç taksiti", "Diğer",
]

# (anahtar kelime, kategori) — açıklamanın ASCII küçük harf halinde aranır. Sıra önemli: ilk eşleşen kazanır.
KEYWORDS: list[tuple[str, str]] = [
    # Kart borcu / nakit avans (önce: "taksitlendir" içinde "taksi" geçiyor)
    ("ekstre taksitlendir", "Borç taksiti"), ("borc taksitlendir", "Borç taksiti"), ("borc erteleme", "Borç taksiti"),
    ("bakiye taksitlendir", "Borç taksiti"), ("nakit avans", "Nakit çekim"), ("taksitli nakit", "Nakit çekim"),
    # Yemek siparişi (marketlerden önce: "getir yemek", "trendyol yemek")
    ("yemeksepeti", "Yemek siparişi"), ("getir yemek", "Yemek siparişi"), ("getiryemek", "Yemek siparişi"),
    ("trendyol yemek", "Yemek siparişi"), ("trendyolyemek", "Yemek siparişi"), ("migros yemek", "Yemek siparişi"),
    # Market
    ("migros", "Market"), ("a101", "Market"), ("bim ", "Market"), ("bim birlesik", "Market"), ("sok market", "Market"),
    ("sok marketler", "Market"), ("carrefour", "Market"), ("macrocenter", "Market"), ("file market", "Market"),
    ("hakmar", "Market"), ("metro gross", "Market"), ("getir", "Market"), ("istegelsin", "Market"),
    ("kim market", "Market"), ("onur market", "Market"), ("bakkal", "Market"), ("manav", "Market"),
    ("kasap", "Market"), ("firin", "Market"), ("ekmek", "Market"), ("tarim kredi", "Market"),
    # Abonelik
    ("amazonprime", "Abonelik"), ("netflix", "Abonelik"), ("spotify", "Abonelik"), ("youtube", "Abonelik"), ("google one", "Abonelik"),
    ("apple.com/bill", "Abonelik"), ("apple.com", "Abonelik"), ("itunes", "Abonelik"), ("icloud", "Abonelik"),
    ("disney", "Abonelik"), ("prime video", "Abonelik"), ("amazon prime", "Abonelik"), ("exxen", "Abonelik"),
    ("blutv", "Abonelik"), ("tabii", "Abonelik"), ("gain ", "Abonelik"), ("tod ", "Abonelik"), ("digiturk", "Abonelik"),
    ("bein", "Abonelik"), ("chatgpt", "Abonelik"), ("openai", "Abonelik"), ("claude.ai", "Abonelik"),
    ("anthropic", "Abonelik"), ("microsoft", "Abonelik"), ("adobe", "Abonelik"), ("dropbox", "Abonelik"),
    ("github", "Abonelik"), ("playstation", "Abonelik"), ("xbox", "Abonelik"), ("steam", "Eğlence"),
    ("storytel", "Abonelik"), ("duolingo", "Abonelik"), ("tailscale", "Abonelik"),
    # Fatura
    ("turkcell", "Fatura"), ("vodafone", "Fatura"), ("turk telekom", "Fatura"), ("turktelekom", "Fatura"),
    ("superonline", "Fatura"), ("turknet", "Fatura"), ("enerjisa", "Fatura"), ("ck enerji", "Fatura"),
    ("elektrik", "Fatura"), ("igdas", "Fatura"), ("dogalgaz", "Fatura"), ("baskentgaz", "Fatura"),
    ("iski", "Fatura"), ("aski", "Fatura"), ("izsu", "Fatura"), ("su idaresi", "Fatura"), ("fatura", "Fatura"),
    ("aidat", "Ev"),
    # Akaryakıt
    ("shell", "Akaryakıt"), ("opet", "Akaryakıt"), ("petrol ofisi", "Akaryakıt"), ("po ", "Akaryakıt"),
    ("bp ", "Akaryakıt"), ("total ", "Akaryakıt"), ("aytemiz", "Akaryakıt"), ("lukoil", "Akaryakıt"),
    ("akaryakit", "Akaryakıt"), ("petrol", "Akaryakıt"), ("tp petrol", "Akaryakıt"),
    # Ulaşım
    ("istanbulkart", "Ulaşım"), ("ankarakart", "Ulaşım"), ("izmirim", "Ulaşım"), ("bitaksi", "Ulaşım"),
    ("uber", "Ulaşım"), ("martı", "Ulaşım"), ("marti ", "Ulaşım"), ("hgs ", "Ulaşım"), ("ogs ", "Ulaşım"),
    ("otopark", "Ulaşım"), ("ispark", "Ulaşım"), ("metro istanbul", "Ulaşım"), ("tcdd", "Ulaşım"),
    ("taksi ", "Ulaşım"), ("otoyol", "Ulaşım"), ("kopru", "Ulaşım"),
    # Seyahat
    ("thy ", "Seyahat"), ("turk hava", "Seyahat"), ("pegasus", "Seyahat"), ("ajet", "Seyahat"),
    ("sunexpress", "Seyahat"), ("obilet", "Seyahat"), ("enuygun", "Seyahat"), ("booking", "Seyahat"),
    ("airbnb", "Seyahat"), ("otel", "Seyahat"), ("hotel", "Seyahat"), ("jolly", "Seyahat"),
    ("etstur", "Seyahat"), ("tatilbudur", "Seyahat"), ("metro turizm", "Seyahat"), ("pamukkale tur", "Seyahat"),
    # Online alışveriş
    ("trendyol", "Online alışveriş"), ("hepsiburada", "Online alışveriş"), ("amazon", "Online alışveriş"),
    ("n11", "Online alışveriş"), ("ciceksepeti", "Online alışveriş"), ("temu", "Online alışveriş"),
    ("aliexpress", "Online alışveriş"), ("shein", "Online alışveriş"), ("pazarama", "Online alışveriş"),
    ("iyzico", "Online alışveriş"),
    # Elektronik
    ("teknosa", "Elektronik"), ("mediamarkt", "Elektronik"), ("media markt", "Elektronik"),
    ("vatan bilgisayar", "Elektronik"), ("apple store", "Elektronik"), ("itopya", "Elektronik"),
    # Giyim
    ("zara", "Giyim"), ("lc waikiki", "Giyim"), ("lcw", "Giyim"), ("koton", "Giyim"), ("defacto", "Giyim"),
    ("mavi ", "Giyim"), ("h&m", "Giyim"), ("hm hennes", "Giyim"), ("boyner", "Giyim"), ("bershka", "Giyim"),
    ("pull&bear", "Giyim"), ("pull and bear", "Giyim"), ("mango", "Giyim"), ("colins", "Giyim"),
    ("flo ", "Giyim"), ("decathlon", "Giyim"), ("nike", "Giyim"), ("adidas", "Giyim"), ("in street", "Giyim"),
    ("network", "Giyim"), ("vakko", "Giyim"), ("beymen", "Giyim"),
    # Yeme-içme
    ("starbucks", "Yeme-içme"), ("kahve dunyasi", "Yeme-içme"), ("cafe", "Yeme-içme"), ("kafe", "Yeme-içme"),
    ("coffee", "Yeme-içme"), ("burger", "Yeme-içme"), ("mcdonald", "Yeme-içme"), ("dominos", "Yeme-içme"),
    ("pizza", "Yeme-içme"), ("restoran", "Yeme-içme"), ("restaurant", "Yeme-içme"), ("lokanta", "Yeme-içme"),
    ("kebap", "Yeme-içme"), ("doner", "Yeme-içme"), ("simit", "Yeme-içme"), ("pastane", "Yeme-içme"),
    ("baklava", "Yeme-içme"), ("kfc", "Yeme-içme"), ("popeyes", "Yeme-içme"), ("nero", "Yeme-içme"),
    ("espresso", "Yeme-içme"), ("big chefs", "Yeme-içme"), ("kofteci", "Yeme-içme"),
    # Sağlık
    ("eczane", "Sağlık"), ("hastane", "Sağlık"), ("hospital", "Sağlık"), ("klinik", "Sağlık"),
    ("acibadem", "Sağlık"), ("medical park", "Sağlık"), ("memorial", "Sağlık"), ("dis hek", "Sağlık"),
    ("optik", "Sağlık"), ("laboratuvar", "Sağlık"),
    # Kişisel bakım
    ("gratis", "Kişisel bakım"), ("watsons", "Kişisel bakım"), ("rossmann", "Kişisel bakım"),
    ("sephora", "Kişisel bakım"), ("kuafor", "Kişisel bakım"), ("berber", "Kişisel bakım"), ("eve shop", "Kişisel bakım"),
    # Ev
    ("ikea", "Ev"), ("koctas", "Ev"), ("bauhaus", "Ev"), ("english home", "Ev"), ("madame coco", "Ev"),
    ("karaca", "Ev"), ("bellona", "Ev"), ("istikbal", "Ev"), ("tekzen", "Ev"), ("hirdavat", "Ev"),
    # Eğitim
    ("udemy", "Eğitim"), ("coursera", "Eğitim"), ("kirtasiye", "Eğitim"), ("kitap", "Eğitim"),
    ("d&r", "Eğitim"), ("idefix", "Eğitim"), ("okul", "Eğitim"), ("universite", "Eğitim"), ("kurs ", "Eğitim"),
    # Eğlence
    ("sinema", "Eğlence"), ("cinemaximum", "Eğlence"), ("paribu cineverse", "Eğlence"), ("biletix", "Eğlence"),
    ("passo", "Eğlence"), ("konser", "Eğlence"), ("tiyatro", "Eğlence"), ("bowling", "Eğlence"),
    # Kira, nakit, havale, vergi, banka masrafı, bağış
    ("kira ", "Kira"), ("kira odeme", "Kira"),
    ("atm ", "Nakit çekim"), ("para cekme", "Nakit çekim"), ("nakit avans", "Nakit çekim"),
    ("havale", "Havale/EFT"), ("eft ", "Havale/EFT"), ("fast ", "Havale/EFT"),
    ("vergi", "Vergi/Harç"), ("gib ", "Vergi/Harç"), ("harci", "Vergi/Harç"), ("noter", "Vergi/Harç"), ("mtv", "Vergi/Harç"),
    ("e-devlet", "Vergi/Harç"), ("trafik ceza", "Vergi/Harç"),
    ("faiz", "Banka masrafı"), ("bsmv", "Banka masrafı"), ("kkdf", "Banka masrafı"), ("kart ucreti", "Banka masrafı"),
    ("yillik ucret", "Banka masrafı"), ("hesap isletim", "Banka masrafı"), ("komisyon", "Banka masrafı"),
    ("ucret", "Banka masrafı"),
    ("losev", "Bağış"), ("tegv", "Bağış"), ("kizilay", "Bağış"), ("afad", "Bağış"), ("bagis", "Bağış"),
]

# Sadece kelimenin tamamıyla eşleşmesi gereken kısa anahtarlar (ör. "po" kelimesi "pos"un içinde geçmesin).
_WORD_ONLY = {
    "po ", "bp ", "bim ", "tod ", "gain ", "mavi ", "flo ", "fast ", "gib ", "marti ", "eft ", "atm ",
    "kira ", "taksi ", "total ", "thy ", "hgs ", "ogs ", "kurs ",
}

_CARD_PAYMENT = (
    "odemeniz icin tesekkur", "odeme tesekkur", "kredi karti odeme", "kredi kartina odeme", "kk odeme",
    "kart odemesi", "kart borcu odeme", "hesaptan odeme", "otomatik odeme talimat", "borc odeme",
    "kredi karti borc", "kartinizin odemesi", "ekstre odeme",
)
_REFUND = ("iade", "iptal", "refund", "geri odeme", "cashback", "chargeback")
_INCOME = ("maas", "maaş", "havale gelen", "eft gelen", "fast gelen", "gelen havale", "gelen eft", "faiz geliri", "kira geliri")


def _contains(text: str, needle: str) -> bool:
    if needle in _WORD_ONLY:
        return re.search(rf"(^|[^a-z0-9]){re.escape(needle.strip())}([^a-z0-9]|$)", text) is not None
    return needle in text


def keyword_category(description: str) -> str | None:
    text = f" {ascii_fold(description)} "
    for needle, category in KEYWORDS:
        if _contains(text, needle):
            return category
    return None


def classify_kind(description: str, amount: float, statement_kind: str | None) -> str:
    """expense | refund | card_payment | income"""
    text = ascii_fold(description)
    if amount > 0:
        if statement_kind == "account" and any(k in text for k in _CARD_PAYMENT):
            return "card_payment"  # kart borcunu hesaptan ödemek: harcama sayılmaz (çift sayım olmasın)
        return "expense"
    if any(k in text for k in _REFUND):
        return "refund"
    if statement_kind == "account" or any(k in text for k in _INCOME):
        return "income"
    if any(k in text for k in _CARD_PAYMENT) or "odeme" in text:
        return "card_payment"
    return "refund"


_NOISE = {
    "tr", "tur", "turkey", "turkiye", "istanbul", "ankara", "izmir", "bursa", "antalya", "kocaeli", "konya",
    "adana", "ist", "nl", "ie", "gb", "us", "lu", "com", "www", "pos", "sanal", "internet", "isyeri",
    "as", "a.s", "ltd", "sti", "san", "tic", "ve", "magaza", "magazalari", "magazacilik", "subesi", "sube",
    "iade", "iptal", "amsterdam", "dublin", "london", "luxembourg", "cork", "san francisco", "usa", "eu",
}


def merchant_key(description: str) -> str:
    """'MIGROS 4521 KADIKOY ISTANBUL TR' -> 'migros kadikoy' (aynı yeri gruplamak için)."""
    text = ascii_fold(description)
    text = re.sub(r"\*+\d*", " ", text)
    tokens = [t for t in re.split(r"[^a-z0-9&]+", text) if t]
    meaningful = [t for t in tokens if not t.isdigit() and t not in _NOISE and len(t) > 1 and not re.fullmatch(r"[a-z]{0,2}\d{4,}[a-z0-9]*", t)]
    return " ".join(meaningful[:2]) or (tokens[0] if tokens else "bilinmiyor")


def merchant_name(description: str) -> str:
    """Ekranda gösterilecek kısa ad: 'Migros Kadikoy'"""
    key = merchant_key(description)
    return " ".join(w.capitalize() for w in key.split())
