#!/usr/bin/env bash
set -euo pipefail
ulimit -c 0

here=$(cd -- "$(dirname -- "$0")" && pwd -P)
repo=$(cd -- "$here/../../../.." && pwd -P)
usage() { echo "Usage: bash $0 [--output-dir NEW_DIR] [--host-cache CACHE] [--env BUILD_ENV | --repo-env]"; }
die() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
output= cache= build_env=
while (($#)); do
  case "$1" in
    --output-dir|--host-cache|--env)
      (($# >= 2)) || die "$1 requires a path"
      case "$1" in
        --output-dir) output=$2;;
        --host-cache) cache=$2;;
        --env) build_env=$2;;
      esac
      shift 2;;
    --repo-env) build_env=$repo/.local/linux-build/environment.sh; shift;;
    -h|--help) usage; exit 0;;
    *) usage >&2; die "unknown argument: $1";;
  esac
done
if [[ -n $build_env ]]; then
  build_env=$(realpath -e -- "$build_env") || die 'build environment does not exist'
  [[ -f $build_env ]] || die 'build environment must be a regular file'
fi
host_path=/usr/bin:/bin
for util in bash awk dbus-run-session gdbus xvfb-run Xvfb xauth timeout fcitx5 fcitx5-remote sha256sum; do
  PATH=$host_path command -v "$util" >/dev/null || die "missing host tool: $util"
done
if [[ -z $cache ]]; then
  if command -v cc >/dev/null; then
    for lib in "/usr/lib/$(cc -dumpmachine)" /usr/lib64 /usr/lib; do
      if [[ -f $lib/gtk-3.0/3.0.0/immodules.cache ]]; then
        cache=$lib/gtk-3.0/3.0.0/immodules.cache
        break
      fi
    done
  fi
  [[ -n $cache ]] || die 'cannot find GTK 3 cache; supply --host-cache for the installed host module'
