"""Modelde (Ollama) o an kimin işi var: notlar, harcamalar, sohbet anahtarları.

Sunucu her model isteğinin başını ve sonunu buraya yazar; durum.py bu dosyayı okur.
Yalnızca kim, ne, ne zaman, ne kadar sürdü tutulur; metin içeriği yazılmaz.
"""

from __future__ import annotations

import itertools
import json
import os
import time
from collections import deque
from contextlib import contextmanager
from pathlib import Path

DATA_DIR = Path(os.getenv("DATA_DIR", str(Path(__file__).resolve().parent / "data")))
FILE = DATA_DIR / "activity.json"

_active: dict[int, dict] = {}
_recent: deque = deque(maxlen=15)
_ids = itertools.count(1)


def _write() -> None:
    try:
        FILE.parent.mkdir(parents=True, exist_ok=True)
        tmp = FILE.with_suffix(".tmp")
        tmp.write_text(json.dumps({"updated": time.time(), "active": list(_active.values()),
                                   "recent": list(_recent)}, ensure_ascii=False))
        tmp.replace(FILE)
    except OSError:
        pass


def start(who: str, what: str) -> int:
    i = next(_ids)
    _active[i] = {"who": who, "what": what, "started": time.time()}
    _write()
    return i


def end(i: int, ok: bool = True) -> None:
    item = _active.pop(i, None)
    if item:
        _recent.appendleft({**item, "seconds": round(time.time() - item["started"], 1), "ok": ok})
    _write()


@contextmanager
def track(who: str, what: str):
    i = start(who, what)
    ok = False
    try:
        yield
        ok = True
    finally:
        end(i, ok)


def reset() -> None:
    _active.clear()
    _write()
