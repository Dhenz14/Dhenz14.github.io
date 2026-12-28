#!/bin/sh
# DESK Universal Join Script (POSIX sh / bash)
# Single-Pool-Forever: pool_23ACB9758EFE021E / @curatorhulk
# Role: member only (backup_coordinator=false) | ZERO Hive keys | ZERO third-party tunnels
# Transport cascade: LAN -> Hive Doorbell P2P -> Sovereign HivePoA Relay

set -eu

POOL_ID="pool_23ACB9758EFE021E"
COORDINATOR_ACCOUNT="curatorhulk"
DEFAULT_RESOURCES="compute"
DEFAULT_VERSION="1.0.0"
RELEASE_BASE="https://github.com/Dhenz14/HivePoA/releases/download/desk-cloud-v1.0.0"
INSTALL_DIR="${DESK_CLOUD_INSTALL_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/desk-cloud}"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/desk-cloud"

ACTION="join"
NODE_NAME=""
COORDINATOR_URL=""
INVITE_CODE=""
LAN_ONLY=0
RESOURCES="$DEFAULT_RESOURCES"

usage() {
  cat <<'EOF'
DESK Universal Joiner — Single-Pool-Forever (pool_23ACB9758EFE021E / @curatorhulk)

Usage:
  curl -sSL https://dhenz14.github.io/join.sh | sh
  curl -sSL https://dhenz14.github.io/join.sh | sh -s -- [options]

Options:
  --name <label>                 Friendly PC/VM name (used with --coordinator + --invite)
  --coordinator <url>            LAN coordinator URL (pairs with --invite for join.py)
  --invite <code>                Invite code (e.g. DESK-JOIN-XXXX)
  --lan                          LAN-only mode (passes --lan-only to desk-cloud join)
  --resources <compute[,storage]> Contributed resources (default: compute)
  --state-dir <dir>              Owner-only state directory
  --status                       Show live joiner status
  --leave                        Cleanly leave the pool and stop
  --help, -h                     Show this help

Guarantees:
  - Always joins as role=member, backup_coordinator=false (never creates a new pool)
  - Zero Hive posting keys required
  - Zero third-party tunnels (LAN -> Hive Doorbell P2P -> Sovereign HivePoA Relay)
  - SHA-256 verified downloads before execution
EOF
}

emit_json_fallback() {
  reason="$1"
  message="$2"
  arch_label="${3:-unknown}"
  cat <<EOF
{
  "ok": false,
  "status": "${reason}",
  "pool_id": "${POOL_ID}",
  "coordinator_account": "${COORDINATOR_ACCOUNT}",
  "role": "member",
  "backup_coordinator": false,
  "requires_hive_keys": false,
  "third_party_tunnels": false,
  "transport_cascade": ["lan", "hive_doorbell_p2p", "sovereign_hivepoa_relay"],
  "arch": "${arch_label}",
  "release_base": "${RELEASE_BASE}",
  "message": "${message}",
  "alternatives": {
    "lan_invite": "curl -sSL https://dhenz14.github.io/join.sh | sh -s -- --coordinator <LAN_URL> --invite <DESK-JOIN-CODE> --name <PC_NAME>",
    "desktop_download": "https://dhenz14.github.io/",
    "future_alias": "https://desksi.io/ (DNS pending)",
    "ai_guide": "https://dhenz14.github.io/llms.txt"
  }
}
EOF
}

fetch_file() {
  url="$1"
  dest="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --retry 2 --connect-timeout 15 --max-time 180 -o "$dest" "$url"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$dest" "$url"
  else
    echo "error: curl or wget is required." >&2
    return 1
  fi
}

sha256_of() {
  file="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$file" | awk '{print tolower($1)}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$file" | awk '{print tolower($1)}'
  elif command -v openssl >/dev/null 2>&1; then
    openssl dgst -sha256 "$file" | awk '{print tolower($NF)}'
  else
    echo "error: sha256sum, shasum, or openssl is required to verify download integrity." >&2
    return 1
  fi
}

