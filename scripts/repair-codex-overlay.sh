#!/usr/bin/env bash
set -euo pipefail

APP_NAME="Kunkun Chick Codex overlay repair"
TARGET_MASCOT_WIDTH="${TARGET_MASCOT_WIDTH:-35}"
MIN_MASCOT_WIDTH="${MIN_MASCOT_WIDTH:-20}"
if [ -z "${CODEX_APP:-}" ]; then
  if [ -d "/Applications/ChatGPT.app" ]; then
    CODEX_APP="/Applications/ChatGPT.app"
  elif [ -d "/Applications/Codex.app" ]; then
    CODEX_APP="/Applications/Codex.app"
  else
    CODEX_APP="/Applications/ChatGPT.app"
  fi
fi
APP_EXECUTABLE="$CODEX_APP/Contents/MacOS/$(basename "$CODEX_APP" .app)"
CODEX_STATE="${CODEX_STATE:-$HOME/.codex/.codex-global-state.json}"
REPAIR_ROOT="${REPAIR_ROOT:-$HOME/.codex/kunkun-chick-repair}"
BACKUP_ROOT="${BACKUP_ROOT:-$REPAIR_ROOT/backups}"
KEEP_BACKUPS="${KEEP_BACKUPS:-3}"
DEFER_LOG="${DEFER_LOG:-$REPAIR_ROOT/deferred-apply.log}"
DEFER_PID="${DEFER_PID:-$REPAIR_ROOT/deferred-apply.pid}"
DEFER_META="${DEFER_META:-$REPAIR_ROOT/deferred-apply.env}"
DEFER_TIMEOUT_SECONDS="${DEFER_TIMEOUT_SECONDS:-0}"
DEFER_POLL_SECONDS="${DEFER_POLL_SECONDS:-1}"
DEFER_LABEL="${DEFER_LABEL:-}"
REOPEN_CODEX_AFTER_REPAIR="${REOPEN_CODEX_AFTER_REPAIR:-1}"
AGENT_LABEL="${AGENT_LABEL:-com.kunkun-chick.codex-overlay-repair}"
AGENT_PLIST="${AGENT_PLIST:-$HOME/Library/LaunchAgents/$AGENT_LABEL.plist}"
AGENT_LOG="${AGENT_LOG:-$REPAIR_ROOT/agent.log}"
AGENT_ERR_LOG="${AGENT_ERR_LOG:-$REPAIR_ROOT/agent.err.log}"
AGENT_LOCK="${AGENT_LOCK:-$REPAIR_ROOT/agent.lock}"
AGENT_INTERVAL_SECONDS="${AGENT_INTERVAL_SECONDS:-900}"
ASAR_BIN="${ASAR_BIN:-}"
APP_ASAR="$CODEX_APP/Contents/Resources/app.asar"
APP_ASAR_UNPACKED="$APP_ASAR.unpacked"
TMP_DIR=""
SIZE_FILE=""
SETTINGS_FILE=""
SCHEMA_FILE_LIST=""

usage() {
  cat <<'EOF'
Usage:
  repair-codex-overlay.sh --check
  repair-codex-overlay.sh --apply
  repair-codex-overlay.sh --defer-apply
  repair-codex-overlay.sh --install-agent
  repair-codex-overlay.sh --uninstall-agent
  repair-codex-overlay.sh --restore-latest

Environment:
  CODEX_APP=                         auto-detects /Applications/ChatGPT.app, then Codex.app
  CODEX_STATE=$HOME/.codex/.codex-global-state.json
  TARGET_MASCOT_WIDTH=35
  MIN_MASCOT_WIDTH=20
  REPAIR_ROOT=$HOME/.codex/kunkun-chick-repair
  BACKUP_ROOT=$HOME/.codex/kunkun-chick-repair/backups
  KEEP_BACKUPS=3
  DEFER_LOG=$HOME/.codex/kunkun-chick-repair/deferred-apply.log
  DEFER_PID=$HOME/.codex/kunkun-chick-repair/deferred-apply.pid
  DEFER_META=$HOME/.codex/kunkun-chick-repair/deferred-apply.env
  DEFER_TIMEOUT_SECONDS=0
  DEFER_POLL_SECONDS=1
  REOPEN_CODEX_AFTER_REPAIR=1
  AGENT_LABEL=com.kunkun-chick.codex-overlay-repair
  AGENT_PLIST=$HOME/Library/LaunchAgents/com.kunkun-chick.codex-overlay-repair.plist
  AGENT_LOCK=$HOME/.codex/kunkun-chick-repair/agent.lock
  AGENT_INTERVAL_SECONDS=900
  ASAR_BIN=
EOF
}

log() {
  printf '%s\n' "$*"
}

warn() {
  printf 'WARN: %s\n' "$*" >&2
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

cleanup() {
  if [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ]; then
    rm -rf "$TMP_DIR"
  fi
}
trap cleanup EXIT

require_command() {
  command -v "$1" >/dev/null 2>&1 || die "Missing required command: $1"
}

resolve_asar_bin() {
  local asar_path
  local cached
  if [ -n "$ASAR_BIN" ]; then
    return 0
  fi
  asar_path="$(type -P asar 2>/dev/null || true)"
  if [ -n "$asar_path" ]; then
    ASAR_BIN="$asar_path"
    return 0
  fi
  cached="$(find "$HOME/.npm/_npx" \( -type f -o -type l \) -path '*/node_modules/.bin/asar' -perm -111 -print 2>/dev/null | sort | tail -n 1 || true)"
  if [ -n "$cached" ]; then
    ASAR_BIN="$cached"
  fi
}

asar() {
  if [ -n "$ASAR_BIN" ] && [ "$ASAR_BIN" != "asar" ]; then
    "$ASAR_BIN" "$@"
  else
    npx --yes @electron/asar "$@"
  fi
}

prepare_tmp_dir() {
  cleanup
  TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kunkun-codex-repair.XXXXXX")"
}

validate_mascot_widths() {
  case "$TARGET_MASCOT_WIDTH" in
    ''|*[!0-9]*) die "TARGET_MASCOT_WIDTH must be a positive integer" ;;
  esac
  case "$MIN_MASCOT_WIDTH" in
    ''|*[!0-9]*) die "MIN_MASCOT_WIDTH must be a positive integer" ;;
  esac
  if [ "$TARGET_MASCOT_WIDTH" -lt 16 ] || [ "$TARGET_MASCOT_WIDTH" -gt 224 ]; then
    die "TARGET_MASCOT_WIDTH must be between 16 and 224"
  fi
  if [ "$MIN_MASCOT_WIDTH" -lt 16 ] || [ "$MIN_MASCOT_WIDTH" -gt 224 ]; then
    die "MIN_MASCOT_WIDTH must be between 16 and 224"
  fi
  if [ "$MIN_MASCOT_WIDTH" -ge "$TARGET_MASCOT_WIDTH" ]; then
    die "MIN_MASCOT_WIDTH must be less than TARGET_MASCOT_WIDTH"
  fi
}

validate_keep_backups() {
  case "$KEEP_BACKUPS" in
    ''|*[!0-9]*) die "KEEP_BACKUPS must be a non-negative integer" ;;
  esac
}

