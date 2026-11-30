#!/usr/bin/env bash
# Pinned MDK SDK (libmdk) preparation for the FVP plugin.
#
# The archive is fetched once under hard time limits, checked against
# scripts/mdk-sdk.lock.json before it is extracted or activated, and installed
# with an atomic swap so a failed run never destroys the last good cache.
# Native builds only read this cache.
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(dirname -- "$SCRIPT_DIR")

CACHE_DIR=''
PLATFORM=''
LOCK_FILE=''
OFFLINE=0
VALIDATE_ONLY=0
SOURCE_BASE_URL=''
RETRIES=3
TIMEOUT_SECONDS=900
RETRY_DELAY_SECONDS=5

usage() {
  cat <<'USAGE'
Usage: scripts/prepare_mdk_sdk.sh [options]

  --cache-dir DIR            cache root (default: <repo>/.local/mdk-sdk)
  --platform NAME            windows-x64 | linux-x64 (default: host platform)
  --lock-file FILE           pin file (default: scripts/mdk-sdk.lock.json)
  --offline                  never download; fail when the cache is not usable
  --validate-only            verify the prepared cache and exit (no download, no extraction)
  --source-base-url URL      replace the download base URL (local fixtures, mirrors)
  --retries N                download attempts (default: 3)
  --timeout-seconds N        per-attempt network timeout (default: 900)
  --retry-delay-seconds N    delay between attempts (default: 5)
  --help                     show this help
USAGE
}

while [ $# -gt 0 ]; do
  case "$1" in
    --cache-dir) CACHE_DIR=${2:?}; shift 2 ;;
    --cache-dir=*) CACHE_DIR=${1#*=}; shift ;;
    --platform) PLATFORM=${2:?}; shift 2 ;;
    --platform=*) PLATFORM=${1#*=}; shift ;;
    --lock-file) LOCK_FILE=${2:?}; shift 2 ;;
    --lock-file=*) LOCK_FILE=${1#*=}; shift ;;
    --offline) OFFLINE=1; shift ;;
    --validate-only) VALIDATE_ONLY=1; shift ;;
    --source-base-url) SOURCE_BASE_URL=${2:?}; shift 2 ;;
    --source-base-url=*) SOURCE_BASE_URL=${1#*=}; shift ;;
    --retries) RETRIES=${2:?}; shift 2 ;;
    --retries=*) RETRIES=${1#*=}; shift ;;
    --timeout-seconds) TIMEOUT_SECONDS=${2:?}; shift 2 ;;
    --timeout-seconds=*) TIMEOUT_SECONDS=${1#*=}; shift ;;
    --retry-delay-seconds) RETRY_DELAY_SECONDS=${2:?}; shift 2 ;;
    --retry-delay-seconds=*) RETRY_DELAY_SECONDS=${1#*=}; shift ;;
    --help|-h) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

case "$RETRIES" in ''|*[!0-9]*) echo '--retries must be a positive integer' >&2; exit 2 ;; esac
case "$TIMEOUT_SECONDS" in ''|*[!0-9]*) echo '--timeout-seconds must be a positive integer' >&2; exit 2 ;; esac
case "$RETRY_DELAY_SECONDS" in ''|*[!0-9]*) echo '--retry-delay-seconds must be a non-negative integer' >&2; exit 2 ;; esac
[ "$RETRIES" -ge 1 ] || { echo '--retries must be a positive integer' >&2; exit 2; }
[ "$TIMEOUT_SECONDS" -ge 1 ] || { echo '--timeout-seconds must be a positive integer' >&2; exit 2; }

if [ -z "$LOCK_FILE" ]; then LOCK_FILE="$SCRIPT_DIR/mdk-sdk.lock.json"; fi
if [ ! -f "$LOCK_FILE" ]; then echo "MDK SDK lock file not found: $LOCK_FILE" >&2; exit 1; fi

command -v python3 >/dev/null 2>&1 || { echo 'python3 is required to read the MDK SDK pin file' >&2; exit 1; }

