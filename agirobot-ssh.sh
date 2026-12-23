#!/usr/bin/env bash
set -euo pipefail

SECRETS_FILE="${SECRETS_FILE:-$HOME/.secrets.env}"
SSH_USER="agi"

usage() {
  cat <<'EOF'
Usage: agirobot-ssh <robot-ip> [hdu|adu|mdu] [extra ssh args...]

Devices:
  hdu  (default) -> <robot-ip>
  adu            -> 10.42.10.11 (via <robot-ip>)
  mdu            -> 10.42.10.12 (via <robot-ip>)

Password is read from AGIROBOT_SSH_PASS in ~/.secrets.env (not committed to git).
EOF
  exit 1
}

if [[ $# -lt 1 ]]; then
  usage
fi

ROBOT_IP="$1"
shift

DEVICE="hdu"
if [[ $# -gt 0 ]]; then
  case "$1" in
    hdu|adu|mdu)
      DEVICE="$1"
      shift
      ;;
    -h|--help)
      usage
      ;;
  esac
fi

if [[ -z "${AGIROBOT_SSH_PASS:-}" && -f "$SECRETS_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$SECRETS_FILE"
fi

if [[ -z "${AGIROBOT_SSH_PASS:-}" ]]; then
  echo "Error: AGIROBOT_SSH_PASS is not set (checked env and $SECRETS_FILE)." >&2
  exit 1
fi

if ! command -v sshpass >/dev/null 2>&1; then
  echo "Error: sshpass is not installed. Run: sudo apt install sshpass" >&2
  exit 1
fi

SSH_OPTS=(
  -o StrictHostKeyChecking=accept-new
  -o ServerAliveInterval=30
)

export SSHPASS="$AGIROBOT_SSH_PASS"

PROXY_CMD="bash -c 'source \"$SECRETS_FILE\" && SSHPASS=\"\$AGIROBOT_SSH_PASS\" exec sshpass -e ssh -o StrictHostKeyChecking=accept-new -W %h:%p ${SSH_USER}@${ROBOT_IP}'"

case "$DEVICE" in
  hdu)
    exec sshpass -e ssh "${SSH_OPTS[@]}" "${SSH_USER}@${ROBOT_IP}" "$@"
    ;;
  adu)
    exec sshpass -e ssh "${SSH_OPTS[@]}" \
      -o "ProxyCommand=${PROXY_CMD}" \
      "${SSH_USER}@10.42.10.11" "$@"
    ;;
  mdu)
    exec sshpass -e ssh "${SSH_OPTS[@]}" \
      -o "ProxyCommand=${PROXY_CMD}" \
      "${SSH_USER}@10.42.10.12" "$@"
    ;;
esac
