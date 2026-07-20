#!/usr/bin/env bash
set -euo pipefail

case "${1:-}" in
  --version)
    printf 'fake-asar 1.0\n'
    ;;
  extract)
    extract_count=1
    if [ -n "${FAKE_ASAR_EXTRACT_COUNT_FILE:-}" ]; then
      if [ -f "$FAKE_ASAR_EXTRACT_COUNT_FILE" ]; then
        extract_count="$(cat "$FAKE_ASAR_EXTRACT_COUNT_FILE")"
        extract_count="$((extract_count + 1))"
      fi
      printf '%s\n' "$extract_count" > "$FAKE_ASAR_EXTRACT_COUNT_FILE"
    fi
    if [ "${FAKE_ASAR_FAIL_EXTRACT:-0}" = "1" ] || {
      [ -n "${FAKE_ASAR_FAIL_EXTRACT_AFTER:-}" ] &&
        [ "$extract_count" -gt "$FAKE_ASAR_FAIL_EXTRACT_AFTER" ]
    }; then
      mkdir -p "$3"
      exit 17
    fi
    cp -R "$ASAR_FIXTURE_ROOT/." "$3/"
    ;;
  *)
    printf 'unsupported fake asar command: %s\n' "${1:-}" >&2
    exit 2
    ;;
esac