find_desk_cloud_bin() {
  if [ -x "$INSTALL_DIR/desk-cloud" ]; then
    printf '%s\n' "$INSTALL_DIR/desk-cloud"
    return 0
  fi
  if command -v desk-cloud >/dev/null 2>&1; then
    command -v desk-cloud
    return 0
  fi
  return 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --name)
      [ "$#" -ge 2 ] || { echo "error: --name requires a value" >&2; exit 2; }
      NODE_NAME="$2"
      shift 2
      ;;
    --name=*)
      NODE_NAME="${1#--name=}"
      shift
      ;;
    --coordinator)
      [ "$#" -ge 2 ] || { echo "error: --coordinator requires a value" >&2; exit 2; }
      COORDINATOR_URL="$2"
      shift 2
      ;;
    --coordinator=*)
      COORDINATOR_URL="${1#--coordinator=}"
      shift
      ;;
    --invite)
      [ "$#" -ge 2 ] || { echo "error: --invite requires a value" >&2; exit 2; }
      INVITE_CODE="$2"
      shift 2
      ;;
    --invite=*)
      INVITE_CODE="${1#--invite=}"
      shift
      ;;
    --resources)
      [ "$#" -ge 2 ] || { echo "error: --resources requires a value" >&2; exit 2; }
      RESOURCES="$2"
      shift 2
      ;;
    --resources=*)
      RESOURCES="${1#--resources=}"
      shift
      ;;
    --state-dir)
      [ "$#" -ge 2 ] || { echo "error: --state-dir requires a value" >&2; exit 2; }
      STATE_DIR="$2"
      shift 2
      ;;
    --state-dir=*)
      STATE_DIR="${1#--state-dir=}"
      shift
      ;;
    --lan)
      LAN_ONLY=1
      shift
      ;;
    --status)
      ACTION="status"
      shift
      ;;
    --leave)
      ACTION="leave"
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

case "$RESOURCES" in
  compute|storage|compute,storage|storage,compute) ;;
  *)
    echo "error: --resources must be compute, storage, or compute,storage" >&2
    exit 2
    ;;
esac

if [ "$ACTION" = "status" ] || [ "$ACTION" = "leave" ]; then
  if BIN_PATH="$(find_desk_cloud_bin)"; then
    exec "$BIN_PATH" "$ACTION" --state-dir "$STATE_DIR"
  fi
  emit_json_fallback "not_installed" "desk-cloud is not installed in ${INSTALL_DIR}. Run join.sh without --${ACTION} first."
  exit 0
fi

# Mode (a): Explicit --coordinator + --invite uses zero-dependency Python joiner from <coordinator>/join.py
if [ -n "$COORDINATOR_URL" ] || [ -n "$INVITE_CODE" ]; then
  if [ -z "$COORDINATOR_URL" ] || [ -z "$INVITE_CODE" ]; then
    echo "error: --coordinator and --invite must be provided together." >&2
    exit 2
  fi
  COORDINATOR_URL="${COORDINATOR_URL%/}"
  case "$COORDINATOR_URL" in
    http://*|https://*) ;;
    *)
      echo "error: --coordinator must start with http:// or https://" >&2
      exit 2
      ;;
  esac
  if ! command -v python3 >/dev/null 2>&1; then
    emit_json_fallback "python3_missing" "python3 is required for direct LAN invite join (<coordinator>/join.py)."
    exit 1
  fi
  if [ -z "$NODE_NAME" ]; then
    NODE_NAME="$(hostname 2>/dev/null || printf '%s' 'desk-member')"
  fi
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT INT TERM
  JOIN_PY="$TMP_DIR/join.py"
  if ! fetch_file "${COORDINATOR_URL}/join.py" "$JOIN_PY" || [ ! -s "$JOIN_PY" ]; then
    emit_json_fallback "coordinator_unreachable" "Could not fetch ${COORDINATOR_URL}/join.py. Confirm the coordinator URL and LAN reachability."
    exit 1
  fi
  python3 "$JOIN_PY" --coordinator "$COORDINATOR_URL" --invite "$INVITE_CODE" --name "$NODE_NAME"
  exit $?
fi

# Mode (b): Sovereign Single-Pool-Forever join via SHA-256 verified desk-cloud tarball
UNAME_S="$(uname -s 2>/dev/null || echo unknown)"
UNAME_M="$(uname -m 2>/dev/null || echo unknown)"