validate_defer_settings() {
  case "$DEFER_TIMEOUT_SECONDS" in
    ''|*[!0-9]*) die "DEFER_TIMEOUT_SECONDS must be a non-negative integer" ;;
  esac
  case "$DEFER_POLL_SECONDS" in
    ''|*[!0-9]*) die "DEFER_POLL_SECONDS must be a positive integer" ;;
  esac
  [ "$DEFER_POLL_SECONDS" -gt 0 ] || die "DEFER_POLL_SECONDS must be greater than 0"
}

validate_agent_settings() {
  case "$AGENT_INTERVAL_SECONDS" in
    ''|*[!0-9]*) die "AGENT_INTERVAL_SECONDS must be a positive integer" ;;
  esac
  [ "$AGENT_INTERVAL_SECONDS" -gt 0 ] || die "AGENT_INTERVAL_SECONDS must be greater than 0"
}

require_app_asar() {
  [ -d "$CODEX_APP" ] || die "Codex app not found: $CODEX_APP"
  [ -f "$APP_ASAR" ] || die "app.asar not found: $APP_ASAR"
  [ -r "$APP_ASAR" ] || die "app.asar is not readable: $APP_ASAR"
}

require_asar_tool() {
  resolve_asar_bin
  if [ -z "$ASAR_BIN" ]; then
    require_command npx
  fi
  asar --version >/dev/null
}

codex_running_lines() {
  ps -axo pid=,command= | awk -v exe="$APP_EXECUTABLE" '
    {
      pid = $1
      $1 = ""
      sub(/^[[:space:]]+/, "", $0)
      if (index($0, exe) == 1) {
        print pid " " $0
      }
    }
  '
}

require_codex_stopped() {
  local running
  running="$(codex_running_lines || true)"
  if [ -n "$running" ]; then
    printf '%s\n' "$running" >&2
    die "Codex is running. Quit Codex before using --apply or --restore-latest."
  fi
}

sha256_file() {
  shasum -a 256 "$1" | awk '{print $1}'
}

app_version_from_file() {
  local package_file="$1"
  node -e 'const fs=require("fs"); const p=process.argv[1]; const data=JSON.parse(fs.readFileSync(p,"utf8")); console.log(data.version || "unknown");' "$package_file"
}

find_archive_one() {
  local archive_list="$1"
  local pattern="$2"
  local label="$3"
  local matches
  local count
  matches="$(printf '%s\n' "$archive_list" | grep -E "$pattern" || true)"
  count="$(printf '%s\n' "$matches" | sed '/^$/d' | wc -l | tr -d ' ')"
  if [ "$count" != "1" ]; then
    printf '%s\n' "$matches" >&2
    die "Expected exactly one $label in app.asar, found $count"
  fi
  printf '%s\n' "$matches"
}

extract_archive_file() {
  local archive_path="$1"
  local dest_root="$2"
  local extracted_path
  (cd "$dest_root" && asar extract-file "$APP_ASAR" "$archive_path")
  extracted_path="$dest_root/$(basename "$archive_path")"
  [ -f "$extracted_path" ] || die "Failed to extract $archive_path from app.asar"
  printf '%s\n' "$extracted_path"
}

script_path() {
  local source_path="${BASH_SOURCE[0]}"
  local source_dir
  source_dir="$(cd "$(dirname "$source_path")" && pwd -P)"
  printf '%s/%s\n' "$source_dir" "$(basename "$source_path")"
}

launchd_domain() {
  printf 'gui/%s\n' "$(id -u)"
}

launchd_job_loaded() {
  local label="$1"
  launchctl print "$(launchd_domain)/$label" >/dev/null 2>&1
}

acquire_agent_lock() {
  mkdir -p "$(dirname "$AGENT_LOCK")"
  if [ -d "$AGENT_LOCK" ]; then
    local now
    local mtime
    now="$(date +%s)"
    mtime="$(stat -f '%m' "$AGENT_LOCK" 2>/dev/null || printf 0)"
    if [ "$((now - mtime))" -gt 900 ]; then
      rm -rf "$AGENT_LOCK"
    fi
  fi
  if mkdir "$AGENT_LOCK" 2>/dev/null; then
    printf '%s\n' "$$" > "$AGENT_LOCK/pid"
    printf '%s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')" > "$AGENT_LOCK/created_at"
    return 0
  fi
  log "Another auto-repair check is already running; skipping this trigger."
  return 1
}

release_agent_lock() {
  rm -rf "$AGENT_LOCK"
}

xml_escape() {
  sed \
    -e 's/&/\&amp;/g' \
    -e 's/</\&lt;/g' \
    -e 's/>/\&gt;/g' \
    -e 's/"/\&quot;/g' \
    -e "s/'/\&apos;/g"
}

load_relevant_from_archive() {
  local extracted_root="$TMP_DIR/extracted"
  mkdir -p "$extracted_root"
  asar extract "$APP_ASAR" "$extracted_root"
  load_relevant_from_extracted "$extracted_root"
}

find_extracted_one() {
  local root="$1"
  local label="$2"
  shift 2
  local matches
  local count
  matches="$(find "$root" "$@" -type f 2>/dev/null | sort || true)"
  count="$(printf '%s\n' "$matches" | sed '/^$/d' | wc -l | tr -d ' ')"
  if [ "$count" != "1" ]; then
    printf '%s\n' "$matches" >&2
    die "Expected exactly one $label in extracted app.asar, found $count"
  fi
  printf '%s\n' "$matches"
}

load_relevant_from_extracted() {
  local extracted_root="$1"
  local modern_size_match
  PACKAGE_FILE="$extracted_root/package.json"
  [ -f "$PACKAGE_FILE" ] || die "Expected package.json in extracted app.asar"
  MAIN_FILE="$(find_extracted_one "$extracted_root/.vite/build" 'main bundle' -name 'main-*.js')"
  modern_size_match="$(find "$extracted_root/webview/assets" -type f -name 'avatar-overlay-mascot-size-*.js' -print -quit 2>/dev/null || true)"
  if [ -n "$modern_size_match" ]; then
    SIZE_FILE="$(find_extracted_one "$extracted_root/webview/assets" 'overlay mascot size bundle' -name 'avatar-overlay-mascot-size-*.js')"
  else
    SIZE_FILE="$(find_extracted_one "$extracted_root/webview/assets" 'overlay mascot size bundle' -name 'avatar-overlay-pill-dismiss-button-*.js')"
  fi
  BUTTON_FILE="$(find_extracted_one "$extracted_root/webview/assets" 'mascot button bundle' -name 'avatar-mascot-button-*.js')"
  CSS_FILE="$(find_extracted_one "$extracted_root/webview/assets" 'avatar CSS bundle' -name 'codex-avatar-*.css')"
  SETTINGS_FILE="$(find_extracted_one "$extracted_root/webview/assets" 'pets settings bundle' -name 'pets-settings-*.js')"
  SCHEMA_FILE_LIST="$TMP_DIR/mascot-schema-files.txt"
  grep -RIl --include='*.js' 'avatar-overlay-mascot-width-px' \
    "$extracted_root/.vite/build" "$extracted_root/webview/assets" | sort > "$SCHEMA_FILE_LIST"
  [ -s "$SCHEMA_FILE_LIST" ] || die "No mascot size schema bundles found in extracted app.asar"
}

