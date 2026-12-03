"""Banka ekstrelerini (PDF, Excel, CSV) işlem listesine çevirir.

Her bankanın düzeni farklı olduğu için tek bir kalıba bağlı değildir:
- Tablo dosyalarında (xlsx, xls, csv, bankaların "xls" adıyla verdiği HTML tabloları) başlık satırını
  ("Tarih", "Açıklama", "Tutar", "Borç", "Alacak" ...) bulup sütunları ona göre eşler.
- PDF'lerde her satırda "tarih ... açıklama ... tutar" kalıbını arar.
- Bu yollarla işlem bulunamazsa ham metni döndürür; app tarafı modele (Qwen) okutur.

Tutar yönü: Döndürülen `amount` her zaman "paranın çıkışı" yönündedir:
pozitif = harcama / para çıkışı, negatif = iade / ödeme / gelen para.
"""

from __future__ import annotations

import csv
import hashlib
import io
import re
import threading
import unicodedata
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta
from decimal import Decimal, InvalidOperation
from html.parser import HTMLParser

# ---------------------------------------------------------------- Veri tipleri


@dataclass
class RawTxn:
    date: date
    description: str
    amount: Decimal  # pozitif = para çıkışı (harcama), negatif = para girişi (iade/ödeme/gelir)
    inst_no: int | None = None
    inst_total: int | None = None
    hint: str | None = None  # bankanın ekstrede verdiği bölüm başlığından kategori ("Akaryakıt", "Cafe & Restaurant")


@dataclass
class ParseResult:
    bank: str | None
    kind: str | None  # "card" (kredi kartı) | "account" (banka hesabı) | None
    txns: list[RawTxn] = field(default_factory=list)
    text: str = ""  # ham metin (model ile okuma ve banka tespiti için)
    error: str | None = None
    # Kredi kartı belgeleri: "statement" (kesin ekstre) | "interim" (dönem içi işlemler) | "account" | None
    doc_type: str | None = None
    card_last4: str | None = None
    cutoff_date: date | None = None   # hesap kesim tarihi
    due_date: date | None = None      # son ödeme tarihi
    statement_total: Decimal | None = None  # dönem borcu
    min_payment: Decimal | None = None      # asgari ödeme


class StatementError(Exception):
    pass


# ---------------------------------------------------------------- Yardımcılar

_TR_MAP = str.maketrans("çğıöşüÇĞİÖŞÜâîûÂÎÛ", "cgiosuCGIOSUaiuAIU")


def ascii_fold(text: str) -> str:
    """'Açıklama İŞLEM' -> 'aciklama islem' (karşılaştırma için)."""
    text = text.translate(_TR_MAP)
    text = unicodedata.normalize("NFKD", text).encode("ascii", "ignore").decode()
    return text.lower()


_MONTHS = {
    "oca": 1, "sub": 2, "mar": 3, "nis": 4, "may": 5, "haz": 6,
    "tem": 7, "agu": 8, "eyl": 9, "eki": 10, "kas": 11, "ara": 12,
    "jan": 1, "feb": 2, "apr": 4, "jun": 6, "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
}

_DATE_NUM = re.compile(r"^(\d{1,2})[./-](\d{1,2})[./-](\d{2,4})$")
_DATE_ISO = re.compile(r"^(\d{4})-(\d{1,2})-(\d{1,2})")
_DATE_TEXT = re.compile(r"^(\d{1,2})\s+([a-z]{3})[a-z]*\.?\s+(\d{4})$")


def parse_date(value) -> date | None:
    if isinstance(value, datetime):
        return value.date()
    if isinstance(value, date):
        return value
    if value is None:
        return None
    s = str(value).strip()
    if not s:
        return None
    s = s.split()[0] if _DATE_NUM.match(s.split()[0]) else s  # "03.12.2026 14:22" -> tarih kısmı
    try:
        if m := _DATE_NUM.match(s):
            d, mo, y = int(m[1]), int(m[2]), int(m[3])
            if y < 100:
                y += 2000
            return date(y, mo, d)
        if m := _DATE_ISO.match(s):
            return date(int(m[1]), int(m[2]), int(m[3]))
        if m := _DATE_TEXT.match(ascii_fold(s)):
            month = _MONTHS.get(m[2])
            if month:
                return date(int(m[3]), month, int(m[1]))
    except ValueError:
        return None
    return None


_AMOUNT_CLEAN = re.compile(r"(tl|try|₺|usd|eur|\s)", re.IGNORECASE)


