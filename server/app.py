"""Ev AI sunucusu: notları saklar, arka planda sırayla düzenler, Ollama'nın önünde anahtar kontrolü yapar.

Uç noktalar (health hariç hepsi "Authorization: Bearer <anahtar>" ister)
  GET    /health                    -> sunucu, Ollama ve kuyruk durumu
  PUT    /notes/{id}                -> yeni not bırak (aynı id tekrar gelirse mevcut kaydı döndürür)
  GET    /notes?since=SEQ           -> SEQ'ten sonra değişen notlar (eşitleme)
  POST   /notes/{id}/reprocess      -> notu yeniden düzenlenmek üzere kuyruğa al
  DELETE /notes/{id}                -> notu sil
  POST   /notes/edit                -> kaydetmeden tek seferlik düzenleme (başka uygulamalar için)
  POST   /v1/chat/completions       -> OpenAI uyumlu sohbet
  GET    /v1/models                 -> OpenAI uyumlu model listesi
  /finance/...                      -> harcamalar: ekstre yükleme ve analiz (bkz. finance.py)

Anahtarlar manage_keys.py ile yönetilir.
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import logging
import os
import time
import uuid
from collections import defaultdict, deque
from contextlib import asynccontextmanager, suppress
from datetime import datetime, timezone
from pathlib import Path
from typing import Literal

import httpx
from fastapi import Depends, FastAPI, HTTPException, Query, Request
from fastapi.responses import JSONResponse, Response, StreamingResponse
from pydantic import BaseModel, Field, ValidationError

import activity
import finance
from db import NoteDB
from prompts import NOTE_SCHEMA, NOTE_SYSTEM_PROMPT, note_user_prompt

# ---------------------------------------------------------------- Ayarlar (config.env)

BASE_DIR = Path(__file__).resolve().parent
OLLAMA_URL = os.getenv("OLLAMA_URL", "http://127.0.0.1:11434").rstrip("/")
DEFAULT_MODEL = os.getenv("DEFAULT_MODEL", "qwen3:8b")
KEYS_FILE = Path(os.getenv("KEYS_FILE", str(BASE_DIR / "keys.json")))
DATA_DIR = Path(os.getenv("DATA_DIR", str(BASE_DIR / "data")))
NUM_CTX = int(os.getenv("NUM_CTX", "4096"))
def _keep_alive(value: str) -> int | str:
    """Ollama sayı (saniye, -1 = hep) ya da birimli süre ("24h") bekler; "-1" metni hata verir."""
    try:
        return int(value)
    except ValueError:
        return value


KEEP_ALIVE = _keep_alive(os.getenv("KEEP_ALIVE", "-1"))
OLLAMA_TIMEOUT = float(os.getenv("OLLAMA_TIMEOUT", "600"))
MAX_NOTE_CHARS = int(os.getenv("MAX_NOTE_CHARS", "20000"))
MAX_BODY_BYTES = int(os.getenv("MAX_BODY_BYTES", "1000000"))
RATE_PER_MIN = int(os.getenv("RATE_PER_MIN", "60"))
MAX_ATTEMPTS = int(os.getenv("MAX_ATTEMPTS", "20"))
BACKUP_KEEP_DAYS = int(os.getenv("BACKUP_KEEP_DAYS", "14"))

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("sesli-ai")
logging.getLogger("httpx").setLevel(logging.WARNING)

db = NoteDB(DATA_DIR / "notes.db")
wake_worker = asyncio.Event()

# ---------------------------------------------------------------- Anahtarlar

ALL_SCOPES = ["notes", "chat"]


class KeyStore:
    """keys.json'u okur; dosya değişince kendini yeniler (yeniden başlatma gerekmez)."""

    def __init__(self, path: Path) -> None:
        self.path = path
        self._mtime: float | None = None
        self._by_hash: dict[str, tuple[str, list[str]]] = {}

    def lookup(self, key: str) -> tuple[str, list[str]] | None:
        self._reload_if_changed()
        return self._by_hash.get(hashlib.sha256(key.encode()).hexdigest())

    def _reload_if_changed(self) -> None:
        try:
            mtime = self.path.stat().st_mtime
        except FileNotFoundError:
            self._by_hash, self._mtime = {}, None
            return
        if mtime == self._mtime:
            return
        try:
            data = json.loads(self.path.read_text())
        except (OSError, json.JSONDecodeError):
            log.exception("keys.json okunamadı")
            return
        self._by_hash = {
            entry["hash"]: (name, entry.get("scopes", ALL_SCOPES))
            for name, entry in data.items()
            if isinstance(entry, dict) and "hash" in entry and not entry.get("revoked")
        }
        self._mtime = mtime


