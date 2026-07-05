#!/usr/bin/env bash
set -euo pipefail

APP_NAME="Kunkun Chick Codex overlay repair"
TARGET_MASCOT_WIDTH="${TARGET_MASCOT_WIDTH:-40}"
CODEX_APP="${CODEX_APP:-/Applications/Codex.app}"
CODEX_STATE="${CODEX_STATE:-$HOME/.codex/.codex-global-state.json}"
BACKUP_ROOT="${BACKUP_ROOT:-$HOME/.codex/kunkun-chick-repair/backups}"
KEEP_BACKUPS="${KEEP_BACKUPS:-3}"
DEFER_LOG="${DEFER_LOG:-$HOME/.codex/kunkun-chick-repair/deferred-apply.log}"
DEFER_PID="${DEFER_PID:-$HOME/.codex/kunkun-chick-repair/deferred-apply.pid}"
DEFER_TIMEOUT_SECONDS="${DEFER_TIMEOUT_SECONDS:-0}"
DEFER_POLL_SECONDS="${DEFER_POLL_SECONDS:-10}"
DEFER_LABEL="${DEFER_LABEL:-}"
REOPEN_CODEX_AFTER_REPAIR="${REOPEN_CODEX_AFTER_REPAIR:-1}"
APP_ASAR="$CODEX_APP/Contents/Resources/app.asar"
APP_ASAR_UNPACKED="$APP_ASAR.unpacked"
TMP_DIR=""