def parse_amount(value) -> Decimal | None:
    """'1.234,56' '-45,90' '45,90-' '1,234.56' '+12' '₺ 99,99' -> Decimal"""
    if value is None or isinstance(value, bool):
        return None
    if isinstance(value, (int, float)):
        return Decimal(str(round(float(value), 2)))
    s = _AMOUNT_CLEAN.sub("", str(value))
    if not s:
        return None
    negative = False
    if s.startswith("(") and s.endswith(")"):
        negative, s = True, s[1:-1]
    if s.endswith("-"):
        negative, s = True, s[:-1]
    if s.startswith("-"):
        negative, s = not negative, s[1:]
    elif s.startswith("+"):
        s = s[1:]
    if not re.fullmatch(r"[\d.,]+", s) or not re.search(r"\d", s):
        return None
    if "," in s and "." in s:
        if s.rfind(",") > s.rfind("."):
            s = s.replace(".", "").replace(",", ".")
        else:
            s = s.replace(",", "")
    elif "," in s:
        head, _, tail = s.rpartition(",")
        s = s.replace(",", ".") if len(tail) in (1, 2) and "," not in head else s.replace(",", "")
    elif "." in s:
        head, _, tail = s.rpartition(".")
        if len(tail) == 3 and head:  # 1.234 -> binlik ayıracı
            s = s.replace(".", "")
        elif "." in head:
            s = head.replace(".", "") + "." + tail
    try:
        result = Decimal(s)
    except InvalidOperation:
        return None
    return -result if negative else result


_INSTALLMENT = [
    re.compile(r"\b(\d{1,2})\s*/\s*(\d{1,2})\s*\.?\s*(?:taksit|tks|tk)\w*", re.IGNORECASE),
    re.compile(r"\b(?:taksit|tks)\w*\s*:?\s*(\d{1,2})\s*/\s*(\d{1,2})\b", re.IGNORECASE),
    re.compile(r"\((\d{1,2})\s*/\s*(\d{1,2})\)"),
    re.compile(r"\s(\d{1,2})/(\d{1,2})\s*$"),
]


def split_installment(description: str) -> tuple[str, int | None, int | None]:
    """'TEKNOSA 2/6 TAKSIT' -> ('TEKNOSA', 2, 6)"""
    for pattern in _INSTALLMENT:
        m = pattern.search(description)
        if m:
            n, total = int(m[1]), int(m[2])
            if 1 <= n <= total <= 48 and total >= 2:
                cleaned = (description[: m.start()] + " " + description[m.end():]).strip()
                return re.sub(r"\s{2,}", " ", cleaned), n, total
    return description, None, None


# ---------------------------------------------------------------- Banka ve ekstre türü

_BANKS = [
    ("garanti", "Garanti BBVA"), ("bonus", "Garanti BBVA"),
    ("is bankasi", "İş Bankası"), ("isbank", "İş Bankası"), ("maximum", "İş Bankası"),
    ("yapi kredi", "Yapı Kredi"), ("yapikredi", "Yapı Kredi"), ("worldcard", "Yapı Kredi"),
    ("akbank", "Akbank"), ("axess", "Akbank"), ("wings", "Akbank"),
    ("ziraat", "Ziraat Bankası"), ("bankkart", "Ziraat Bankası"),
    ("halkbank", "Halkbank"), ("paraf", "Halkbank"),
    ("vakifbank", "VakıfBank"), ("vakif katilim", "Vakıf Katılım"),
    ("enpara", "Enpara"), ("qnb", "QNB"), ("finansbank", "QNB"), ("cardfinans", "QNB"),
    ("denizbank", "DenizBank"), ("teb ", "TEB"), ("ing bank", "ING"), ("hsbc", "HSBC"),
    ("kuveyt turk", "Kuveyt Türk"), ("albaraka", "Albaraka"), ("sekerbank", "Şekerbank"),
    ("fibabanka", "Fibabanka"), ("odeabank", "Odeabank"), ("turkiye finans", "Türkiye Finans"),
    ("papara", "Papara"), ("ininal", "ininal"), ("midas", "Midas"), ("colendi", "Colendi"),
    ("tosla", "Tosla"), ("param ", "Param"),
]


def detect_bank(text: str, filename: str = "") -> str | None:
    hay = ascii_fold(f" {filename} {text[:20000]} ")
    for needle, name in _BANKS:
        if needle in hay:
            return name
    return None


def detect_kind(text: str) -> str | None:
    t = ascii_fold(text[:20000])
    card = sum(k in t for k in ("kredi karti", "son odeme tarihi", "donem borcu", "asgari", "kart limiti", "hesap kesim"))
    account = sum(k in t for k in ("bakiye", "iban", "hesap hareketleri", "hesap ozeti", "vadesiz"))
    if card > account:
        return "card"
    if account > card:
        return "account"
    return None