print_check_report() {
  local app_hash
  local app_mtime
  local version
  app_hash="$(sha256_file "$APP_ASAR")"
  app_mtime="$(stat -f '%Sm' -t '%Y-%m-%d %H:%M:%S %z' "$APP_ASAR")"
  version="$(app_version_from_file "$PACKAGE_FILE")"

  log "$APP_NAME"
  log "Codex app: $CODEX_APP"
  log "Codex version: $version"
  log "app.asar: $APP_ASAR"
  log "app.asar sha256: $app_hash"
  log "app.asar mtime: $app_mtime"
  log "Codex running: $([ -n "$(codex_running_lines || true)" ] && printf yes || printf no)"

  node - "$MAIN_FILE" "$SIZE_FILE" "$BUTTON_FILE" "$CSS_FILE" "$SETTINGS_FILE" "$SCHEMA_FILE_LIST" "$CODEX_STATE" "$MIN_MASCOT_WIDTH" "$TARGET_MASCOT_WIDTH" <<'NODE'
const fs = require("fs");
const path = require("path");
const [mainFile, sizeFile, buttonFile, cssFile, settingsFile, schemaFileList, stateFile, minWidthText, targetWidthText] = process.argv.slice(2);
const minWidth = Number(minWidthText);
const targetWidth = Number(targetWidthText);

function read(file) {
  return fs.readFileSync(file, "utf8");
}

const mainText = read(mainFile);
const sizeText = read(sizeFile);
const buttonText = read(buttonFile);
const cssText = read(cssFile);
const settingsText = read(settingsFile);
const schemaFiles = read(schemaFileList).trim().split("\n").filter(Boolean);

const targetHeight = Math.ceil(targetWidth * 208 / 192);
const cssFallback = `${Number((targetWidth / 16).toFixed(4))}rem`;
const modernSizeBundle = path.basename(sizeFile).startsWith("avatar-overlay-mascot-size-");
const mainStock = /\{width:112,height:121\}.*,.*=80,.*=224/.test(mainText);
const legacyMinStock = /[A-Za-z_$][\w$]*=80,[A-Za-z_$][\w$]*=224,[A-Za-z_$][\w$]*=[A-Za-z_$][\w$]*\(`avatar-overlay-mascot-width-px`,null\)/.test(sizeText);
const legacyFallbackStock = /Number\.isFinite\(([A-Za-z_$][\w$]*)\)\?Math\.round\(Math\.min\(([A-Za-z_$][\w$]*),Math\.max\(([A-Za-z_$][\w$]*),\1\)\)\):112/.test(sizeText);
const modernClampStock = /Math\.min\(224,Math\.max\(80,[A-Za-z_$][\w$]*\)\)/.test(sizeText);
const sizeStock = modernSizeBundle ? modernClampStock : legacyMinStock || legacyFallbackStock;
const cssStock = cssText.includes("var(--codex-avatar-width,7.04rem)");
const badgeStock = buttonText.includes('"top-end":`top-0 right-0`');
const mainPatched = new RegExp(`\\{width:${targetWidth},height:${targetHeight}\\}.*,.*=${minWidth},.*=${targetWidth}`).test(mainText) && !mainStock;
const restoreMatch = mainText.match(/restoreBoundsForDisplay\([^)]*\)\{([\s\S]*?)\}resetToDefaultAnchor\(/);
let mainRestoreStatus = "unknown";
if (restoreMatch) {
  if (/this\.mascotSize=[A-Za-z_$][\w$]*\([A-Za-z_$][\w$]*\.width\),this\.placement=/.test(restoreMatch[1])) {
    mainRestoreStatus = "patched";
  } else if (!/this\.mascotSize=/.test(restoreMatch[1])) {
    mainRestoreStatus = "not-needed";
  } else {
    mainRestoreStatus = "stock";
  }
}
const mainRestoreSafe = mainRestoreStatus === "patched" || mainRestoreStatus === "not-needed";
const legacyMinPatched = new RegExp(`[A-Za-z_$][\\w$]*=${minWidth},[A-Za-z_$][\\w$]*=${targetWidth},[A-Za-z_$][\\w$]*=[A-Za-z_$][\\w$]*\\(\\\`avatar-overlay-mascot-width-px\\\`,null\\)`).test(sizeText);
const legacyFallbackPatched = new RegExp(`Number\\.isFinite\\(([A-Za-z_$][\\w$]*)\\)\\?Math\\.round\\(Math\\.min\\(([A-Za-z_$][\\w$]*),Math\\.max\\(([A-Za-z_$][\\w$]*),\\1\\)\\)\\):${targetWidth}`).test(sizeText);
const modernClampPatched = new RegExp(`Math\\.min\\(${targetWidth},Math\\.max\\(${minWidth},[A-Za-z_$][\\w$]*\\)\\)`).test(sizeText);
const sizePatched = modernSizeBundle ? modernClampPatched && !modernClampStock : legacyMinPatched && legacyFallbackPatched && !sizeStock;
const schemaEntries = [];
const schemaPattern = /default:(\d+),description:`Size of the floating Codex pet`,key:`avatar-overlay-mascot-width-px`,schema:[A-Za-z_$][\w$]*\(\)\.int\(\)\.min\((\d+)\)\.max\((\d+)\)/g;
for (const schemaFile of schemaFiles) {
  for (const match of read(schemaFile).matchAll(schemaPattern)) {
    schemaEntries.push(match.slice(1).map(Number));
  }
}
const schemaPatched = schemaEntries.length > 0 && schemaEntries.every(([defaultWidth, schemaMinWidth, maxWidth]) => (
  defaultWidth === targetWidth && schemaMinWidth === minWidth && maxWidth === targetWidth
));
const schemaSafe = !modernSizeBundle || schemaPatched;
const schemaStock = modernSizeBundle && !schemaPatched;
const cssPatched = cssText.includes(`var(--codex-avatar-width,${cssFallback})`) && !cssStock;
const badgePatched = buttonText.includes("data-avatar-overlay-hit-region") && buttonText.includes("-top-1 -right-5") && !badgeStock;
const sliderRange = targetWidth - minWidth;
const settingsStock = /\([A-Za-z_$][\w$]*-80\)\/144\*100/.test(settingsText) && settingsText.includes("max:224,min:80,onInput:");
const settingsPatched = new RegExp(`\\([A-Za-z_$][\\w$]*-${minWidth}\\)\\/${sliderRange}\\*100`).test(settingsText) && settingsText.includes(`max:${targetWidth},min:${minWidth},onInput:`);

let stateWidth = "missing";
let boundsMascotWidth = "missing";
let boundsPresent = false;
if (fs.existsSync(stateFile)) {
  try {
    const state = JSON.parse(fs.readFileSync(stateFile, "utf8"));
    const persisted = state["electron-persisted-atom-state"] || {};
    stateWidth = persisted["avatar-overlay-mascot-width-px"];
    const bounds = state["electron-avatar-overlay-bounds"];
    boundsPresent = bounds != null;
    boundsMascotWidth = bounds?.mascot?.width ?? "missing";
  } catch (error) {
    stateWidth = `unreadable: ${error.message}`;
    boundsMascotWidth = "unreadable";
  }
}

const overlayPatched = mainPatched && mainRestoreSafe && sizePatched && schemaSafe && settingsPatched && cssPatched && badgePatched;
const overlayStock = mainStock || !mainRestoreSafe || sizeStock || schemaStock || settingsStock || cssStock || badgeStock;
const statePatched = stateWidth === targetWidth && !boundsPresent;

console.log(`target mascot width: ${targetWidth}`);
console.log(`minimum mascot width: ${minWidth}`);
console.log(`target css fallback: ${cssFallback}`);
console.log(`overlay main: ${mainPatched ? "patched" : mainStock ? "stock" : "unknown"}`);
console.log(`overlay bounds restore: ${mainRestoreStatus}`);
console.log(`overlay mascot size: ${sizePatched ? "patched" : sizeStock ? "stock" : "unknown"}`);
console.log(`mascot setting schema: ${schemaSafe ? modernSizeBundle ? "patched" : "not-needed" : "stock-or-unknown"} (${schemaEntries.length} occurrence(s))`);
console.log(`settings slider: ${settingsPatched ? `patched (min ${minWidth}, max ${targetWidth}, default ${targetWidth})` : settingsStock ? "stock" : "unknown"}`);
console.log(`overlay css: ${cssPatched ? "patched" : cssStock ? "stock" : "unknown"}`);
console.log(`badge placement: ${badgePatched ? "patched" : badgeStock ? "stock" : "unknown"}`);
console.log(`state mascot width: ${stateWidth}`);
console.log(`state overlay bounds present: ${boundsPresent ? "yes" : "no"}`);
console.log(`state bounds mascot width: ${boundsMascotWidth}`);
console.log(`overlay patch status: ${overlayPatched ? "patched" : overlayStock ? "stock-or-partial" : "unknown"}`);
console.log(`state patch status: ${statePatched ? "patched" : "needs-apply"}`);
NODE
}