keys = KeyStore(KEYS_FILE)
_recent: dict[str, deque[float]] = defaultdict(deque)


def require(scope: str):
    async def check(request: Request) -> str:
        scheme, _, token = request.headers.get("authorization", "").partition(" ")
        if scheme.lower() != "bearer" or not token.strip():
            raise HTTPException(401, "API anahtarı eksik (Authorization: Bearer ...)")
        found = keys.lookup(token.strip())
        if found is None:
            raise HTTPException(401, "API anahtarı geçersiz")
        name, scopes = found
        request.state.user = name
        if scope not in scopes:
            raise HTTPException(403, "Bu anahtarın bu işleme izni yok")

        now = time.monotonic()
        window = _recent[name]
        while window and now - window[0] > 60:
            window.popleft()
        if len(window) >= RATE_PER_MIN:
            raise HTTPException(429, "Dakikalık istek sınırı aşıldı, biraz bekle")
        window.append(now)
        return name

    return check


# ---------------------------------------------------------------- Düzenleme (Ollama)


class EditedNote(BaseModel):
    title: str = ""
    cleanedText: str
    summary: list[str] = []
    technicalNotes: list[str] = []
    tags: list[str] = []


class EditFailure(Exception):
    def __init__(self, message: str, retryable: bool, status: int = 502) -> None:
        super().__init__(message)
        self.message = message
        self.retryable = retryable
        self.status = status


def _strip_fences(text: str) -> str:
    text = text.strip()
    if text.startswith("```"):
        text = text.removeprefix("```json").removeprefix("```").removesuffix("```").strip()
    return text


async def run_edit(raw_text: str) -> EditedNote:
    """Notu Ollama'ya düzenletir. Başarısızlıkta EditFailure fırlatır."""
    http: httpx.AsyncClient = app.state.http
    payload = {
        "model": DEFAULT_MODEL,
        "stream": False,
        "think": False,  # Qwen3 "düşünme" modu kapalı: çok daha hızlı
        "keep_alive": KEEP_ALIVE,
        "format": NOTE_SCHEMA,
        "options": {"temperature": 0.2, "num_ctx": NUM_CTX},
        "messages": [
            {"role": "system", "content": NOTE_SYSTEM_PROMPT},
            {"role": "user", "content": note_user_prompt(raw_text)},
        ],
    }
    for attempt in range(3):
        try:
            resp = await http.post(f"{OLLAMA_URL}/api/chat", json=payload)
        except httpx.ConnectError:
            raise EditFailure("Ollama'ya ulaşılamadı (çalışıyor mu?)", retryable=True, status=503)
        except httpx.TimeoutException:
            raise EditFailure("Model zamanında yanıt vermedi", retryable=True, status=504)

        if resp.status_code != 200:
            try:
                message = str(resp.json().get("error", resp.text))
            except ValueError:
                message = resp.text
            if "think" in message.lower() and "think" in payload:
                payload.pop("think")  # "think" desteklemeyen modeller için onsuz dene
                continue
            if resp.status_code == 404:
                raise EditFailure(f"Model bulunamadı: {message}", retryable=False, status=404)
            raise EditFailure(f"Ollama: {message}", retryable=True)

        data = resp.json()
        if data.get("done_reason") == "length":
            raise EditFailure("Yanıt yarıda kesildi (not çok uzun, NUM_CTX'i artır)",
                              retryable=False, status=422)
        content = (data.get("message") or {}).get("content", "")
        try:
            return EditedNote.model_validate_json(_strip_fences(content))
        except ValidationError:
            log.warning("Model geçersiz JSON döndürdü (deneme %d)", attempt + 1)
    raise EditFailure("Model geçerli bir yanıt üretemedi", retryable=True)


def retry_delay(attempts: int) -> float:
    """30 sn, 1 dk, 2 dk, 4 dk ... en fazla 1 saat."""
    return min(30 * 2 ** (attempts - 1), 3600)