# Toplam / özet satırları işlem değildir.
_SUMMARY_WORDS = (
    "donem borcu", "onceki donem", "asgari", "toplam", "bakiye", "devreden", "limit", "son odeme",
    "hesap kesim", "kullanilabilir", "faiz orani", "ekstre borcu", "gecen donem", "yeni donem",
)


def _is_summary(description: str) -> bool:
    d = ascii_fold(description)
    return any(w in d for w in _SUMMARY_WORDS) and len(d) < 60


# ---------------------------------------------------------------- Tablo dosyaları


class _HTMLTable(HTMLParser):
    """Bankaların '.xls' adıyla verdiği HTML tablolarını okur."""

    def __init__(self) -> None:
        super().__init__()
        self.rows: list[list[str]] = []
        self._row: list[str] | None = None
        self._cell: list[str] | None = None

    def handle_starttag(self, tag, attrs):
        if tag == "tr":
            self._row = []
        elif tag in ("td", "th") and self._row is not None:
            self._cell = []
        elif tag == "br" and self._cell is not None:
            self._cell.append(" ")

    def handle_endtag(self, tag):
        if tag in ("td", "th") and self._row is not None and self._cell is not None:
            self._row.append(re.sub(r"\s+", " ", "".join(self._cell)).strip())
            self._cell = None
        elif tag == "tr" and self._row is not None:
            if any(c for c in self._row):
                self.rows.append(self._row)
            self._row = None

    def handle_data(self, data):
        if self._cell is not None:
            self._cell.append(data)


def _decode_text(data: bytes) -> str:
    for enc in ("utf-8-sig", "cp1254", "iso-8859-9", "latin-1"):
        try:
            return data.decode(enc)
        except UnicodeDecodeError:
            continue
    return data.decode("utf-8", "ignore")


def read_rows(filename: str, data: bytes) -> list[list]:
    name = filename.lower()
    head = data[:2048].lstrip().lower()
    if head.startswith(b"<") or b"<table" in head or b"<html" in head:
        parser = _HTMLTable()
        parser.feed(_decode_text(data))
        return parser.rows
    if data[:4] == b"PK\x03\x04":  # xlsx
        import openpyxl

        wb = openpyxl.load_workbook(io.BytesIO(data), read_only=True, data_only=True)
        rows: list[list] = []
        for ws in wb.worksheets:
            for row in ws.iter_rows(values_only=True):
                if any(c not in (None, "") for c in row):
                    rows.append(list(row))
        return rows
    if data[:8] == b"\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1":  # eski xls
        import xlrd

        book = xlrd.open_workbook(file_contents=data)
        rows = []
        for sheet in book.sheets():
            for r in range(sheet.nrows):
                values = []
                for c in range(sheet.ncols):
                    cell = sheet.cell(r, c)
                    if cell.ctype == xlrd.XL_CELL_DATE:
                        values.append(xlrd.xldate.xldate_as_datetime(cell.value, book.datemode))
                    else:
                        values.append(cell.value)
                if any(v not in (None, "") for v in values):
                    rows.append(values)
        return rows
    # CSV / TXT
    text = _decode_text(data)
    sample = text[:5000]
    try:
        dialect = csv.Sniffer().sniff(sample, delimiters=";,\t|")
    except csv.Error:
        dialect = csv.excel
        dialect.delimiter = ";" if sample.count(";") > sample.count(",") else ","
    return [row for row in csv.reader(io.StringIO(text), dialect) if any(c.strip() for c in row)]


_H_DATE = ("islem tarihi", "tarih", "date")
_H_DESC = ("aciklama", "islem detay", "isyeri", "uye isyeri", "detay", "description", "islem", "hareket")
_H_AMOUNT = ("islem tutari", "tutar", "amount", "tl tutar", "tutari")
_H_DEBIT = ("borc", "cikan", "harcama")
_H_CREDIT = ("alacak", "giren", "yatan")
_H_BALANCE = ("bakiye", "balance")
_H_INST = ("taksit",)


def _cell_text(value) -> str:
    if value is None:
        return ""
    if isinstance(value, float) and value.is_integer():
        return str(int(value))
    return str(value).strip()


def _find_col(headers: list[str], keys: tuple[str, ...], exclude: set[int], avoid=()) -> int | None:
    for key in keys:
        for i, h in enumerate(headers):
            if i in exclude or not h:
                continue
            if key in h and not any(a in h for a in avoid):
                return i
    return None


