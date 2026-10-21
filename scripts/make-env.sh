#!/usr/bin/env bash
# Creates .env from .env.example with random secrets and this machine's LAN IP.
# Never overwrites an existing .env.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ -f .env ]]; then
  echo ".env already exists — leaving it alone."
  exit 0
fi

rand() { openssl rand -hex "$1"; }
lan_ip() {
  if command -v ipconfig >/dev/null 2>&1; then
    ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || echo 127.0.0.1
  else
    hostname -I 2>/dev/null | awk '{print $1}' || echo 127.0.0.1
  fi
}

cp .env.example .env
password="$(rand 6)"
sed -i.bak \
  -e "s|^PUBLIC_HOST=.*|PUBLIC_HOST=$(lan_ip)|" \
  -e "s|^DASHBOARD_PASSWORD=.*|DASHBOARD_PASSWORD=${password}|" \
  -e "s|^SESSION_SECRET=.*|SESSION_SECRET=$(rand 32)|" \
  -e "s|^LIVEKIT_API_SECRET=.*|LIVEKIT_API_SECRET=$(rand 24)|" \
  -e "s|^MINIO_ROOT_PASSWORD=.*|MINIO_ROOT_PASSWORD=$(rand 16)|" \
  .env
rm -f .env.bak
chmod 600 .env

echo "Created .env"
echo "  PUBLIC_HOST        = $(grep '^PUBLIC_HOST=' .env | cut -d= -f2)"
echo "  DASHBOARD_PASSWORD = ${password}"
echo "Add ANTHROPIC_API_KEY and ELEVENLABS_API_KEY to .env before asking questions."