case "$UNAME_S" in
  Linux*) OS_KEY="linux" ;;
  Darwin*) OS_KEY="darwin" ;;
  *)
    emit_json_fallback "unsupported_os" "Unsupported OS (${UNAME_S}). Use join.ps1 on Windows or DESK Desktop from https://dhenz14.github.io/." "${UNAME_S}-${UNAME_M}"
    exit 1
    ;;
esac

case "$UNAME_M" in
  x86_64|amd64) ARCH_KEY="x64" ;;
  aarch64|arm64) ARCH_KEY="arm64" ;;
  *)
    emit_json_fallback "unsupported_arch" "Unsupported CPU architecture (${UNAME_M}). Only x86_64 (x64) and aarch64 (arm64) are supported." "${OS_KEY}-${UNAME_M}"
    exit 1
    ;;
esac

PLATFORM_LABEL="${OS_KEY}-${ARCH_KEY}"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT INT TERM

ARCHIVE_NAME="desk-cloud-${DEFAULT_VERSION}-${OS_KEY}-${ARCH_KEY}.tar.gz"
ARCHIVE_URL="${RELEASE_BASE}/${ARCHIVE_NAME}"
SHA_URL="${ARCHIVE_URL}.sha256"
EXPECTED_SHA=""

# Prefer manifest.json when published so latest release versions resolve automatically.
MANIFEST_FILE="$TMP_DIR/manifest.json"
if fetch_file "${RELEASE_BASE}/manifest.json" "$MANIFEST_FILE" 2>/dev/null && [ -s "$MANIFEST_FILE" ]; then
  if command -v python3 >/dev/null 2>&1; then
    PARSED="$(python3 - "$MANIFEST_FILE" "$ARCH_KEY" <<'PY' 2>/dev/null || true
import json, os, sys
try:
    data = json.load(open(sys.argv[1], "r", encoding="utf-8"))
    entry = data.get(sys.argv[2])
    if isinstance(entry, dict) and entry.get("file") and entry.get("sha256"):
        print(f"{os.path.basename(str(entry['file']))}|{str(entry['sha256']).strip().lower()}")
except Exception:
    pass
PY
)"
    if [ -n "$PARSED" ]; then
      MANIFEST_NAME="${PARSED%%|*}"
      MANIFEST_SHA="${PARSED#*|}"
      if [ -n "$MANIFEST_NAME" ] && [ -n "$MANIFEST_SHA" ]; then
        case "$MANIFEST_NAME" in
          *"-${OS_KEY}-${ARCH_KEY}.tar.gz")
            ARCHIVE_NAME="$MANIFEST_NAME"
            ARCHIVE_URL="${RELEASE_BASE}/${ARCHIVE_NAME}"
            SHA_URL="${ARCHIVE_URL}.sha256"
            EXPECTED_SHA="$MANIFEST_SHA"
            ;;
        esac
      fi
    fi
  fi
fi

ARCHIVE_FILE="$TMP_DIR/$ARCHIVE_NAME"
if ! fetch_file "$ARCHIVE_URL" "$ARCHIVE_FILE" 2>/dev/null || [ ! -s "$ARCHIVE_FILE" ]; then
  emit_json_fallback "release_asset_unavailable" "Prebuilt desk-cloud tarball (${ARCHIVE_NAME}) is not published yet at GitHub Releases. Join directly via LAN invite or download DESK Desktop from https://dhenz14.github.io/." "$PLATFORM_LABEL"
  exit 1
fi

if [ -z "$EXPECTED_SHA" ]; then
  SHA_FILE="$TMP_DIR/${ARCHIVE_NAME}.sha256"
  if ! fetch_file "$SHA_URL" "$SHA_FILE" 2>/dev/null || [ ! -s "$SHA_FILE" ]; then
    emit_json_fallback "checksum_unavailable" "Refusing unverified download: SHA-256 file (${SHA_URL}) could not be fetched." "$PLATFORM_LABEL"
    exit 1
  fi
  EXPECTED_SHA="$(awk 'NR==1 {print tolower($1)}' "$SHA_FILE")"
