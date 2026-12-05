"""Harcamalar: ekstre yükleme, işlemler, kategoriler, analiz, abonelik/taksit takibi, bütçeler.

Uç noktalar (hepsi "notes" izinli anahtar ister)
  POST   /finance/statements               -> ekstre yükle (PDF, xlsx, xls, csv); arka planda okunur
  GET    /finance/statements               -> yüklenen ekstreler ve durumları
  POST   /finance/statements/{id}/reprocess
  PATCH  /finance/statements/{id}          -> {"docType": "statement" | "interim"} (ekstre / dönem içi düzeltme)
  GET    /finance/cycles                   -> kredi kartı ekstre dönemleri + açık (henüz kesilmemiş) dönemler
  DELETE /finance/statements/{id}          -> ekstreyi ve işlemlerini sil
  GET    /finance/summary?month=YYYY-MM    -> aylık analiz (kategoriler, değişim, bütçe, öneriler, uyarılar)
  GET    /finance/transactions?month=&category=&q=
  PATCH  /finance/transactions/{id}        -> kategori düzelt (aynı yerin diğer işlemleri de öğrenir)
  DELETE /finance/transactions/{id}
  POST   /finance/expenses                 -> elle / sesle harcama ekle
  GET    /finance/recurring                -> abonelikler ve düzenli ödemeler
  GET    /finance/installments             -> devam eden taksitler ve önümüzdeki aylar
  GET    /finance/budgets, PUT /finance/budgets
  GET    /finance/categories
  GET    /finance/payments?month=YYYY-MM   -> yapılan ödemeler (kart borcu, kira, kredi...)
  POST   /finance/payments                 -> ödeme kaydet; kart ekstresine bağlanabilir
  DELETE /finance/payments/{id}
"""

from __future__ import annotations

import asyncio
import logging
import os
import re
import statistics
import uuid
from collections import defaultdict
from datetime import date, datetime, timedelta
from decimal import Decimal
from pathlib import Path

from fastapi import APIRouter, HTTPException, Query, Request, UploadFile
from pydantic import BaseModel, Field

from categorizer import CATEGORIES, classify_kind, keyword_category, merchant_key, merchant_name
from finance_db import FinanceDB, now_iso, payment_to_api, statement_to_api, txn_to_api
from llm import LLMError, chat_json
from statement_parser import (
    RawTxn,
    StatementError,
    amount_appears,
    chunk_text,
    parse_date,
    parse_statement,
    recent_cutoff,
    split_installment,
    with_fingerprints,
    _is_summary,
)

log = logging.getLogger("sesli-ai.finance")

BASE_DIR = Path(__file__).resolve().parent
DATA_DIR = Path(os.getenv("DATA_DIR", str(BASE_DIR / "data")))
STATEMENT_DIR = DATA_DIR / "statements"
MAX_STATEMENT_BYTES = int(os.getenv("MAX_STATEMENT_BYTES", str(20 * 1024 * 1024)))
UNCATEGORIZED = "Kategorisiz"

fdb = FinanceDB(DATA_DIR / "finance.db")
wake = asyncio.Event()
router = APIRouter(prefix="/finance")


# ---------------------------------------------------------------- yardımcılar


def tl(amount: float) -> str:
    """12345.6 -> '12.346 TL'"""
    return f"{amount:,.0f}".replace(",", ".") + " TL"


def month_of(d: str) -> str:
    return d[:7]


def add_months(month: str, n: int) -> str:
    y, m = int(month[:4]), int(month[5:7])
    m += n
    y += (m - 1) // 12
    m = (m - 1) % 12 + 1
    return f"{y:04d}-{m:02d}"


def short_date(d: str) -> str:
    months = ["Oca", "Şub", "Mar", "Nis", "May", "Haz", "Tem", "Ağu", "Eyl", "Eki", "Kas", "Ara"]
    return f"{int(d[8:10])} {months[int(d[5:7]) - 1]}"


def _categorize(description: str, kind: str) -> tuple[str | None, str | None]:
    if kind not in ("expense", "refund"):
        return None, None
    key = merchant_key(description)
    rule = fdb.rule(key)
    if rule:
        return rule["category"], "rule"
    category = keyword_category(description)
    if category:
        return category, "keyword"
    return None, None


# ---------------------------------------------------------------- arka plan işçisi

EXTRACT_SYSTEM = (
    "Sen bir banka ekstresi okuyucususun. Verilen metin parçasındaki HER işlem satırını çıkar. "
    "Sadece metinde açıkça yazan işlemleri yaz; tahmin etme, uydurma. Toplam, dönem borcu, asgari ödeme, "
    "limit ve bakiye satırları işlem değildir. Tarihi YYYY-MM-DD yaz. Tutarı sayı olarak yaz: harcama ve para "
    "çıkışı pozitif; ödeme, iade ve gelen para negatif. Taksit varsa '2/6' gibi yaz, yoksa boş bırak."
)
EXTRACT_SCHEMA = {
    "type": "object",
    "properties": {
        "transactions": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "date": {"type": "string"},
                    "description": {"type": "string"},
                    "amount": {"type": "number"},
                    "installment": {"type": "string"},
                },
                "required": ["date", "description", "amount"],
            },
        }
    },
    "required": ["transactions"],
}

CATEGORY_SYSTEM = (
    "Sen bir harcama sınıflandırıcısısın. Türkiye'deki kredi kartı ve banka işlemlerinin işyeri açıklamalarını "
    "verilen kategorilerden TAM OLARAK birine koy. Emin değilsen 'Diğer' seç. Yalnızca JSON döndür."
)
CATEGORY_SCHEMA = {
    "type": "object",
    "properties": {
        "items": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {"index": {"type": "integer"}, "category": {"type": "string", "enum": CATEGORIES}},
                "required": ["index", "category"],
            },
        }
    },
    "required": ["items"],
}