backup_current_files() {
  local timestamp
  local backup_dir
  timestamp="$(date '+%Y%m%d-%H%M%S')"
  backup_dir="$BACKUP_ROOT/$timestamp"
  mkdir -p "$backup_dir"
  cp -p "$APP_ASAR" "$backup_dir/app.asar"
  if [ -d "$APP_ASAR_UNPACKED" ]; then
    cp -pR "$APP_ASAR_UNPACKED" "$backup_dir/app.asar.unpacked"
  fi
  if [ -f "$CODEX_STATE" ]; then
    cp -p "$CODEX_STATE" "$backup_dir/codex-global-state.json"
  else
    printf '%s\n' "state file did not exist at backup time" > "$backup_dir/codex-global-state.missing"
  fi
  {
    printf 'created_at=%s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"
    printf 'codex_app=%s\n' "$CODEX_APP"
    printf 'app_asar=%s\n' "$APP_ASAR"
    printf 'app_asar_sha256=%s\n' "$(sha256_file "$APP_ASAR")"
    printf 'app_asar_unpacked=%s\n' "$APP_ASAR_UNPACKED"
    printf 'codex_state=%s\n' "$CODEX_STATE"
  } > "$backup_dir/manifest.txt"
  printf '%s\n' "$backup_dir"
}

install_patched_asar() {
  local patched_asar="$1"
  local patched_unpacked="$patched_asar.unpacked"
  local staged_asar="$APP_ASAR.kunkun-new.$$"
  local relative_path

  [ -f "$patched_asar" ] || die "Patched app.asar was not created: $patched_asar"

  if [ -d "$APP_ASAR_UNPACKED" ]; then
    [ -d "$patched_unpacked" ] || die "Patched archive did not produce app.asar.unpacked"
    while IFS= read -r relative_path; do
      [ -f "$APP_ASAR_UNPACKED/$relative_path" ] || die "Installed app.asar.unpacked is missing required file: $relative_path"
      cmp -s "$patched_unpacked/$relative_path" "$APP_ASAR_UNPACKED/$relative_path" || die "Installed app.asar.unpacked differs for required file: $relative_path"
    done < <(cd "$patched_unpacked" && find . -type f | sed 's#^\./##' | sort)
  fi

  cp -p "$patched_asar" "$staged_asar"
  mv "$staged_asar" "$APP_ASAR"
}

prune_backups() {
  validate_keep_backups
  [ "$KEEP_BACKUPS" -gt 0 ] || return 0
  [ -d "$BACKUP_ROOT" ] || return 0
  find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d | sort -r | tail -n +"$((KEEP_BACKUPS + 1))" | while IFS= read -r old_backup; do
    [ -n "$old_backup" ] && rm -rf "$old_backup"
  done
}

