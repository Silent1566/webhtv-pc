#!/usr/bin/env bash
# Compile the current sources without replacing the checked-in host.jar or packaging locks.
set -euo pipefail
ROOT=$(realpath -- "$(dirname -- "${BASH_SOURCE[0]}")/..")
HOST="$ROOT/sidecars/spider-host-jvm"
WORK=$(mktemp -d /var/tmp/webhtv-jvm-reentrant.XXXXXXXX)
[[ "$WORK" == /var/tmp/webhtv-jvm-reentrant.* && -d "$WORK" && ! -L "$WORK" ]] || exit 1
cleanup() {
  [[ "$(realpath -- "${WORK:?}")" == "$WORK" && "$WORK" == /var/tmp/webhtv-jvm-reentrant.* && ! -L "$WORK" ]] || return 1
  rm -rf -- "${WORK:?}"
}
trap cleanup EXIT
mkdir -- "$WORK/classes" "$WORK/lint" "$WORK/tmp"
find "$HOST/src" "$HOST/src-android-shim/src" "$HOST/src-android-typeface" -name '*.java' -type f -print | sort > "$WORK/sources.txt"
if ! javac --release 17 -encoding UTF-8 -proc:none -nowarn -cp "$HOST/lib/*" -d "$WORK/classes" "@$WORK/sources.txt" > "$WORK/compile.log" 2>&1; then
  tail -n 80 -- "$WORK/compile.log" >&2
  exit 1
fi
CP="$WORK/classes:$HOST/lib/*"
TEST="$HOST/test/ReentrantInitializationContractTest.java"
# Existing serial-version warnings are unrelated; every other warning is an error here.
if ! javac --release 17 -encoding UTF-8 -proc:none -Xlint:all,-serial -Werror -cp "$CP" -d "$WORK/lint" \
  "$HOST/src/webhtv/spider/CatVodSpiderAdapter.java" "$HOST/src/webhtv/spider/SidecarServer.java" "$TEST" > "$WORK/lint.log" 2>&1; then
  tail -n 80 -- "$WORK/lint.log" >&2
  exit 1
fi
java -Dfile.encoding=UTF-8 -Djava.io.tmpdir="$WORK/tmp" -cp "$WORK/lint:$CP" webhtv.spider.ReentrantInitializationContractTest