async def extract_with_model(http, text: str) -> list[RawTxn]:
    """Kalıpla okunamayan ekstreler: metni parça parça modele okutur, uydurmaları eler."""
    found: list[RawTxn] = []
    for chunk in chunk_text(text)[:25]:
        try:
            data = await chat_json(http, EXTRACT_SYSTEM, f"Ekstre metni:\n{chunk}", EXTRACT_SCHEMA, "ekstre okuma")
        except LLMError as e:
            log.warning("Model ile ekstre okuma hatası: %s", e.message)
            raise
        for item in data.get("transactions", []):
            d = parse_date(item.get("date"))
            try:
                amount = Decimal(str(item.get("amount"))).quantize(Decimal("0.01"))
            except Exception:
                continue
            desc = str(item.get("description") or "").strip()
            if not d or not desc or amount == 0 or not amount_appears(chunk, amount) or _is_summary(desc):
                continue  # metinde geçmeyen tutar = uydurma, alma
            desc, n, total = split_installment(desc)
            inst = re.match(r"^\s*(\d{1,2})\s*/\s*(\d{1,2})\s*$", str(item.get("installment") or ""))
            if inst and n is None and 1 <= int(inst[1]) <= int(inst[2]) and int(inst[2]) >= 2:
                n, total = int(inst[1]), int(inst[2])
            found.append(RawTxn(d, desc, amount, n, total))
    return found


async def process_statement(http, row) -> None:
    statement_id = row["id"]
    fdb.set_statement(statement_id, status="processing", error=None)
    try:
        data = Path(row["file_path"]).read_bytes()
        result = await asyncio.to_thread(parse_statement, row["filename"], data)
        # Yeniden okuma: önceki sonuçları temizle (devre dışı bıraktığı dönem içi kayıtlar geri gelir).
        fdb.clear_statement_txns(statement_id)
        doc_type = row["doc_type"] if row["doc_type_source"] == "user" and row["doc_type"] else result.doc_type
        if doc_type in ("statement", "interim"):
            result.kind = "card"
        txns = result.txns
        if len(txns) < 3 and len(result.text) > 200:
            log.info("Ekstre %s kalıpla okunamadı (%d işlem), model ile okunuyor", statement_id[:8], len(txns))
            try:
                txns = await extract_with_model(http, result.text) or txns
            except LLMError as e:
                if not txns:
                    raise StatementError(f"Ekstre model ile okunamadı: {e.message}")

        cutoff, latest = recent_cutoff(), date.today() + timedelta(days=60)
        txns = [t for t in txns if cutoff <= t.date <= latest]
        if not txns:
            raise StatementError(
                "Ekstrede işlem bulunamadı. Bankanın uygulamasından Excel/CSV ya da e-ekstre PDF'ini indirip yeniden dene."
            )

        dates = sorted(t.date for t in txns)
        meta = dict(
            bank=result.bank, kind=result.kind, doc_type=doc_type, card_last4=result.card_last4,
            cutoff_date=result.cutoff_date.isoformat() if result.cutoff_date else None,
            due_date=result.due_date.isoformat() if result.due_date else None,
            statement_total=float(result.statement_total) if result.statement_total is not None else None,
            min_payment=float(result.min_payment) if result.min_payment is not None else None,
            period_start=dates[0].isoformat(), period_end=dates[-1].isoformat(),
        )
        fdb.set_statement(statement_id, **meta)
        superseded = 0
        if doc_type == "statement" and result.bank:
            # Kesin ekstre geldi: bu döneme ait dönem içi kayıtların yerini alır.
            final = {"id": statement_id, **meta}
            amounts = [(t.date.isoformat(), abs(float(t.amount))) for t in txns]
            superseded = fdb.supersede(final, amounts)

        new = 0
        for t, fp in with_fingerprints(txns):
            amount = float(t.amount)
            kind = classify_kind(t.description, amount, result.kind)
            category, source = _categorize(t.description, kind)
            if category is None and t.hint and kind in ("expense", "refund"):
                category, source = t.hint, "bank"
            added = fdb.insert_txn(
                statement_id=statement_id,
                date=t.date.isoformat(),
                description=t.description[:200],
                merchant=merchant_name(t.description),
                merchant_key=merchant_key(t.description),
                amount=abs(amount),
                kind=kind,
                category=category,
                category_source=source,
                inst_no=t.inst_no,
                inst_total=t.inst_total,
                source="statement",
                fingerprint=fp,
            )
            new += int(added)
        fdb.set_statement(statement_id, status="done", txn_count=len(txns), new_count=new, processed_at=now_iso())
        if doc_type == "interim" and result.bank:
            # Daha önce yüklenmiş kesin ekstrelerin dönemine düşen kayıtlar hemen devre dışı kalır.
            for final in fdb.same_card_statements(result.bank, result.card_last4, "statement", statement_id):
                amounts = [(r["date"], r["amount"]) for r in fdb.q(
                    "SELECT date, amount FROM transactions WHERE statement_id = ?", (final["id"],))]
                superseded += fdb.supersede(final, amounts)
        log.info("Ekstre %s okundu: %d işlem (%d yeni, %d dönem içi kayıt ekstreye devredildi), banka=%s, tür=%s",
                 statement_id[:8], len(txns), new, superseded, result.bank, doc_type)
    except StatementError as e:
        fdb.set_statement(statement_id, status="failed", error=str(e), processed_at=now_iso())
    except LLMError as e:
        fdb.set_statement(statement_id, status="failed", error=e.message, processed_at=now_iso())
    except Exception:
        log.exception("Ekstre %s işlenirken beklenmeyen hata", statement_id[:8])
        fdb.set_statement(statement_id, status="failed", error="Sunucuda beklenmeyen hata", processed_at=now_iso())