apply_bundle_patch() {
  node - "$MAIN_FILE" "$SIZE_FILE" "$BUTTON_FILE" "$CSS_FILE" "$SETTINGS_FILE" "$SCHEMA_FILE_LIST" "$MIN_MASCOT_WIDTH" "$TARGET_MASCOT_WIDTH" <<'NODE'
const fs = require("fs");
const path = require("path");
const [mainFile, sizeFile, buttonFile, cssFile, settingsFile, schemaFileList, minWidthText, targetWidthText] = process.argv.slice(2);
const minWidth = Number(minWidthText);
const targetWidth = Number(targetWidthText);
const targetHeight = Math.ceil(targetWidth * 208 / 192);
const sliderRange = targetWidth - minWidth;
const cssFallback = `${Number((targetWidth / 16).toFixed(4))}rem`;
const modernSizeBundle = path.basename(sizeFile).startsWith("avatar-overlay-mascot-size-");
const schemaFiles = fs.readFileSync(schemaFileList, "utf8").trim().split("\n").filter(Boolean);

function read(file) {
  return fs.readFileSync(file, "utf8");
}

function write(file, text) {
  fs.writeFileSync(file, text);
}

function replaceRegexOnce(file, regex, replacement, alreadyRegex, label) {
  const original = read(file);
  const matches = original.match(regex);
  if (!matches) {
    if (alreadyRegex && alreadyRegex.test(original)) {
      console.log(`${label}: already patched`);
      return;
    }
    throw new Error(`${label}: expected source pattern not found`);
  }
  if (matches.length !== 1) {
    throw new Error(`${label}: expected 1 source pattern, found ${matches.length}`);
  }
  write(file, original.replace(regex, replacement));
  console.log(`${label}: patched`);
}

function replaceRegexAll(file, regex, replacement, alreadyRegex, label) {
  const original = read(file);
  const matches = original.match(regex);
  if (!matches) {
    if (alreadyRegex && alreadyRegex.test(original)) {
      console.log(`${label}: already patched`);
      return;
    }
    throw new Error(`${label}: expected source pattern not found`);
  }
  write(file, original.replace(regex, replacement));
  console.log(`${label}: patched ${matches.length} occurrence(s)`);
}

function replaceTextOnce(file, search, replacement, label) {
  const original = read(file);
  const count = original.split(search).length - 1;
  if (count === 0) {
    if (original.includes(replacement)) {
      console.log(`${label}: already patched`);
      return;
    }
    throw new Error(`${label}: expected source text not found`);
  }
  if (count !== 1) {
    throw new Error(`${label}: expected 1 source text, found ${count}`);
  }
  write(file, original.replace(search, replacement));
  console.log(`${label}: patched`);
}

function replaceTextAll(file, search, replacement, label) {
  const original = read(file);
  const count = original.split(search).length - 1;
  if (count === 0) {
    if (original.includes(replacement)) {
      console.log(`${label}: already patched`);
      return;
    }
    throw new Error(`${label}: expected source text not found`);
  }
  write(file, original.split(search).join(replacement));
  console.log(`${label}: patched ${count} occurrence(s)`);
}

replaceRegexOnce(
  mainFile,
  /([A-Za-z_$][\w$]*)=\{width:\d+,height:\d+\},([A-Za-z_$][\w$]*)=\d+,([A-Za-z_$][\w$]*)=\d+/g,
  `$1={width:${targetWidth},height:${targetHeight}},$2=${minWidth},$3=${targetWidth}`,
  new RegExp(`\\{width:${targetWidth},height:${targetHeight}\\}.*,.*=${minWidth},.*=${targetWidth}`),
  "main mascot default/min/max width"
);

{
  const mainText = read(mainFile);
  const restoreMatch = mainText.match(/restoreBoundsForDisplay\([^)]*\)\{([\s\S]*?)\}resetToDefaultAnchor\(/);
  if (!restoreMatch) {
    throw new Error("main restored bounds clamp: restore method not found");
  }
  if (/this\.mascotSize=\{width:[A-Za-z_$][\w$]*\.width,height:[A-Za-z_$][\w$]*\.height\},this\.placement=/.test(restoreMatch[1])) {
    const clampMatch = mainText.match(/configureDevelopmentWindow\(\{mascotWidth:([A-Za-z_$][\w$]*),placement:[A-Za-z_$][\w$]*\}\)\{[\s\S]*?=([A-Za-z_$][\w$]*)\(\1\);this\.mascotSize=/);
    if (!clampMatch) {
      throw new Error("main restored bounds clamp: mascot clamp function not found");
    }
    const clampFunction = clampMatch[2];
    replaceRegexOnce(
      mainFile,
      /this\.mascotSize=\{width:([A-Za-z_$][\w$]*)\.width,height:\1\.height\},this\.placement=/g,
      (_match, restoredBoundsVar) => `this.mascotSize=${clampFunction}(${restoredBoundsVar}.width),this.placement=`,
      new RegExp(`this\\.mascotSize=${clampFunction}\\([A-Za-z_$][\\w$]*\\.width\\),this\\.placement=`),
      "main restored bounds clamp"
    );
  } else if (/this\.mascotSize=[A-Za-z_$][\w$]*\([A-Za-z_$][\w$]*\.width\),this\.placement=/.test(restoreMatch[1])) {
    console.log("main restored bounds clamp: already patched");
  } else if (!/this\.mascotSize=/.test(restoreMatch[1])) {
    console.log("main restored bounds clamp: not required by this app version");
  } else {
    throw new Error("main restored bounds clamp: unsupported restore method");
  }
}

if (modernSizeBundle) {
  replaceRegexOnce(
    sizeFile,
    /Math\.min\(\d+,Math\.max\(\d+,([A-Za-z_$][\w$]*)\)\)/g,
    `Math.min(${targetWidth},Math.max(${minWidth},$1))`,
    new RegExp(`Math\\.min\\(${targetWidth},Math\\.max\\(${minWidth},[A-Za-z_$][\\w$]*\\)\\)`),
    "renderer mascot min/max width"
  );
} else {
  replaceRegexOnce(
    sizeFile,
    /([A-Za-z_$][\w$]*)=\d+,([A-Za-z_$][\w$]*)=\d+,([A-Za-z_$][\w$]*)=([A-Za-z_$][\w$]*)\(`avatar-overlay-mascot-width-px`,null\)/g,
    `$1=${minWidth},$2=${targetWidth},$3=$4(\`avatar-overlay-mascot-width-px\`,null)`,
    new RegExp(`[A-Za-z_$][\\w$]*=${minWidth},[A-Za-z_$][\\w$]*=${targetWidth},[A-Za-z_$][\\w$]*=[A-Za-z_$][\\w$]*\\(\\\`avatar-overlay-mascot-width-px\\\`,null\\)`),
    "renderer mascot min/max width"
  );

  replaceRegexOnce(
    sizeFile,
    /Number\.isFinite\(([A-Za-z_$][\w$]*)\)\?Math\.round\(Math\.min\(([A-Za-z_$][\w$]*),Math\.max\(([A-Za-z_$][\w$]*),\1\)\)\):\d+/g,
    `Number.isFinite($1)?Math.round(Math.min($2,Math.max($3,$1))):${targetWidth}`,
    new RegExp(`Number\\.isFinite\\(([A-Za-z_$][\\w$]*)\\)\\?Math\\.round\\(Math\\.min\\(([A-Za-z_$][\\w$]*),Math\\.max\\(([A-Za-z_$][\\w$]*),\\1\\)\\)\\):${targetWidth}`),
    "renderer mascot fallback width"
  );
}

{
  let schemaPatchCount = 0;
  const schemaRegex = /default:\d+,description:`Size of the floating Codex pet`,key:`avatar-overlay-mascot-width-px`,schema:([A-Za-z_$][\w$]*)\(\)\.int\(\)\.min\(\d+\)\.max\(\d+\)/g;
  for (const schemaFile of schemaFiles) {
    const original = read(schemaFile);
    const matches = original.match(schemaRegex);
    if (!matches) {
      continue;
    }
    schemaPatchCount += matches.length;
    write(schemaFile, original.replace(
      schemaRegex,
      `default:${targetWidth},description:\`Size of the floating Codex pet\`,key:\`avatar-overlay-mascot-width-px\`,schema:$1().int().min(${minWidth}).max(${targetWidth})`
    ));
  }
  if (modernSizeBundle && schemaPatchCount === 0) {
    throw new Error("mascot setting schema: expected source pattern not found");
  }
  console.log(`mascot setting schema: patched ${schemaPatchCount} occurrence(s)`);
}

replaceRegexOnce(
  settingsFile,
  /\(([A-Za-z_$][\w$]*)-\d+\)\/\d+\*100/g,
  `($1-${minWidth})/${sliderRange}*100`,
  new RegExp(`\\([A-Za-z_$][\\w$]*-${minWidth}\\)\\/${sliderRange}\\*100`),
  "settings slider percentage"
);

replaceRegexOnce(
  settingsFile,
  /max:\d+,min:\d+,onInput:/g,
  `max:${targetWidth},min:${minWidth},onInput:`,
  new RegExp(`max:${targetWidth},min:${minWidth},onInput:`),
  "settings slider min/max"
);

replaceRegexAll(
  cssFile,
  /var\(--codex-avatar-width,\d+(?:\.\d+)?rem\)/g,
  `var(--codex-avatar-width,${cssFallback})`,
  new RegExp(`var\\(--codex-avatar-width,${cssFallback.replace(".", "\\.")}\\)`),
  "avatar css fallback width"
);

replaceTextOnce(
  buttonFile,
  '"top-end":`top-0 right-0`',
  '"top-end":`-top-1 -right-5`',
  "notification badge placement"
);

replaceRegexOnce(
  buttonFile,
  /("data-testid":`avatar-overlay-notification-badge`,)(initial:[A-Za-z_$][\w$]*)/g,
  '$1"data-avatar-overlay-hit-region":`mascot-badge`,$2',
  /"data-testid":`avatar-overlay-notification-badge`,"data-avatar-overlay-hit-region":`mascot-badge`,initial:/,
  "notification badge hit region"
);
NODE
}

build_unpack_file_pattern() {
  local extracted_dir="$1"
  local unpacked_dir="$2"
  [ -d "$extracted_dir" ] || return 1
  [ -d "$unpacked_dir" ] || return 1

  node - "$extracted_dir" "$unpacked_dir" <<'NODE'
const fs = require("fs");
const path = require("path");
const [extractedDir, unpackedDir] = process.argv.slice(2);

function toPosix(value) {
  return value.split(path.sep).join("/");
}

function walkFiles(root) {
  const files = [];
  function visit(dir) {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) {
        visit(full);
      } else if (entry.isFile()) {
        files.push(toPosix(path.relative(root, full)));
      }
    }
  }
  visit(root);
  return files.sort();
}

