#!/usr/bin/env bash
# Compile the JVM host sources and run standalone WASM ownership/runtime contracts.
set -euo pipefail
ROOT=$(realpath -- "$(dirname -- "${BASH_SOURCE[0]}")/..")
HOST="$ROOT/sidecars/spider-host-jvm"
WORK=$(mktemp -d /var/tmp/webhtv-jvm-wasm.XXXXXXXX)
[[ "$WORK" == /var/tmp/webhtv-jvm-wasm.* && -d "$WORK" && ! -L "$WORK" ]] || exit 1
cleanup() {
  [[ "$(realpath -- "${WORK:?}")" == "$WORK" && "$WORK" == /var/tmp/webhtv-jvm-wasm.* && ! -L "$WORK" ]] || return 1
  rm -rf -- "${WORK:?}"
}
trap cleanup EXIT
mkdir -- "$WORK/classes" "$WORK/test" "$WORK/tmp"
find "$HOST/src" "$HOST/src-android-shim/src" "$HOST/src-android-typeface" -name '*.java' -type f -print | LC_ALL=C sort > "$WORK/sources.txt"
if ! javac --release 17 -encoding UTF-8 -proc:none -nowarn -cp "$HOST/lib/*" -d "$WORK/classes" "@$WORK/sources.txt" > "$WORK/compile.log" 2>&1; then
  tail -n 80 -- "$WORK/compile.log" >&2
  exit 1
fi
if ! javac --release 17 -encoding UTF-8 -proc:none -nowarn -cp "$WORK/classes:$HOST/lib/*" -d "$WORK/test" "$HOST/test/WasmRuntimeContractTest.java" > "$WORK/test-compile.log" 2>&1; then
  tail -n 80 -- "$WORK/test-compile.log" >&2
  exit 1
fi
java -Dfile.encoding=UTF-8 -Djava.io.tmpdir="$WORK/tmp" -ea -cp "$WORK/test:$WORK/classes:$HOST/lib/*" webhtv.spider.WasmRuntimeContractTest