async def categorize_batch(http) -> bool:
    """Kategorisiz işyerlerini modele sınıflandırtır. Bir şey yaptıysa True."""
    rows = fdb.uncategorized(25)
    if not rows:
        return False
    lines = "\n".join(f"{i}: {r['description'][:80]}" for i, r in enumerate(rows))
    user = f"Kategoriler: {', '.join(CATEGORIES)}\n\nİşyerleri:\n{lines}"
    data = await chat_json(http, CATEGORY_SYSTEM, user, CATEGORY_SCHEMA, "kategori bulma")
    answered = {}
    for item in data.get("items", []):
        idx, category = item.get("index"), item.get("category")
        if isinstance(idx, int) and 0 <= idx < len(rows) and category in CATEGORIES:
            answered[idx] = category
    for i, r in enumerate(rows):
        category = answered.get(i, "Diğer")  # yanıtsız kalan tekrar tekrar sorulmasın
        fdb.set_rule(r["merchant_key"], category, "ai")
        fdb.apply_rule(r["merchant_key"], category, "ai")
    log.info("%d işyeri kategorize edildi", len(rows))
    return True


async def worker(app) -> None:
    stuck = fdb.reset_stuck()
    if stuck:
        log.info("%d yarıda kalmış ekstre yeniden sıraya alındı", stuck)
    while True:
        pause = 300.0
        try:
            row = fdb.next_statement()
            if row:
                await process_statement(app.state.http, row)
                continue
            if await categorize_batch(app.state.http):
                continue
        except LLMError as e:
            log.warning("Kategorizasyon bekletildi: %s", e.message)
            pause = 60.0
        except asyncio.CancelledError:
            raise
        except Exception:
            log.exception("Harcama işçisinde beklenmeyen hata")
            pause = 60.0
        wake.clear()
        try:
            await asyncio.wait_for(wake.wait(), pause)
        except asyncio.TimeoutError:
            pass


# ---------------------------------------------------------------- analiz


def _expense_rows(month_from: str, month_to: str) -> list:
    return fdb.q(
        """SELECT * FROM active_txns WHERE kind IN ('expense', 'refund')
           AND substr(date, 1, 7) BETWEEN ? AND ?""",
        (month_from, month_to),
    )


def _net(rows) -> float:
    return sum(r["amount"] if r["kind"] == "expense" else -r["amount"] for r in rows)


def source_labels() -> dict[str | None, str]:
    """Ekstre id → "Garanti BBVA •1234" / "Akbank hesabı". Elle eklenenler (None) → "Elle".
    Kart numarası bilinmeyen dönem içi liste, o bankanın bilinen tek kartına yazılır."""
    known: dict[str, set] = defaultdict(set)
    sts = fdb.q("SELECT id, bank, card_last4, kind, doc_type FROM statements")
    for s in sts:
        if s["bank"] and s["card_last4"]:
            known[s["bank"]].add(s["card_last4"])
    out: dict[str | None, str] = {None: "Elle eklenen"}
    for s in sts:
        if s["doc_type"] in ("statement", "interim") or s["kind"] == "card":
            last4 = s["card_last4"]
            if last4 is None and len(known[s["bank"]]) == 1:
                last4 = next(iter(known[s["bank"]]))
            out[s["id"]] = _card_label(s["bank"], last4)
        else:
            out[s["id"]] = f"{s['bank'] or 'Banka'} hesabı"
    return out


def recurring_payments() -> list[dict]:
    latest = fdb.one("SELECT MAX(date) AS d FROM active_txns")
    if not latest or not latest["d"]:
        return []
    end = latest["d"]
    start_month = add_months(month_of(end), -5)
    rows = fdb.q(
        """SELECT * FROM active_txns WHERE kind = 'expense' AND inst_no IS NULL
           AND substr(date, 1, 7) >= ? ORDER BY date""",
        (start_month,),
    )
    by_key: dict[str, list] = defaultdict(list)
    for r in rows:
        by_key[r["merchant_key"]].append(r)
    labels = source_labels()
    end_date = date.fromisoformat(end)
    result = []
    for key, items in by_key.items():
        per_month: dict[str, float] = defaultdict(float)
        for r in items:
            per_month[month_of(r["date"])] += r["amount"]
        if len(per_month) < 2:
            continue
        span = (date.fromisoformat(items[-1]["date"]) - date.fromisoformat(items[0]["date"])).days
        if span < 25:
            continue  # ör. 30 Ekim ve 8 Kasım: iki ay ama düzenli ödeme değil
        category = items[-1]["category"]
        totals = list(per_month.values())
        steady = max(totals) <= min(totals) * 1.35 and len(items) <= len(per_month) * 1.5
        if not (steady or category in ("Abonelik", "Fatura")):
            continue
        last = items[-1]
        last_date = date.fromisoformat(last["date"])
        if (end_date - last_date).days > 45:
            continue  # artık devam etmiyor
        nxt = add_months(month_of(last["date"]), 1)
        day = min(last_date.day, 28)
        result.append({
            "merchant": last["merchant"],
            "merchantKey": key,
            "card": labels.get(last["statement_id"], "Elle eklenen"),
            "category": category,
            "amount": round(totals[-1] if len(items) > len(per_month) else last["amount"], 2),
            "averageAmount": round(statistics.mean(totals), 2),
            "months": len(per_month),
            "lastDate": last["date"],
            "nextDate": f"{nxt}-{day:02d}",
        })
    result.sort(key=lambda x: -x["amount"])
    return result


