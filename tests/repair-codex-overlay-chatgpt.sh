#!/usr/bin/env bash
set -euo pipefail

SOURCE_APP="${SOURCE_APP:-/Applications/ChatGPT.app}"
EXPECTED_TARGET_WIDTH="${EXPECTED_TARGET_WIDTH:-35}"
EXPECTED_MIN_WIDTH="${EXPECTED_MIN_WIDTH:-20}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/kunkun-overlay-test.XXXXXX")"
TEST_APP="$TEST_ROOT/ChatGPT.app"
TEST_STATE="$TEST_ROOT/codex-global-state.json"

cleanup() {
  rm -rf "$TEST_ROOT"
}
trap cleanup EXIT

write_stale_state() {
  node - "$TEST_STATE" <<'NODE'
const fs = require("fs");
const stateFile = process.argv[2];
const state = {
  "electron-persisted-atom-state": {
    "avatar-overlay-mascot-width-px": 20,
  },
  "electron-avatar-overlay-bounds": {
    mascot: { width: 20, height: 22 },
    placement: "top-end",
    x: 100,
    y: 100,
  },
};
fs.writeFileSync(stateFile, `${JSON.stringify(state, null, 2)}\n`);
NODE
}

[ -f "$SOURCE_APP/Contents/Resources/app.asar" ] || {
  printf 'SKIP: source app.asar not found: %s\n' "$SOURCE_APP"
  exit 0
}

mkdir -p "$TEST_APP/Contents/Resources"
cp -p "$SOURCE_APP/Contents/Resources/app.asar" "$TEST_APP/Contents/Resources/app.asar"
if [ -d "$SOURCE_APP/Contents/Resources/app.asar.unpacked" ]; then
  cp -pR "$SOURCE_APP/Contents/Resources/app.asar.unpacked" "$TEST_APP/Contents/Resources/app.asar.unpacked"
fi

write_stale_state

common_env=(
  "CODEX_APP=$TEST_APP"
  "CODEX_STATE=$TEST_STATE"
  "REPAIR_ROOT=$TEST_ROOT/repair"
  "BACKUP_ROOT=$TEST_ROOT/backups"
)

help_output="$("$REPO_ROOT/scripts/repair-codex-overlay.sh" --help)"
grep -q '^  DEFER_POLL_SECONDS=1$' <<<"$help_output"

env "${common_env[@]}" "$REPO_ROOT/scripts/repair-codex-overlay.sh" --apply
report="$(env "${common_env[@]}" "$REPO_ROOT/scripts/repair-codex-overlay.sh" --check)"
printf '%s\n' "$report"

grep -q '^overlay patch status: patched$' <<<"$report"
grep -q "^target mascot width: $EXPECTED_TARGET_WIDTH$" <<<"$report"
grep -q "^minimum mascot width: $EXPECTED_MIN_WIDTH$" <<<"$report"
grep -q "^settings slider: patched (min $EXPECTED_MIN_WIDTH, max $EXPECTED_TARGET_WIDTH, default $EXPECTED_TARGET_WIDTH)$" <<<"$report"
grep -q '^state patch status: patched$' <<<"$report"

patched_asar_sha="$(shasum -a 256 "$TEST_APP/Contents/Resources/app.asar" | awk '{print $1}')"
write_stale_state
state_only_output="$(env "${common_env[@]}" "$REPO_ROOT/scripts/repair-codex-overlay.sh" --apply)"
printf '%s\n' "$state_only_output"

grep -q '^Overlay bundle already patched; repairing state only\.$' <<<"$state_only_output"
if grep -q '^Backup created:' <<<"$state_only_output"; then
  printf 'state-only repair unexpectedly created another backup\n' >&2
  exit 1
fi
[ "$(shasum -a 256 "$TEST_APP/Contents/Resources/app.asar" | awk '{print $1}')" = "$patched_asar_sha" ]

state_only_report="$(env "${common_env[@]}" "$REPO_ROOT/scripts/repair-codex-overlay.sh" --check)"
grep -q '^overlay patch status: patched$' <<<"$state_only_report"
grep -q '^state patch status: patched$' <<<"$state_only_report"
