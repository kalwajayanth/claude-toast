# Phone Alerts (step 1) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Send a phone push (ntfy) only when you are away from the laptop: not while you use it, not for a chat that has Remote Control on. Each chat gets its own push, like separate apps.

**Architecture:** Hooks no longer push directly. They drop a small queue file (`state\phone\<session>.<slot>.json`) and start one hidden `notify.ps1 -Event phonewatch` (mutex, like the lock watcher). The watcher waits `delaySeconds`, drops entries you already handled at the laptop, keeps waiting while you are present, skips chats with Remote Control on, and sends each chat's entry as its own push. A setup script makes the ntfy.sh path two minutes of work; a self-hosted server (homelab over Tailscale) is the same code with another `server` and `token`.

**Tech Stack:** Windows PowerShell 5.1, ntfy HTTP JSON API, Win32 `GetLastInputInfo` via `Add-Type`, existing claude-toast test harness (`test/test.ps1`).

**Spec:** the Decisions section below (agreed in conversation, 2026-12-18). Step 2, answering from the phone over Tailscale, is out of scope.

## Decisions

1. No push while you look at the chat's terminal tab (today: no toast, no push; unchanged).
2. No push while the laptop is unlocked and you used mouse or keyboard within `idleSeconds`.
3. Push when the screen is locked, or there has been no input for `idleSeconds`, once an entry is `delaySeconds` old. Replying, answering the toast, switching to the chat or unlocking within the delay means no push.
4. No push for a chat whose Claude Code session has Remote Control on: `~/.claude/sessions/<pid>.json` with matching `sessionId` and a non-empty `bridgeSessionId` (verified: it clears when Remote Control disconnects). Setting `ntfy.skipWhenRemoteControl`, default `true`. Unreadable, missing or stale file means push anyway.
5. Both kinds go to the phone: blocking (question, permission) and "Claude finished".
6. One push per chat entry, never combined or summarised: each chat is treated like a separate app.
7. `ntfy.includeDetails`: `false` (default, for public ntfy.sh) sends short text only; `true` (own server) adds the full text.
8. A setup command creates a random topic, explains how to subscribe, and sends a test push.

## Global Constraints

- Windows PowerShell 5.1; no new modules or downloads. `Add-Type` P/Invoke only inside hidden watchers, never in a hook.
- Hook contract unchanged: exit 0, empty stdout (except decisions), phone work in a hook is one file write plus `Start-Process`.
- ntfy stays off by default (`"enabled": false`). The test suite never touches the network.
- Defaults: `delaySeconds` 30, `idleSeconds` 300, `skipWhenRemoteControl` true, `includeDetails` false. Entries older than 60 min are dropped.
- Push HTTP timeout stays 3 s.
- Log lines start with `PHONE | ` in `logs\activity.log`.
- All 25 existing `test/test.ps1` cases and the 4 `test/test-plugin.ps1` cases keep passing.

## Review Focus

1. **Laptop slept with an entry queued** → on wake you are at the laptop: no push now, and entries older than 60 min are dropped instead of arriving in a burst. Test: case `35` (Task 2).
2. **Stale Remote Control file** (Claude exited, PID reused by another process) → treated as unknown, push goes out. Test: case `30` (Task 3).
3. **ntfy server unreachable** (Wi-Fi down, homelab off) → one `ntfy failed` line in `error.log`, entries dropped, watcher does not retry forever or hang. Test: case `36` (Task 1).
4. **Toast dismissed with its X while unlocked**, then you walk away → counts as handled at the laptop: no push. Test: case `37` (Task 2).
5. **Two chats queue at the same moment** → two separate pushes, each with its own chat name, no half-read file. Test: case `31` (Task 2).

## File Structure

- Create `lib/phone.ps1`: everything phone-side (queue, watcher, presence, Remote Control check, message text, sending). Dot-sourced by `notify.ps1`.
- Modify `notify.ps1`: dot-source `lib/phone.ps1`; replace the five `Send-NtfySafe` calls with `Add-PhonePush`; call `Clear-PhonePush` where a chat is handled; new events `phonewatch` and `phonetest`; remove the old `Send-Ntfy` / `Send-NtfySafe`.
- Create `phone-setup.ps1`: writes the ntfy settings and sends the test push.
- Create `commands/phone-setup.md`: plugin slash command that runs `phone-setup.ps1`.
- Modify `config.json`, `README.md`, `.claude-plugin/plugin.json` (version 1.4.0).
- Modify `test/test.ps1`: phone configs, fake env, new actions, cases 26–37.
- Create `test/test-phone-setup.ps1`.