lock_get() {
  python3 - "$LOCK_FILE" "$1" "$2" <<'PY'
import json, sys
lock = json.load(open(sys.argv[1], encoding='utf-8'))
value = lock
for part in sys.argv[2].split('.'):
    value = value[part]
print(value)
PY
}

if [ -z "$PLATFORM" ]; then
  case "$(uname -s)" in
    Linux) PLATFORM=linux-x64 ;;
    *) echo 'Unsupported host platform; pass --platform explicitly' >&2; exit 1 ;;
  esac
fi

if [ -z "$CACHE_DIR" ]; then CACHE_DIR="$REPO_ROOT/$(lock_get cacheDir)"; fi

SHA256=$(lock_get "platforms.$PLATFORM.sha256" 2>/dev/null || true)
if [ -z "$SHA256" ]; then echo "Platform '$PLATFORM' is not pinned in $LOCK_FILE" >&2; exit 1; fi
SHA256=$(printf '%s' "$SHA256" | tr 'A-Z' 'a-z')
SIZE=$(lock_get "platforms.$PLATFORM.size")
STAGED_NAME=$(lock_get "platforms.$PLATFORM.stagedName")
PINNED_URL=$(lock_get "platforms.$PLATFORM.url")
SDK_VERSION=$(lock_get sdk.version)
EXTRACT_ROOT=$(lock_get sdk.extractRoot)
EXTRACT_MARKER=$(lock_get sdk.extractMarker)
VERSION_HEADER=$(lock_get sdk.versionHeader)

ARCHIVE="$CACHE_DIR/$STAGED_NAME"
SDK_DIR="$CACHE_DIR/extracted/$PLATFORM"
STAMP="$SDK_DIR/.mdk-sdk-archive.sha256"
MANIFEST="$CACHE_DIR/manifest-$PLATFORM.json"
if [ -n "$SOURCE_BASE_URL" ]; then DOWNLOAD_URL="${SOURCE_BASE_URL%/}/$STAGED_NAME"; else DOWNLOAD_URL="$PINNED_URL"; fi

file_sha256() { sha256sum -- "$1" | cut -d' ' -f1 | tr 'A-Z' 'a-z'; }

archive_state() {
  if [ ! -f "$ARCHIVE" ]; then echo missing; return; fi
  local actual
  actual=$(file_sha256 "$ARCHIVE")
  if [ "$actual" != "$SHA256" ]; then echo "corrupt:sha256=$actual"; return; fi
  local length
  length=$(wc -c < "$ARCHIVE" | tr -d ' ')
  if [ "$length" != "$SIZE" ]; then echo "corrupt:size=$length"; return; fi
  echo ok
}

extracted_state() {
  if [ ! -f "$SDK_DIR/$EXTRACT_MARKER" ]; then echo missing; return; fi
  if [ ! -f "$STAMP" ]; then echo missing:stamp; return; fi
  local cached
  cached=$(tr -d '[:space:]' < "$STAMP" | tr 'A-Z' 'a-z')
  if [ "$cached" != "$SHA256" ]; then echo "stale:sha256=$cached"; return; fi
  echo ok
}

sdk_version() {
  local header="$SDK_DIR/$VERSION_HEADER"
  [ -f "$header" ] || { echo "MDK SDK version header not found: $header" >&2; return 1; }
  local major minor micro
  major=$(sed -n 's/^[[:space:]]*#[[:space:]]*define[[:space:]]\{1,\}MDK_MAJOR[[:space:]]\{1,\}\([0-9]\{1,\}\).*/\1/p' "$header" | head -n 1)
  minor=$(sed -n 's/^[[:space:]]*#[[:space:]]*define[[:space:]]\{1,\}MDK_MINOR[[:space:]]\{1,\}\([0-9]\{1,\}\).*/\1/p' "$header" | head -n 1)
  micro=$(sed -n 's/^[[:space:]]*#[[:space:]]*define[[:space:]]\{1,\}MDK_MICRO[[:space:]]\{1,\}\([0-9]\{1,\}\).*/\1/p' "$header" | head -n 1)
  if [ -z "$major" ] || [ -z "$minor" ] || [ -z "$micro" ]; then echo "Cannot read MDK version macros from $header" >&2; return 1; fi
  echo "$major.$minor.$micro"
}