function dirnamePosix(value) {
  const dir = path.posix.dirname(value);
  return dir === "." ? "" : dir;
}

const unpackedFiles = walkFiles(unpackedDir);
if (unpackedFiles.length === 0) {
  process.exit(1);
}
for (const file of unpackedFiles) {
  if (/[{},]/.test(file)) {
    console.error(`Unsupported unpacked path for brace pattern: ${file}`);
    process.exit(2);
  }
}

const unpackedSet = new Set(unpackedFiles);
const allExtractedFiles = walkFiles(extractedDir);
const filesByDir = new Map();
for (const file of allExtractedFiles) {
  let dir = dirnamePosix(file);
  while (dir) {
    if (!filesByDir.has(dir)) {
      filesByDir.set(dir, []);
    }
    filesByDir.get(dir).push(file);
    dir = dirnamePosix(dir);
  }
}

function dirIsFullyUnpacked(dir) {
  const files = filesByDir.get(dir);
  return files != null && files.length > 0 && files.every(file => unpackedSet.has(file));
}

const candidates = new Map();
for (const file of unpackedFiles) {
  let best = file;
  let dir = dirnamePosix(file);
  while (dir && dirIsFullyUnpacked(dir)) {
    best = dir;
    dir = dirnamePosix(dir);
  }
  if (best === file) {
    best = dirnamePosix(file);
  }
  if (!best) {
    console.error(`Unable to build unpack directory for: ${file}`);
    process.exit(4);
  }
  candidates.set(best, true);
}

const parts = [...candidates.keys()].sort((a, b) => a.localeCompare(b));
const reduced = parts.filter((part, index) => {
  return !parts.some((other, otherIndex) => (
    otherIndex !== index && part.startsWith(`${other}/`)
  ));
});

const pattern = `**/{${reduced.join(",")}}`;
if (pattern.length > 60000) {
  console.error(`Generated unpack pattern is too long: ${pattern.length}`);
  process.exit(3);
}
console.log(pattern);
NODE
}

patch_state_file() {
  mkdir -p "$(dirname "$CODEX_STATE")"
  node - "$CODEX_STATE" "$TARGET_MASCOT_WIDTH" <<'NODE'
const fs = require("fs");
const path = require("path");
const [stateFile, targetWidthText] = process.argv.slice(2);
const targetWidth = Number(targetWidthText);
let state = {};

if (fs.existsSync(stateFile)) {
  const text = fs.readFileSync(stateFile, "utf8").trim();
  if (text.length > 0) {
    state = JSON.parse(text);
  }
}

if (state == null || typeof state !== "object" || Array.isArray(state)) {
  state = {};
}

let persisted = state["electron-persisted-atom-state"];
if (persisted == null || typeof persisted !== "object" || Array.isArray(persisted)) {
  persisted = {};
}
persisted["avatar-overlay-mascot-width-px"] = targetWidth;
state["electron-persisted-atom-state"] = persisted;
delete state["electron-avatar-overlay-bounds"];

fs.mkdirSync(path.dirname(stateFile), { recursive: true });
fs.writeFileSync(stateFile, `${JSON.stringify(state, null, 2)}\n`);
console.log(`state mascot width set to ${targetWidth}; overlay bounds cache cleared`);
NODE
}

verify_live_patch() {
  prepare_tmp_dir
  load_relevant_from_archive
  local report
  report="$(print_check_report)"
  printf '%s\n' "$report"
  printf '%s\n' "$report" | grep -q '^overlay patch status: patched$' || die "Live app.asar verification failed"
  printf '%s\n' "$report" | grep -q '^state patch status: patched$' || die "Live state verification failed"
}

run_check() {
  validate_mascot_widths
  require_command node
  require_app_asar
  require_asar_tool
  prepare_tmp_dir
  load_relevant_from_archive
  print_check_report
}

capture_check_report() {
  trap cleanup EXIT
  run_check
}

run_apply() {
  validate_mascot_widths
  require_command node
  require_app_asar
  require_asar_tool
  require_codex_stopped

  local current_report
  current_report="$(capture_check_report)"
  if printf '%s\n' "$current_report" | grep -q '^overlay patch status: patched$'; then
    log "Overlay bundle already patched; repairing state only."
    require_codex_stopped
    patch_state_file
    log "Verifying live app.asar and state..."
    verify_live_patch
    log "Repair complete. Start Codex again to let it recalculate overlay bounds."
    return
  fi

  local backup_dir
  local extract_dir
  local patched_asar
  local work_resources_dir
  local work_asar
  local work_unpacked
  local unpack_pattern
  backup_dir="$(backup_current_files)"
  log "Backup created: $backup_dir"
  prune_backups

  prepare_tmp_dir
  work_resources_dir="$TMP_DIR/resources"
  extract_dir="$TMP_DIR/extracted"
  patched_asar="$TMP_DIR/patched/app.asar"
  work_asar="$work_resources_dir/app.asar"
  work_unpacked="$work_asar.unpacked"
  mkdir -p "$work_resources_dir" "$(dirname "$patched_asar")"
  cp -p "$APP_ASAR" "$work_asar"
  if [ -d "$APP_ASAR_UNPACKED" ]; then
    cp -pR "$APP_ASAR_UNPACKED" "$work_unpacked"
  fi
  mkdir -p "$extract_dir"

  log "Extracting app.asar..."
  asar extract "$work_asar" "$extract_dir"
  load_relevant_from_extracted "$extract_dir"

  log "Patching overlay bundles..."
  apply_bundle_patch

  log "Checking patched JavaScript syntax..."
  node --check "$MAIN_FILE" >/dev/null
  node --check "$SIZE_FILE" >/dev/null
  node --check "$BUTTON_FILE" >/dev/null
  node --check "$SETTINGS_FILE" >/dev/null
  while IFS= read -r schema_file; do
    node --check "$schema_file" >/dev/null
  done < "$SCHEMA_FILE_LIST"

  log "Packing patched app.asar..."
  if [ -d "$work_unpacked" ]; then
    unpack_pattern="$(build_unpack_file_pattern "$extract_dir" "$work_unpacked")" || die "Unable to build unpacked file pattern"
    asar pack --unpack-dir="$unpack_pattern" "$extract_dir" "$patched_asar"
  else
    asar pack "$extract_dir" "$patched_asar"
  fi
  install_patched_asar "$patched_asar"

  log "Patching Codex global state..."
  patch_state_file

  log "Verifying live app.asar and state..."
  verify_live_patch
  log "Repair complete. Start Codex again to let it recalculate overlay bounds."
}