---

### Task 1: Push sending and message text

**Files:**
- Create: `lib/phone.ps1`
- Modify: `notify.ps1` (dot-source, `phonetest` event, remove old `Send-Ntfy`/`Send-NtfySafe` bodies once Task 2 replaces their callers; in this task keep `Send-NtfySafe` as a thin wrapper over the new functions so the existing callers still work)
- Test: `test/test.ps1`

**Interfaces:**
- Produces:
  - `Send-Ntfy([string]$title, [string]$message, [int]$priority, [string[]]$tags)`: POSTs `{topic,title,message,priority,tags}` to `ntfy.server` with `Bearer ntfy.token` if set, 3 s timeout. If `$env:CLAUDE_TOAST_FAKE_NTFY` is set, appends that JSON as one line to the file it names instead (tests). Throws on failure; callers catch.
  - `Get-PhoneText([string]$kind, [string]$body, $blocks, [string]$tool, [bool]$details)` → `[string]`. `$kind`: `question` | `permission` | `ready`. Short text, exact copy: `Claude has a question`; `Claude needs your permission` plus ` - <tool>` when `$tool` is set; `Claude finished`. With `$details`: short text, newline, `$body`, newline, `Get-BlockText $blocks "`n" "`n`n"`, whole message cut to 1000 chars with `Limit-Text`.
  - `Get-PhoneTags([string]$kind)` → `[string[]]`: `question`→`question`, `permission`→`lock`, `ready`→`white_check_mark`. Priority: 4 for question/permission, 3 for ready.
  - Event `phonetest`: sends title `claude-toast`, message `Phone notifications are on.`, priority 3, right away (no rules). Logs `PHONE | test push sent`.

- [ ] **Step 1: Add test plumbing and the failing case**

In `test/test.ps1`: add `$fakeNtfy = Join-Path $cfgDir 'fake-ntfy.jsonl'`, delete it at the start of every case, and pass `CLAUDE_TOAST_FAKE_NTFY` in `Start-Notify` unless the case has `NoFakeNtfy = $true`. Add config `phone = '{ "interactive": { "enabled": false, "skipWhenWatching": false }, "ntfy": { "enabled": true, "topic": "test", "delaySeconds": 1 } }'` and `phonedown` = same plus `"server": "http://127.0.0.1:9"`. Add action `pushes <n> [regex]`: wait up to 8 s until `$fakeNtfy` has `<n>` lines, then 1 s more, assert exactly `<n>` lines and that the regex (if given, spaces as `_`) matches the file text. Add case field `AllowError` (regex): `error.log` lines matching it do not fail the case.

Then add a direct check after the case loop: run `notify.ps1 -Event phonetest` with config `phone` and assert one line in `$fakeNtfy` with `"title":"claude-toast"`.

- [ ] **Step 2: Run it and see it fail**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File test\test.ps1 -Only 13 -DelaySeconds 0` plus the new phonetest check.
Expected: phonetest check FAILS (unknown `-Event 'phonetest'` in `error.log`, no fake push line).

- [ ] **Step 3: Implement `Send-Ntfy`, `Get-PhoneText`, `Get-PhoneTags` in `lib/phone.ps1`, the `phonetest` event, and dot-source `lib/phone.ps1` at script level in `notify.ps1` (before `Invoke-Main`)**

- [ ] **Step 4: Run the full suite**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File test\test.ps1 -DelaySeconds 0`
Expected: all cases pass, phonetest check passes.

- [ ] **Step 5: Commit** (`lib/phone.ps1`, `notify.ps1`, `test/test.ps1`): "Phone: push text and sending in lib/phone.ps1, test push event"

---

### Task 2: Queue, phone watcher, presence

**Files:**
- Modify: `lib/phone.ps1`, `notify.ps1`
- Test: `test/test.ps1`