def parse_table(rows: list[list]) -> tuple[list[RawTxn], str | None]:
    """Başlık satırını bulup işlemleri çıkarır. (işlemler, tür) döndürür."""
    header_idx = None
    headers: list[str] = []
    for i, row in enumerate(rows[:60]):
        folded = [ascii_fold(_cell_text(c)) for c in row]
        has_date = any(any(k in h for k in _H_DATE) for h in folded)
        has_amount = any(any(k in h for k in _H_AMOUNT + _H_DEBIT + _H_CREDIT) for h in folded)
        if has_date and has_amount and sum(1 for h in folded if h) >= 3:
            header_idx, headers = i, folded
            break

    if header_idx is None:
        return _parse_table_by_content(rows), None

    used: set[int] = set()
    date_col = _find_col(headers, ("islem tarihi",), used)
    if date_col is None:
        date_col = _find_col(headers, _H_DATE, used, avoid=("valor", "son odeme"))
    if date_col is None:
        date_col = _find_col(headers, _H_DATE, used)
    used.add(date_col)
    balance_col = _find_col(headers, _H_BALANCE, used)
    if balance_col is not None:
        used.add(balance_col)
    amount_col = _find_col(headers, _H_AMOUNT, used, avoid=("bakiye", "puan", "bonus", "doviz", "chip", "taksit tutari"))
    debit_col = credit_col = None
    if amount_col is None:
        debit_col = _find_col(headers, _H_DEBIT, used)
        credit_col = _find_col(headers, _H_CREDIT, used)
    for c in (amount_col, debit_col, credit_col):
        if c is not None:
            used.add(c)
    desc_col = _find_col(headers, _H_DESC, used)
    inst_col = _find_col(headers, _H_INST, used | ({desc_col} if desc_col is not None else set()))

    kind = "account" if balance_col is not None or (debit_col is not None and credit_col is not None) else None
    txns: list[RawTxn] = []
    for row in rows[header_idx + 1:]:
        cells = list(row) + [None] * (len(headers) - len(row))
        d = parse_date(cells[date_col]) if date_col is not None else None
        if d is None:
            continue
        if amount_col is not None:
            amount = parse_amount(cells[amount_col])
        else:
            debit = parse_amount(cells[debit_col]) if debit_col is not None else None
            credit = parse_amount(cells[credit_col]) if credit_col is not None else None
            if debit:
                amount = abs(debit)
            elif credit:
                amount = -abs(credit)
            else:
                amount = None
        if amount is None or amount == 0:
            continue
        desc = _cell_text(cells[desc_col]) if desc_col is not None else ""
        if not desc:
            desc = " ".join(_cell_text(c) for j, c in enumerate(cells) if j not in used and isinstance(c, str))[:120]
        if _is_summary(desc):
            continue
        desc, n, total = split_installment(desc)
        if inst_col is not None and n is None:
            m = re.search(r"(\d{1,2})\s*/\s*(\d{1,2})", _cell_text(cells[inst_col]))
            if m and 1 <= int(m[1]) <= int(m[2]) and int(m[2]) >= 2:
                n, total = int(m[1]), int(m[2])
        txns.append(RawTxn(d, desc.strip(), amount, n, total))

    if amount_col is not None and kind == "account":
        # Hesap dökümünde harcamalar eksi gelir; bizim yönümüzde pozitif olmalı.
        txns = [RawTxn(t.date, t.description, -t.amount, t.inst_no, t.inst_total) for t in txns]
    return txns, kind


def _parse_table_by_content(rows: list[list]) -> list[RawTxn]:
    """Başlık yoksa: tarih içeren ilk hücre, en uzun yazı ve sonraki ilk tutar."""
    txns = []
    for row in rows:
        cells = [c for c in row]
        d_idx = next((i for i, c in enumerate(cells) if parse_date(c)), None)
        if d_idx is None:
            continue
        texts = [(i, _cell_text(c)) for i, c in enumerate(cells) if i != d_idx and isinstance(c, str) and parse_amount(c) is None]
        desc_i, desc = max(texts, key=lambda t: len(t[1]), default=(None, ""))
        amount = None
        for i, c in enumerate(cells):
            if i in (d_idx, desc_i):
                continue
            amount = parse_amount(c)
            if amount is not None and amount != 0:
                break
        if amount is None or not desc or _is_summary(desc):
            continue
        desc, n, total = split_installment(desc)
        txns.append(RawTxn(parse_date(cells[d_idx]), desc, amount, n, total))
    return txns


# ---------------------------------------------------------------- PDF

