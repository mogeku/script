#!/usr/bin/env bash
set -euo pipefail

SECRETS_FILE="${SECRETS_FILE:-$HOME/.secrets.env}"
HOSTS_FILE="${AGIROBOT_HOSTS_FILE:-$HOME/.agirobot_hosts}"
SSH_USER="agi"

usage() {
  cat <<'EOF'
Usage: agirobot-ssh <robot-ip> [hdu|adu|mdu] [-s <serial>] [extra ssh args...]

Devices:
  hdu  (default) -> <robot-ip>
  adu            -> 10.42.10.11 (via <robot-ip>)
  mdu            -> 10.42.10.12 (via <robot-ip>)

Options:
  -s, --serial <sn>  Robot serial number (last 6 chars + AGIROBOT_PASS_SUFFIX).
                     Automatically cached in ~/.agirobot_hosts per IP.
  -h, --help         Show this help message.

Secrets are read from ~/.secrets.env (not committed to git).
EOF
  exit 1
}

if [[ $# -lt 1 ]]; then
  usage
fi

if [[ "$1" == "-h" || "$1" == "--help" ]]; then
  usage
fi

ROBOT_IP="$1"
shift

DEVICE="hdu"
SERIAL=""
EXTRA_ARGS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    hdu|adu|mdu)
      DEVICE="$1"
      shift
      ;;
    -s|--serial)
      if [[ $# -lt 2 ]]; then
        echo "Error: $1 requires a serial number argument." >&2
        exit 1
      fi
      SERIAL="$2"
      shift 2
      ;;
    -h|--help)
      usage
      ;;
    *)
      EXTRA_ARGS+=("$1")
      shift
      ;;
  esac
done

if [[ -f "$SECRETS_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$SECRETS_FILE"
fi

if ! command -v sshpass >/dev/null 2>&1; then
  echo "Error: sshpass is not installed. Run: sudo apt install sshpass" >&2
  exit 1
fi

get_cached_serial() {
  local ip="$1"
  [[ -f "$HOSTS_FILE" ]] || return 0
  awk -F= -v ip="$ip" '$1 == ip { print $2; exit }' "$HOSTS_FILE"
}

save_cached_serial() {
  local ip="$1" sn6="$2" tmp
  touch "$HOSTS_FILE"
  chmod 600 "$HOSTS_FILE"
  tmp="$(mktemp)"
  awk -F= -v ip="$ip" '$1 != ip' "$HOSTS_FILE" >"$tmp"
  printf '%s=%s\n' "$ip" "$sn6" >>"$tmp"
  mv "$tmp" "$HOSTS_FILE"
  chmod 600 "$HOSTS_FILE"
}

PASS=""
if [[ -n "$SERIAL" ]]; then
  SN6="${SERIAL: -6}"
  save_cached_serial "$ROBOT_IP" "$SN6"
  if [[ -n "${AGIROBOT_PASS_SUFFIX:-}" ]]; then
    PASS="${SN6}${AGIROBOT_PASS_SUFFIX}"
  fi
else
  CACHED_SN6="$(get_cached_serial "$ROBOT_IP")"
  if [[ -n "$CACHED_SN6" && -n "${AGIROBOT_PASS_SUFFIX:-}" ]]; then
    PASS="${CACHED_SN6}${AGIROBOT_PASS_SUFFIX}"
  elif [[ -n "${AGIROBOT_SSH_PASS:-}" ]]; then
    PASS="$AGIROBOT_SSH_PASS"
  fi
fi

if [[ -z "$PASS" && -t 0 && -n "${AGIROBOT_PASS_SUFFIX:-}" ]]; then
  read -r -p "Enter serial number for ${ROBOT_IP} (will cache last 6 chars): " INPUT_SN
  if [[ -n "$INPUT_SN" ]]; then
    SN6="${INPUT_SN: -6}"
    save_cached_serial "$ROBOT_IP" "$SN6"
    PASS="${SN6}${AGIROBOT_PASS_SUFFIX}"
  fi
fi

if [[ -z "$PASS" ]]; then
  echo "Error: Cannot determine password for ${ROBOT_IP}. Pass -s <serial> or set AGIROBOT_SSH_PASS in $SECRETS_FILE." >&2
  exit 1
fi

SSH_OPTS=(
  -o StrictHostKeyChecking=accept-new
  -o ServerAliveInterval=30
)

export SSHPASS="$PASS"
# Pass password to ProxyCommand via a short-lived temp file (600) so it never appears in ps
PASS_FILE=""
cleanup() {
  [[ -n "$PASS_FILE" && -f "$PASS_FILE" ]] && rm -f "$PASS_FILE"
}
trap cleanup EXIT

case "$DEVICE" in
  hdu)
    exec sshpass -e ssh "${SSH_OPTS[@]}" "${SSH_USER}@${ROBOT_IP}" "${EXTRA_ARGS[@]}"
    ;;
  adu)
    PASS_FILE="$(mktemp)"
    chmod 600 "$PASS_FILE"
    printf '%s' "$PASS" >"$PASS_FILE"
    sshpass -f "$PASS_FILE" ssh "${SSH_OPTS[@]}" \
      -o "ProxyCommand=sshpass -f '$PASS_FILE' ssh -o StrictHostKeyChecking=accept-new -W %h:%p ${SSH_USER}@${ROBOT_IP}" \
      "${SSH_USER}@10.42.10.11" "${EXTRA_ARGS[@]}"
    ;;
  mdu)
    PASS_FILE="$(mktemp)"
    chmod 600 "$PASS_FILE"
    printf '%s' "$PASS" >"$PASS_FILE"
    sshpass -f "$PASS_FILE" ssh "${SSH_OPTS[@]}" \
      -o "ProxyCommand=sshpass -f '$PASS_FILE' ssh -o StrictHostKeyChecking=accept-new -W %h:%p ${SSH_USER}@${ROBOT_IP}" \
      "${SSH_USER}@10.42.10.12" "${EXTRA_ARGS[@]}"
    ;;
esac