wait_for_codex_to_stop() {
  validate_defer_settings
  local start
  local now
  start="$(date +%s)"
  while [ -n "$(codex_running_lines || true)" ]; do
    if [ "$DEFER_TIMEOUT_SECONDS" -gt 0 ]; then
      now="$(date +%s)"
      if [ "$((now - start))" -ge "$DEFER_TIMEOUT_SECONDS" ]; then
        die "Timed out waiting for Codex to quit"
      fi
    fi
    sleep "$DEFER_POLL_SECONDS"
  done
}

run_defer_apply_worker() {
  local status
  log "Deferred repair worker started at $(date '+%Y-%m-%d %H:%M:%S %z')"

  if wait_for_codex_to_stop; then
    if run_apply; then
      status=0
    else
      status=$?
    fi
  else
    status=$?
  fi

  if [ "$status" -eq 0 ] && [ "$REOPEN_CODEX_AFTER_REPAIR" = "1" ]; then
    if open "$CODEX_APP"; then
      log "Codex reopened."
    else
      warn "Repair completed, but Codex could not be reopened automatically."
    fi
  fi

  if [ "$status" -ne 0 ]; then
    warn "Deferred repair worker failed with status $status"
  fi
  log "Deferred repair worker finished at $(date '+%Y-%m-%d %H:%M:%S %z')"
  if [ -n "$DEFER_LABEL" ]; then
    if [ -f "$DEFER_PID" ] && [ "$(cat "$DEFER_PID" 2>/dev/null || true)" = "$DEFER_LABEL" ]; then
      rm -f "$DEFER_PID" "$DEFER_META"
    fi
    launchctl remove "$DEFER_LABEL" >/dev/null 2>&1 || true
  fi
  exit 0
}

loaded_defer_label() {
  [ -f "$DEFER_PID" ] || return 1
  local label
  label="$(cat "$DEFER_PID" 2>/dev/null || true)"
  [ -n "$label" ] || return 1
  launchd_job_loaded "$label" || return 1
  printf '%s\n' "$label"
}

remove_loaded_defer_label() {
  local label="$1"
  [ -n "$label" ] || return 0
  launchctl remove "$label" >/dev/null 2>&1 || true
  if [ -f "$DEFER_PID" ] && [ "$(cat "$DEFER_PID" 2>/dev/null || true)" = "$label" ]; then
    rm -f "$DEFER_PID" "$DEFER_META"
  fi
}

run_defer_apply() {
  validate_mascot_widths
  validate_defer_settings
  require_command node
  require_command launchctl
  require_app_asar
  require_asar_tool

  mkdir -p "$(dirname "$DEFER_LOG")"
  mkdir -p "$(dirname "$DEFER_PID")"

  if [ -z "$(codex_running_lines || true)" ]; then
    run_apply
    return
  fi

  local self
  local label
  local quit_hint
  local existing_label
  local existing_target
  local existing_min
  local existing_app
  existing_label="$(loaded_defer_label || true)"
  if [ -n "$existing_label" ]; then
    existing_target="$(sed -n 's/^target_width=//p' "$DEFER_META" 2>/dev/null | tail -n 1)"
    existing_min="$(sed -n 's/^min_width=//p' "$DEFER_META" 2>/dev/null | tail -n 1)"
    existing_app="$(sed -n 's/^codex_app=//p' "$DEFER_META" 2>/dev/null | tail -n 1)"
    if [ "$existing_target" = "$TARGET_MASCOT_WIDTH" ] && [ "$existing_min" = "$MIN_MASCOT_WIDTH" ] && [ "$existing_app" = "$CODEX_APP" ]; then
      log "Deferred repair is already scheduled as $existing_label for mascot range ${MIN_MASCOT_WIDTH}-${TARGET_MASCOT_WIDTH}px."
      return
    fi
    warn "Removing older deferred repair $existing_label before scheduling mascot range ${MIN_MASCOT_WIDTH}-${TARGET_MASCOT_WIDTH}px."
    remove_loaded_defer_label "$existing_label"
  fi

  self="$(script_path)"
  label="com.codex.kunkun-chick-repair.$(date +%s).$$"
  launchctl submit -l "$label" -o "$DEFER_LOG" -e "$DEFER_LOG" -- /usr/bin/env \
    PATH="$PATH" \
    CODEX_APP="$CODEX_APP" \
    CODEX_STATE="$CODEX_STATE" \
    TARGET_MASCOT_WIDTH="$TARGET_MASCOT_WIDTH" \
    MIN_MASCOT_WIDTH="$MIN_MASCOT_WIDTH" \
    BACKUP_ROOT="$BACKUP_ROOT" \
    KEEP_BACKUPS="$KEEP_BACKUPS" \
    ASAR_BIN="$ASAR_BIN" \
    DEFER_LOG="$DEFER_LOG" \
    DEFER_PID="$DEFER_PID" \
    DEFER_META="$DEFER_META" \
    DEFER_LABEL="$label" \
    DEFER_TIMEOUT_SECONDS="$DEFER_TIMEOUT_SECONDS" \
    DEFER_POLL_SECONDS="$DEFER_POLL_SECONDS" \
    REOPEN_CODEX_AFTER_REPAIR="$REOPEN_CODEX_AFTER_REPAIR" \
    "$self" --defer-apply-worker
  printf '%s\n' "$label" > "$DEFER_PID"
  {
    printf 'label=%s\n' "$label"
    printf 'target_width=%s\n' "$TARGET_MASCOT_WIDTH"
    printf 'min_width=%s\n' "$MIN_MASCOT_WIDTH"
    printf 'codex_app=%s\n' "$CODEX_APP"
    printf 'app_asar_sha256=%s\n' "$(sha256_file "$APP_ASAR")"
    printf 'created_at=%s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"
  } > "$DEFER_META"
  if [ "$DEFER_TIMEOUT_SECONDS" -eq 0 ]; then
    quit_hint="Quit Codex when ready"
  else
    quit_hint="Quit Codex within ${DEFER_TIMEOUT_SECONDS}s"
  fi
  log "Deferred repair scheduled as one-shot launchd job $label. $quit_hint; log: $DEFER_LOG"
}

run_agent_body() {
  local report
  if ! report="$(capture_check_report 2>&1)"; then
    printf '%s\n' "$report" >&2
    return 1
  fi

  printf '%s\n' "$report"
  if printf '%s\n' "$report" | grep -q '^overlay patch status: patched$' &&
    printf '%s\n' "$report" | grep -q '^state patch status: patched$'; then
    log "Auto-repair check complete: no repair needed."
    return 0
  fi

  if [ -n "$(codex_running_lines || true)" ]; then
    log "Auto-repair needed, but Codex is running. Scheduling deferred repair."
    run_defer_apply
  else
    log "Auto-repair needed and Codex is stopped. Applying now."
    run_apply
  fi
}

run_agent() {
  validate_mascot_widths
  if ! acquire_agent_lock; then
    return 0
  fi
  trap 'release_agent_lock; cleanup' EXIT

  local status
  if run_agent_body; then
    status=0
  else
    status=$?
  fi
  release_agent_lock
  trap cleanup EXIT
  return "$status"
}