_AMOUNT_TOKEN = r"[-+]?(?:\d{1,3}(?:[.,]\d{3})+|\d+)[.,]\d{2}\s?-?"
_DATE_PART = r"(?:\d{1,2}[./]\d{1,2}[./]\d{2,4}|\d{1,2}\s+[^\W\d_]{3,9}\.?\s+\d{4})"
_PDF_LINE = re.compile(
    rf"^(?P<date>{_DATE_PART})\s+"
    rf"(?:{_DATE_PART}\s+)?"                      # ikinci tarih (valör) varsa atla
    r"(?P<body>.+)$"
)
_AMOUNT_ANY = re.compile(r"(?<![\d.,])" + _AMOUNT_TOKEN + r"(?:\+(?!\s?\d))?")
# "1.874,75x4=7.499,00 4.Taksit 1.874,75" (Garanti): aylık tutar x taksit sayısı = toplam, kaçıncı taksit
_INSTALLMENT_X = re.compile(r"[\d.,]+\s*[xX]\s*(\d{1,2})\s*=\s*[\d.,]+(?:\s+(\d{1,2})\s*\.?\s*taksit)?", re.IGNORECASE)
_PDF_JUNK = re.compile(r"\bb+o+s+l+u+k+\b", re.IGNORECASE)  # bazı PDF'lerdeki görünmez "boşluk" yazıları
# Tarihsiz faiz / vergi / ücret satırları (kredi kartı ekstresi): "DÖNEM FAİZİ 461,28", "KKDF + BSMV 138,38"
_FEE_LINE = re.compile(
    r"^(donem faizi|akdi faiz|gecikme faizi|nakit avans faizi|kkdf|bsmv|kart ucreti|yillik (?:kart |uyelik )?ucret\w*|"
    r"uyelik ucreti|nakit avans ucreti|hesap isletim ucreti)[a-z +/.]*?\s+([\d.,]+,\d{2})\s*$"
)


def _extract(data: bytes) -> str:
    import pdfplumber

    parts = []
    with pdfplumber.open(io.BytesIO(data)) as pdf:
        for page in pdf.pages[:60]:
            parts.append(page.extract_text(x_tolerance=1.5, y_tolerance=3) or "")
    return "\n".join(parts)


_EBCDIC_LOCK = threading.Lock()
# EBCDIC yazı tipinde Türkçe harflerin düştüğü yerler (Akbank ekstreleri)
_EBCDIC_FIX = str.maketrans({"Þ": "İ", "®": "ş", "¥": "Ş", "^": "ı", "Ð": "ğ", "Ý": "ı", "¡": "ı", "¿": "ş"})


def _extract_ebcdic(data: bytes) -> str:
    """Bazı bankaların PDF'leri harfleri EBCDIC (IBM ana bilgisayar) kodlarıyla saklar ve Unicode eşlemesi
    koymaz; normal okumada metin "(cid:133)¢¢@..." gibi çıkar. Kodları EBCDIC olarak çözer."""
    import pdfminer.pdffont as pf

    classes = [c for c in (pf.PDFFont, pf.PDFSimpleFont, pf.PDFCIDFont) if "to_unichr" in c.__dict__]
    with _EBCDIC_LOCK:
        saved = {c: c.__dict__["to_unichr"] for c in classes}

        def to_unichr(self, cid):
            return bytes([cid]).decode("cp037") if 0 <= cid < 256 else ""

        try:
            for c in classes:
                c.to_unichr = to_unichr
            text = _extract(data)
        finally:
            for c, f in saved.items():
                c.to_unichr = f
    return text.translate(_EBCDIC_FIX)


def _readable(text: str) -> float:
    words = re.findall(r"[A-Za-zÇĞİÖŞÜçğıöşü]{3,}", text)
    return sum(len(w) for w in words) / max(len(text), 1) - text.count("(cid:") * 0.01


def pdf_text(data: bytes) -> str:
    text = _extract(data)
    if text.count("(cid:") >= 20:
        try:
            alt = _extract_ebcdic(data)
            if _readable(alt) > _readable(text) and re.search(r"\d{2}[./]\d{2}[./]\d{4}", alt):
                return alt
        except Exception:
            pass
    return text


def _signed(token: str) -> Decimal | None:
    """Kart ekstresinde sonu '+' olan tutar (ör. ödeme '54.579,00+') karta giren paradır."""
    t = token.strip()
    if t.endswith("+"):
        v = parse_amount(t[:-1])
        return -v if v is not None else None
    return parse_amount(t)


