# Kunkun Overlay Quarter Size Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Keep Kunkun Chick at a true one-quarter Codex stock overlay width after Codex updates.

**Architecture:** Patch Codex overlay bundle constants and runtime state to `20px` true width, then install a user LaunchAgent that briefly checks after login, app/state changes, or a low-frequency interval. The agent never writes Codex files while Codex is running; it schedules a one-shot deferred repair for the next full quit.

**Tech Stack:** Bash, Node.js, `npx @electron/asar`, macOS `launchctl`.

## Global Constraints

- Do not resize by making the unused sprite area transparent.
- Do not change `kunkun-chick/spritesheet.webp` or `kunkun-chick/pet.json`.
- Do not write `/Applications/Codex.app/Contents/Resources/app.asar` or `~/.codex/.codex-global-state.json` while Codex is running.
- Avoid a resident watcher process; the LaunchAgent must run briefly and exit.
- Keep dialogue/tray dimensions unchanged.

---

### Task 1: True 20px Overlay Patch

**Files:**
- Modify: `scripts/repair-codex-overlay.sh`

**Interfaces:**
- Consumes: `TARGET_MASCOT_WIDTH`
- Produces: patched overlay bundle constants, CSS fallback, and state width

- [x] Change default `TARGET_MASCOT_WIDTH` from `40` to `20`.
- [x] Allow target width `20` by lowering validation minimum to `16`.
- [x] Calculate CSS fallback from `TARGET_MASCOT_WIDTH / 16`, so `20px` maps to `1.25rem`.
- [x] Make bundle patching tolerate stock `80px` and previously patched widths.

### Task 2: Update-Resistant Auto Repair

**Files:**
- Modify: `scripts/repair-codex-overlay.sh`

**Interfaces:**
- Consumes: `--install-agent`, `--uninstall-agent`, `--agent-run`
- Produces: `~/Library/LaunchAgents/com.kunkun-chick.codex-overlay-repair.plist`

- [x] Add `--agent-run` to run `--check`, then either do nothing, apply immediately when Codex is stopped, or schedule deferred apply when Codex is running.
- [x] Add `--install-agent` to create and bootstrap a user LaunchAgent with `RunAtLoad`, `WatchPaths`, and `StartInterval=900`.
- [x] Add `--uninstall-agent` to unload and remove the LaunchAgent.
- [x] Record deferred job metadata so old pending repairs with a different target width are replaced.
- [x] Add an agent lock so repeated launchd triggers do not stack concurrent checks.
- [x] Resolve a stable external `asar` binary with `type -P` or cached npx path; avoid recursive shell function lookup.

### Task 3: Documentation and Verification

**Files:**
- Modify: `README.md`
- Create: `docs/superpowers/plans/2026-07-08-kunkun-overlay-quarter-size.md`

**Interfaces:**
- Consumes: shell commands from README
- Produces: reproducible repair and rollback instructions

- [x] Document that the default true width is `20px`, not a transparent sprite workaround.
- [x] Document `--install-agent` and `--uninstall-agent`.
- [x] Run `bash -n scripts/repair-codex-overlay.sh`.
- [x] Run a temporary-copy apply/check cycle against the current Codex bundle.
- [x] Install the LaunchAgent on this machine and verify it schedules a `20px` deferred repair when Codex is running.
