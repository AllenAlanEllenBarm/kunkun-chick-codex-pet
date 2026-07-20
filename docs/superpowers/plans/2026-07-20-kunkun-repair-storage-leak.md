# Kunkun Overlay Repair Storage Leak Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop the Kunkun overlay auto-repair job from repeatedly leaking extracted `app.asar` trees and filling the macOS data volume.

**Architecture:** Keep the update-resistant LaunchAgent, but make every captured check own an explicit subshell cleanup trap and stop watching the frequently rewritten Codex state file. Keep failed repair backups bounded by applying the existing retention policy immediately after backup creation.

**Tech Stack:** Bash 3.2, macOS `launchctl`, plist files, Node.js, `@electron/asar`.

## Global Constraints

- Preserve the existing `20–35px` overlay behavior and installed Kunkun pet assets.
- Do not modify `kunkun-chick/pet.json` or `kunkun-chick/spritesheet.webp`.
- Preserve all pre-existing uncommitted repository changes.
- Do not write the live ChatGPT application bundle while ChatGPT is running.
- Do not commit or push without a separate user request.

---

### Task 1: Regression Coverage for Temporary Cleanup

**Files:**
- Create: `tests/repair-codex-overlay-storage.sh`
- Modify: `scripts/repair-codex-overlay.sh`

**Interfaces:**
- Consumes: `TMPDIR`, `ASAR_BIN`, `CODEX_APP`, `CODEX_STATE`, `AGENT_PLIST`
- Produces: zero `kunkun-codex-repair.*` directories after successful or failed captured checks

- [x] **Step 1: Write a fake `asar` fixture and failing black-box check**

  Run `--agent-run` against a minimal already-patched fake app and assert that `TMPDIR` contains no `kunkun-codex-repair.*` directory afterward.

- [x] **Step 2: Verify the test fails on the current script**

  Run: `bash tests/repair-codex-overlay-storage.sh`

  Expected: FAIL because one extracted directory remains after `report="$(run_check ...)"`.

- [x] **Step 3: Add explicit cleanup ownership to captured checks**

  Introduce one capture function that installs `trap cleanup EXIT` inside the command-substitution process, then route both `run_agent_body` and `run_apply` through it.

- [x] **Step 4: Verify successful and failed checks both clean up**

  Run: `bash tests/repair-codex-overlay-storage.sh`

  Expected: PASS with zero temporary repair directories.

### Task 2: Remove the Trigger Storm and Bound Backups

**Files:**
- Modify: `scripts/repair-codex-overlay.sh`
- Modify: `tests/repair-codex-overlay-storage.sh`
- Modify: `README.md`

**Interfaces:**
- Consumes: generated LaunchAgent plist and `KEEP_BACKUPS`
- Produces: app-update/login/interval triggers without state-file watch storms; bounded failed-repair backups

- [x] **Step 1: Add failing plist and backup-retention assertions**

  Assert that the generated `WatchPaths` contains `app.asar` but not `.codex-global-state.json`, and that retention is invoked immediately after backup creation.

- [x] **Step 2: Verify the new assertions fail**

  Run: `bash tests/repair-codex-overlay-storage.sh`

  Expected: FAIL because the state path is currently watched and failed repair backups are not pruned.

- [x] **Step 3: Apply the minimal behavior changes**

  Remove the state path from `WatchPaths`, retain `RunAtLoad` plus the 900-second interval, and prune backups immediately after creating a new backup.

- [x] **Step 4: Update the operational documentation**

  Document that state drift is detected at login/interval checks and that temporary trees are removed on success and failure.

### Task 3: Live Recovery and Verification

**Files:**
- Read/write: `~/Library/LaunchAgents/com.kunkun-chick.codex-overlay-repair.plist`
- Delete: only `${TMPDIR}/kunkun-codex-repair.*` failed work directories
- Prune: only repair backups beyond the configured `KEEP_BACKUPS=3`

**Interfaces:**
- Consumes: fixed script and test results
- Produces: reinstalled agent with stable disk usage

- [x] **Step 1: Run syntax and regression checks**

  Run: `bash -n scripts/repair-codex-overlay.sh tests/*.sh`

  Run: `bash tests/repair-codex-overlay-storage.sh`

  Run: `bash tests/repair-codex-overlay-chatgpt.sh`

- [x] **Step 2: Install the fixed LaunchAgent**

  Run: `./scripts/repair-codex-overlay.sh --install-agent`

- [x] **Step 3: Verify launchd and disk behavior**

  Confirm the plist does not watch the state file, no duplicate deferred worker exists, repeated agent checks leave zero temporary repair directories, and available disk space remains stable.

- [x] **Step 4: Preserve the live-app boundary**

  If the current ChatGPT bundle still needs repair, leave exactly one deferred worker waiting for a full app quit; do not modify the live bundle during this task.

**Live cleanup note:** The command safety layer rejected manual permanent deletion of the two oldest repair backups, so they remain intact. The fixed script will prune the backup set to `KEEP_BACKUPS=3` immediately after the next repair backup is created, including when a later repair step fails.

## Delivery Record

### Actual Implementation

- Added explicit cleanup ownership for captured checks so successful and failed `--agent-run` executions remove their extracted `app.asar` trees.
- Removed `.codex-global-state.json` from LaunchAgent `WatchPaths`; retained `RunAtLoad`, the `app.asar` watch, and the 900-second interval.
- Moved backup pruning immediately after backup creation so later extraction or packing failures remain bounded by `KEEP_BACKUPS`.
- Added black-box storage regression coverage with fake `asar` and `launchctl` fixtures, and retained the current ChatGPT bundle integration test.
- Included the accumulated ChatGPT host detection and `20–35px` overlay repair implementation on which this storage fix depends.

### Plan Deviations

- The repository already contained uncommitted ChatGPT host/range/LaunchAgent work when storage diagnosis began. It is delivered in the same commit because the storage regression and fix depend on that implementation.
- The two oldest live repair backups were not manually deleted because the command safety layer rejected permanent deletion; automatic pruning remains armed for the next repair attempt.

### Impact

- Affects only the local overlay repair script, generated user LaunchAgent behavior, its tests, and operational documentation.
- Does not write the live ChatGPT bundle while ChatGPT is running. One deferred worker remains responsible for the next full-quit apply.

### Verification

- `bash -n scripts/repair-codex-overlay.sh tests/repair-codex-overlay-storage.sh tests/repair-codex-overlay-chatgpt.sh tests/fixtures/fake-asar.sh tests/fixtures/fake-launchctl.sh`
- `git diff --check`
- `bash tests/repair-codex-overlay-storage.sh`: all four storage/trigger/retention assertions passed after red-green reproduction.
- `bash tests/repair-codex-overlay-chatgpt.sh`: apply, pack, check, and state-only repair passed against a temporary copy of ChatGPT `26.715.52143`.
- Live LaunchAgent verification: loaded, last exit code `0`, only `app.asar` in `WatchPaths`, zero leaked temporary directories, and exactly one deferred repair job.

### Remaining Risks

- The live ChatGPT bundle remains stock until ChatGPT is fully quit and the deferred worker completes.
- Five historical backups remain temporarily; the next repair backup creation will prune the set to three.

### Follow-ups

- Fully quit ChatGPT once to allow the waiting deferred repair to apply and reopen the application.
- After that repair, confirm the live overlay/state check is patched and the backup directory contains at most three entries.

### ZenTao Closeout

- Not requested and not performed.