async def worker() -> None:
    """Kuyruktaki notları en eskiden başlayarak tek tek düzenler."""
    log.info("İşçi başladı (kuyrukta %d not)", db.queue_length())
    while True:
        row = db.next_due()
        if row is None:
            wait = db.seconds_until_next_due()
            with suppress(asyncio.TimeoutError):
                await asyncio.wait_for(wake_worker.wait(), timeout=wait if wait is not None else 3600)
            wake_worker.clear()
            continue

        note_id = row["id"]
        attempts = row["attempts"] + 1
        db.mark_processing(note_id)
        started = time.monotonic()
        try:
            with activity.track("not düzenleme", "not"):
                result = await run_edit(row["raw_text"])
            db.mark_edited(note_id, result.model_dump())
            log.info("Not düzenlendi %s (%.1f sn)", note_id[:8], time.monotonic() - started)
        except EditFailure as e:
            if e.retryable and attempts < MAX_ATTEMPTS:
                delay = retry_delay(attempts)
                db.mark_retry(note_id, e.message, attempts, delay)
                log.warning("Not %s düzenlenemedi, %d sn sonra tekrar: %s", note_id[:8], delay, e.message)
            else:
                db.mark_failed(note_id, e.message, attempts)
                log.warning("Not %s düzenlenemedi (kalıcı): %s", note_id[:8], e.message)
        except Exception:
            log.exception("Beklenmeyen hata, not %s", note_id[:8])
            db.mark_retry(note_id, "Sunucuda beklenmeyen hata", attempts, retry_delay(attempts))


async def daily_backup() -> None:
    await asyncio.sleep(60)
    while True:
        try:
            path = db.backup(DATA_DIR / "backups", keep=BACKUP_KEEP_DAYS)
            finance.fdb.backup(DATA_DIR / "backups", keep=BACKUP_KEEP_DAYS)
            log.info("Yedek alındı: %s", path)
        except Exception:
            log.exception("Yedek alınamadı")
        await asyncio.sleep(24 * 3600)


# ---------------------------------------------------------------- Uygulama


@asynccontextmanager
async def lifespan(app: FastAPI):
    app.state.http = httpx.AsyncClient(timeout=httpx.Timeout(OLLAMA_TIMEOUT, connect=5))
    activity.reset()
    stuck = db.reset_stuck()
    if stuck:
        log.info("%d yarıda kalmış not yeniden kuyruğa alındı", stuck)
    tasks = [
        asyncio.create_task(worker()),
        asyncio.create_task(daily_backup()),
        asyncio.create_task(finance.worker(app)),
    ]
    log.info("Başladı. Ollama=%s model=%s veri=%s", OLLAMA_URL, DEFAULT_MODEL, DATA_DIR)
    yield
    for t in tasks:
        t.cancel()
    await app.state.http.aclose()


# /docs sayfaları kapalı: internete açık sunucuda gereksiz bilgi vermesin.
app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)
app.include_router(finance.router, dependencies=[Depends(require("notes"))])


@app.middleware("http")
async def limits_and_logging(request: Request, call_next):
    length = request.headers.get("content-length")
    limit = finance.MAX_STATEMENT_BYTES + 100_000 if request.url.path == "/finance/statements" else MAX_BODY_BYTES
    if length and length.isdigit() and int(length) > limit:
        return JSONResponse({"detail": "İstek çok büyük"}, status_code=413)
    start = time.monotonic()
    response = await call_next(request)
    # Not içeriği günlüğe yazılmaz; yalnızca kim, ne zaman, ne kadar sürdü.
    if request.url.path != "/health":
        log.info("%s %s %s %d %.1fs", getattr(request.state, "user", "-"), request.method,
                 request.url.path, response.status_code, time.monotonic() - start)
    return response


@app.get("/health")
async def health():
    try:
        r = await app.state.http.get(f"{OLLAMA_URL}/api/version", timeout=3)
        ollama_ok = r.status_code == 200
    except httpx.HTTPError:
        ollama_ok = False
    return {"status": "ok", "ollama": ollama_ok, "queue": db.queue_length()}


# ------------------------------------------------------------ Notlar


class NoteCreate(BaseModel):
    rawText: str = Field(min_length=1, max_length=MAX_NOTE_CHARS)
    createdAt: datetime | None = None
    source: Literal["app", "siri"] = "app"


def _note_or_404(note_id: uuid.UUID):
    row = db.get(str(note_id))
    if row is None:
        raise HTTPException(404, "Not bulunamadı")
    return row