check_sdk_version() {
  local actual
  actual=$(sdk_version)
  if [ "$actual" != "$SDK_VERSION" ]; then
    echo "Extracted MDK SDK reports version $actual but $LOCK_FILE pins $SDK_VERSION" >&2
    return 1
  fi
  echo "$actual"
}

download_archive() {
  command -v curl >/dev/null 2>&1 || { echo 'curl is required to fetch the pinned MDK SDK archive' >&2; return 1; }
  mkdir -p -- "$CACHE_DIR"
  local partial="$ARCHIVE.part"
  local attempt actual
  for attempt in $(seq 1 "$RETRIES"); do
    rm -f -- "$partial"
    echo "downloading $DOWNLOAD_URL (attempt $attempt/$RETRIES)"
    # --speed-limit/--speed-time turn a stalled peer into a fast, explicit
    # failure instead of an indefinite wait.
    local rc=0
    curl --fail --silent --show-error --location \
        --max-time "$TIMEOUT_SECONDS" --speed-limit 1024 --speed-time 60 \
        --output "$partial" "$DOWNLOAD_URL" || rc=$?
    if [ "$rc" -ne 0 ]; then
      rm -f -- "$partial"
      echo "failed      download (curl exit $rc)"
      if [ "$attempt" -lt "$RETRIES" ]; then sleep "$RETRY_DELAY_SECONDS"; fi
      continue
    fi
    actual=$(file_sha256 "$partial")
    if [ "$actual" != "$SHA256" ]; then
      rm -f -- "$partial"
      echo "SHA-256 mismatch for $DOWNLOAD_URL" >&2
      echo "  expected: $SHA256" >&2
      echo "  actual:   $actual" >&2
      return 1
    fi
    mv -f -- "$partial" "$ARCHIVE"
    echo "fetched     $STAGED_NAME"
    return 0
  done
  echo "Failed to download $DOWNLOAD_URL after $RETRIES attempt(s)" >&2
  return 1
}

expand_archive() {
  command -v tar >/dev/null 2>&1 || { echo 'tar is required to unpack the pinned MDK SDK archive' >&2; return 1; }
  local extracted_root="$CACHE_DIR/extracted"
  mkdir -p -- "$extracted_root"
  local temp
  temp=$(mktemp -d "$extracted_root/.tmp-XXXXXX")
  # shellcheck disable=SC2064
  trap "rm -rf -- '$temp'" RETURN
  tar -xf "$ARCHIVE" -C "$temp"
  if [ ! -f "$temp/$EXTRACT_ROOT/$EXTRACT_MARKER" ]; then
    echo "Extracted archive does not contain $EXTRACT_ROOT/$EXTRACT_MARKER" >&2
    return 1
  fi
  printf '%s\n' "$SHA256" > "$temp/$EXTRACT_ROOT/.mdk-sdk-archive.sha256"
  local backup=''
  if [ -e "$SDK_DIR" ]; then
    backup="$SDK_DIR.bak-$$"
    mv -- "$SDK_DIR" "$backup"
  fi
  if ! mv -- "$temp/$EXTRACT_ROOT" "$SDK_DIR"; then
    if [ -n "$backup" ]; then mv -- "$backup" "$SDK_DIR"; fi
    echo "Failed to install the extracted MDK SDK into $SDK_DIR" >&2
    return 1
  fi
  if [ -n "$backup" ]; then rm -rf -- "$backup"; fi
  echo "extracted   $STAGED_NAME"
}