**Interfaces:**
- Consumes: `Send-Ntfy`, `Get-PhoneText`, `Get-PhoneTags` (Task 1); `Test-ScreenLocked`, `Get-OurToasts`, `Get-SessionGroup`, `Get-AwayPath`, `Write-JsonFile`, `Update-Config`, `Get-ConfigValue` (existing).
- Produces:
  - `Add-PhonePush($ctx, [string]$kind, [string]$body, $blocks, [string]$tool)`: does nothing unless `ntfy.enabled`. Writes `state\phone\<SafeId>.wait.json` (question, permission) or `<SafeId>.ready.json` (ready; also deletes that chat's `.wait.json`: Claude got past it). Fields: `sessionId` (SafeId), `chatName`, `kind`, `body`, `blocks`, `tool`, `createdAt` (UTC, `o` format). Logs `PHONE | queued | <kind> | <chat>`. Then `Start-PhoneWatch`.
  - `Clear-PhonePush([string]$safeId)`: deletes both queue files of the chat.
  - `Start-PhoneWatch`: like `Start-LockWatch`; mutex `Local\claude-toast-phonewatch` (`-test` suffix when `CLAUDE_TOAST_FAKE_LOCK` is set); passes `-DataDir` in plugin mode.
  - `Get-IdleSeconds` → `[double]` (`GetLastInputInfo`; tests: `CLAUDE_TOAST_FAKE_IDLE` names a file holding the seconds, and a missing file means 0). `Test-UserAway` → `[bool]`: locked, or idle ≥ `ntfy.idleSeconds` (300).
  - `Test-PhoneEntryHandled([string]$safeId)` → `[bool]`: no toast of the chat's group in `Get-OurToasts`, no `<safeId>.away*.json`, no `<safeId>.session.json`.
  - `Invoke-PhoneWatch`: loop every 1 s with `Update-Config`. Each entry: older than 60 min → delete, log `PHONE | dropped - nobody away within 60 min | <chat>`; handled → delete, log `PHONE | dropped - handled at the laptop | <chat>`. Each entry that is ≥ `ntfy.delaySeconds` old while `Test-UserAway`: send it with `Send-PhonePush`, delete it. Exit when the queue is empty.
  - `Send-PhonePush($entry)`: title `<chatName>`, message `Get-PhoneText` (details per `ntfy.includeDetails`), priority and tags from the entry's kind. Logs `PHONE | sent | <kind> | <chatName>`. On error: `Write-ErrorLog ('ntfy failed: ' + ...)`, logs `PHONE | send failed | <chatName>`, entry still deleted (no retry).
- `notify.ps1` changes: the five `Send-NtfySafe` calls become `Add-PhonePush $ctx '<kind>' ...` (permission hook passes `$tool`; the `Notification` fallback passes kind `permission`, tool `''`). `Clear-PhonePush` in `Invoke-PromptEvent`, in `Stop-ToastWait` for outcomes `answered`, `allowed`, `denied`, `terminal`, and in `Clear-WatchedToasts` for each chat it clears. Remove `Send-NtfySafe` and the old `Send-Ntfy`. New event `phonewatch` → `Invoke-PhoneWatch`.

- [ ] **Step 1: Write the failing cases**

Test plumbing: `$fakeIdle` file + `CLAUDE_TOAST_FAKE_IDLE` env; config `phoneslow` = `phone` with `"delaySeconds": 3`; before each case whose config starts with `phone`, delete `state\phone\test-*` and wait until mutex `Local\claude-toast-phonewatch-test` has been absent 2.5 s in a row (same loop as `FreshLockWatch`). New actions: `nopush <s>` (sleep, assert `$fakeNtfy` absent or empty), `idle <s>` (write seconds to `$fakeIdle`), `unlockonly` (delete `$fakeLock`), `hook <payload> <event>` (run a second hook with the case config and wait for it to exit), `dismiss` (`Clear-TestToasts` for the case session), `agequeue <min>` (rewrite `createdAt` of the case session's queue files to that many minutes ago), `wait <s>`.

| Id | Payload / event | Config | Setup | Clicks | Expect |
|---|---|---|---|---|---|
| 26 | 08-stop / stop | phone | LockedAtStart | `pushes 1 Claude_finished` | file does not contain `TokenVerifier` (short text) |
| 27 | 08-stop / stop | phone | — | `nopush 4` | present → nothing |
| 28 | 08-stop / stop | phone | — | `idle 400`, `pushes 1` | idle → push |
| 31 | 08-stop / stop | phone | LockedAtStart | `hook 05-permission-prompt.json notification`, `pushes 2 my-api`; file also contains `Refactor_auth` | two chats → two pushes |
| 32 | 08-stop / stop | phoneslow | LockedAtStart | `hook 09-prompt-submit.json prompt`, `nopush 5` | replied in time |
| 33 | 08-stop / stop | phoneslow | LockedAtStart | `wait 1`, `unlockonly`, `nopush 5` | unlocked in time |
| 34 | 08-stop / stop | phonedetails (`phone` + `"includeDetails": true`) | LockedAtStart | `pushes 1 TokenVerifier` | full text |
| 35 | 08-stop / stop | phoneslow | LockedAtStart | `agequeue 61`, `nopush 5`; ExpectLog `dropped - nobody away within 60 min` | old entry dropped |
| 36 | 08-stop / stop | phonedown | LockedAtStart, NoFakeNtfy | `wait 6`; AllowError `ntfy failed`; ExpectLog `PHONE \| send failed \|` | no hang, error once, queue empty |
| 37 | 08-stop / stop | phoneslow | — | `dismiss`, `idle 400`, `nopush 6`; ExpectLog `dropped - handled at the laptop` | dismissed = handled |

- [ ] **Step 2: Run them and see them fail**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File test\test.ps1 -Only 2[678] -DelaySeconds 0`
Expected: 26 and 28 FAIL (pushes are still sent straight away, without the queue), 27 FAILS (a push is sent while present).

- [ ] **Step 3: Implement the Interfaces above in `lib/phone.ps1` and the `notify.ps1` changes**

- [ ] **Step 4: Run the full suite**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File test\test.ps1 -DelaySeconds 0`
Expected: all cases pass (25 old + 26–28, 31–37).

- [ ] **Step 5: Commit**: "Phone: push only when you're away, after a short delay, one push per chat"

---

### Task 3: Skip chats with Remote Control on

**Files:**
- Modify: `lib/phone.ps1`
- Test: `test/test.ps1`

**Interfaces:**
- Consumes: `Invoke-PhoneWatch`, `Send-PhonePush` (Task 2).
- Produces: `Get-RemoteControlState([string]$safeId)` → `'on'` | `'off'` | `'unknown'`. Folder: `$env:CLAUDE_TOAST_SESSIONS_DIR` (tests), else `$env:CLAUDE_CONFIG_DIR\sessions`, else `~\.claude\sessions`. Reads `*.json` (never `*.key`); match `Get-SafeId $json.sessionId -eq $safeId`; process `$json.pid` must run and its `StartTime.ToFileTimeUtc()` must equal `$json.procStart`, else that file is ignored. Matching live file: `bridgeSessionId` non-empty → `on`, else `off`. No usable file or any error → `unknown`.
- In `Invoke-PhoneWatch`, right before sending: entries whose chat is `on` while `ntfy.skipWhenRemoteControl` is true are deleted and logged `PHONE | skipped - Remote Control is on | <chat>`; the rest go to `Send-PhonePush`.

- [ ] **Step 1: Write the failing cases**

Test plumbing: `$fakeSessions` folder, emptied each case, passed as `CLAUDE_TOAST_SESSIONS_DIR`. Action `rcsession <session> <on|off|stale>` writes `$fakeSessions\<pid>.json` with `sessionId`, `pid`, `procStart`, `bridgeSessionId` (`session_test` for on/stale, `null` for off). `on`/`off` use the test runner's own `$PID` and `(Get-Process -Id $PID).StartTime.ToFileTimeUtc()`; `stale` uses the same PID with `procStart` `"1"`.

| Id | Config | Setup | Clicks | Expect |
|---|---|---|---|---|
| 29 | phone | LockedAtStart | `rcsession test-session-b on`, `nopush 4`; ExpectLog `skipped - Remote Control is on` | no push |
| 30 | phone | LockedAtStart | `rcsession test-session-b stale`, `pushes 1` | stale file ignored, push |

Plus case 29b: config `phonerc` (`phone` + `"skipWhenRemoteControl": false`), `rcsession test-session-b on`, `pushes 1`.

- [ ] **Step 2: Run them and see them fail**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File test\test.ps1 -Only 29 -DelaySeconds 0`
Expected: 29 FAILS (push sent).

- [ ] **Step 3: Implement `Get-RemoteControlState` and the check in `Invoke-PhoneWatch`**

- [ ] **Step 4: Run the full suite**

Expected: all cases pass.

- [ ] **Step 5: Commit**: "Phone: no push for a chat with Remote Control on"

---

### Task 4: Setup command, config, docs

**Files:**
- Create: `phone-setup.ps1`, `commands/phone-setup.md`, `test/test-phone-setup.ps1`
- Modify: `config.json`, `README.md`, `.claude-plugin/plugin.json`

**Interfaces:**
- Consumes: event `phonetest` (Task 1).
- Produces: `phone-setup.ps1 [-DataDir <dir>] [-Server <url>] [-Token <token>] [-Topic <name>] [-NoTestPush]`.
  - Config file: `<DataDir>\config.json`, or the script folder's `config.json` without `-DataDir`. Missing: copy the shipped `config.json` first.
  - Sets `ntfy.enabled = true`; `ntfy.server` = `-Server` (default `https://ntfy.sh`); `ntfy.token` if given; `ntfy.topic` = `-Topic`, else the existing non-empty topic, else `claude-toast-` + 20 random `[a-z0-9]` from `System.Security.Cryptography.RandomNumberGenerator`. Adds `includeDetails` only when the key is missing: `true` when the server is not `https://ntfy.sh`, else `false`. Every other setting is kept.
  - Prints: the server and topic; how to subscribe ("ntfy app → + → topic `<topic>`; for your own server tick *Use another server* and enter `<server>`"); the web link `<server>/<topic>`; for ntfy.sh, that the topic name is the only secret.
  - Then, unless `-NoTestPush`: runs `notify.ps1 -Event phonetest` (with `-DataDir` when given) and prints `Test push sent - check your phone.` or the error.
- `commands/phone-setup.md`: frontmatter `description: Set up phone notifications for claude-toast (ntfy)`, `argument-hint: [-Server <url> -Token <token>]`; body tells Claude to run `powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/phone-setup.ps1" -DataDir "${CLAUDE_PLUGIN_DATA}" $ARGUMENTS` and show the output unchanged.
- `config.json` `ntfy` block: `"enabled": false, "server": "https://ntfy.sh", "topic": "", "token": "", "includeDetails": false, "delaySeconds": 30, "idleSeconds": 300, "skipWhenRemoteControl": true`.

- [ ] **Step 1: Write `test/test-phone-setup.ps1`**, each case in a fresh temp data folder with `-NoTestPush`:
  - S1 fresh: `ntfy.enabled` true, topic matches `^claude-toast-[a-z0-9]{20}$`, `includeDetails` false, `sounds.question` equals the shipped value.
  - S2 run again: topic unchanged.
  - S3 `-Server https://ntfy.example.ts.net -Token tk_test`: server and token set, `includeDetails` true.
  - S4 existing `"includeDetails": false` with an own server: stays false.
  - S5 `phonetest` with `CLAUDE_TOAST_FAKE_NTFY`: exactly one line, `"title":"claude-toast"`.
- [ ] **Step 2: Run it and see it fail** (`phone-setup.ps1` missing).
- [ ] **Step 3: Implement `phone-setup.ps1`, `commands/phone-setup.md`, the `config.json` block.**
- [ ] **Step 4: README**: replace the `ntfy` bullet with a "Phone notifications" section: when a push is sent (the Decisions table, in plain words), the three levels (off / ntfy.sh with `/claudecode-notification-toast:phone-setup` or `.\phone-setup.ps1` / own server: `-Server` and `-Token`, `includeDetails`), each new setting with its default, and that idle detection counts only mouse and keyboard (watching a video for 5 min counts as away). Add cases 26–37 to the test table and `test-phone-setup.ps1` to the Test section. Bump `plugin.json` to `1.4.0`.
- [ ] **Step 5: Run all three suites**: `test\test.ps1`, `test\test-plugin.ps1`, `test\test-phone-setup.ps1`. Expected: all pass.
- [ ] **Step 6: Manual check (user)**: install the plugin build, run `/claudecode-notification-toast:phone-setup`, confirm `${CLAUDE_PLUGIN_DATA}` was filled in (config written to the plugin data folder) and the test push arrives on the phone. If the variable is not filled in for commands, change the command to call `phone-setup.ps1` without `-DataDir` and let the script find the data folder from `CLAUDE_PLUGIN_DATA` in its environment.
- [ ] **Step 7: Commit**: "Phone: setup command, settings, docs; version 1.4.0"
