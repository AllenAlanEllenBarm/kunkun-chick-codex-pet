# Kunkun Fixed Quarter Size Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Kunkun Chick render at a fixed true one-quarter width of the current `80px` runtime size.

**Architecture:** Patch both renderer and main-process overlay code so target width is the default, minimum, and maximum. Also patch main-process restoration from persisted bounds so stale `mascot.width=80` is clamped to the target instead of being trusted.

**Tech Stack:** Bash, Node.js, `@electron/asar`, macOS `launchctl`.

## Global Constraints

- Target width is `20px`, derived from current runtime `80px / 4`.
- Do not resize by making the unused sprite area transparent.
- Do not change `kunkun-chick/spritesheet.webp` or `kunkun-chick/pet.json`.
- Keep tray/dialogue dimensions unchanged.
- Do not write Codex app/state while Codex is running; schedule deferred repair instead.

---

### Task 1: Root Cause Check

**Files:**
- Read: `/Applications/Codex.app/Contents/Resources/app.asar`
- Read: `~/.codex/.codex-global-state.json`

**Interfaces:**
- Consumes: `./scripts/repair-codex-overlay.sh --check`
- Produces: root-cause evidence

- [x] Confirm live app bundle is patched but state still has `avatar-overlay-mascot-width-px = 80`.
- [x] Confirm `electron-avatar-overlay-bounds.mascot.width = 80`.
- [x] Confirm previous patch left max width at `224`, so persisted `80` remained valid.

### Task 2: Fixed Width Bundle Patch

**Files:**
- Modify: `scripts/repair-codex-overlay.sh`

**Interfaces:**
- Consumes: `TARGET_MASCOT_WIDTH=20`
- Produces: bundle patch where min width and max width both equal `20`

- [x] Change main bundle replacement from `min=20,max=224` to `min=20,max=20`.
- [x] Change renderer hook replacement from `min=20,max=224` to `min=20,max=20`.
- [x] Patch main-process restore-from-bounds path to clamp restored `mascot.width` through the existing mascot size function.
- [x] Update `--check` and live verification to require the restored-bounds clamp patch.

### Task 3: Verification and Install

**Files:**
- Modify: `README.md`
- Create: `docs/superpowers/plans/2026-07-09-kunkun-fixed-quarter-size.md`

**Interfaces:**
- Consumes: temporary copied Codex app bundle and copied state with old `80px` bounds
- Produces: verified deferred repair for the real Codex install

- [x] Run `bash -n scripts/repair-codex-overlay.sh`.
- [x] Run temporary-copy `--apply`, then `--check`.
- [x] Inspect patched temporary main/hook bundles for `max=20` and restored-bounds clamp.
- [x] Replace the old waiting deferred job with a new one using the updated script.
