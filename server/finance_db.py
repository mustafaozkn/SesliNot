"""Harcama veritabanı (data/finance.db)."""

from __future__ import annotations

import sqlite3
import threading
import uuid
from datetime import datetime, timezone
from pathlib import Path

SCHEMA = """
CREATE TABLE IF NOT EXISTS statements (
    id TEXT PRIMARY KEY,
    filename TEXT NOT NULL,
    file_path TEXT NOT NULL,
    bank TEXT,
    kind TEXT,
    status TEXT NOT NULL DEFAULT 'queued',   -- queued | processing | done | failed
    error TEXT,
    txn_count INTEGER NOT NULL DEFAULT 0,
    new_count INTEGER NOT NULL DEFAULT 0,
    period_start TEXT,
    period_end TEXT,
    uploaded_at TEXT NOT NULL,
    processed_at TEXT
);
CREATE TABLE IF NOT EXISTS transactions (
    id TEXT PRIMARY KEY,
    statement_id TEXT,
    date TEXT NOT NULL,                      -- YYYY-MM-DD
    description TEXT NOT NULL,
    merchant TEXT NOT NULL,
    merchant_key TEXT NOT NULL,
    amount REAL NOT NULL,                    -- her zaman pozitif
    kind TEXT NOT NULL,                      -- expense | refund | card_payment | income
    category TEXT,                           -- NULL = henüz kategorize edilmedi
    category_source TEXT,                    -- keyword | rule | ai | user
    inst_no INTEGER,
    inst_total INTEGER,
    source TEXT NOT NULL,                    -- statement | manual
    fingerprint TEXT NOT NULL UNIQUE,
    created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS tx_date ON transactions(date);
CREATE INDEX IF NOT EXISTS tx_merchant ON transactions(merchant_key);
CREATE TABLE IF NOT EXISTS merchant_rules (
    merchant_key TEXT PRIMARY KEY,
    category TEXT NOT NULL,
    source TEXT NOT NULL,                    -- ai | user
    updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS budgets (
    category TEXT PRIMARY KEY,
    monthly_limit REAL NOT NULL
);
"""


def now_iso() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