def installment_plans() -> dict:
    rows = fdb.q("SELECT * FROM active_txns WHERE kind = 'expense' AND inst_total IS NOT NULL")
    labels = source_labels()
    groups: dict[tuple, dict] = {}
    for r in rows:
        key = (r["merchant_key"], round(r["amount"], 2), r["inst_total"], labels.get(r["statement_id"]))
        if key not in groups or r["inst_no"] > groups[key]["inst_no"]:
            groups[key] = dict(r)
    this_month = date.today().strftime("%Y-%m")
    plans, schedule = [], defaultdict(float)
    for r in groups.values():
        remaining = r["inst_total"] - r["inst_no"]
        if remaining <= 0:
            continue
        months = [add_months(month_of(r["date"]), k) for k in range(1, remaining + 1)]
        future = [m for m in months if m >= this_month]
        for m in future:
            schedule[m] += r["amount"]
        plans.append({
            "merchant": r["merchant"],
            "card": labels.get(r["statement_id"], "Elle eklenen"),
            "category": r["category"],
            "amount": round(r["amount"], 2),
            "paid": r["inst_no"],
            "total": r["inst_total"],
            "remaining": remaining,
            "remainingAmount": round(remaining * r["amount"], 2),
            "lastDate": r["date"],
            "endMonth": months[-1],
        })
    plans.sort(key=lambda p: -p["remainingAmount"])
    return {
        "plans": plans,
        "schedule": [{"month": m, "amount": round(a, 2)} for m, a in sorted(schedule.items())][:12],
        "totalRemaining": round(sum(p["remainingAmount"] for p in plans), 2),
    }


def _warnings(month_rows: list, month: str) -> list[str]:
    out: list[str] = []
    expenses = sorted((r for r in month_rows if r["kind"] == "expense"), key=lambda r: r["date"])
    seen: set[str] = set()
    for i, a in enumerate(expenses):
        for b in expenses[i + 1:]:
            da, db_ = date.fromisoformat(a["date"]), date.fromisoformat(b["date"])
            if (db_ - da).days > 1:
                break
            if (a["merchant_key"] == b["merchant_key"] and abs(a["amount"] - b["amount"]) < 0.01
                    and a["inst_no"] is None and a["amount"] >= 100 and a["id"] not in seen):
                seen.update((a["id"], b["id"]))
                out.append(
                    f"{a['merchant']}: {tl(a['amount'])} iki kez çekilmiş görünüyor "
                    f"({short_date(a['date'])}, {short_date(b['date'])}). Çift çekim olabilir, kontrol et."
                )
    history = [r["amount"] for r in _expense_rows(add_months(month, -3), month) if r["kind"] == "expense"]
    if len(history) >= 10:
        median = statistics.median(history)
        big = [r for r in expenses if r["amount"] >= max(3000, median * 8) and r["inst_no"] is None
               and r["category"] not in ("Kira", "Vergi/Harç")]
        for r in sorted(big, key=lambda r: -r["amount"])[:3]:
            out.append(f"Büyük harcama: {r['merchant']} {tl(r['amount'])} ({short_date(r['date'])}).")
    return out[:6]


