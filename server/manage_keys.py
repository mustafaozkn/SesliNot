#!/usr/bin/env python3
"""API anahtarlarını yönetir. Anahtarın kendisi saklanmaz, yalnızca özeti (SHA-256).

  python3 manage_keys.py add iphone      # yeni anahtar üretir ve BİR KEZ gösterir
  python3 manage_keys.py add app2 --sadece-sohbet
                                         # notlarına erişemeyen, yalnızca sohbet/düzenleme anahtarı
  python3 manage_keys.py list            # anahtar adlarını listeler
  python3 manage_keys.py revoke iphone   # anahtarı iptal eder

Sunucu dosyadaki değişikliği kendisi algılar, yeniden başlatmak gerekmez.
"""

import hashlib
import json
import os
import secrets
import sys
from datetime import datetime, timezone
from pathlib import Path

KEYS_FILE = Path(os.getenv("KEYS_FILE", str(Path(__file__).resolve().parent / "keys.json")))


def load() -> dict:
    if not KEYS_FILE.exists():
        return {}
    return json.loads(KEYS_FILE.read_text())


def save(data: dict) -> None:
    tmp = KEYS_FILE.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, indent=2, ensure_ascii=False))
    os.chmod(tmp, 0o600)
    tmp.replace(KEYS_FILE)


def main() -> int:
    if len(sys.argv) < 2 or sys.argv[1] not in {"add", "list", "revoke"}:
        print(__doc__)
        return 1
    cmd = sys.argv[1]
    data = load()

    if cmd == "list":
        if not data:
            print("Henüz anahtar yok.")
        for name, entry in data.items():
            state = "İPTAL" if entry.get("revoked") else "aktif"
            scopes = ",".join(entry.get("scopes", ["notes", "chat"]))
            print(f"{name:20} {state:6} {scopes:12} {entry.get('created', '')}")
        return 0

    args = sys.argv[2:]
    chat_only = "--sadece-sohbet" in args
    args = [a for a in args if a != "--sadece-sohbet"]
    if len(args) != 1:
        print(f"Kullanım: python3 manage_keys.py {cmd} <ad>")
        return 1
    name = args[0]

    if cmd == "add":
        if name in data and not data[name].get("revoked"):
            print(f"'{name}' zaten var. Önce iptal et ya da başka ad kullan.")
            return 1
        key = "sk-ev-" + secrets.token_urlsafe(32)
        data[name] = {
            "hash": hashlib.sha256(key.encode()).hexdigest(),
            "created": datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC"),
            "scopes": ["chat"] if chat_only else ["notes", "chat"],
        }
        save(data)
        print(f"'{name}' için anahtar (bir daha gösterilmeyecek, şimdi kopyala):\n\n{key}\n")
        return 0

    if cmd == "revoke":
        if name not in data:
            print(f"'{name}' bulunamadı.")
            return 1
        data[name]["revoked"] = True
        save(data)
        print(f"'{name}' iptal edildi.")
        return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