runtime_inventory() {
  local runtime_dir
  case "$PLATFORM" in
    windows-*) runtime_dir="$SDK_DIR/bin/x64" ;;
    *) runtime_dir="$SDK_DIR/lib/amd64" ;;
  esac
  [ -d "$runtime_dir" ] || return 0
  find "$runtime_dir" -maxdepth 1 -type f \( -name '*.dll' -o -name '*.so' -o -name '*.so.*' \) -printf '%f\n' | sort
}

write_manifest() {
  python3 - "$MANIFEST" "$LOCK_FILE" "$PLATFORM" "$SDK_DIR" <<'PY'
import hashlib, json, os, sys
manifest_path, lock_path, platform, sdk_dir = sys.argv[1:5]
lock = json.load(open(lock_path, encoding='utf-8'))
entry = lock['platforms'][platform]
runtime_dir = os.path.join(sdk_dir, 'bin/x64' if platform.startswith('windows') else 'lib/amd64')
runtime = []
if os.path.isdir(runtime_dir):
    for name in sorted(os.listdir(runtime_dir)):
        path = os.path.join(runtime_dir, name)
        if os.path.islink(path) or not os.path.isfile(path):
            continue
        if not (name.endswith('.dll') or '.so' in name):
            continue
        with open(path, 'rb') as handle:
            digest = hashlib.sha256(handle.read()).hexdigest()
        runtime.append({'name': name, 'size': os.path.getsize(path), 'sha256': digest})
manifest = {
    'schemaVersion': 1,
    'sdk': lock['sdk']['name'],
    'version': lock['sdk']['version'],
    'platform': platform,
    'asset': entry['asset'],
    'stagedName': entry['stagedName'],
    'url': entry['url'],
    'sha256': entry['sha256'].lower(),
    'size': entry['size'],
    'extracted': sdk_dir,
    'marker': lock['sdk']['extractMarker'],
    'runtime': runtime,
}
with open(manifest_path, 'w', encoding='utf-8') as handle:
    json.dump(manifest, handle, indent=2)
    handle.write('\n')
PY
}

ARCHIVE_STATE=$(archive_state)
EXTRACTED_STATE=$(extracted_state)

if [ "$VALIDATE_ONLY" -eq 1 ]; then
  if [ "$ARCHIVE_STATE" != ok ]; then
    echo "MDK SDK archive is not usable ($ARCHIVE_STATE): $ARCHIVE. Run scripts/prepare_mdk_sdk.sh" >&2
    exit 1
  fi
  if [ "$EXTRACTED_STATE" != ok ]; then
    echo "MDK SDK cache is not usable ($EXTRACTED_STATE): $SDK_DIR. Run scripts/prepare_mdk_sdk.sh" >&2
    exit 1
  fi
  VERSION=$(check_sdk_version)
  echo "validated   mdk-sdk $VERSION ($PLATFORM) sha256=$SHA256"
  exit 0
fi

if [ "$ARCHIVE_STATE" != ok ]; then
  if [ "$OFFLINE" -eq 1 ]; then
    echo "MDK SDK archive is not usable ($ARCHIVE_STATE): $ARCHIVE, and --offline was requested" >&2
    exit 1
  fi
  if [ "$ARCHIVE_STATE" != missing ]; then
    echo "corrupted   $STAGED_NAME ($ARCHIVE_STATE)"
    rm -f -- "$ARCHIVE"
  fi
  download_archive
fi

if [ "$EXTRACTED_STATE" != ok ]; then
  case "$EXTRACTED_STATE" in
    missing|missing:stamp) ;;
    *) echo "replacing   extracted cache ($EXTRACTED_STATE)" ;;
  esac
  expand_archive
fi

VERSION=$(check_sdk_version)
write_manifest
RUNTIME_NAMES=$(runtime_inventory | paste -sd ', ' -)
echo "mdk-sdk     $VERSION ($PLATFORM)"
echo "archive     $STAGED_NAME sha256=$SHA256 size=$SIZE"
echo "extracted   $SDK_DIR"
echo "runtime     $RUNTIME_NAMES"
echo "ready       $CACHE_DIR"
