#!/usr/bin/env bash
# Prints the address phones use to reach this machine (PUBLIC_HOST: LiveKit's --node-ip and the
# LiveKit URL in /api/config). The Mac's Wi-Fi address changes often (2026-11-30: .20.175 ->
# .10.36 -> .10.53 in one evening), and a stale address breaks live video without any error, so:
#
#   PUBLIC_HOST=auto (or empty)            -> this machine's current address (en0, then en1, ...)
#   PUBLIC_HOST=tailscale                  -> this machine's Tailscale address (`tailscale ip -4`), so a
#                                             phone with Tailscale on reaches the API and live video from
#                                             any network; the current address, with a warning, if
#                                             Tailscale is not running
#   an IPv4 address this machine no longer has -> the current address, with a warning
#   anything else (an address it has, 127.0.0.1, a host name such as the AWS domain) -> unchanged
#
#   scripts/public-host.sh [configured]    default: $PUBLIC_HOST, else .env's PUBLIC_HOST, else auto
#
# The address goes to stdout; what was decided goes to stderr, so start logs show it.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [[ $# -gt 0 ]]; then
  configured="$1"
elif [[ -n "${PUBLIC_HOST+set}" ]]; then
  configured="$PUBLIC_HOST"
elif [[ -f "$ROOT/.env" ]]; then
  configured="$(grep -E '^PUBLIC_HOST=' "$ROOT/.env" | tail -1 | cut -d= -f2- | tr -d "\"' ")"
else
  configured=""
fi

current_ip() {
  local ip=""
  if command -v ipconfig >/dev/null 2>&1; then  # macOS: Wi-Fi is en0 on laptops, en1 on some desktops
    ip="$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || true)"
  fi
  if [[ -z "$ip" ]] && hostname -I >/dev/null 2>&1; then  # Linux
    ip="$(hostname -I | awk '{print $1}')"
  fi
  echo "${ip:-127.0.0.1}"
}

is_local_ip() {
  if command -v ifconfig >/dev/null 2>&1; then
    ifconfig 2>/dev/null | grep -q "inet $1 "
  else
    ip -4 addr 2>/dev/null | grep -q "inet $1/"
  fi
}

tailscale_ip() {
  command -v tailscale >/dev/null 2>&1 || return 0
  tailscale ip -4 2>/dev/null | head -1 || true
}

case "$configured" in
  tailscale | TAILSCALE)
    host="$(tailscale_ip)"
    if [[ -n "$host" ]]; then
      echo "PUBLIC_HOST=tailscale -> $host (this machine's Tailscale address)" >&2
    else
      host="$(current_ip)"
      echo "PUBLIC_HOST=tailscale but Tailscale is not running -> using $host (start it:" \
        "sudo brew services start tailscale)" >&2
    fi
    ;;
  "" | auto | AUTO)
    host="$(current_ip)"
    echo "PUBLIC_HOST=auto -> $host (this machine's current network address)" >&2
    ;;
  *)
    if [[ "$configured" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ && "$configured" != 127.* ]] \
      && ! is_local_ip "$configured"; then
      host="$(current_ip)"
      echo "PUBLIC_HOST=$configured is not an address of this machine any more -> using $host" \
        "(set PUBLIC_HOST=auto in .env to follow the Wi-Fi without this warning)" >&2
    else
      host="$configured"
    fi
    ;;
esac
echo "$host"
