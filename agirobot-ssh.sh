#!/usr/bin/env bash
set -euo pipefail

SECRETS_FILE="${SECRETS_FILE:-$HOME/.secrets.env}"
SSH_USER="agi"
KEY_FILE="$HOME/.ssh/id_ed25519"
PUB_KEY="${KEY_FILE}.pub"

usage() {
  cat <<'EOF'
Usage: agirobot-ssh <robot-ip> [hdu|adu|mdu] [extra ssh args...]

Devices:
  hdu  (default) -> <robot-ip>
  adu            -> 10.42.10.11 (via <robot-ip>)
  mdu            -> 10.42.10.12 (via <robot-ip>)

Tries passwordless SSH key login first.
If unreachable by key, prompts for the last 6 digits of the robot serial
number, installs your public key automatically, and connects seamlessly.
EOF
  exit 1
}

if [[ $# -lt 1 || "$1" == "-h" || "$1" == "--help" ]]; then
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

if [[ -f "$SECRETS_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$SECRETS_FILE"
fi
PASS_SUFFIX="${AGIROBOT_PASS_SUFFIX:-TyA3E3}"

SSH_OPTS=(
  -o StrictHostKeyChecking=accept-new
  -o ServerAliveInterval=30
)

case "$DEVICE" in
  hdu) TARGET_IP="$ROBOT_IP" ;;
  adu) TARGET_IP="10.42.10.11" ;;
  mdu) TARGET_IP="10.42.10.12" ;;
esac

ensure_local_key() {
  if [[ ! -f "$PUB_KEY" ]]; then
    mkdir -p "$HOME/.ssh"
    chmod 700 "$HOME/.ssh"
    ssh-keygen -t ed25519 -N "" -f "$KEY_FILE" -C "lijingguo1"
  fi
}

key_ok() {
  local target="$1" jump="${2:-}"
  if [[ -n "$jump" ]]; then
    ssh "${SSH_OPTS[@]}" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
      -o BatchMode=yes -o ConnectTimeout=5 \
      -J "${SSH_USER}@${jump}" "${SSH_USER}@${target}" true >/dev/null 2>&1
  else
    ssh "${SSH_OPTS[@]}" -o BatchMode=yes -o ConnectTimeout=5 \
      "${SSH_USER}@${target}" true >/dev/null 2>&1
  fi
}

connect_with_key() {
  if [[ "$DEVICE" == "hdu" ]]; then
    exec ssh "${SSH_OPTS[@]}" "${SSH_USER}@${TARGET_IP}" "$@"
  else
    exec ssh "${SSH_OPTS[@]}" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
      -J "${SSH_USER}@${ROBOT_IP}" "${SSH_USER}@${TARGET_IP}" "$@"
  fi
}

# 1. Fast path: try passwordless SSH key login directly
if [[ "$DEVICE" == "hdu" ]]; then
  if key_ok "$TARGET_IP"; then
    connect_with_key "$@"
  fi
else
  if key_ok "$TARGET_IP" "$ROBOT_IP"; then
    connect_with_key "$@"
  fi
fi

# 2. Key login failed -> prompt for last 6 chars of serial, copy key, then connect
if ! command -v sshpass >/dev/null 2>&1; then
  echo "Error: sshpass is not installed. Run: sudo apt install sshpass" >&2
  exit 1
fi

ensure_local_key

read -r -p "Key login failed. Enter last 6 chars of serial number for ${ROBOT_IP}: " SN6
if [[ -z "$SN6" ]]; then
  echo "Error: Serial number cannot be empty." >&2
  exit 1
fi
PASS="${SN6: -6}${PASS_SUFFIX}"

PASS_FILE="$(mktemp)"
chmod 600 "$PASS_FILE"
trap 'rm -f "$PASS_FILE"' EXIT
printf '%s' "$PASS" >"$PASS_FILE"

# Ensure hdu has our key first
if ! key_ok "$ROBOT_IP"; then
  echo "Installing public key on hdu (${ROBOT_IP})..."
  sshpass -f "$PASS_FILE" ssh-copy-id -i "$PUB_KEY" \
    -o StrictHostKeyChecking=accept-new \
    "${SSH_USER}@${ROBOT_IP}"
fi

# Install key on both adu and mdu via hdu during initialization
for node in adu mdu; do
  case "$node" in
    adu) node_ip="10.42.10.11" ;;
    mdu) node_ip="10.42.10.12" ;;
  esac
  if ! key_ok "$node_ip" "$ROBOT_IP"; then
    echo "Installing public key on ${node} (${node_ip}) via ${ROBOT_IP}..."
    sshpass -f "$PASS_FILE" ssh-copy-id -i "$PUB_KEY" \
      -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
      -o "ProxyJump=${SSH_USER}@${ROBOT_IP}" \
      "${SSH_USER}@${node_ip}" || echo "Warning: failed to install key on ${node} (${node_ip}), skipping." >&2
  fi
done

rm -f "$PASS_FILE"
trap - EXIT

connect_with_key "$@"