def build_summary(month: str | None) -> dict:
    months = [r["m"] for r in fdb.q(
        "SELECT DISTINCT substr(date, 1, 7) AS m FROM active_txns ORDER BY m DESC")]
    if not month:
        month = months[0] if months else date.today().strftime("%Y-%m")
    prev = add_months(month, -1)

    rows = _expense_rows(month, month)
    prev_rows = _expense_rows(prev, prev)
    income = fdb.one(
        "SELECT COALESCE(SUM(amount), 0) AS s FROM active_txns WHERE kind = 'income' AND substr(date, 1, 7) = ?",
        (month,),
    )["s"]
    coverage = fdb.one("SELECT MIN(date) AS a, MAX(date) AS b FROM active_txns WHERE substr(date, 1, 7) = ?", (month,))

    def by_category(rs) -> dict[str, tuple[float, int]]:
        acc: dict[str, list] = defaultdict(lambda: [0.0, 0])
        for r in rs:
            cat = r["category"] or UNCATEGORIZED
            acc[cat][0] += r["amount"] if r["kind"] == "expense" else -r["amount"]
            acc[cat][1] += 1
        return {k: (v[0], v[1]) for k, v in acc.items()}

    cur, old = by_category(rows), by_category(prev_rows)

    def covered_days(m: str) -> int:
        row = fdb.one("SELECT MIN(date) AS a, MAX(date) AS b FROM active_txns WHERE substr(date, 1, 7) = ?", (m,))
        if not row or not row["a"]:
            return 0
        return (date.fromisoformat(row["b"]) - date.fromisoformat(row["a"])).days + 1

    # Geçen ayın verisi azsa (ör. sadece birkaç günü olan bir ekstre) karşılaştırma yanıltıcı olur.
    comparable = covered_days(prev) >= 20
    budgets = fdb.budgets()
    total, prev_total = _net(rows), _net(prev_rows)
    categories = []
    for cat in sorted(set(cur) | set(budgets), key=lambda c: -cur.get(c, (0, 0))[0]):
        amount, count = cur.get(cat, (0.0, 0))
        categories.append({
            "category": cat,
            "amount": round(amount, 2),
            "count": count,
            "previous": round(old.get(cat, (0.0, 0))[0], 2),
            "budget": budgets.get(cat),
            "share": round(amount / total, 4) if total > 0 else 0,
        })

    merchants: dict[str, list] = defaultdict(lambda: [0.0, 0, ""])
    for r in rows:
        m = merchants[r["merchant_key"]]
        m[0] += r["amount"] if r["kind"] == "expense" else -r["amount"]
        m[1] += 1
        m[2] = r["merchant"]
    top = sorted(merchants.values(), key=lambda m: -m[0])[:5]

    recurring = recurring_payments()
    installments = installment_plans()
    insights: list[str] = []
    if total > 0:
        if prev_total > 0 and comparable:
            change = (total - prev_total) / prev_total * 100
            word = "fazla" if change >= 0 else "az"
            insights.append(
                f"Bu ay toplam {tl(total)} harcadın; geçen aydan %{abs(change):.0f} {word} "
                f"({'+' if change >= 0 else '-'}{tl(abs(total - prev_total))})."
            )
        else:
            insights.append(f"Bu ay toplam {tl(total)} harcadın.")
        real = [c for c in categories if c["category"] != UNCATEGORIZED and c["amount"] > 0]
        if real:
            c = real[0]
            insights.append(f"En çok {c['category']} için harcadın: {tl(c['amount'])} (toplamın %{c['share'] * 100:.0f}'i).")
        if prev_total > 0 and not comparable:
            insights.append("Geçen ayın verisi eksik olduğu için aylar karşılaştırılmadı. Önceki ayın ekstresini de yükleyebilirsin.")
        changes = []
        for c in categories if comparable else []:
            if c["previous"] > 0 and c["category"] != UNCATEGORIZED:
                diff = c["amount"] - c["previous"]
                pct = diff / c["previous"] * 100
                if abs(diff) >= 500 and abs(pct) >= 30:
                    changes.append((abs(diff), c["category"], pct, diff))
        for _, cat, pct, diff in sorted(changes, reverse=True)[:3]:
            verb = "arttı" if diff > 0 else "azaldı"
            insights.append(f"{cat} geçen aya göre %{abs(pct):.0f} {verb} ({'+' if diff > 0 else '-'}{tl(abs(diff))}).")
    for c in categories:
        if c["budget"]:
            ratio = c["amount"] / c["budget"]
            if ratio >= 1:
                insights.append(f"{c['category']} bütçesini aştın: {tl(c['amount'])} / {tl(c['budget'])}.")
            elif ratio >= 0.8:
                insights.append(f"{c['category']} bütçesinin %{ratio * 100:.0f}'ini kullandın.")
    if recurring:
        insights.append(f"Abonelik ve düzenli ödemelerin ayda yaklaşık {tl(sum(r['amount'] for r in recurring))}.")
    next_month = add_months(date.today().strftime("%Y-%m"), 1)
    upcoming = next((s["amount"] for s in installments["schedule"] if s["month"] == next_month), 0)
    if upcoming:
        insights.append(f"Önümüzdeki ay {tl(upcoming)} taksit ödemen var.")

    paid = fdb.one("SELECT COALESCE(SUM(amount), 0) AS s FROM payments WHERE substr(date, 1, 7) = ?", (month,))["s"]
    statuses = fdb.one(
        "SELECT SUM(status IN ('queued', 'processing')) AS pending FROM statements")
    uncategorized = fdb.one(
        "SELECT COUNT(*) AS n FROM active_txns WHERE category IS NULL AND kind IN ('expense', 'refund')")
    return {
        "month": month,
        "months": months,
        "total": round(total, 2),
        "previousTotal": round(prev_total, 2),
        "previousComparable": comparable,
        "income": round(income, 2),
        "transactionCount": len(rows),
        "coverageFrom": coverage["a"] if coverage else None,
        "coverageTo": coverage["b"] if coverage else None,
        "categories": categories,
        "topMerchants": [{"merchant": m[2], "amount": round(m[0], 2), "count": m[1]} for m in top],
        "insights": insights,
        "warnings": _warnings(rows, month),
        "recurringTotal": round(sum(r["amount"] for r in recurring), 2),
        "upcomingInstallments": round(upcoming, 2),
        "pendingStatements": int(statuses["pending"] or 0) if statuses else 0,
        "uncategorized": uncategorized["n"] if uncategorized else 0,
        "sources": spending_by_source(month, total),
        "paymentsTotal": round(paid, 2),
    }


def spending_by_source(month: str, total: float) -> list[dict]:
    """Ayın harcamaları kart kart / hesap hesap. Kart numarası bilinmeyen dönem içi liste,
    o bankanın bilinen tek kartına sayılır."""
    rows = fdb.q(
        """SELECT t.amount, t.kind, s.bank, s.card_last4, s.kind AS skind, s.doc_type
           FROM active_txns t LEFT JOIN statements s ON s.id = t.statement_id
           WHERE t.kind IN ('expense', 'refund') AND substr(t.date, 1, 7) = ?""",
        (month,),
    )
    known: dict[str, set] = defaultdict(set)
    for r in fdb.q("SELECT DISTINCT bank, card_last4 FROM statements WHERE bank IS NOT NULL AND card_last4 IS NOT NULL"):
        known[r["bank"]].add(r["card_last4"])

    groups: dict[tuple, list] = {}
    for r in rows:
        if r["bank"] is None and r["skind"] is None and r["doc_type"] is None:
            key = ("manual", None, None)
        elif r["doc_type"] in ("statement", "interim") or r["skind"] == "card":
            last4 = r["card_last4"]
            if last4 is None and len(known[r["bank"]]) == 1:
                last4 = next(iter(known[r["bank"]]))
            key = ("card", r["bank"], last4)
        else:
            key = ("account", r["bank"], None)
        g = groups.setdefault(key, [0.0, 0])
        g[0] += r["amount"] if r["kind"] == "expense" else -r["amount"]
        g[1] += 1

    out = []
    for (kind, bank, last4), (amount, count) in groups.items():
        if kind == "manual":
            label = "Elle / sesle eklenen"
        elif kind == "card":
            label = _card_label(bank, last4)
        else:
            label = f"{bank or 'Banka'} hesabı"
        out.append({
            "label": label,
            "type": kind,
            "bank": bank,
            "cardLast4": last4,
            "amount": round(amount, 2),
            "count": count,
            "share": round(amount / total, 4) if total > 0 else 0,
        })
    out.sort(key=lambda g: -g["amount"])
    return out


# ---------------------------------------------------------------- uç noktalar


