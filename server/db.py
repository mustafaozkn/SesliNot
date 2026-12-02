"""Notların saklandığı SQLite veritabanı.

Her değişiklik notun `seq` değerini artırır; telefon "şu seq'ten sonraki değişiklikleri ver"
diyerek eşitlenir. Silinen notlar içerikleri temizlenmiş halde (tombstone) kalır ki
telefon da silindiğini öğrensin.
"""

from __future__ import annotations

import json
import sqlite3
import time
from datetime import datetime, timezone
from pathlib import Path

SCHEMA = """
CREATE TABLE IF NOT EXISTS notes (
    id              TEXT PRIMARY KEY,
    created_at      TEXT NOT NULL,
    source          TEXT NOT NULL DEFAULT 'app',
    raw_text        TEXT NOT NULL,
    status          TEXT NOT NULL,              -- queued | processing | edited | failed
    title           TEXT,
    edited_text     TEXT,
    summary         TEXT NOT NULL DEFAULT '[]',
    tech_notes      TEXT NOT NULL DEFAULT '[]',
    tags            TEXT NOT NULL DEFAULT '[]',
    error           TEXT,
    attempts        INTEGER NOT NULL DEFAULT 0,
    next_attempt_at REAL NOT NULL DEFAULT 0,
    edited_at       TEXT,
    deleted         INTEGER NOT NULL DEFAULT 0,
    seq             INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS notes_seq ON notes(seq);
CREATE INDEX IF NOT EXISTS notes_queue ON notes(status, next_attempt_at);
"""


def _now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


class NoteDB:
    def __init__(self, path: Path) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        self.conn = sqlite3.connect(path, isolation_level=None)
        self.conn.row_factory = sqlite3.Row
        self.conn.execute("PRAGMA journal_mode=WAL")
        self.conn.execute("PRAGMA synchronous=NORMAL")
        self.conn.executescript(SCHEMA)

    # ------------------------------------------------------------------ yardımcılar

    def _next_seq(self) -> int:
        return self.conn.execute("SELECT COALESCE(MAX(seq), 0) + 1 FROM notes").fetchone()[0]

    def _update(self, note_id: str, **fields) -> None:
        fields["seq"] = self._next_seq()
        cols = ", ".join(f"{k} = ?" for k in fields)
        self.conn.execute(f"UPDATE notes SET {cols} WHERE id = ?", (*fields.values(), note_id))

    @staticmethod
    def to_api(row: sqlite3.Row) -> dict:
        return {
            "id": row["id"],
            "createdAt": row["created_at"],
            "source": row["source"],
            "rawText": row["raw_text"],
            "status": row["status"],
            "title": row["title"],
            "editedText": row["edited_text"],
            "summary": json.loads(row["summary"]),
            "technicalNotes": json.loads(row["tech_notes"]),
            "tags": json.loads(row["tags"]),
            "error": row["error"],
            "editedAt": row["edited_at"],
            "deleted": bool(row["deleted"]),
            "seq": row["seq"],
        }

    # ------------------------------------------------------------------ okuma

    def get(self, note_id: str) -> sqlite3.Row | None:
        return self.conn.execute("SELECT * FROM notes WHERE id = ?", (note_id,)).fetchone()

    def changes(self, since: int, limit: int) -> list[sqlite3.Row]:
        return self.conn.execute(
            "SELECT * FROM notes WHERE seq > ? ORDER BY seq LIMIT ?", (since, limit)
        ).fetchall()

    def next_due(self) -> sqlite3.Row | None:
        return self.conn.execute(
            "SELECT * FROM notes WHERE status = 'queued' AND deleted = 0 AND next_attempt_at <= ? "
            "ORDER BY created_at LIMIT 1",
            (time.time(),),
        ).fetchone()

    def seconds_until_next_due(self) -> float | None:
        row = self.conn.execute(
            "SELECT MIN(next_attempt_at) FROM notes WHERE status = 'queued' AND deleted = 0"
        ).fetchone()
        if row[0] is None:
            return None
        return max(0.0, row[0] - time.time())

    def queue_length(self) -> int:
        return self.conn.execute(
            "SELECT COUNT(*) FROM notes WHERE status IN ('queued', 'processing') AND deleted = 0"
        ).fetchone()[0]

    # ------------------------------------------------------------------ yazma

    def create(self, note_id: str, created_at: str, source: str, raw_text: str) -> sqlite3.Row:
        """Aynı id ikinci kez gelirse (telefon yeniden denediyse) mevcut kaydı döndürür."""
        existing = self.get(note_id)
        if existing is not None:
            return existing
        self.conn.execute(
            "INSERT INTO notes (id, created_at, source, raw_text, status, seq) VALUES (?, ?, ?, ?, 'queued', ?)",
            (note_id, created_at, source, raw_text, self._next_seq()),
        )
        return self.get(note_id)

    def mark_processing(self, note_id: str) -> None:
        self._update(note_id, status="processing", error=None)

    def mark_edited(self, note_id: str, note: dict) -> None:
        row = self.get(note_id)
        if row is None or row["deleted"] or row["status"] != "processing":
            return  # bu arada silindiyse veya yeniden kuyruğa alındıysa dokunma
        self._update(
            note_id,
            status="edited",
            title=note["title"],
            edited_text=note["cleanedText"],
            summary=json.dumps(note["summary"], ensure_ascii=False),
            tech_notes=json.dumps(note["technicalNotes"], ensure_ascii=False),
            tags=json.dumps(note["tags"], ensure_ascii=False),
            error=None,
            attempts=0,
            edited_at=_now_iso(),
        )

    def mark_retry(self, note_id: str, error: str, attempts: int, delay: float) -> None:
        row = self.get(note_id)
        if row is None or row["deleted"]:
            return
        self._update(note_id, status="queued", error=error, attempts=attempts,
                     next_attempt_at=time.time() + delay)

    def mark_failed(self, note_id: str, error: str, attempts: int) -> None:
        row = self.get(note_id)
        if row is None or row["deleted"]:
            return
        self._update(note_id, status="failed", error=error, attempts=attempts)

    def requeue(self, note_id: str) -> None:
        self._update(note_id, status="queued", error=None, attempts=0, next_attempt_at=0)

    def delete(self, note_id: str) -> None:
        """İçeriği siler, yalnızca "silindi" işaretini bırakır."""
        self._update(
            note_id, deleted=1, status="failed", raw_text="", title=None, edited_text=None,
            summary="[]", tech_notes="[]", tags="[]", error=None,
        )

    def reset_stuck(self) -> int:
        """Sunucu düzenleme sırasında kapandıysa o notları yeniden kuyruğa al."""
        rows = self.conn.execute(
            "SELECT id FROM notes WHERE status = 'processing' AND deleted = 0"
        ).fetchall()
        for row in rows:
            self._update(row["id"], status="queued", next_attempt_at=0)
        return len(rows)

    # ------------------------------------------------------------------ yedek

    def backup(self, backup_dir: Path, keep: int = 14) -> Path:
        backup_dir.mkdir(parents=True, exist_ok=True)
        target = backup_dir / f"notes-{datetime.now().strftime('%Y-%m-%d')}.db"
        dest = sqlite3.connect(target)
        try:
            self.conn.backup(dest)
        finally:
            dest.close()
        for old in sorted(backup_dir.glob("notes-*.db"))[:-keep]:
            old.unlink()
        return target
