#!/usr/bin/env bash
set -euo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
cd "$HERE"
JAR=lib/chicory-runtime-android.jar
EXPECTED_SHA=48d61c7a0a7830eddbf20f3cd5fd14862b030260d7f4814a450b5afdbd143d90
EXPECTED_SIZE=361606
actual_size=$(wc -c < "$JAR" | tr -d ' ')
actual_sha=$(sha256sum "$JAR" | cut -d ' ' -f1)
[[ "$actual_size" == "$EXPECTED_SIZE" && "$actual_sha" == "$EXPECTED_SHA" ]] || {
  printf 'WASM runtime pin mismatch: size=%s sha256=%s\n' "$actual_size" "$actual_sha" >&2
  exit 1
}

if [[ -n "${JAVA_HOME:-}" && -x "$JAVA_HOME/bin/javac" ]]; then
  JAVAC="$JAVA_HOME/bin/javac"
  JAR_TOOL="$JAVA_HOME/bin/jar"
else
  JAVAC=$(command -v javac)
  JAR_TOOL=$(command -v jar)
fi
major=$($JAVAC -version 2>&1 | sed -E 's/[^0-9]*([0-9]+).*/\1/')
[[ "$major" =~ ^[0-9]+$ && "$major" -ge 17 ]] || { echo "JDK 17+ required, javac major=$major" >&2; exit 1; }
echo "Using JDK $($JAVAC -version 2>&1); building Java release 17"

BUILD="$HERE/.build"
rm -rf -- "$BUILD"
mkdir -p "$BUILD/classes"
cleanup() { rm -rf -- "$BUILD"; }
trap cleanup EXIT

mapfile -t sources < <(find src src-android-shim/src src-android-typeface -type f -name '*.java' -print | LC_ALL=C sort)
[[ ${#sources[@]} -gt 0 ]] || { echo 'No Java sources found' >&2; exit 1; }
mapfile -t jars < <(find lib -maxdepth 1 -type f -name '*.jar' -print | LC_ALL=C sort)
[[ ${#jars[@]} -gt 0 ]] || { echo 'No lib jars found' >&2; exit 1; }
for dep in "${jars[@]}"; do
  [[ -s "$dep" ]] && unzip -tqq "$dep" >/dev/null || { echo "Invalid dependency jar: $dep" >&2; exit 1; }
done

classpath=$(IFS=:; echo "${jars[*]}")
printf '%s\n' "${sources[@]}" > "$BUILD/sources.txt"
"$JAVAC" -encoding UTF-8 -proc:none -nowarn --release 17 -classpath "$classpath" -d "$BUILD/classes" "@$BUILD/sources.txt"

write_manifest_line() {
  local line="$1"
  while (( ${#line} > 70 )); do
    printf '%s\r\n' "${line:0:70}"
    line=" ${line:70}"
  done
  printf '%s\r\n' "$line"
}
{
  write_manifest_line 'Manifest-Version: 1.0'
  write_manifest_line 'Main-Class: webhtv.spider.Host'
  class_path='Class-Path:'
  for dep in "${jars[@]}"; do class_path+=" lib/$(basename "$dep")"; done
  write_manifest_line "$class_path"
  printf '\r\n'
} > "$BUILD/MANIFEST.MF"
rm -f -- host.jar
"$JAR_TOOL" --create --file host.jar --manifest "$BUILD/MANIFEST.MF" -C "$BUILD/classes" .

host_entries=$("$JAR_TOOL" tf host.jar)
for class in webhtv/spider/Host.class com/github/catvod/wasm/WasmRuntime.class; do
  grep -Fxq "$class" <<< "$host_entries" || { echo "host.jar lacks $class" >&2; exit 1; }
done
chicory_entries=$("$JAR_TOOL" tf "$JAR")
grep -Fxq 'com/dylibso/chicory/runtime/Instance.class' <<< "$chicory_entries" || { echo 'WASM runtime lacks Chicory Instance' >&2; exit 1; }
echo "OK host.jar size=$(wc -c < host.jar) sha256=$(sha256sum host.jar | cut -d ' ' -f1) sources=${#sources[@]} class-path-jars=${#jars[@]}"
