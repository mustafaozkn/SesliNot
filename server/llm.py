"""Ollama'ya JSON şemalı istek atmak için ortak yardımcı (harcama bölümü kullanır)."""

from __future__ import annotations

import json
import os

import httpx

import activity

OLLAMA_URL = os.getenv("OLLAMA_URL", "http://127.0.0.1:11434").rstrip("/")
DEFAULT_MODEL = os.getenv("DEFAULT_MODEL", "qwen3:8b")
NUM_CTX = int(os.getenv("NUM_CTX", "4096"))


def _keep_alive(value: str) -> int | str:
    try:
        return int(value)
    except ValueError:
        return value


KEEP_ALIVE = _keep_alive(os.getenv("KEEP_ALIVE", "-1"))


class LLMError(Exception):
    def __init__(self, message: str, retryable: bool = True) -> None:
        super().__init__(message)
        self.message = message
        self.retryable = retryable


async def chat_json(http: httpx.AsyncClient, system: str, user: str, schema: dict, what: str = "harcama") -> dict:
    with activity.track("harcamalar", what):
        return await _chat_json(http, system, user, schema)


async def _chat_json(http: httpx.AsyncClient, system: str, user: str, schema: dict) -> dict:
    payload = {
        "model": DEFAULT_MODEL,
        "stream": False,
        "think": False,
        "keep_alive": KEEP_ALIVE,
        "format": schema,
        "options": {"temperature": 0.1, "num_ctx": NUM_CTX},
        "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}],
    }
    for _ in range(3):
        try:
            resp = await http.post(f"{OLLAMA_URL}/api/chat", json=payload)
        except httpx.ConnectError:
            raise LLMError("Ollama'ya ulaşılamadı (çalışıyor mu?)")
        except httpx.TimeoutException:
            raise LLMError("Model zamanında yanıt vermedi")
        if resp.status_code != 200:
            try:
                message = str(resp.json().get("error", resp.text))
            except ValueError:
                message = resp.text
            if "think" in message.lower() and "think" in payload:
                payload.pop("think")
                continue
            raise LLMError(f"Ollama: {message}", retryable=resp.status_code != 404)
        content = (resp.json().get("message") or {}).get("content", "").strip()
        if content.startswith("```"):
            content = content.strip("`").removeprefix("json").strip()
        try:
            data = json.loads(content)
            if isinstance(data, dict):
                return data
        except json.JSONDecodeError:
            pass
    raise LLMError("Model geçerli bir yanıt üretemedi")