class FinanceDB:
    def __init__(self, path: Path) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        self.path = path
        self.conn = sqlite3.connect(path, check_same_thread=False, isolation_level=None)
        self.conn.row_factory = sqlite3.Row
        self.conn.execute("PRAGMA journal_mode=WAL")
        self.conn.executescript(SCHEMA)
        self.lock = threading.Lock()

    def q(self, sql: str, params=()) -> list[sqlite3.Row]:
        with self.lock:
            return self.conn.execute(sql, params).fetchall()

    def one(self, sql: str, params=()) -> sqlite3.Row | None:
        rows = self.q(sql, params)
        return rows[0] if rows else None

    def x(self, sql: str, params=()) -> int:
        with self.lock:
            return self.conn.execute(sql, params).rowcount

    # ------------------------------------------------------------ ekstreler

    def add_statement(self, filename: str, file_path: str, statement_id: str) -> dict:
        self.x(
            "INSERT INTO statements (id, filename, file_path, uploaded_at) VALUES (?, ?, ?, ?)",
            (statement_id, filename, file_path, now_iso()),
        )
        return self.statement(statement_id)

    def statement(self, statement_id: str) -> dict | None:
        row = self.one("SELECT * FROM statements WHERE id = ?", (statement_id,))
        return statement_to_api(row) if row else None

    def statements(self) -> list[dict]:
        return [statement_to_api(r) for r in self.q("SELECT * FROM statements ORDER BY uploaded_at DESC")]

    def next_statement(self) -> sqlite3.Row | None:
        return self.one("SELECT * FROM statements WHERE status = 'queued' ORDER BY uploaded_at LIMIT 1")

    def set_statement(self, statement_id: str, **fields) -> None:
        cols = ", ".join(f"{k} = ?" for k in fields)
        self.x(f"UPDATE statements SET {cols} WHERE id = ?", (*fields.values(), statement_id))

    def reset_stuck(self) -> int:
        return self.x("UPDATE statements SET status = 'queued' WHERE status = 'processing'")

    def delete_statement(self, statement_id: str) -> int:
        with self.lock:
            n = self.conn.execute("DELETE FROM transactions WHERE statement_id = ?", (statement_id,)).rowcount
            self.conn.execute("DELETE FROM statements WHERE id = ?", (statement_id,))
            return n

    # ------------------------------------------------------------ işlemler

    def insert_txn(self, **t) -> bool:
        """Aynı parmak izi varsa eklemez (aynı ekstre iki kez yüklenirse çift kayıt olmaz)."""
        t.setdefault("id", str(uuid.uuid4()))
        t.setdefault("created_at", now_iso())
        cols = ", ".join(t)
        marks = ", ".join("?" for _ in t)
        return self.x(f"INSERT OR IGNORE INTO transactions ({cols}) VALUES ({marks})", tuple(t.values())) == 1

    def txn(self, txn_id: str) -> sqlite3.Row | None:
        return self.one("SELECT * FROM transactions WHERE id = ?", (txn_id,))

    def uncategorized(self, limit: int = 25) -> list[sqlite3.Row]:
        return self.q(
            """SELECT merchant_key, MIN(description) AS description, COUNT(*) AS n
               FROM transactions WHERE category IS NULL AND kind IN ('expense', 'refund')
               GROUP BY merchant_key ORDER BY n DESC LIMIT ?""",
            (limit,),
        )

    def rule(self, key: str) -> sqlite3.Row | None:
        return self.one("SELECT * FROM merchant_rules WHERE merchant_key = ?", (key,))

    def set_rule(self, key: str, category: str, source: str) -> None:
        existing = self.rule(key)
        if existing and existing["source"] == "user" and source != "user":
            return  # kullanıcının düzeltmesini modelin tahmini ezmesin
        self.x(
            """INSERT INTO merchant_rules (merchant_key, category, source, updated_at) VALUES (?, ?, ?, ?)
               ON CONFLICT(merchant_key) DO UPDATE SET category = excluded.category,
               source = excluded.source, updated_at = excluded.updated_at""",
            (key, category, source, now_iso()),
        )

    def apply_rule(self, key: str, category: str, source: str) -> int:
        """Bu yerdeki, kullanıcının elle değiştirmediği işlemlere kategoriyi uygular."""
        return self.x(
            """UPDATE transactions SET category = ?, category_source = ?
               WHERE merchant_key = ? AND kind IN ('expense', 'refund')
               AND (category_source IS NULL OR category_source != 'user')""",
            (category, source, key),
        )

    # ------------------------------------------------------------ bütçeler

    def budgets(self) -> dict[str, float]:
        return {r["category"]: r["monthly_limit"] for r in self.q("SELECT * FROM budgets")}

    def set_budget(self, category: str, limit: float | None) -> None:
        if limit is None or limit <= 0:
            self.x("DELETE FROM budgets WHERE category = ?", (category,))
        else:
            self.x(
                "INSERT INTO budgets (category, monthly_limit) VALUES (?, ?) "
                "ON CONFLICT(category) DO UPDATE SET monthly_limit = excluded.monthly_limit",
                (category, float(limit)),
            )

    def backup(self, backup_dir: Path, keep: int = 14) -> Path:
        backup_dir.mkdir(parents=True, exist_ok=True)
        target = backup_dir / f"finance-{datetime.now().strftime('%Y-%m-%d')}.db"
        dest = sqlite3.connect(target)
        try:
            with self.lock:
                self.conn.backup(dest)
        finally:
            dest.close()
        for old in sorted(backup_dir.glob("finance-*.db"))[:-keep]:
            old.unlink()
        return target


def statement_to_api(row: sqlite3.Row) -> dict:
    return {
        "id": row["id"],
        "filename": row["filename"],
        "bank": row["bank"],
        "kind": row["kind"],
        "status": row["status"],
        "error": row["error"],
        "transactionCount": row["txn_count"],
        "newCount": row["new_count"],
        "periodStart": row["period_start"],
        "periodEnd": row["period_end"],
        "uploadedAt": row["uploaded_at"],
        "processedAt": row["processed_at"],
    }


def txn_to_api(row: sqlite3.Row) -> dict:
    return {
        "id": row["id"],
        "date": row["date"],
        "description": row["description"],
        "merchant": row["merchant"],
        "amount": round(row["amount"], 2),
        "kind": row["kind"],
        "category": row["category"],
        "categorySource": row["category_source"],
        "installment": f"{row['inst_no']}/{row['inst_total']}" if row["inst_no"] else None,
        "source": row["source"],
        "statementId": row["statement_id"],
    }