@router.get("/categories")
async def categories():
    return {"categories": CATEGORIES}


_ALLOWED_EXT = {".pdf", ".xlsx", ".xls", ".csv", ".txt", ".html", ".htm"}


@router.post("/statements", status_code=202)
async def upload_statement(file: UploadFile):
    data = await file.read(MAX_STATEMENT_BYTES + 1)
    if len(data) > MAX_STATEMENT_BYTES:
        raise HTTPException(413, "Dosya çok büyük (en fazla 20 MB)")
    if not data:
        raise HTTPException(422, "Dosya boş")
    name = Path(file.filename or "ekstre").name[:120]
    ext = Path(name).suffix.lower()
    if ext not in _ALLOWED_EXT:
        ext = ".pdf" if data[:5] == b"%PDF-" else ".bin"
    statement_id = str(uuid.uuid4())
    STATEMENT_DIR.mkdir(parents=True, exist_ok=True)
    path = STATEMENT_DIR / f"{statement_id}{ext}"
    path.write_bytes(data)
    os.chmod(path, 0o600)
    st = fdb.add_statement(name, str(path), statement_id)
    wake.set()
    return st


@router.get("/statements")
async def list_statements():
    return {"statements": fdb.statements()}


@router.post("/statements/{statement_id}/reprocess")
async def reprocess_statement(statement_id: uuid.UUID):
    st = fdb.statement(str(statement_id))
    if not st:
        raise HTTPException(404, "Ekstre bulunamadı")
    fdb.set_statement(str(statement_id), status="queued", error=None)
    wake.set()
    return fdb.statement(str(statement_id))


class StatementUpdate(BaseModel):
    docType: str = Field(pattern=r"^(statement|interim)$")


@router.patch("/statements/{statement_id}")
async def update_statement(statement_id: uuid.UUID, body: StatementUpdate):
    sid = str(statement_id)
    if not fdb.statement(sid):
        raise HTTPException(404, "Ekstre bulunamadı")
    fdb.set_statement(sid, doc_type=body.docType, doc_type_source="user", kind="card", status="queued", error=None)
    wake.set()
    return fdb.statement(sid)


def _card_label(bank: str | None, last4: str | None) -> str:
    return f"{bank or 'Kart'} •{last4}" if last4 else (bank or "Kart")


def _spend(rows) -> tuple[float, int, list[dict]]:
    total, count, cats = 0.0, 0, defaultdict(float)
    for r in rows:
        if r["kind"] not in ("expense", "refund"):
            continue
        v = r["amount"] if r["kind"] == "expense" else -r["amount"]
        total += v
        count += 1
        cats[r["category"] or UNCATEGORIZED] += v
    top = [{"category": c, "amount": round(a, 2)} for c, a in sorted(cats.items(), key=lambda x: -x[1]) if a > 0][:4]
    return round(total, 2), count, top


def build_cycles() -> dict:
    finals = fdb.q(
        """SELECT * FROM statements WHERE doc_type = 'statement' AND status = 'done'
           ORDER BY COALESCE(cutoff_date, period_end) DESC""")
    cycles: list[dict] = []
    last_cut: dict[tuple, str] = {}
    subs = {r["merchantKey"]: r for r in recurring_payments()}
    paid_by = {r["statement_id"]: (r["s"], r["n"]) for r in fdb.q(
        "SELECT statement_id, SUM(amount) AS s, COUNT(*) AS n FROM payments WHERE statement_id IS NOT NULL GROUP BY statement_id")}
    for st in finals:
        rows = fdb.q("SELECT * FROM active_txns WHERE statement_id = ?", (st["id"],))
        spent, count, top = _spend(rows)
        end = st["cutoff_date"] or st["period_end"]
        ending, carried, seen = [], 0.0, set()
        for r in rows:
            if r["kind"] != "expense" or not r["inst_total"]:
                continue
            if r["inst_no"] >= r["inst_total"]:
                ending.append({"merchant": r["merchant"], "amount": round(r["amount"], 2), "total": r["inst_total"]})
            else:
                carried += r["amount"]
        card_subs = []
        for r in rows:
            sub = subs.get(r["merchant_key"])
            if r["kind"] == "expense" and sub and r["merchant_key"] not in seen and not r["inst_total"]:
                seen.add(r["merchant_key"])
                card_subs.append({"merchant": sub["merchant"], "amount": round(r["amount"], 2), "category": sub["category"]})
        key = (st["bank"], st["card_last4"])
        last_cut.setdefault(key, end)
        cycles.append({
            "statementId": st["id"],
            "card": _card_label(st["bank"], st["card_last4"]),
            "bank": st["bank"],
            "cardLast4": st["card_last4"],
            "periodStart": st["period_start"],
            "periodEnd": end,
            "dueDate": st["due_date"],
            "statementTotal": st["statement_total"],
            "minPayment": st["min_payment"],
            "spent": spent,
            "count": count,
            "topCategories": top,
            "endingInstallments": sorted(ending, key=lambda x: -x["amount"]),
            "carriedInstallments": round(carried, 2),
            "subscriptions": sorted(card_subs, key=lambda x: -x["amount"]),
            "paid": round(paid_by.get(st["id"], (0, 0))[0], 2),
            "paymentCount": paid_by.get(st["id"], (0, 0))[1],
            "remaining": round(max(st["statement_total"] - paid_by.get(st["id"], (0, 0))[0], 0), 2)
            if st["statement_total"] is not None else None,
        })

    # Açık dönem: son kesin ekstreden sonra dönem içi listelerden gelen harcamalar.
    interims = fdb.q("SELECT * FROM statements WHERE doc_type = 'interim' AND status = 'done' AND bank IS NOT NULL")
    cards: dict[tuple, list] = defaultdict(list)
    for st in interims:
        cards[(st["bank"], st["card_last4"])].append(st["id"])
    open_cycles = []
    for (bank, last4), ids in cards.items():
        since = None
        for (fb, fl), cut in last_cut.items():
            if fb == bank and (fl is None or last4 is None or fl == last4):
                since = max(since or cut, cut)
        marks = ",".join("?" for _ in ids)
        sql = f"SELECT * FROM active_txns WHERE statement_id IN ({marks})"
        params: list = list(ids)
        if since:
            sql += " AND date > ?"
            params.append(since)
        rows = fdb.q(sql, params)
        spent, count, top = _spend(rows)
        if not count:
            continue
        open_cycles.append({
            "card": _card_label(bank, last4),
            "bank": bank,
            "cardLast4": last4,
            "since": (date.fromisoformat(since) + timedelta(days=1)).isoformat() if since else min(r["date"] for r in rows),
            "lastDate": max(r["date"] for r in rows),
            "spent": spent,
            "count": count,
            "topCategories": top,
        })
    open_cycles.sort(key=lambda c: -c["spent"])
    return {"cycles": cycles, "open": open_cycles}