@app.put("/notes/{note_id}")
async def create_note(note_id: uuid.UUID, body: NoteCreate, _: str = Depends(require("notes"))):
    created = body.createdAt or datetime.now(timezone.utc)
    if created.tzinfo is None:
        created = created.replace(tzinfo=timezone.utc)
    created_iso = created.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    row = db.create(str(note_id), created_iso, body.source, body.rawText)
    wake_worker.set()
    return NoteDB.to_api(row)


@app.get("/notes")
async def list_changes(
    since: int = Query(0, ge=0),
    limit: int = Query(500, ge=1, le=1000),
    _: str = Depends(require("notes")),
):
    rows = db.changes(since, limit)
    latest = rows[-1]["seq"] if rows else since
    return {"notes": [NoteDB.to_api(r) for r in rows], "latest": latest, "hasMore": len(rows) == limit}


@app.get("/notes/{note_id}")
async def get_note(note_id: uuid.UUID, _: str = Depends(require("notes"))):
    return NoteDB.to_api(_note_or_404(note_id))


@app.post("/notes/{note_id}/reprocess")
async def reprocess_note(note_id: uuid.UUID, _: str = Depends(require("notes"))):
    row = _note_or_404(note_id)
    if row["deleted"]:
        raise HTTPException(410, "Not silinmiş")
    if row["status"] != "processing":
        db.requeue(str(note_id))
        wake_worker.set()
    return NoteDB.to_api(db.get(str(note_id)))


@app.delete("/notes/{note_id}")
async def delete_note(note_id: uuid.UUID, _: str = Depends(require("notes"))):
    row = db.get(str(note_id))
    if row is not None and not row["deleted"]:
        db.delete(str(note_id))
    return {"deleted": True}


# ------------------------------------------------------------ Kaydetmeden düzenleme


class EditRequest(BaseModel):
    text: str = Field(min_length=1, max_length=MAX_NOTE_CHARS)


@app.post("/notes/edit", response_model=EditedNote)
async def edit_once(req: EditRequest, who: str = Depends(require("chat"))) -> EditedNote:
    try:
        with activity.track(who, "metin düzenleme"):
            return await run_edit(req.text)
    except EditFailure as e:
        raise HTTPException(e.status, e.message)


# ------------------------------------------------------------ OpenAI uyumlu


@app.get("/v1/models")
async def list_models(_: str = Depends(require("chat"))):
    try:
        r = await app.state.http.get(f"{OLLAMA_URL}/v1/models")
    except httpx.HTTPError:
        raise HTTPException(503, "Ollama'ya ulaşılamadı")
    return Response(r.content, status_code=r.status_code, media_type="application/json")


@app.post("/v1/chat/completions")
async def chat_completions(request: Request, who: str = Depends(require("chat"))):
    try:
        body = await request.json()
    except ValueError:
        raise HTTPException(400, "Geçersiz JSON")
    if not isinstance(body, dict):
        raise HTTPException(400, "Geçersiz istek")
    if not body.get("model") or body.get("model") == "default":
        body["model"] = DEFAULT_MODEL

    http: httpx.AsyncClient = app.state.http
    url = f"{OLLAMA_URL}/v1/chat/completions"
    job = activity.start(who, "sohbet")
    try:
        if not body.get("stream"):
            r = await http.post(url, json=body)
            activity.end(job, r.status_code == 200)
            return Response(r.content, status_code=r.status_code, media_type="application/json")
        upstream = await http.send(http.build_request("POST", url, json=body), stream=True)
    except httpx.ConnectError:
        activity.end(job, False)
        raise HTTPException(503, "Ollama'ya ulaşılamadı")
    except httpx.TimeoutException:
        activity.end(job, False)
        raise HTTPException(504, "Model zamanında yanıt vermedi")
    except BaseException:
        activity.end(job, False)
        raise

    if upstream.status_code != 200:
        content = await upstream.aread()
        await upstream.aclose()
        activity.end(job, False)
        return Response(content, status_code=upstream.status_code, media_type="application/json")

    async def relay():
        ok = False
        try:
            async for chunk in upstream.aiter_raw():
                yield chunk
            ok = True
        finally:
            await upstream.aclose()
            activity.end(job, ok)

    return StreamingResponse(relay(), media_type="text/event-stream")