usage() {
  cat <<'EOF'
Usage:
  repair-codex-overlay.sh --check
  repair-codex-overlay.sh --apply
  repair-codex-overlay.sh --defer-apply
  repair-codex-overlay.sh --restore-latest

Environment:
  CODEX_APP=/Applications/Codex.app
  CODEX_STATE=$HOME/.codex/.codex-global-state.json
  TARGET_MASCOT_WIDTH=40
  BACKUP_ROOT=$HOME/.codex/kunkun-chick-repair/backups
  KEEP_BACKUPS=3
  DEFER_LOG=$HOME/.codex/kunkun-chick-repair/deferred-apply.log
  DEFER_PID=$HOME/.codex/kunkun-chick-repair/deferred-apply.pid
  DEFER_TIMEOUT_SECONDS=0
  DEFER_POLL_SECONDS=10
  REOPEN_CODEX_AFTER_REPAIR=1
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

asar() {
  npx --yes @electron/asar "$@"
}

prepare_tmp_dir() {
  cleanup
  TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kunkun-codex-repair.XXXXXX")"
}

validate_target_width() {
  case "$TARGET_MASCOT_WIDTH" in
    ''|*[!0-9]*) die "TARGET_MASCOT_WIDTH must be a positive integer" ;;
  esac
  if [ "$TARGET_MASCOT_WIDTH" -lt 24 ] || [ "$TARGET_MASCOT_WIDTH" -gt 224 ]; then
    die "TARGET_MASCOT_WIDTH must be between 24 and 224"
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

require_app_asar() {
  [ -d "$CODEX_APP" ] || die "Codex app not found: $CODEX_APP"
  [ -f "$APP_ASAR" ] || die "app.asar not found: $APP_ASAR"
  [ -r "$APP_ASAR" ] || die "app.asar is not readable: $APP_ASAR"
}

require_asar_tool() {
  require_command npx
  asar --version >/dev/null
}

codex_running_lines() {
  ps -axo pid=,command= | awk -v exe="$CODEX_APP/Contents/MacOS/Codex" '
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

load_relevant_from_archive() {
  local archive_list
  archive_list="$(asar list "$APP_ASAR" | sed 's#^/##')"

  PACKAGE_FILE="$(extract_archive_file "package.json" "$TMP_DIR")"
  MAIN_FILE="$(extract_archive_file "$(find_archive_one "$archive_list" '^\.vite/build/main-.*\.js$' 'main bundle')" "$TMP_DIR")"
  HOOK_FILE="$(extract_archive_file "$(find_archive_one "$archive_list" '^webview/assets/avatar-overlay-pill-dismiss-button-.*\.js$' 'overlay hook bundle')" "$TMP_DIR")"
  BUTTON_FILE="$(extract_archive_file "$(find_archive_one "$archive_list" '^webview/assets/avatar-mascot-button-.*\.js$' 'mascot button bundle')" "$TMP_DIR")"
  CSS_FILE="$(extract_archive_file "$(find_archive_one "$archive_list" '^webview/assets/codex-avatar-.*\.css$' 'avatar CSS bundle')" "$TMP_DIR")"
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
  MAIN_FILE="$(find_extracted_one "$extracted_root/.vite/build" 'main bundle' -name 'main-*.js')"
  HOOK_FILE="$(find_extracted_one "$extracted_root/webview/assets" 'overlay hook bundle' -name 'avatar-overlay-pill-dismiss-button-*.js')"
  BUTTON_FILE="$(find_extracted_one "$extracted_root/webview/assets" 'mascot button bundle' -name 'avatar-mascot-button-*.js')"
  CSS_FILE="$(find_extracted_one "$extracted_root/webview/assets" 'avatar CSS bundle' -name 'codex-avatar-*.css')"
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

  node - "$MAIN_FILE" "$HOOK_FILE" "$BUTTON_FILE" "$CSS_FILE" "$CODEX_STATE" "$TARGET_MASCOT_WIDTH" <<'NODE'
const fs = require("fs");
const [mainFile, hookFile, buttonFile, cssFile, stateFile, targetWidthText] = process.argv.slice(2);
const targetWidth = Number(targetWidthText);

function read(file) {
  return fs.readFileSync(file, "utf8");
}

const mainText = read(mainFile);
const hookText = read(hookFile);
const buttonText = read(buttonFile);
const cssText = read(cssFile);

const targetHeight = Math.ceil(targetWidth * 208 / 192);
const mainStock = /\{width:112,height:121\}.*,.*=80,.*=224/.test(mainText);
const hookMinStock = /[A-Za-z_$][\w$]*=80,[A-Za-z_$][\w$]*=224,[A-Za-z_$][\w$]*=u\(`avatar-overlay-mascot-width-px`,null\)/.test(hookText);
const hookFallbackStock = /Number\.isFinite\(([A-Za-z_$][\w$]*)\)\?Math\.round\(Math\.min\(([A-Za-z_$][\w$]*),Math\.max\(([A-Za-z_$][\w$]*),\1\)\)\):112/.test(hookText);
const hookStock = hookMinStock || hookFallbackStock;
const cssStock = cssText.includes("var(--codex-avatar-width,7.04rem)");
const badgeStock = buttonText.includes('"top-end":`top-0 right-0`');
const mainPatched = new RegExp(`\\{width:${targetWidth},height:${targetHeight}\\}.*,.*=${targetWidth},.*=224`).test(mainText) && !mainStock;
const hookMinPatched = new RegExp(`[A-Za-z_$][\\w$]*=${targetWidth},[A-Za-z_$][\\w$]*=224,[A-Za-z_$][\\w$]*=u\\(\\\`avatar-overlay-mascot-width-px\\\`,null\\)`).test(hookText);
const hookFallbackPatched = new RegExp(`Number\\.isFinite\\(([A-Za-z_$][\\w$]*)\\)\\?Math\\.round\\(Math\\.min\\(([A-Za-z_$][\\w$]*),Math\\.max\\(([A-Za-z_$][\\w$]*),\\1\\)\\)\\):${targetWidth}`).test(hookText);
const hookPatched = hookMinPatched && hookFallbackPatched && !hookStock;
const cssPatched = cssText.includes(`var(--codex-avatar-width,2.5rem)`) && !cssStock;
const badgePatched = buttonText.includes("data-avatar-overlay-hit-region") && buttonText.includes("-top-1 -right-5") && !badgeStock;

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

const overlayPatched = mainPatched && hookPatched && cssPatched && badgePatched;
const overlayStock = mainStock || hookStock || cssStock || badgeStock;
const statePatched = stateWidth === targetWidth && !boundsPresent;

console.log(`overlay main: ${mainPatched ? "patched" : mainStock ? "stock" : "unknown"}`);
console.log(`overlay hook: ${hookPatched ? "patched" : hookStock ? "stock" : "unknown"}`);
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
  node - "$MAIN_FILE" "$HOOK_FILE" "$BUTTON_FILE" "$CSS_FILE" "$TARGET_MASCOT_WIDTH" <<'NODE'
const fs = require("fs");
const [mainFile, hookFile, buttonFile, cssFile, targetWidthText] = process.argv.slice(2);
const targetWidth = Number(targetWidthText);
const targetHeight = Math.ceil(targetWidth * 208 / 192);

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
  /([A-Za-z_$][\w$]*)=\{width:112,height:121\},([A-Za-z_$][\w$]*)=80,([A-Za-z_$][\w$]*)=224/g,
  `$1={width:${targetWidth},height:${targetHeight}},$2=${targetWidth},$3=224`,
  new RegExp(`\\{width:${targetWidth},height:${targetHeight}\\}.*,.*=${targetWidth},.*=224`),
  "main mascot default/min width"
);

replaceRegexOnce(
  hookFile,
  /([A-Za-z_$][\w$]*)=80,([A-Za-z_$][\w$]*)=224,([A-Za-z_$][\w$]*)=u\(`avatar-overlay-mascot-width-px`,null\)/g,
  `$1=${targetWidth},$2=224,$3=u(\`avatar-overlay-mascot-width-px\`,null)`,
  new RegExp(`[A-Za-z_$][\\w$]*=${targetWidth},[A-Za-z_$][\\w$]*=224,[A-Za-z_$][\\w$]*=u\\(\\\`avatar-overlay-mascot-width-px\\\`,null\\)`),
  "renderer mascot min width"
);

replaceRegexOnce(
  hookFile,
  /Number\.isFinite\(([A-Za-z_$][\w$]*)\)\?Math\.round\(Math\.min\(([A-Za-z_$][\w$]*),Math\.max\(([A-Za-z_$][\w$]*),\1\)\)\):112/g,
  `Number.isFinite($1)?Math.round(Math.min($2,Math.max($3,$1))):${targetWidth}`,
  new RegExp(`Number\\.isFinite\\(([A-Za-z_$][\\w$]*)\\)\\?Math\\.round\\(Math\\.min\\(([A-Za-z_$][\\w$]*),Math\\.max\\(([A-Za-z_$][\\w$]*),\\1\\)\\)\\):${targetWidth}`),
  "renderer mascot fallback width"
);

replaceTextAll(
  cssFile,
  "var(--codex-avatar-width,7.04rem)",
  "var(--codex-avatar-width,2.5rem)",
  "avatar css fallback width"
);

replaceTextOnce(
  buttonFile,
  '"top-end":`top-0 right-0`',
  '"top-end":`-top-1 -right-5`',
  "notification badge placement"
);

replaceTextOnce(
  buttonFile,
  '"data-testid":`avatar-overlay-notification-badge`,initial:U',
  '"data-testid":`avatar-overlay-notification-badge`,"data-avatar-overlay-hit-region":`mascot-badge`,initial:U',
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
  node - "$MAIN_FILE" "$HOOK_FILE" "$BUTTON_FILE" "$CSS_FILE" "$CODEX_STATE" "$TARGET_MASCOT_WIDTH" <<'NODE'
const fs = require("fs");
const [mainFile, hookFile, buttonFile, cssFile, stateFile, targetWidthText] = process.argv.slice(2);
const targetWidth = Number(targetWidthText);
const targetHeight = Math.ceil(targetWidth * 208 / 192);
const mainText = fs.readFileSync(mainFile, "utf8");
const hookText = fs.readFileSync(hookFile, "utf8");
const buttonText = fs.readFileSync(buttonFile, "utf8");
const cssText = fs.readFileSync(cssFile, "utf8");
const state = fs.existsSync(stateFile) ? JSON.parse(fs.readFileSync(stateFile, "utf8")) : {};
const persisted = state["electron-persisted-atom-state"] || {};
const hookMinPatched = new RegExp(`[A-Za-z_$][\\w$]*=${targetWidth},[A-Za-z_$][\\w$]*=224,[A-Za-z_$][\\w$]*=u\\(\\\`avatar-overlay-mascot-width-px\\\`,null\\)`).test(hookText);
const hookMinStock = /[A-Za-z_$][\w$]*=80,[A-Za-z_$][\w$]*=224,[A-Za-z_$][\w$]*=u\(`avatar-overlay-mascot-width-px`,null\)/.test(hookText);
const hookFallbackPatched = new RegExp(`Number\\.isFinite\\(([A-Za-z_$][\\w$]*)\\)\\?Math\\.round\\(Math\\.min\\(([A-Za-z_$][\\w$]*),Math\\.max\\(([A-Za-z_$][\\w$]*),\\1\\)\\)\\):${targetWidth}`).test(hookText);
const hookFallbackStock = /Number\.isFinite\(([A-Za-z_$][\w$]*)\)\?Math\.round\(Math\.min\(([A-Za-z_$][\w$]*),Math\.max\(([A-Za-z_$][\w$]*),\1\)\)\):112/.test(hookText);
const checks = [
  ["main patched", new RegExp(`\\{width:${targetWidth},height:${targetHeight}\\}.*,.*=${targetWidth},.*=224`).test(mainText) && !/\{width:112,height:121\}.*,.*=80,.*=224/.test(mainText)],
  ["hook min patched", hookMinPatched && !hookMinStock],
  ["hook fallback patched", hookFallbackPatched && !hookFallbackStock],
  ["css fallback patched", cssText.includes("var(--codex-avatar-width,2.5rem)") && !cssText.includes("var(--codex-avatar-width,7.04rem)")],
  ["badge placement patched", buttonText.includes('"top-end":`-top-1 -right-5`') && !buttonText.includes('"top-end":`top-0 right-0`')],
  ["badge hit region patched", buttonText.includes('"data-avatar-overlay-hit-region":`mascot-badge`')],
  ["state width patched", persisted["avatar-overlay-mascot-width-px"] === targetWidth],
  ["state bounds cleared", state["electron-avatar-overlay-bounds"] == null],
];
const failed = checks.filter(([, ok]) => !ok);
for (const [label, ok] of checks) {
  console.log(`${label}: ${ok ? "ok" : "failed"}`);
}
if (failed.length > 0) {
  process.exit(1);
}
NODE
}

run_check() {
  validate_target_width
  require_command node
  require_app_asar
  require_asar_tool
  prepare_tmp_dir
  load_relevant_from_archive
  print_check_report
}

run_apply() {
  validate_target_width
  require_command node
  require_app_asar
  require_asar_tool
  require_codex_stopped

  local backup_dir
  local extract_dir
  local patched_asar
  local work_resources_dir
  local work_asar
  local work_unpacked
  local unpack_pattern
  backup_dir="$(backup_current_files)"
  log "Backup created: $backup_dir"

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
  node --check "$HOOK_FILE" >/dev/null
  node --check "$BUTTON_FILE" >/dev/null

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

  prune_backups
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

  if ( wait_for_codex_to_stop ); then
    if ( run_apply ); then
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
    launchctl remove "$DEFER_LABEL" >/dev/null 2>&1 || true
  fi
  exit 0
}

run_defer_apply() {
  validate_target_width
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
  self="$(script_path)"
  label="com.codex.kunkun-chick-repair.$(date +%s).$$"
  launchctl submit -l "$label" -o "$DEFER_LOG" -e "$DEFER_LOG" -- /usr/bin/env \
    PATH="$PATH" \
    CODEX_APP="$CODEX_APP" \
    CODEX_STATE="$CODEX_STATE" \
    TARGET_MASCOT_WIDTH="$TARGET_MASCOT_WIDTH" \
    BACKUP_ROOT="$BACKUP_ROOT" \
    KEEP_BACKUPS="$KEEP_BACKUPS" \
    DEFER_LOG="$DEFER_LOG" \
    DEFER_PID="$DEFER_PID" \
    DEFER_LABEL="$label" \
    DEFER_TIMEOUT_SECONDS="$DEFER_TIMEOUT_SECONDS" \
    DEFER_POLL_SECONDS="$DEFER_POLL_SECONDS" \
    REOPEN_CODEX_AFTER_REPAIR="$REOPEN_CODEX_AFTER_REPAIR" \
    "$self" --defer-apply-worker
  printf '%s\n' "$label" > "$DEFER_PID"
  if [ "$DEFER_TIMEOUT_SECONDS" -eq 0 ]; then
    quit_hint="Quit Codex when ready"
  else
    quit_hint="Quit Codex within ${DEFER_TIMEOUT_SECONDS}s"
  fi
  log "Deferred repair scheduled as one-shot launchd job $label. $quit_hint; log: $DEFER_LOG"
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
