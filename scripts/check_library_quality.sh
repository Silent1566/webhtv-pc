#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(dirname -- "$SCRIPT_DIR")
APP_DIR="$REPO_ROOT/apps/desktop-flutter"
CALLER_DIR=$PWD
MODE=${1-all}
fail() { printf 'library-quality: %s\n' "$*" >&2; exit 2; }
[[ $# -le 1 ]] || fail 'usage: check_library_quality.sh [benchmark|visual|update-visual|all]'
case "$MODE" in
  benchmark|visual|update-visual|all) ;;
  *) fail "invalid mode '$MODE'; expected benchmark, visual, update-visual, or all" ;;
esac

FLUTTER=${FLUTTER_BIN-$REPO_ROOT/.tools/flutter/bin/flutter}
[[ -n "$FLUTTER" ]] || fail 'FLUTTER_BIN must name an executable, not an empty value'
if [[ "$FLUTTER" != */* ]]; then
  FLUTTER=$(type -P -- "$FLUTTER") || fail 'FLUTTER_BIN was not found on PATH'
fi
[[ "$FLUTTER" == /* ]] || FLUTTER="$CALLER_DIR/$FLUTTER"
[[ -f "$FLUTTER" && -x "$FLUTTER" ]] || fail "Flutter executable missing: $FLUTTER; provision the pinned SDK separately (no installs are performed)"
[[ -f "$APP_DIR/.dart_tool/package_config.json" ]] || fail 'dependencies are not prepared: provision the pinned SDK/pub cache and run flutter pub get separately; this runner uses --no-pub'

BENCHMARK=tool/library_quality/library_performance_test.dart
VISUAL=tool/library_quality/library_visual_baseline_test.dart
if [[ "$MODE" == benchmark || "$MODE" == all ]]; then
  [[ -f "$APP_DIR/$BENCHMARK" ]] || fail "missing fixture: $BENCHMARK"
  SAMPLES=${LIBRARY_BENCH_SAMPLES-7}
  WARMUP=${LIBRARY_BENCH_WARMUP-2}
  [[ "$SAMPLES" =~ ^([1-9][0-9]?|100)$ ]] || fail 'LIBRARY_BENCH_SAMPLES must be an integer from 1 through 100 (no leading zeros)'
  [[ "$WARMUP" =~ ^(0|[1-9][0-9]?|100)$ ]] || fail 'LIBRARY_BENCH_WARMUP must be an integer from 0 through 100 (no leading zeros)'
fi
if [[ "$MODE" != benchmark ]]; then
  [[ -f "$APP_DIR/$VISUAL" ]] || fail "missing fixture: $VISUAL"
  [[ -f "$APP_DIR/tool/library_quality/visual_environment.json" ]] || fail 'missing visual_environment.json; do not regenerate it to bypass a pin mismatch'
fi

cat >&2 <<'PREFLIGHT'
Library quality prerequisites (prepared separately; no installation/network setup here):
  Flutter 3.47.5 / Dart 3.13.4; Flutter revision 6a19cca56475dbfba1478ee68d7bd0c2ef891da1
  Engine af7e796e161ae0bb1ff0758c71a7105418bd9ded; resolved app pub dependencies.
  Linux native libmpv.so.2 plus its transitive libraries must be loadable.
  This checkout's provisioned path: <repo>/.local/libmpv-full/usr/lib/x86_64-linux-gnu
  Set LD_LIBRARY_PATH explicitly if needed; runner does not replace your loader path.
  Font: /usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc, SHA256
    b76b0433203017ca80401b2ee0dd69350349871c4b19d504c34dbdd80541690a
  LIBRARY_CJK_FONT is forwarded unchanged; both fixtures verify the font bytes.
  Visual comparison requires Linux, DPR 1 and the exact SDK pins above.
  No substitute fonts or implicit golden updates. See docs/testing/library-quality.md.
PREFLIGHT

if [[ "$MODE" == benchmark || "$MODE" == all ]]; then
  if [[ "${LIBRARY_QUALITY_OUTPUT_DIR+x}" == x ]]; then
    OUTPUT_DIR=$LIBRARY_QUALITY_OUTPUT_DIR
    [[ -n "$OUTPUT_DIR" ]] || fail 'LIBRARY_QUALITY_OUTPUT_DIR must be a new nonempty directory path'
    case "$OUTPUT_DIR" in /*) ;; *) OUTPUT_DIR="$CALLER_DIR/$OUTPUT_DIR" ;; esac
    [[ ! -e "$OUTPUT_DIR" && ! -L "$OUTPUT_DIR" ]] || fail "output destination already exists (left untouched): $OUTPUT_DIR"
    OUTPUT_PARENT=$(dirname -- "$OUTPUT_DIR")
    [[ -d "$OUTPUT_PARENT" ]] || fail "output parent must already exist: $OUTPUT_PARENT"
    OUTPUT_PARENT=$(cd -- "$OUTPUT_PARENT" && pwd -P)
    OUTPUT_DIR="$OUTPUT_PARENT/$(basename -- "$OUTPUT_DIR")"
    mkdir -- "$OUTPUT_DIR" || fail "cannot reserve new output directory: $OUTPUT_DIR"
  else
    mkdir -p -- "$APP_DIR/build/library_quality"
    OUTPUT_DIR=$(mktemp -d "$APP_DIR/build/library_quality/run.XXXXXXXX")
  fi
  printf 'Benchmark JSON: %s/benchmark.json (retained even on failure; never cleaned by runner)\n' "$OUTPUT_DIR" >&2
fi

cd -- "$APP_DIR"
if [[ "$MODE" == benchmark || "$MODE" == all ]]; then
  "$FLUTTER" test --no-pub --concurrency=1 "$BENCHMARK" \
    "--dart-define=LIBRARY_BENCH_SAMPLES=$SAMPLES" \
    "--dart-define=LIBRARY_BENCH_WARMUP=$WARMUP" \
    "--dart-define=LIBRARY_BENCH_OUTPUT=$OUTPUT_DIR/benchmark.json"
fi
if [[ "$MODE" != benchmark ]]; then
  VISUAL_ARGS=(test --no-pub --concurrency=1 "$VISUAL")
  if [[ "$MODE" == update-visual ]]; then VISUAL_ARGS+=(--update-goldens); fi
  "$FLUTTER" "${VISUAL_ARGS[@]}"
fi
