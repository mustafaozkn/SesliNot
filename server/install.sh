#!/usr/bin/env bash
# Ev AI sunucusunu kurar ve bilgisayar açılınca kendiliğinden başlayan bir servis yapar.
# Kullanım (normal kullanıcınla, sudo OLMADAN):  ./install.sh
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
RUN_USER="$(id -un)"

if [ "$(id -u)" -eq 0 ]; then
  echo "Bu betiği sudo olmadan çalıştır: ./install.sh" >&2
  exit 1
fi

echo "==> Gerekli paketler (python3-venv)"
sudo apt-get update -qq
sudo apt-get install -y -qq python3-venv

echo "==> Python ortamı: $DIR/.venv"
python3 -m venv "$DIR/.venv"
"$DIR/.venv/bin/pip" install -q --upgrade pip
"$DIR/.venv/bin/pip" install -q -r "$DIR/requirements.txt"

if [ ! -f "$DIR/config.env" ]; then
  cp "$DIR/config.env.example" "$DIR/config.env"
  echo "==> config.env oluşturuldu"
fi

echo "==> systemd servisi: sesli-ai"
sudo tee /etc/systemd/system/sesli-ai.service >/dev/null <<EOF
[Unit]
Description=Ev AI sunucusu (Sesli Not)
After=network-online.target ollama.service
Wants=network-online.target

[Service]
User=$RUN_USER
WorkingDirectory=$DIR
EnvironmentFile=$DIR/config.env
ExecStart=$DIR/.venv/bin/uvicorn app:app --host 127.0.0.1 --port 8000 --proxy-headers
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable --now sesli-ai
sleep 2

echo
if curl -fsS http://127.0.0.1:8000/health; then
  echo
  echo "✓ Sunucu çalışıyor: http://127.0.0.1:8000"
else
  echo "✗ Sunucu yanıt vermedi. Günlük: journalctl -u sesli-ai -n 50" >&2
  exit 1
fi