fi
cache=$(realpath -e -- "$cache") || die 'host cache does not exist'
[[ -f $cache ]] || die 'host cache must be a regular file'
module=$(awk '/^"\// {split($0,f,"\""); path=f[2]} /^"fcitx" / {print path}' "$cache")
[[ $module == /* && $module != *$'\n'* ]] || die 'expected one fcitx GTK 3 module in host cache'
module=$(realpath -e -- "$module") || die 'cached Fcitx module does not exist'
[[ -f $module && $(basename -- "$module") == im-fcitx5.so ]] || die 'cache does not select an Fcitx5 GTK 3 module'
if [[ -n $output ]]; then
  mkdir -m 700 -- "$output" || die 'output directory must be new (parent must already exist)'
  output=$(cd -- "$output" && pwd -P)
else
  output=$(mktemp -d /tmp/webhtv-linux-shutdown.XXXXXXXX)
fi
printf 'Logs: %s\n' "$output"
mkdir -m 700 -- "$output"/{home,runtime,tmp}
(
  if [[ -n $build_env ]]; then
    # This optional setup only supplies build tools and headers, never runtime libraries.
    set +u
    source "$build_env"
    set -u
  fi
  export TMPDIR="$output/tmp"
  command -v cc >/dev/null || die 'missing C compiler'
  command -v pkg-config >/dev/null || die 'missing pkg-config (or use --repo-env)'
  pkg-config --exists gtk+-3.0 || die 'missing GTK 3 development metadata'
  read -r -a flags <<< "$(pkg-config --cflags gtk+-3.0)"
  read -r -a libs <<< "$(pkg-config --libs gtk+-3.0)"
  cc -std=gnu11 -Wall -Wextra -Werror -g -O0 -o "$output/probe" \
    "$here/repro.c" "$here/ime.c" "${flags[@]}" "${libs[@]}"
) >"$output/build.log" 2>&1 || die 'C build failed; see build.log'
sha256sum -- "$module" "$cache" "$output/probe" "$here/"{repro.c,ime.c,run.sh} >"$output/sha256.txt"

cd -- "$output"
env -i PATH="$host_path" HOME="$output/home" LC_ALL=C.UTF-8 TMPDIR=./tmp \
  XDG_CONFIG_HOME="$output/home/config" XDG_DATA_HOME="$output/home/data" \
  XDG_CACHE_HOME="$output/home/cache" XDG_RUNTIME_DIR="$output/runtime" \
  GTK_IM_MODULE=fcitx GTK_IM_MODULE_FILE="$cache" GDK_BACKEND=x11 \
  GIO_USE_VFS=local NO_AT_BRIDGE=1 FCITX_SYNC_MODE=1 \
  dbus-run-session -- xvfb-run -a -e xvfb.log \
    bash -s -- "$module" > session.log 2>&1 <<'SESSION' || session_failed=1
set -euo pipefail
module=$1
fail() { printf 'FAIL: %s\n' "$*" | tee -a results.log >&2; exit 1; }

probe() {
  local name=$1 mode=$2 debug=$3 expected=$4 rc=0
  G_DEBUG="$debug" timeout -k 2s 20s ./probe "$mode" "$module" >"$name.log" 2>&1 || rc=$?
  printf '%s exit=%d expected=%d\n' "$name" "$rc" "$expected" | tee -a results.log
  [[ $rc == "$expected" ]] || fail "$name unexpected exit; see $name.log"
  grep -Fxq "MODULE=$module" "$name.log" || fail "$name did not load expected host module"
}

clean_probe() {
  probe "$1" "$1" fatal-criticals 0
  grep -Fxq CLEAN_RETURN "$1.log" || fail "$1 did not complete"
  if grep -Eq 'CRITICAL|WARNING' "$1.log"; then fail "$1 emitted a diagnostic"; fi
}

probe late-normal late '' 0
for diagnostic in 'invalid (NULL) pointer instance' 'g_signal_handler_disconnect: assertion'; do
  grep -Fq "$diagnostic" late-normal.log || fail "late detach did not reproduce: $diagnostic"
done
probe late-fatal late fatal-criticals 133
grep -Fq 'invalid (NULL) pointer instance' late-fatal.log || fail 'wrong fatal diagnostic'
for mode in early retained cycle; do clean_probe "$mode"; done
grep -Fqx 'REATTACHED new-client-window' cycle.log || fail 'did not reattach a new client window'

mkdir -p "$XDG_CONFIG_HOME/fcitx5"
cat >"$XDG_CONFIG_HOME/fcitx5/profile" <<'PROFILE'
[Groups/0]
Name=Default
Default Layout=us
DefaultIM=pinyin

[Groups/0/Items/0]
Name=pinyin
Layout=

[GroupOrder]
0=Default
PROFILE
fcitx5 -D --disable=wayland > daemon.log 2>&1 &
daemon=$!
trap 'kill "$daemon" 2>/dev/null || true; wait "$daemon" 2>/dev/null || true' EXIT
ready=no
for ((i=0; i<100; i++)); do
  kill -0 "$daemon" 2>/dev/null || fail 'private Fcitx daemon exited; see daemon.log'
  if gdbus call --session --timeout 1 --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
    --method org.freedesktop.DBus.NameHasOwner org.fcitx.Fcitx5 | grep -Fq '(true,)'; then
    ready=yes
    break
  fi
  sleep .05
done
[[ $ready == yes ]] || fail 'private Fcitx D-Bus name unavailable; see daemon.log'
for mode in ime ime-cycle; do
  clean_probe "$mode"
  grep -Eq '^TEARDOWN active_preedit=.+' "$mode.log" || fail "$mode lost active preedit before detach"
  grep '^ROUND=' "$mode.log" >"$mode.rounds"
  [[ $(wc -l <"$mode.rounds") == 2 ]] || fail "$mode did not exercise two rounds"
done
grep -Fqx 'REATTACHED new-client-window' ime-cycle.log || fail 'IME probe did not reattach'
cmp -s ime.rounds ime-cycle.rounds || fail 'Pinyin commit/reset semantics changed on reattach'
SESSION
if [[ -f results.log ]]; then cat results.log; fi
[[ ! -v session_failed ]] || die 'private session failed; see results.log and session.log'
printf 'PASS: host red matched; timing, lifecycle, and Pinyin controls passed.\n'