@router.get("/cycles")
async def cycles():
    return build_cycles()


@router.delete("/statements/{statement_id}")
async def delete_statement(statement_id: uuid.UUID):
    row = fdb.one("SELECT * FROM statements WHERE id = ?", (str(statement_id),))
    if not row:
        raise HTTPException(404, "Ekstre bulunamadı")
    removed = fdb.delete_statement(str(statement_id))
    Path(row["file_path"]).unlink(missing_ok=True)
    return {"deleted": True, "transactionsRemoved": removed}


@router.get("/summary")
async def summary(month: str | None = Query(None, pattern=r"^\d{4}-\d{2}$")):
    return build_summary(month)


@router.get("/transactions")
async def transactions(
    month: str | None = Query(None, pattern=r"^\d{4}-\d{2}$"),
    category: str | None = None,
    kind: str | None = None,
    q: str | None = Query(None, max_length=100),
    statement: uuid.UUID | None = None,
    bank: str | None = Query(None, max_length=60),
    card: str | None = Query(None, pattern=r"^\d{4}$"),
    doc: str | None = Query(None, pattern=r"^(card|account)$"),
    source: str | None = Query(None, pattern=r"^(manual|statement)$"),
    date_from: str | None = Query(None, alias="from", pattern=r"^\d{4}-\d{2}-\d{2}$"),
    date_to: str | None = Query(None, alias="to", pattern=r"^\d{4}-\d{2}-\d{2}$"),
    limit: int = Query(500, ge=1, le=2000),
):
    sql, params = "SELECT * FROM active_txns WHERE 1 = 1", []
    if statement:
        sql += " AND statement_id = ?"
        params.append(str(statement))
    if bank:
        sql += " AND statement_id IN (SELECT id FROM statements WHERE bank = ?"
        params.append(bank)
        if card:
            sql += " AND (card_last4 IS NULL OR card_last4 = ?)"
            params.append(card)
        if doc == "card":
            sql += " AND (doc_type IN ('statement', 'interim') OR kind = 'card')"
        elif doc == "account":
            sql += " AND NOT (COALESCE(doc_type, '') IN ('statement', 'interim') OR COALESCE(kind, '') = 'card')"
        sql += ")"
    if source:
        sql += " AND source = ?"
        params.append(source)
    if date_from:
        sql += " AND date >= ?"
        params.append(date_from)
    if date_to:
        sql += " AND date <= ?"
        params.append(date_to)
    if month:
        sql += " AND substr(date, 1, 7) = ?"
        params.append(month)
    if category == UNCATEGORIZED:
        sql += " AND category IS NULL AND kind IN ('expense', 'refund')"
    elif category:
        sql += " AND category = ?"
        params.append(category)
    if kind:
        sql += " AND kind = ?"
        params.append(kind)
    if q:
        sql += " AND (description LIKE ? OR merchant LIKE ?)"
        params += [f"%{q}%", f"%{q}%"]
    sql += " ORDER BY date DESC, created_at DESC LIMIT ?"
    params.append(limit)
    return {"transactions": [txn_to_api(r) for r in fdb.q(sql, params)]}


class CategoryUpdate(BaseModel):
    category: str


@router.patch("/transactions/{txn_id}")
async def update_transaction(txn_id: uuid.UUID, body: CategoryUpdate):
    if body.category not in CATEGORIES:
        raise HTTPException(422, "Geçersiz kategori")
    row = fdb.txn(str(txn_id))
    if not row:
        raise HTTPException(404, "İşlem bulunamadı")
    fdb.x("UPDATE transactions SET category = ?, category_source = 'user' WHERE id = ?", (body.category, str(txn_id)))
    others = 0
    if row["source"] == "statement":
        # Aynı yerin diğer işlemleri de bu kategoriye geçsin ve sonraki ekstrelerde hatırlansın.
        fdb.set_rule(row["merchant_key"], body.category, "user")
        others = fdb.apply_rule(row["merchant_key"], body.category, "rule")
    return {"transaction": txn_to_api(fdb.txn(str(txn_id))), "updatedOthers": others}


@router.delete("/transactions/{txn_id}")
async def delete_transaction(txn_id: uuid.UUID):
    if fdb.x("DELETE FROM transactions WHERE id = ?", (str(txn_id),)) == 0:
        raise HTTPException(404, "İşlem bulunamadı")
    return {"deleted": True}


class ExpenseCreate(BaseModel):
    id: uuid.UUID
    amount: float = Field(gt=0, lt=10_000_000)
    description: str = Field(min_length=1, max_length=200)
    date: str | None = Field(None, pattern=r"^\d{4}-\d{2}-\d{2}$")
    category: str | None = None