# Bazı bankalar (ör. Garanti) harcamaları sektör başlıkları altında listeler.
_SECTION_HINTS = {
    "akaryakit": "Akaryakıt", "benzin": "Akaryakıt", "cafe & restaurant": "Yeme-içme", "cafe & restoran": "Yeme-içme",
    "restoran": "Yeme-içme", "restaurant": "Yeme-içme", "pastane": "Yeme-içme", "fast food": "Yeme-içme",
    "supermarket": "Market", "market": "Market", "gida": "Market", "giyim": "Giyim", "giyim & aksesuar": "Giyim",
    "elektronik": "Elektronik", "beyaz esya": "Elektronik", "saglik": "Sağlık", "eczane": "Sağlık",
    "kozmetik": "Kişisel bakım", "egitim": "Eğitim", "kirtasiye": "Eğitim", "seyahat": "Seyahat",
    "turizm": "Seyahat", "konaklama": "Seyahat", "havayolu": "Seyahat", "ulasim": "Ulaşım",
    "eglence": "Eğlence", "eglence/sanat": "Eğlence", "mobilya & dekorasyon": "Ev", "yapi market": "Ev",
    "telekomunikasyon": "Fatura", "e-ticaret": "Online alışveriş", "online alisveris": "Online alışveriş",
}


_PAREN = re.compile(r"\([^()]*\)")  # "(8.976,64 TL)", "(orjinal tutar 24.00 $)": toplam / döviz tutarı, işlem tutarı değil
_REMAINING = re.compile(r"[\d.,]+\s*[xX]\s*\d")  # "4.991,53x1": kalan taksitler
_INSTALLMENT_SLASH = re.compile(r"(\d{1,2})\s*/\s*(\d{1,2})\s*\.?\s*taksit", re.IGNORECASE)
_FEE_WORDS = ("faizi", "kkdf", "bsmv", "ucreti", "komisyon")


def _card_amount(body: str) -> tuple[Decimal | None, int, list]:
    """Kart satırında işlem tutarını bulur. (tutar, açıklamanın bittiği yer, tüm tutar eşleşmeleri)"""
    work = body.replace("(-)", "-")                     # Akbank: "28,000.00(-)" = karta giren para
    work = _PAREN.sub(lambda m: " " * len(m[0]), work)  # parantez içleri (uzunluk korunur)
    tokens = list(_AMOUNT_ANY.finditer(work))
    usable = [t for t in tokens
              if not _REMAINING.match(work, t.start())
              and not work[max(0, t.start() - 2):t.start()].strip().endswith("=")]
    pick = usable[-1] if usable else (tokens[-1] if tokens else None)
    first = min([t.start() for t in tokens] + [m.start() for m in _PAREN.finditer(body.replace("(-)", "-"))] or [len(body)])
    return (_signed(pick[0]) if pick else None), first, tokens


def parse_pdf_lines(text: str, kind: str | None = None, cutoff: date | None = None) -> tuple[list[RawTxn], bool]:
    """(işlemler, satırlarda bakiye sütunu var mı)

    Kredi kartında satırın SON tutarı işlem tutarıdır (öncekiler bonus, taksit toplamı vb. olabilir).
    Hesap dökümünde İLK tutar işlem tutarı, sonraki bakiyedir."""
    txns: list[RawTxn] = []
    with_balance = 0
    section: str | None = None
    for raw_line in text.splitlines():
        line = _PDF_JUNK.sub(" ", raw_line)
        line = re.sub(r"\s+", " ", line).strip()
        m = _PDF_LINE.match(line)
        if not m:
            folded = ascii_fold(line)
            if folded in _SECTION_HINTS:
                section = _SECTION_HINTS[folded]
                continue
            if "harcama" in folded or "nakit avans" in folded or "taksit" in folded:
                section = None
            if kind == "card" and cutoff and "%" not in line and (f := _FEE_LINE.match(ascii_fold(line))):
                amount = parse_amount(f[2])
                if amount:
                    txns.append(RawTxn(cutoff, line[: line.rfind(f[2])].strip() or f[1].upper(), amount))
            continue
        d = parse_date(m["date"])
        body = m["body"]
        tokens = list(_AMOUNT_ANY.finditer(body))
        if d is None or not tokens:
            continue
        desc = body[: tokens[0].start()].strip(" -*")
        n = total = None
        if kind == "card":
            amount, cut, _ = _card_amount(body)
            desc = body[:cut].strip(" -*(")
            if ix := _INSTALLMENT_X.search(body):
                total = int(ix[1])
                n = int(ix[2]) if ix[2] else None
            elif isl := _INSTALLMENT_SLASH.search(body):
                a, b = int(isl[1]), int(isl[2])
                n, total = min(a, b), max(a, b)   # Akbank "3/2.taksit" = 3 taksitin 2.'si
            if any(w in ascii_fold(desc) for w in _FEE_WORDS):
                if amount and amount > 0:
                    txns.append(RawTxn(d, desc, amount))
                continue
        else:
            amount = parse_amount(tokens[0][0])
            if len(tokens) > 1:
                with_balance += 1
        if amount is None or amount == 0 or not desc or _is_summary(desc):
            continue
        desc, n2, total2 = split_installment(desc)
        if n is None or total is None or not (1 <= n <= total):
            n, total = (n2, total2) if n2 else (None, None)
        txns.append(RawTxn(d, desc, amount, n, total, section))
    return txns, with_balance > len(txns) / 2 if txns else False