fi

case "$EXPECTED_SHA" in
  [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*)
    if [ "${#EXPECTED_SHA}" -ne 64 ]; then
      emit_json_fallback "checksum_invalid" "Refusing unverified download: expected SHA-256 digest is not 64 hex characters." "$PLATFORM_LABEL"
      exit 1
    fi
    ;;
  *)
    emit_json_fallback "checksum_invalid" "Refusing unverified download: expected SHA-256 digest is malformed." "$PLATFORM_LABEL"
    exit 1
    ;;
esac

ACTUAL_SHA="$(sha256_of "$ARCHIVE_FILE")"
if [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
  emit_json_fallback "checksum_mismatch" "SHA-256 verification failed for ${ARCHIVE_NAME}. Expected ${EXPECTED_SHA}, got ${ACTUAL_SHA}." "$PLATFORM_LABEL"
  exit 1
fi

EXTRACT_DIR="$TMP_DIR/extract"
mkdir -p "$EXTRACT_DIR"
tar -C "$EXTRACT_DIR" -xzf "$ARCHIVE_FILE"

TOP_DIR=""
for candidate in "$EXTRACT_DIR"/*; do
  if [ -d "$candidate" ] && [ -x "$candidate/desk-cloud" ]; then
    TOP_DIR="$candidate"
    break
  fi
done
if [ -z "$TOP_DIR" ]; then
  emit_json_fallback "archive_layout_invalid" "Downloaded archive did not contain an executable desk-cloud launcher." "$PLATFORM_LABEL"
  exit 1
fi

INSTALL_PARENT="$(dirname "$INSTALL_DIR")"
mkdir -p "$INSTALL_PARENT"
rm -rf "${INSTALL_DIR}.tmp"
mv "$TOP_DIR" "${INSTALL_DIR}.tmp"
rm -rf "$INSTALL_DIR"
mv "${INSTALL_DIR}.tmp" "$INSTALL_DIR"

echo "DESK verified SHA-256 (${ACTUAL_SHA}) — joining Single-Pool-Forever ${POOL_ID} (@${COORDINATOR_ACCOUNT}) as role=member..."
MAGNET_FLAG=""
MAGNET_ARG=""
if [ "$LAN_ONLY" -eq 0 ]; then
  mkdir -p "$STATE_DIR"
  chmod 700 "$STATE_DIR" 2>/dev/null || true
  MAGNET_LOCAL="$STATE_DIR/pool-magnet.json"
  if (fetch_file "https://dhenz14.github.io/pool.json" "$MAGNET_LOCAL.tmp" 2>/dev/null || fetch_file "${RELEASE_BASE}/pool.json" "$MAGNET_LOCAL.tmp" 2>/dev/null) && grep -q "\"poolId\"" "$MAGNET_LOCAL.tmp" 2>/dev/null; then
    mv "$MAGNET_LOCAL.tmp" "$MAGNET_LOCAL"
    chmod 600 "$MAGNET_LOCAL" 2>/dev/null || true
    MAGNET_FLAG="--magnet"
    MAGNET_ARG="$MAGNET_LOCAL"
  else
    rm -f "$MAGNET_LOCAL.tmp"
  fi
fi

if [ "$LAN_ONLY" -eq 1 ]; then
  exec "$INSTALL_DIR/desk-cloud" join \
    --coordinator-account "$COORDINATOR_ACCOUNT" \
    --pool-id "$POOL_ID" \
    --resources "$RESOURCES" \
    --state-dir "$STATE_DIR" \
    --lan-only
elif [ -n "$MAGNET_FLAG" ]; then
  exec "$INSTALL_DIR/desk-cloud" join \
    "$MAGNET_FLAG" "$MAGNET_ARG" \
    --pool-id "$POOL_ID" \
    --resources "$RESOURCES" \
    --state-dir "$STATE_DIR" \
    --require-peer
else
  exec "$INSTALL_DIR/desk-cloud" join \
    --coordinator-account "$COORDINATOR_ACCOUNT" \
    --pool-id "$POOL_ID" \
    --resources "$RESOURCES" \
    --state-dir "$STATE_DIR"
fi