@router.post("/expenses")
async def add_expense(body: ExpenseCreate):
    fp = f"manual:{body.id}"
    existing = fdb.one("SELECT * FROM transactions WHERE fingerprint = ?", (fp,))
    if existing:
        return txn_to_api(existing)
    if body.category and body.category not in CATEGORIES:
        raise HTTPException(422, "Geçersiz kategori")
    category, source = (body.category, "user") if body.category else _categorize(body.description, "expense")
    fdb.insert_txn(
        id=str(body.id),
        statement_id=None,
        date=body.date or date.today().isoformat(),
        description=body.description.strip(),
        merchant=body.description.strip()[:60],
        merchant_key=merchant_key(body.description),
        amount=round(body.amount, 2),
        kind="expense",
        category=category,
        category_source=source,
        inst_no=None,
        inst_total=None,
        source="manual",
        fingerprint=fp,
    )
    if category is None:
        wake.set()
    return txn_to_api(fdb.txn(str(body.id)))


@router.get("/recurring")
async def recurring():
    items = recurring_payments()
    return {"items": items, "monthlyTotal": round(sum(i["amount"] for i in items), 2)}


@router.get("/installments")
async def installments():
    return installment_plans()


@router.get("/budgets")
async def get_budgets():
    return {"budgets": [{"category": c, "limit": v} for c, v in sorted(fdb.budgets().items())]}


class BudgetUpdate(BaseModel):
    budgets: dict[str, float | None]


@router.put("/budgets")
async def put_budgets(body: BudgetUpdate):
    for category, limit in body.budgets.items():
        if category not in CATEGORIES:
            raise HTTPException(422, f"Geçersiz kategori: {category}")
        fdb.set_budget(category, limit)
    return await get_budgets()


# ---------------------------------------------------------------- ödemeler


class PaymentCreate(BaseModel):
    id: uuid.UUID
    amount: float = Field(gt=0, lt=10_000_000)
    date: str = Field(pattern=r"^\d{4}-\d{2}-\d{2}$")
    payee: str | None = Field(None, max_length=120)
    statementId: uuid.UUID | None = None
    method: str | None = Field(None, max_length=80)
    note: str | None = Field(None, max_length=300)
    countAsExpense: bool = False
    category: str | None = None


def _clean(text: str | None) -> str | None:
    text = " ".join((text or "").split())
    return text or None


@router.get("/payments")
async def list_payments(month: str | None = Query(None, pattern=r"^\d{4}-\d{2}$")):
    sql, params = "SELECT * FROM payments", []
    if month:
        sql += " WHERE substr(date, 1, 7) = ?"
        params.append(month)
    rows = fdb.q(sql + " ORDER BY date DESC, created_at DESC", params)
    methods = [r["method"] for r in fdb.q(
        """SELECT method, MAX(date) AS d FROM payments WHERE method IS NOT NULL
           GROUP BY method ORDER BY d DESC LIMIT 8""")]
    payees = [r["payee"] for r in fdb.q(
        """SELECT payee, MAX(date) AS d FROM payments WHERE statement_id IS NULL AND bank IS NULL
           GROUP BY payee ORDER BY d DESC LIMIT 8""")]
    return {
        "payments": [payment_to_api(r) for r in rows],
        "total": round(sum(r["amount"] for r in rows), 2),
        "recentMethods": methods,
        "recentPayees": payees,
    }


@router.post("/payments")
async def add_payment(body: PaymentCreate):
    pid = str(body.id)
    existing = fdb.one("SELECT * FROM payments WHERE id = ?", (pid,))
    if existing:
        return payment_to_api(existing)
    payee, bank, last4, sid = _clean(body.payee), None, None, None
    if body.statementId:
        st = fdb.one("SELECT * FROM statements WHERE id = ?", (str(body.statementId),))
        if not st:
            raise HTTPException(404, "Ekstre bulunamadı")
        sid, bank, last4 = st["id"], st["bank"], st["card_last4"]
        payee = payee or f"{_card_label(bank, last4)} kart borcu"
    if not payee:
        raise HTTPException(422, "Neye ödediğini yaz")
    if body.category and body.category not in CATEGORIES:
        raise HTTPException(422, "Geçersiz kategori")

    expense_id = None
    # Kart borcu ödemesi harcama sayılmaz (harcamalar zaten ekstrede); kira, kredi gibi ödemeler sayılabilir.
    if body.countAsExpense and not sid:
        expense_id = str(uuid.uuid4())
        category, source = (body.category, "user") if body.category else _categorize(payee, "expense")
        fdb.insert_txn(
            id=expense_id, statement_id=None, date=body.date, description=payee, merchant=payee[:60],
            merchant_key=merchant_key(payee), amount=round(body.amount, 2), kind="expense",
            category=category, category_source=source, inst_no=None, inst_total=None,
            source="manual", fingerprint=f"payment:{pid}",
        )
        if category is None:
            wake.set()
    fdb.x(
        """INSERT INTO payments (id, date, amount, payee, statement_id, bank, card_last4, method, note,
           expense_txn_id, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
        (pid, body.date, round(body.amount, 2), payee, sid, bank, last4, _clean(body.method),
         _clean(body.note), expense_id, now_iso()),
    )
    return payment_to_api(fdb.one("SELECT * FROM payments WHERE id = ?", (pid,)))


@router.delete("/payments/{payment_id}")
async def delete_payment(payment_id: uuid.UUID):
    row = fdb.one("SELECT * FROM payments WHERE id = ?", (str(payment_id),))
    if not row:
        raise HTTPException(404, "Ödeme bulunamadı")
    if row["expense_txn_id"]:
        fdb.x("DELETE FROM transactions WHERE id = ?", (row["expense_txn_id"],))
    fdb.x("DELETE FROM payments WHERE id = ?", (str(payment_id),))
    return {"deleted": True}
