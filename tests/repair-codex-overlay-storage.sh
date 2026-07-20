#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/kunkun-storage-test.XXXXXX")"
TEST_APP="$TEST_ROOT/ChatGPT.app"
TEST_STATE="$TEST_ROOT/codex-global-state.json"
TEST_TMP="$TEST_ROOT/tmp"
FIXTURE_ROOT="$TEST_ROOT/fixture"
FAKE_ASAR="$REPO_ROOT/tests/fixtures/fake-asar.sh"
FAKE_BIN="$TEST_ROOT/bin"
TEST_AGENT_PLIST="$TEST_ROOT/com.kunkun-chick.test.plist"

cleanup() {
  rm -rf "$TEST_ROOT"
}
trap cleanup EXIT

mkdir -p \
  "$TEST_APP/Contents/MacOS" \
  "$TEST_APP/Contents/Resources" \
  "$TEST_TMP" \
  "$FAKE_BIN" \
  "$FIXTURE_ROOT/.vite/build" \
  "$FIXTURE_ROOT/webview/assets"

printf 'fake archive\n' > "$TEST_APP/Contents/Resources/app.asar"
printf '{"version":"storage-test"}\n' > "$FIXTURE_ROOT/package.json"
printf '%s\n' \
  'const a={width:35,height:38},b=20,c=35;' \
  'class Bounds { restoreBoundsForDisplay(x){this.placement=x}resetToDefaultAnchor(){} }' \
  'const schema={default:35,description:`Size of the floating Codex pet`,key:`avatar-overlay-mascot-width-px`,schema:z().int().min(20).max(35)};' \
  > "$FIXTURE_ROOT/.vite/build/main-test.js"
printf '%s\n' 'const size=x=>Math.min(35,Math.max(20,x));' \
  > "$FIXTURE_ROOT/webview/assets/avatar-overlay-mascot-size-test.js"
printf '%s\n' \
  'const button={"data-testid":"pet","data-avatar-overlay-hit-region":true,className:"-top-1 -right-5"};' \
  > "$FIXTURE_ROOT/webview/assets/avatar-mascot-button-test.js"
printf '%s\n' '.pet{width:var(--codex-avatar-width,2.1875rem)}' \
  > "$FIXTURE_ROOT/webview/assets/codex-avatar-test.css"
printf '%s\n' 'const percent=x=>(x-20)/15*100; const slider={max:35,min:20,onInput:()=>{}};' \
  > "$FIXTURE_ROOT/webview/assets/pets-settings-test.js"
printf '%s\n' '{"electron-persisted-atom-state":{"avatar-overlay-mascot-width-px":35}}' > "$TEST_STATE"

common_env=(
  "TMPDIR=$TEST_TMP"
  "ASAR_BIN=$FAKE_ASAR"
  "ASAR_FIXTURE_ROOT=$FIXTURE_ROOT"
  "CODEX_APP=$TEST_APP"
  "CODEX_STATE=$TEST_STATE"
  "REPAIR_ROOT=$TEST_ROOT/repair"
  "BACKUP_ROOT=$TEST_ROOT/backups"
  "AGENT_LOCK=$TEST_ROOT/agent.lock"
)

env "${common_env[@]}" "$REPO_ROOT/scripts/repair-codex-overlay.sh" --agent-run >/dev/null

remaining="$(find "$TEST_TMP" -mindepth 1 -maxdepth 1 -type d -name 'kunkun-codex-repair.*' | wc -l | tr -d ' ')"
if [ "$remaining" != "0" ]; then
  printf 'FAIL: successful agent check leaked %s temporary repair directory\n' "$remaining" >&2
  exit 1
fi

printf 'PASS: captured agent check removes temporary repair directories\n'

set +e
env "${common_env[@]}" FAKE_ASAR_FAIL_EXTRACT=1 \
  "$REPO_ROOT/scripts/repair-codex-overlay.sh" --agent-run >/dev/null 2>&1
failed_check_status=$?
set -e
if [ "$failed_check_status" -eq 0 ]; then
  printf 'FAIL: fake extraction failure unexpectedly succeeded\n' >&2
  exit 1
fi
remaining="$(find "$TEST_TMP" -mindepth 1 -maxdepth 1 -type d -name 'kunkun-codex-repair.*' | wc -l | tr -d ' ')"
if [ "$remaining" != "0" ]; then
  printf 'FAIL: failed agent check leaked %s temporary repair directory\n' "$remaining" >&2
  exit 1
fi
printf 'PASS: failed captured agent check removes temporary repair directories\n'

ln -s "$REPO_ROOT/tests/fixtures/fake-launchctl.sh" "$FAKE_BIN/launchctl"
env "${common_env[@]}" \
  "PATH=$FAKE_BIN:$PATH" \
  "AGENT_LABEL=com.kunkun-chick.test" \
  "AGENT_PLIST=$TEST_AGENT_PLIST" \
  "AGENT_LOG=$TEST_ROOT/agent.log" \
  "AGENT_ERR_LOG=$TEST_ROOT/agent.err.log" \
  "$REPO_ROOT/scripts/repair-codex-overlay.sh" --install-agent >/dev/null

watch_paths="$(awk '
  /<key>WatchPaths<\/key>/ { printing=1 }
  printing { print }
  printing && /<\/array>/ { exit }
' "$TEST_AGENT_PLIST")"
grep -Fq "<string>$TEST_APP/Contents/Resources/app.asar</string>" <<<"$watch_paths"
if grep -Fq "$TEST_STATE" <<<"$watch_paths"; then
  printf 'FAIL: LaunchAgent WatchPaths includes the frequently rewritten state file\n' >&2
  exit 1
fi
printf 'PASS: LaunchAgent watches app.asar without watching the state file\n'

printf '%s\n' '.pet{width:var(--codex-avatar-width,7.04rem)}' \
  > "$FIXTURE_ROOT/webview/assets/codex-avatar-test.css"
mkdir -p \
  "$TEST_ROOT/backups/20000101-000001" \
  "$TEST_ROOT/backups/20000101-000002" \
  "$TEST_ROOT/backups/20000101-000003" \
  "$TEST_ROOT/backups/20000101-000004"
extract_count_file="$TEST_ROOT/extract-count"
set +e
env "${common_env[@]}" \
  "KEEP_BACKUPS=3" \
  "FAKE_ASAR_EXTRACT_COUNT_FILE=$extract_count_file" \
  "FAKE_ASAR_FAIL_EXTRACT_AFTER=1" \
  "$REPO_ROOT/scripts/repair-codex-overlay.sh" --apply >/dev/null 2>&1
failed_apply_status=$?
set -e
if [ "$failed_apply_status" -eq 0 ]; then
  printf 'FAIL: fake post-backup extraction failure unexpectedly succeeded\n' >&2
  exit 1
fi
backup_count="$(find "$TEST_ROOT/backups" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
if [ "$backup_count" -gt 3 ]; then
  printf 'FAIL: failed repair left %s backups despite KEEP_BACKUPS=3\n' "$backup_count" >&2
  exit 1
fi
printf 'PASS: failed repairs keep at most three backups\n'
