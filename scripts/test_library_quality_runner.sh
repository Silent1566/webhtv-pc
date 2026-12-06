#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SOURCE="$SCRIPT_DIR/check_library_quality.sh"
[[ -f "$SOURCE" ]] || { echo 'FAIL: runner is missing' >&2; exit 1; }
TEMP_ROOT=$(mktemp -d /tmp/library-quality-runner.XXXXXXXX)
[[ "$TEMP_ROOT" == /tmp/library-quality-runner.* && -d "$TEMP_ROOT" && ! -L "$TEMP_ROOT" ]] || exit 1
cleanup() {
  [[ "$TEMP_ROOT" == /tmp/library-quality-runner.* && -d "$TEMP_ROOT" && ! -L "$TEMP_ROOT" ]] || return 1
  [[ "$(cd -- "$TEMP_ROOT" && pwd -P)" == "$TEMP_ROOT" ]] || return 1
  rm -rf -- "$TEMP_ROOT"
}
trap cleanup EXIT
ROOT="$TEMP_ROOT/repo with spaces"
APP="$ROOT/apps/desktop-flutter"
mkdir -p "$ROOT/scripts" "$ROOT/.tools/flutter/bin" "$APP/.dart_tool" "$APP/tool/library_quality" "$TEMP_ROOT/unrelated cwd"
cp -- "$SOURCE" "$ROOT/scripts/check_library_quality.sh"
touch "$APP/.dart_tool/package_config.json" "$APP/tool/library_quality/library_performance_test.dart" "$APP/tool/library_quality/library_visual_baseline_test.dart" "$APP/tool/library_quality/visual_environment.json"
cat > "$ROOT/.tools/flutter/bin/flutter" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
{
  printf 'CALL\nCWD=%s\nFONT=%s\n' "$PWD" "${LIBRARY_CJK_FONT-}"
  printf 'ARG=%s\n' "$@"
} >> "$MOCK_LOG"
for arg in "$@"; do
  case "$arg" in
    --dart-define=LIBRARY_BENCH_OUTPUT=*)
      output=${arg#--dart-define=LIBRARY_BENCH_OUTPUT=}
      [[ ! -e "$output" ]] || exit 91
      printf '{"mock":true}\n' > "$output"
      ;;
  esac
done
if [[ "$*" == *library_performance_test.dart* ]]; then exit "${MOCK_BENCH_EXIT:-0}"; fi
exit "${MOCK_VISUAL_EXIT:-0}"
MOCK
chmod +x "$ROOT/.tools/flutter/bin/flutter"
export MOCK_LOG="$TEMP_ROOT/sdk.log"
unset FLUTTER_BIN LIBRARY_QUALITY_OUTPUT_DIR LIBRARY_BENCH_SAMPLES LIBRARY_BENCH_WARMUP LIBRARY_CJK_FONT MOCK_BENCH_EXIT MOCK_VISUAL_EXIT
RUNNER="$ROOT/scripts/check_library_quality.sh"
cd -- "$TEMP_ROOT/unrelated cwd"
fail() { echo "FAIL: $*" >&2; exit 1; }
expect_status() {
  local expected=$1 actual=0
  shift
  : > "$MOCK_LOG"
  "$@" > "$TEMP_ROOT/stdout" 2> "$TEMP_ROOT/stderr" || actual=$?
  [[ "$actual" == "$expected" ]] || { cat "$TEMP_ROOT/stderr" >&2; fail "expected status $expected, got $actual"; }
}
has() { grep -Fx -- "$1" "$MOCK_LOG" >/dev/null || fail "missing $1"; }
no_update() { ! grep -F -- '--update-goldens' "$MOCK_LOG" >/dev/null || fail 'implicit golden update'; }
no_sdk() { [[ ! -s "$MOCK_LOG" ]] || fail 'SDK called despite invalid input'; }

expect_status 0 bash "$RUNNER"
[[ $(grep -c '^CALL$' "$MOCK_LOG") == 2 ]] || fail 'all must invoke exactly two fixtures'
[[ $(grep '^ARG=tool/' "$MOCK_LOG" | head -1) == ARG=tool/library_quality/library_performance_test.dart ]] || fail 'benchmark must run first'
has "CWD=$APP"
has 'ARG=--no-pub'
has 'ARG=--concurrency=1'
has 'ARG=--dart-define=LIBRARY_BENCH_SAMPLES=7'
has 'ARG=--dart-define=LIBRARY_BENCH_WARMUP=2'
no_update
first_output=$(sed -n 's/^ARG=--dart-define=LIBRARY_BENCH_OUTPUT=//p' "$MOCK_LOG")
[[ -f "$first_output" && "$first_output" == "$APP/build/library_quality/"* ]] || fail 'default artifact path'
expect_status 0 bash "$RUNNER" benchmark
second_output=$(sed -n 's/^ARG=--dart-define=LIBRARY_BENCH_OUTPUT=//p' "$MOCK_LOG")
[[ "$first_output" != "$second_output" && -f "$first_output" ]] || fail 'default output overwritten'
no_update

cp -- "$ROOT/.tools/flutter/bin/flutter" "$TEMP_ROOT/flutter custom"
expect_status 0 env FLUTTER_BIN='../flutter custom' LIBRARY_QUALITY_OUTPUT_DIR='../result with spaces' LIBRARY_BENCH_SAMPLES=3 LIBRARY_BENCH_WARMUP=0 LIBRARY_CJK_FONT='/font path/custom.ttc' bash "$RUNNER" benchmark
has "ARG=--dart-define=LIBRARY_BENCH_OUTPUT=$TEMP_ROOT/result with spaces/benchmark.json"
has 'ARG=--dart-define=LIBRARY_BENCH_SAMPLES=3'
has 'ARG=--dart-define=LIBRARY_BENCH_WARMUP=0'
has 'FONT=/font path/custom.ttc'
[[ -f "$TEMP_ROOT/result with spaces/benchmark.json" ]] || fail 'explicit output missing'
expect_status 2 env LIBRARY_QUALITY_OUTPUT_DIR='../result with spaces' bash "$RUNNER" benchmark
no_sdk
[[ $(cat "$TEMP_ROOT/result with spaces/benchmark.json") == '{"mock":true}' ]] || fail 'existing output changed'
mkdir "$TEMP_ROOT/empty existing"
touch "$TEMP_ROOT/existing file"
ln -s "$TEMP_ROOT/missing" "$TEMP_ROOT/dangling link"
for destination in '../empty existing' '../existing file' '../dangling link' '../missing-parent/new' ''; do
  expect_status 2 env LIBRARY_QUALITY_OUTPUT_DIR="$destination" bash "$RUNNER" benchmark
  no_sdk
done
[[ "$(cd -- .. && pwd -P)" == "$TEMP_ROOT" ]] || fail 'unexpected fixture parent'
cp -- "$ROOT/.tools/flutter/bin/flutter" "./mock-flutter"
expect_status 0 env PATH=".:$PATH" FLUTTER_BIN=mock-flutter bash "$RUNNER" visual
no_update
for mode in visual update-visual; do
  expect_status 0 bash "$RUNNER" "$mode"
  [[ $(grep -c '^CALL$' "$MOCK_LOG") == 1 ]] || fail 'visual must run only once'
  has 'ARG=tool/library_quality/library_visual_baseline_test.dart'
  if [[ "$mode" == update-visual ]]; then has 'ARG=--update-goldens'; else no_update; fi
  ! grep -F 'LIBRARY_BENCH_OUTPUT' "$MOCK_LOG" >/dev/null || fail 'visual allocated benchmark output'
done
expect_status 2 bash "$RUNNER" invalid
no_sdk
expect_status 2 bash "$RUNNER" visual --update-goldens
no_sdk
for value in '' -1 0 101 1.5 abc 999999999999999999999999 01; do
  expect_status 2 env LIBRARY_BENCH_SAMPLES="$value" bash "$RUNNER" benchmark
  no_sdk
done
for value in '' -1 101 1.5 abc 999999999999999999999999 01; do
  expect_status 2 env LIBRARY_BENCH_WARMUP="$value" bash "$RUNNER" benchmark
  no_sdk
done
expect_status 0 env LIBRARY_BENCH_SAMPLES=100 LIBRARY_BENCH_WARMUP=100 bash "$RUNNER" benchmark
expect_status 37 env MOCK_BENCH_EXIT=37 bash "$RUNNER" all
[[ $(grep -c '^CALL$' "$MOCK_LOG") == 1 ]] || fail 'all continued after benchmark failure'
no_update
expect_status 42 env MOCK_VISUAL_EXIT=42 bash "$RUNNER" visual
expect_status 43 env MOCK_VISUAL_EXIT=43 bash "$RUNNER" update-visual
expect_status 44 env MOCK_VISUAL_EXIT=44 bash "$RUNNER" all
[[ $(grep -c '^CALL$' "$MOCK_LOG") == 2 ]] || fail 'all did not reach visual'
expect_status 2 env FLUTTER_BIN='/missing/flutter' bash "$RUNNER" visual
no_sdk
[[ "$(cd -- "$APP/.dart_tool" && pwd -P)" == "$TEMP_ROOT/repo with spaces/apps/desktop-flutter/.dart_tool" ]] || fail 'unexpected fixture path'
mv -- "$APP/.dart_tool/package_config.json" "$APP/.dart_tool/package_config.saved"
expect_status 2 bash "$RUNNER" visual
no_sdk
printf 'PASS: runner modes, serial order, cwd/spaces, defines, font forwarding, nonoverwriting outputs, validation, SDK failures, and no implicit golden updates\n'