run_install_agent() {
  validate_mascot_widths
  validate_agent_settings
  require_command launchctl
  resolve_asar_bin

  local self
  local domain
  local label_xml
  local self_xml
  local path_xml
  local codex_app_xml
  local codex_state_xml
  local repair_root_xml
  local backup_root_xml
  local defer_log_xml
  local defer_pid_xml
  local defer_meta_xml
  local agent_log_xml
  local agent_err_log_xml
  local agent_lock_xml
  local asar_bin_xml
  local app_asar_xml

  self="$(script_path)"
  domain="$(launchd_domain)"
  mkdir -p "$(dirname "$AGENT_PLIST")" "$(dirname "$AGENT_LOG")" "$(dirname "$AGENT_ERR_LOG")"

  label_xml="$(printf '%s' "$AGENT_LABEL" | xml_escape)"
  self_xml="$(printf '%s' "$self" | xml_escape)"
  path_xml="$(printf '%s' "$PATH" | xml_escape)"
  codex_app_xml="$(printf '%s' "$CODEX_APP" | xml_escape)"
  codex_state_xml="$(printf '%s' "$CODEX_STATE" | xml_escape)"
  repair_root_xml="$(printf '%s' "$REPAIR_ROOT" | xml_escape)"
  backup_root_xml="$(printf '%s' "$BACKUP_ROOT" | xml_escape)"
  defer_log_xml="$(printf '%s' "$DEFER_LOG" | xml_escape)"
  defer_pid_xml="$(printf '%s' "$DEFER_PID" | xml_escape)"
  defer_meta_xml="$(printf '%s' "$DEFER_META" | xml_escape)"
  agent_log_xml="$(printf '%s' "$AGENT_LOG" | xml_escape)"
  agent_err_log_xml="$(printf '%s' "$AGENT_ERR_LOG" | xml_escape)"
  agent_lock_xml="$(printf '%s' "$AGENT_LOCK" | xml_escape)"
  asar_bin_xml="$(printf '%s' "$ASAR_BIN" | xml_escape)"
  app_asar_xml="$(printf '%s' "$APP_ASAR" | xml_escape)"

  cat > "$AGENT_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$label_xml</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$self_xml</string>
    <string>--agent-run</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>$path_xml</string>
    <key>CODEX_APP</key>
    <string>$codex_app_xml</string>
    <key>CODEX_STATE</key>
    <string>$codex_state_xml</string>
    <key>REPAIR_ROOT</key>
    <string>$repair_root_xml</string>
    <key>BACKUP_ROOT</key>
    <string>$backup_root_xml</string>
    <key>TARGET_MASCOT_WIDTH</key>
    <string>$TARGET_MASCOT_WIDTH</string>
    <key>MIN_MASCOT_WIDTH</key>
    <string>$MIN_MASCOT_WIDTH</string>
    <key>KEEP_BACKUPS</key>
    <string>$KEEP_BACKUPS</string>
    <key>DEFER_LOG</key>
    <string>$defer_log_xml</string>
    <key>DEFER_PID</key>
    <string>$defer_pid_xml</string>
    <key>DEFER_META</key>
    <string>$defer_meta_xml</string>
    <key>DEFER_TIMEOUT_SECONDS</key>
    <string>$DEFER_TIMEOUT_SECONDS</string>
    <key>DEFER_POLL_SECONDS</key>
    <string>$DEFER_POLL_SECONDS</string>
    <key>REOPEN_CODEX_AFTER_REPAIR</key>
    <string>$REOPEN_CODEX_AFTER_REPAIR</string>
    <key>AGENT_LOCK</key>
    <string>$agent_lock_xml</string>
    <key>ASAR_BIN</key>
    <string>$asar_bin_xml</string>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>StartInterval</key>
  <integer>$AGENT_INTERVAL_SECONDS</integer>
  <key>WatchPaths</key>
  <array>
    <string>$app_asar_xml</string>
  </array>
  <key>StandardOutPath</key>
  <string>$agent_log_xml</string>
  <key>StandardErrorPath</key>
  <string>$agent_err_log_xml</string>
</dict>
</plist>
EOF

  if command -v plutil >/dev/null 2>&1; then
    plutil -lint "$AGENT_PLIST" >/dev/null
  fi

  launchctl bootout "$domain" "$AGENT_PLIST" >/dev/null 2>&1 || true
  launchctl bootstrap "$domain" "$AGENT_PLIST"
  launchctl kickstart -k "$domain/$AGENT_LABEL" >/dev/null 2>&1 || true
  log "Auto-repair LaunchAgent installed: $AGENT_PLIST"
  log "It runs at login, on app.asar changes, and every ${AGENT_INTERVAL_SECONDS}s; it exits after each check."
}

run_uninstall_agent() {
  require_command launchctl
  local domain
  domain="$(launchd_domain)"
  launchctl bootout "$domain" "$AGENT_PLIST" >/dev/null 2>&1 || launchctl remove "$AGENT_LABEL" >/dev/null 2>&1 || true
  rm -f "$AGENT_PLIST"
  log "Auto-repair LaunchAgent removed: $AGENT_PLIST"
}

latest_backup_dir() {
  [ -d "$BACKUP_ROOT" ] || die "No backup directory found: $BACKUP_ROOT"
  local latest
  latest="$(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d | sort | tail -n 1)"
  [ -n "$latest" ] || die "No backups found in $BACKUP_ROOT"
  printf '%s\n' "$latest"
}

run_restore_latest() {
  require_app_asar
  require_command rsync
  require_codex_stopped

  local latest
  local staged_asar
  latest="$(latest_backup_dir)"
  [ -f "$latest/app.asar" ] || die "Backup is missing app.asar: $latest"

  staged_asar="$APP_ASAR.kunkun-restore.$$"
  cp -p "$latest/app.asar" "$staged_asar"
  if [ -d "$latest/app.asar.unpacked" ]; then
    mkdir -p "$APP_ASAR_UNPACKED"
    rsync -a --delete "$latest/app.asar.unpacked/" "$APP_ASAR_UNPACKED/"
  elif [ -d "$APP_ASAR_UNPACKED" ]; then
    warn "Backup did not include app.asar.unpacked; current unpacked directory left unchanged."
  fi
  mv "$staged_asar" "$APP_ASAR"
  if [ -f "$latest/codex-global-state.json" ]; then
    mkdir -p "$(dirname "$CODEX_STATE")"
    cp -p "$latest/codex-global-state.json" "$CODEX_STATE"
  else
    warn "Backup did not include a state file; current state left unchanged."
  fi
  log "Restored latest backup: $latest"
}

main() {
  local command="${1:-}"
  case "$command" in
    --check)
      run_check
      ;;
    --apply)
      run_apply
      ;;
    --defer-apply)
      run_defer_apply
      ;;
    --defer-apply-worker)
      run_defer_apply_worker
      ;;
    --agent-run)
      run_agent
      ;;
    --install-agent)
      run_install_agent
      ;;
    --uninstall-agent)
      run_uninstall_agent
      ;;
    --restore-latest)
      run_restore_latest
      ;;
    -h|--help|help)
      usage
      ;;
    *)
      usage >&2
      exit 2
      ;;
  esac
}

main "$@"