# ---------------------------------------------------------------- Giriş noktası


# ---------------------------------------------------------------- Ekstre bilgileri

_MASKED_CARD = re.compile(
    r"(?<!\d)(?:\d{4}|[*x•]{4})[ -]?(?:\d{2}[*x•]{2}|[*x•]{4})[ -]?[*x•]{4}[ -]?(\d{4})(?!\d)"
)
_LAST4_PHRASES = (
    re.compile(r"(\d{4})\s*(?:ile|ıle)\s*biten"),
    re.compile(r"son\s*4\s*hane(?:si)?\s*[:\-]?\s*(\d{4})"),
    re.compile(r"[*x•]{2,}\s?(\d{4})(?!\d)"),
)
_DATE_TOKEN = re.compile(r"(\d{1,2}[./-]\d{1,2}[./-]\d{2,4}|\d{1,2}\s+[a-z]{3,8}\s+\d{4})")
_MONEY_TOKEN = re.compile(r"-?(?:\d{1,3}(?:[.,]\d{3})+|\d+)[.,]\d{2}")


def _card_last4(folded: str) -> str | None:
    counts: dict[str, int] = {}
    for m in _MASKED_CARD.finditer(folded):
        counts[m[1]] = counts.get(m[1], 0) + 2
    if not counts:
        for rx in _LAST4_PHRASES:
            for m in rx.finditer(folded):
                counts[m[1]] = counts.get(m[1], 0) + 1
            if counts:
                break
    return max(counts, key=counts.get) if counts else None


def _after(folded: str, labels: tuple[str, ...], token: re.Pattern, window: int = 60) -> str | None:
    for label in labels:
        for m in re.finditer(label, folded):
            if v := token.search(folded[m.end():m.end() + window]):
                return v[1] if token.groups else v[0]
    return None


def statement_meta(text: str, kind: str | None) -> dict:
    """Kredi kartı belgesinin ekstre mi, dönem içi işlem listesi mi olduğunu ve özet bilgilerini bulur."""
    folded = ascii_fold(text[:60000])
    meta: dict = {"card_last4": _card_last4(folded)}
    meta["cutoff_date"] = parse_date(_after(folded, ("hesap kesim tarihi", "kesim tarihi", "ekstre tarihi"), _DATE_TOKEN))
    meta["due_date"] = parse_date(_after(folded, ("son odeme tarihi",), _DATE_TOKEN))
    total = _after(folded, ("donem borcu", "toplam borc", "ekstre borcu"), _MONEY_TOKEN)
    minimum = _after(folded, ("asgari odeme tutari", "asgari odeme", "min. odeme tutari", "minimum odeme tutari", "min odeme tutari", "en az odeme tutar"), _MONEY_TOKEN)
    meta["statement_total"] = abs(parse_amount(total)) if total and parse_amount(total) is not None else None
    meta["min_payment"] = abs(parse_amount(minimum)) if minimum and parse_amount(minimum) is not None else None
    if kind == "account":
        meta["doc_type"] = "account"
    elif kind == "card":
        is_final = meta["cutoff_date"] is not None or (meta["due_date"] is not None and meta["statement_total"] is not None)
        # Kesim tarihi henüz gelmediyse dönem kapanmamıştır: bu bir dönem içi listesidir.
        if meta["cutoff_date"] and meta["cutoff_date"] > date.today():
            is_final = False
        meta["doc_type"] = "statement" if is_final else "interim"
    else:
        meta["doc_type"] = None
    return meta


def _with_meta(result: ParseResult) -> ParseResult:
    for k, v in statement_meta(result.text, result.kind).items():
        setattr(result, k, v)
    # Bazı bankalar (ör. Akbank) taksiti ilk alışveriş tarihiyle yazar ("07/03/2026 ... 9/9.taksit").
    # Taksit bu ekstrede ödendiği için ekstre kesim tarihine alınır; yoksa aylık analiz ve dönem aralığı kayar.
    if result.cutoff_date:
        old = result.cutoff_date - timedelta(days=40)
        result.txns = [
            RawTxn(result.cutoff_date, t.description, t.amount, t.inst_no, t.inst_total, t.hint)
            if t.inst_total and t.date < old else t
            for t in result.txns
        ]
    return result


