#!/usr/bin/env python3
"""Sunucunun iş sırasını gösterir: bekleyen/işlenen notlar, ekstreler, kategori bekleyen yerler, model.

  ~/sesli-ai/.venv/bin/python ~/sesli-ai/durum.py            # bir kez göster
  watch -n 3 ~/sesli-ai/.venv/bin/python ~/sesli-ai/durum.py # 3 saniyede bir yenile (çıkış: Ctrl+C)

Veritabanlarını yalnızca okur; sunucuya dokunmaz.
"""

import json
import os
import time
import sqlite3
import subprocess
from datetime import datetime, timezone
from pathlib import Path

BASE = Path(__file__).resolve().parent
DATA = Path(os.getenv("DATA_DIR", str(BASE / "data")))


def ro(name: str) -> sqlite3.Connection | None:
    path = DATA / name
    if not path.exists():
        return None
    conn = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=2)
    conn.row_factory = sqlite3.Row
    return conn


def ago(iso: str | None) -> str:
    if not iso:
        return ""
    try:
        t = datetime.fromisoformat(iso)
        if t.tzinfo is None:
            t = t.replace(tzinfo=timezone.utc)
        s = int((datetime.now(timezone.utc) - t).total_seconds())
    except ValueError:
        return iso
    if s < 60:
        return f"{s} sn önce"
    if s < 3600:
        return f"{s // 60} dk önce"
    if s < 86400:
        return f"{s // 3600} sa önce"
    return f"{s // 86400} gün önce"


LABEL = {"queued": "SIRADA", "processing": "İŞLENİYOR", "failed": "HATA", "done": "bitti", "edited": "bitti"}


def notes() -> None:
    conn = ro("notes.db")
    print("── NOTLAR " + "─" * 50)
    if not conn:
        print("  (veritabanı yok)")
        return
    rows = conn.execute(
        """SELECT status, created_at, raw_text, attempts, error FROM notes WHERE deleted = 0
           AND status IN ('queued', 'processing', 'failed') ORDER BY status = 'processing' DESC, created_at"""
    ).fetchall()
    if not rows:
        print("  Bekleyen not yok.")
    for r in rows:
        text = " ".join(r["raw_text"].split())[:45]
        extra = f"  deneme {r['attempts']}" if r["attempts"] else ""
        err = f"  → {r['error'][:60]}" if r["status"] == "failed" and r["error"] else ""
        print(f"  {LABEL.get(r['status'], r['status']):10} {ago(r['created_at']):12} {text}{extra}{err}")


def finance() -> None:
    conn = ro("finance.db")
    print("── EKSTRELER " + "─" * 47)
    if not conn:
        print("  (veritabanı yok)")
        return
    rows = conn.execute(
        """SELECT filename, status, bank, txn_count, error, uploaded_at, processed_at FROM statements
           ORDER BY status IN ('queued', 'processing') DESC, uploaded_at DESC LIMIT 8"""
    ).fetchall()
    if not rows:
        print("  Ekstre yok.")
    for r in rows:
        when = ago(r["processed_at"] or r["uploaded_at"])
        info = f"{r['bank'] or ''} {r['txn_count']} işlem" if r["status"] == "done" else (r["error"] or "")[:60]
        print(f"  {LABEL.get(r['status'], r['status']):10} {when:12} {r['filename'][:32]:32} {info}")
    n = conn.execute(
        """SELECT COUNT(DISTINCT merchant_key) FROM transactions
           WHERE category IS NULL AND kind IN ('expense', 'refund') AND superseded_by IS NULL"""
    ).fetchone()[0]
    print(f"  Kategori bekleyen yer: {n}" + ("  (model sırayla sınıflıyor)" if n else ""))


def requests() -> None:
    print("── MODEL İSTEKLERİ (not, harcama, sohbet) " + "─" * 22)
    path = DATA / "activity.json"
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError):
        print("  (henüz kayıt yok — sunucu yeni sürümle yeniden başlatılmalı)")
        return
    now = time.time()
    active = sorted(data.get("active", []), key=lambda a: a["started"])
    if not active:
        print("  Şu an modelde iş yok.")
    for i, a in enumerate(active):
        state = "ÇALIŞIYOR" if i == 0 else "SIRADA"
        print(f"  {state:10} {int(now - a['started']):>4} sn   {a['who'][:20]:20} {a['what']}")
    if len(active) > 1:
        print("  (Ollama istekleri tek tek işler; en eskisi çalışıyor, diğerleri bekliyor.)")
    recent = data.get("recent", [])[:8]
    if recent:
        print("  Son bitenler:")
    for r in recent:
        mark = "✓" if r.get("ok") else "✗"
        when = datetime.fromtimestamp(r["started"]).strftime("%H:%M:%S")
        print(f"    {mark} {when}  {r['seconds']:>6.1f} sn   {r['who'][:20]:20} {r['what']}")


def model() -> None:
    print("── MODEL (ollama ps) " + "─" * 39)
    try:
        out = subprocess.run(["ollama", "ps"], capture_output=True, text=True, timeout=5).stdout.strip()
        print("  " + out.replace("\n", "\n  ") if out else "  (yanıt yok)")
    except (OSError, subprocess.TimeoutExpired):
        print("  ollama komutu çalışmadı")
    try:
        gpu = subprocess.run(
            ["nvidia-smi", "--query-gpu=utilization.gpu,memory.used,memory.total", "--format=csv,noheader"],
            capture_output=True, text=True, timeout=5,
        ).stdout.strip()
        if gpu:
            print(f"  Ekran kartı: kullanım / bellek → {gpu}")
    except (OSError, subprocess.TimeoutExpired):
        pass


if __name__ == "__main__":
    print(datetime.now().strftime("%H:%M:%S"), "· Sesli Not sunucu durumu")
    notes()
    finance()
    requests()
    model()