def parse_statement(filename: str, data: bytes) -> ParseResult:
    return _with_meta(_parse_statement(filename, data))


def _parse_statement(filename: str, data: bytes) -> ParseResult:
    if not data:
        raise StatementError("Dosya boş.")
    is_pdf = data[:5] == b"%PDF-" or filename.lower().endswith(".pdf")
    if is_pdf:
        try:
            text = pdf_text(data)
        except Exception as e:  # bozuk / şifreli PDF
            raise StatementError(f"PDF okunamadı (şifreli ya da bozuk olabilir): {e.__class__.__name__}")
        if len(text.strip()) < 40:
            raise StatementError(
                "PDF'te yazı bulunamadı (taranmış görüntü olabilir). Bankadan Excel/CSV ya da e-ekstre PDF'ini indirip dene."
            )
        kind = detect_kind(text)
        cutoff = statement_meta(text, kind)["cutoff_date"] if kind == "card" else None
        txns, with_balance = parse_pdf_lines(text, kind, cutoff)
        if with_balance and kind != "card":
            kind = "account"
        if kind == "account":
            # Hesap dökümünde para çıkışı eksi yazılır.
            negatives = sum(1 for t in txns if t.amount < 0)
            if negatives > len(txns) / 3:
                txns = [RawTxn(t.date, t.description, -t.amount, t.inst_no, t.inst_total) for t in txns]
        return ParseResult(detect_bank(text, filename), kind, txns, text)

    try:
        rows = read_rows(filename, data)
    except Exception as e:
        raise StatementError(f"Dosya okunamadı ({e.__class__.__name__}). PDF, Excel (xlsx/xls) ya da CSV yükle.")
    head = data[:2048].lstrip().lower()
    is_binary_sheet = data[:4] == b"PK\x03\x04" or data[:8] == b"\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1"
    if is_binary_sheet or head.startswith(b"<") or b"<table" in head:
        text = "\n".join(" | ".join(_cell_text(c) for c in row) for row in rows)
    else:
        text = _decode_text(data)  # CSV/TXT: modele dosyanın kendisi gitsin (ayırıcı tahmini bozmasın)
    txns, kind = parse_table(rows)
    kind = kind or detect_kind(text)
    return ParseResult(detect_bank(text, filename), kind, txns, text)


def _compact(text: str) -> str:
    return re.sub(r"[^a-z0-9]", "", ascii_fold(text))[:40]


def fingerprint(t: RawTxn, occurrence: int) -> str:
    key = f"{t.date.isoformat()}|{t.amount:.2f}|{_compact(t.description)}|{t.inst_no}/{t.inst_total}|{occurrence}"
    return hashlib.sha1(key.encode()).hexdigest()


def with_fingerprints(txns: list[RawTxn]) -> list[tuple[RawTxn, str]]:
    """Aynı ekstrede aynı gün aynı tutarda iki gerçek işlem olabilir: sıra numarası eklenir."""
    seen: dict[str, int] = {}
    out = []
    for t in txns:
        base = f"{t.date}|{t.amount:.2f}|{_compact(t.description)}"
        n = seen.get(base, 0)
        seen[base] = n + 1
        out.append((t, fingerprint(t, n)))
    return out


def chunk_text(text: str, size: int = 2500) -> list[str]:
    """Model ile okumak için metni satır sınırlarından böler."""
    chunks, current = [], []
    length = 0
    for line in text.splitlines():
        if not line.strip():
            continue
        if length + len(line) > size and current:
            chunks.append("\n".join(current))
            current, length = [], 0
        current.append(line)
        length += len(line) + 1
    if current:
        chunks.append("\n".join(current))
    return chunks


def amount_appears(text: str, amount: Decimal) -> bool:
    """Modelin bulduğu tutar metinde gerçekten geçiyor mu? (uydurmayı önlemek için)"""
    a = abs(amount).quantize(Decimal("0.01"))
    whole, frac = f"{a:.2f}".split(".")
    with_dots = f"{int(whole):,}".replace(",", ".")
    candidates = {f"{whole},{frac}", f"{with_dots},{frac}", f"{whole}.{frac}", f"{int(whole):,}.{frac}"}
    flat = text.replace(" ", "")
    return any(c in flat for c in candidates)


def recent_cutoff(today: date | None = None) -> date:
    """Çok eski ya da gelecekteki tarihleri ele (yanlış okunmuş satırlar)."""
    return (today or date.today()) - timedelta(days=3 * 366)
