<#
.SYNOPSIS
  Pipes the sample payloads in test\payloads into notify.ps1 exactly like Claude Code would,
  so you can see every toast without running Claude.

.DESCRIPTION
  Display cases (01-07) check the hook contract (exit 0, empty stdout, fast) and print what
  each toast says. Interactive cases (08-12) show the answerable toasts and "click" their
  buttons by opening the same claude-toast: links Windows opens on a real click (registry ->
  conhost --headless -> answer.ps1), then check the answer JSON the hook hands to Claude Code.
  Interactive cases need install.ps1 to have registered the claude-toast: link handler.
  The real config.json is not used; each case runs with its own small test config.

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\test\test.ps1
  powershell -NoProfile -ExecutionPolicy Bypass -File .\test\test.ps1 -Only 09 -DelaySeconds 0
#>
param(
    [double]$DelaySeconds = 2,
    [string]$Only
)

$ErrorActionPreference = 'Stop'
$testDir  = $PSScriptRoot
$root     = Split-Path -Parent $testDir
$notify   = Join-Path $root 'notify.ps1'
$stateDir = Join-Path $root 'state'
$activity = Join-Path $root 'logs\activity.log'
$errorLog = Join-Path $root 'logs\error.log'
$psExe    = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$utf8     = New-Object System.Text.UTF8Encoding($false)

# Per-case configs (the real config.json is left alone).
$cfgDir = Join-Path $env:TEMP 'claude-toast-test'
$null = New-Item -ItemType Directory -Path $cfgDir -Force
# skipWhenWatching is off so toasts show even while you watch the test in your terminal.
$configs = @{
    display     = '{ "interactive": { "enabled": false, "skipWhenWatching": false } }'
    interactive = '{ "interactive": { "enabled": true, "timeoutSeconds": 30, "skipWhenWatching": false } }'
    timeout     = '{ "interactive": { "enabled": true, "timeoutSeconds": 3, "skipWhenWatching": false } }'
    watching    = '{ "interactive": { "enabled": true, "timeoutSeconds": 30, "skipWhenWatching": true } }'
    locked      = '{ "interactive": { "enabled": true, "timeoutSeconds": 30, "lockedTimeoutSeconds": 1, "skipWhenWatching": false } }'
    lockfast    = '{ "lockScreenSeconds": 2, "interactive": { "enabled": false, "skipWhenWatching": false } }'
    watchclear  = '{ "interactive": { "enabled": false, "skipWhenWatching": true } }'
    live        = '{ "interactive": { "enabled": false, "skipWhenWatching": false } }'   # case 25 rewrites it
    # Phone pushes: written to $fakeNtfy instead of the network (see Start-Notify).
    phone       = '{ "interactive": { "enabled": false, "skipWhenWatching": false }, "ntfy": { "enabled": true, "topic": "test", "delaySeconds": 1 } }'
    phoneslow   = '{ "interactive": { "enabled": false, "skipWhenWatching": false }, "ntfy": { "enabled": true, "topic": "test", "delaySeconds": 3 } }'
    phonedetails = '{ "interactive": { "enabled": false, "skipWhenWatching": false }, "ntfy": { "enabled": true, "topic": "test", "delaySeconds": 1, "includeDetails": true } }'
    phonerc     = '{ "interactive": { "enabled": false, "skipWhenWatching": false }, "ntfy": { "enabled": true, "topic": "test", "delaySeconds": 1, "skipWhenRemoteControl": false } }'
    phonewait   = '{ "interactive": { "enabled": false, "skipWhenWatching": false }, "ntfy": { "enabled": true, "topic": "test", "delaySeconds": 10 } }'
    phonelive   = '{ "interactive": { "enabled": false, "skipWhenWatching": false }, "ntfy": { "enabled": true, "topic": "test", "delaySeconds": 3 } }'   # case 38 rewrites it
    phoneoff    = '{ "interactive": { "enabled": false, "skipWhenWatching": false }, "ntfy": { "enabled": false, "topic": "test", "delaySeconds": 3 } }'
    # Your own settings on top ("<name>.local.json" next to "<name>.json", like config.local.json).
    phoneoverlay = '{ "interactive": { "enabled": false, "skipWhenWatching": false }, "ntfy": { "enabled": false, "topic": "test", "delaySeconds": 1 } }'
    'phoneoverlay.local' = '{ "ntfy": { "enabled": true } }'
    phonelocal  = '{ "interactive": { "enabled": false, "skipWhenWatching": false }, "ntfy": { "enabled": true, "topic": "test", "delaySeconds": 3 } }'      # case 40 adds phonelocal.local.json
    phonebroken = '{ "interactive": { "enabled": false, "skipWhenWatching": false }, "ntfy": { "enabled": true, "topic": "test", "delaySeconds": 1 } }'
    'phonebroken.local' = '{ "ntfy": '
    phonedown   = '{ "interactive": { "enabled": false, "skipWhenWatching": false }, "ntfy": { "enabled": true, "topic": "test", "delaySeconds": 1, "server": "http://127.0.0.1:9" } }'
}
Remove-Item -Path (Join-Path $cfgDir '*.local.json') -Force -ErrorAction SilentlyContinue      # from an earlier run
foreach ($k in $configs.Keys) { [System.IO.File]::WriteAllText((Join-Path $cfgDir "$k.json"), $configs[$k], $utf8) }
# Files that make notify.ps1 believe the screen is locked / you are looking at the chat (tests only).
$fakeLock  = Join-Path $cfgDir 'fake-lock'
$fakeWatch = Join-Path $cfgDir 'fake-watch'
$fakeNtfy  = Join-Path $cfgDir 'fake-ntfy.jsonl'     # phone pushes land here, one JSON per line
$fakeIdle  = Join-Path $cfgDir 'fake-idle'           # seconds since your last mouse/keyboard input
$fakeClock = Join-Path $cfgDir 'fake-clock'          # seconds the phone watcher's clock jumps ahead (laptop slept)
$fakeSessions = Join-Path $cfgDir 'sessions'         # stands in for ~\.claude\sessions (Remote Control status)
Remove-Item $fakeLock, $fakeWatch -Force -ErrorAction SilentlyContinue

# Multi-select buttons are checkboxes: "☐ 1" / "☑ 1" (written as char codes: this file has no BOM).
$Box = [string][char]0x2610; $Tick = [string][char]0x2611
$Q1 = 'Which database should back the local cache?'
$Q3 = 'Which test suites should I run before opening the PR?'
$cases = @(
    @{ Id = '01'; File = '01-question-single.json';      Event = 'question';     Config = 'display'; Expect = 'SHOWN';   What = 'single question; chat name from /rename (custom-title)' }
    @{ Id = '02'; File = '02-permission-duplicate.json'; Event = 'notification'; Config = 'display'; Expect = 'SKIPPED'; What = 'generic permission ping right after 01, same session -> de-duplicated' }
    @{ Id = '03'; File = '03-question-multiselect.json'; Event = 'question';     Config = 'display'; Expect = 'SHOWN';   What = 'multi-select; chat name from latest ai-title' }
    @{ Id = '04'; File = '04-questions-three.json';      Event = 'question';     Config = 'display'; Expect = 'SHOWN';   What = 'three questions; XML chars; chat name from first prompt' }
    @{ Id = '05'; File = '05-permission-prompt.json';    Event = 'notification'; Config = 'display'; Expect = 'SHOWN';   What = 'permission prompt; no transcript -> folder name' }
    @{ Id = '06'; File = '06-idle.json';                 Event = 'notification'; Config = 'display'; Expect = 'SKIPPED'; What = 'idle "waiting for your input" reminder -> no toast (Stop sends "Response ready" instead)' }
    @{ Id = '07'; File = '07-malformed.json';            Event = 'question';     Config = 'display'; Expect = 'ERROR';   What = 'broken JSON -> no toast, error logged, still exit 0' }
    @{ Id = '08'; File = '01-question-single.json';      Event = 'question';     Config = 'interactive'; Expect = 'ANSWERED'
       What = 'answer from toast: forged link ignored, then click "2. SQLite"'
       Clicks = @('forged 0 0', 'pick 0 1'); Answers = @{ $Q1 = 'SQLite' } }
    @{ Id = '09'; File = '03-question-multiselect.json'; Event = 'question';     Config = 'interactive'; Expect = 'ANSWERED'
       What = 'multi-select: tick Unit, tick End-to-end, untick Unit, tick Lint, Done'
       Clicks = @('toggle 0 0', 'toggle 0 2', 'toggle 0 0', 'toggle 0 3', 'submit 0'); Answers = @{ $Q3 = 'End-to-end, Lint & typecheck' }
       # 4 options: the 5th button is Terminal until something is ticked, then Done.
       ExpectLog = "(?s)buttons: $Box 1, $Box 2, $Box 3, $Box 4, Terminal\r?\n.*buttons: $Tick 1, $Box 2, $Box 3, $Box 4, Done\r?\n.*buttons: $Box 1, $Box 2, $Tick 3, $Box 4, Done\r?\n" }
    @{ Id = '10'; File = '04-questions-three.json';      Event = 'question';     Config = 'interactive'; Expect = 'ANSWERED'
       What = 'three questions, one toast after another (single, single, multi)'
       Clicks = @('pick 0 0', 'pick 1 1', 'toggle 2 0', 'toggle 2 2', 'submit 2')
       Answers = @{
           'Should retries use exponential backoff with <jitter> & a 30s cap?' = 'Yes, "full" jitter'
           'Where should the SDK client be constructed?' = 'Module singleton'
           'Which endpoints migrate first?' = 'Invoices, Webhooks' }
       # 3 options: checkboxes + Done + Terminal, always.
       ExpectLog = "(?s)buttons: $Box 1, $Box 2, $Box 3, Done, Terminal\r?\n.*buttons: $Tick 1, $Box 2, $Box 3, Done, Terminal\r?\n" }
    @{ Id = '11'; File = '01-question-single.json';      Event = 'question';     Config = 'interactive'; Expect = 'FALLBACK'
       What = '"Answer in terminal" -> hook returns nothing, terminal brought to front'
       Clicks = @('terminal 0') }
    @{ Id = '12'; File = '03-question-multiselect.json'; Event = 'question';     Config = 'timeout';     Expect = 'FALLBACK'
       What = 'nobody clicks -> gives up after the timeout (3 s here), terminal question appears'
       Clicks = @() }
    @{ Id = '13'; File = '08-stop.json';                 Event = 'stop';         Config = 'display';     Expect = 'SHOWN'
       What = 'Claude finished -> one "Response ready" toast with the start of the reply' }
    @{ Id = '14'; File = '09-prompt-submit.json';        Event = 'prompt';       Config = 'display';     Expect = 'CLEARED'
       What = 'you replied in that chat -> its toasts (the "Response ready" from 13) are removed' }
    @{ Id = '15'; File = '10-permission-bash.json';      Event = 'permission';   Config = 'interactive'; Expect = 'ALLOW'
       What = 'permission for a Bash command -> click Allow'; Clicks = @('allow 0') }
    @{ Id = '16'; File = '10-permission-bash.json';      Event = 'permission';   Config = 'interactive'; Expect = 'DENY'
       What = 'permission for a Bash command -> click Deny'; Clicks = @('deny 0') }
    @{ Id = '17'; File = '11-permission-askuserquestion.json'; Event = 'permission'; Config = 'interactive'; Expect = 'NOOP'
       What = 'permission request for AskUserQuestion -> left to the question hook, returns at once' }
    @{ Id = '18'; File = '01-question-single.json';      Event = 'question';     Config = 'interactive'; Expect = 'ANSWERED'
       What = 'screen locked while waiting (toast hidden) -> unlocked -> toast shown again within 0.6 s -> click 3'
       Clicks = @('lock', 'unlock', 'pick 0 2'); Answers = @{ $Q1 = 'Skip' }; ExpectLog = 'RESHOWN'; MaxReshowMs = 600 }
    @{ Id = '19'; File = '01-question-single.json';      Event = 'question';     Config = 'watching';    Expect = 'FALLBACK'
       What = 'you switch to the chat''s terminal tab while it waits -> question moves to the terminal'
       Clicks = @('watch'); ExpectLog = 'MOVED' }
    @{ Id = '20'; File = '01-question-single.json';      Event = 'question';     Config = 'locked';      Expect = 'FALLBACK'
       What = 'screen stays locked past lockedTimeoutSeconds (1 s here) -> question goes to the terminal; pops up again on unlock'
       Clicks = @('lock', 'awayunlock'); MaxReshowMs = 600
       ExpectLog = '(?s)AWAY \| screen locked.*RESULT \| locked.*RESHOWN \| screen unlocked - the prompt is waiting in the terminal.*SHOWN \| [^|]*\| Which database' }
    @{ Id = '21'; File = '08-stop.json';                 Event = 'stop';         Config = 'display';     Expect = 'SHOWN'
       What = 'Claude finishes while the screen is locked -> lasts 10 s on the lock screen, pops up again on unlock (and stays)'
       LockedAtStart = $true; Clicks = @('expires-within 11', 'awayunlock', 'expires-after 3600'); MaxReshowMs = 600
       ExpectLog = '(?s)LOCKSCREEN \| screen locked - this toast is removed after 10 s.*AWAY \| screen locked - this toast pops up again.*RESHOWN \| screen unlocked - "Response ready".*SHOWN \| [^|]*\| Claude finished' }
    @{ Id = '22'; File = '05-permission-prompt.json';    Event = 'notification'; Config = 'display';     Expect = 'SHOWN'
       What = 'permission notice while the screen is locked -> lasts 10 s on the lock screen, pops up again on unlock (and stays)'
       LockedAtStart = $true; Clicks = @('expires-within 11', 'awayunlock', 'expires-after 3600'); MaxReshowMs = 600
       ExpectLog = '(?s)LOCKSCREEN \|.*AWAY \| screen locked - this toast pops up again.*RESHOWN \| screen unlocked - the toast pops up again.*SHOWN \| [^|]*\| Claude needs your permission' }
    @{ Id = '23'; File = '08-stop.json';                 Event = 'stop';         Config = 'lockfast';    Expect = 'SHOWN'
       What = '"Response ready" already up when you lock -> leaves the lock screen after lockScreenSeconds (2 s here), pops up again on unlock'
       FreshLockWatch = $true; Clicks = @('settle', 'lockonly', 'gone 8', 'awayunlock', 'expires-after 3600'); MaxReshowMs = 600
       ExpectLog = '(?s)LOCKSCREEN \| screen locked for 2 s - removed 1 toast.*RESHOWN \| screen unlocked - the toast pops up again.*\] SHOWN \|' }
    @{ Id = '24'; File = '08-stop.json';                 Event = 'stop';         Config = 'watchclear';  Expect = 'SHOWN'
       What = '"Response ready" is up, you switch to that chat''s terminal tab yourself -> the toast goes away'
       FreshLockWatch = $true; Clicks = @('settle', 'watchonly', 'gone 3', 'wait 1')
       ExpectLog = '(?s)\] SHOWN \|.*CLEARED \| you switched to this chat - 1 toast\(s\) removed' }
    @{ Id = '25'; File = '08-stop.json';                 Event = 'stop';         Config = 'live';        Expect = 'SHOWN'
       What = 'config.json changes while the hidden watcher runs -> it uses the new settings without a restart'
       FreshLockWatch = $true; Clicks = @('settle', 'watchonly', 'still 3', 'setconfig live watchclear', 'gone 5', 'wait 1')
       ExpectLog = '(?s)\] SHOWN \|.*CONFIG \| config.json changed - settings reloaded.*CLEARED \| you switched to this chat - 1 toast\(s\) removed' }
    # Phone pushes: only when you're away, after delaySeconds (1 s here, 3 s for "phoneslow").
    @{ Id = '26'; File = '08-stop.json'; Event = 'stop'; Config = 'phone';        Expect = 'SHOWN'; LockedAtStart = $true
       What = 'Claude finishes while the screen is locked -> one short phone push'
       Clicks = @('pushes 1 Claude_finished', 'pushlacks TokenVerifier') }
    @{ Id = '27'; File = '08-stop.json'; Event = 'stop'; Config = 'phone';        Expect = 'SHOWN'
       What = 'Claude finishes while you use the laptop -> no phone push'
       Clicks = @('nopush 4') }
    @{ Id = '28'; File = '08-stop.json'; Event = 'stop'; Config = 'phone';        Expect = 'SHOWN'
       What = 'no mouse/keyboard input for 400 s (walked away without locking) -> phone push'
       Clicks = @('idle 400', 'pushes 1') }
    @{ Id = '29'; File = '08-stop.json'; Event = 'stop'; Config = 'phone';        Expect = 'SHOWN'; LockedAtStart = $true
       What = 'Remote Control is on for that chat -> no phone push (the Claude app has it)'
       Clicks = @('rcsession test-session-b on', 'nopush 4'); ExpectLog = 'PHONE \| skipped - Remote Control is on' }
    @{ Id = '29b'; File = '08-stop.json'; Event = 'stop'; Config = 'phonerc';     Expect = 'SHOWN'; LockedAtStart = $true
       What = 'Remote Control is on, skipWhenRemoteControl turned off -> phone push anyway'
       Clicks = @('rcsession test-session-b on', 'pushes 1') }
    @{ Id = '30'; File = '08-stop.json'; Event = 'stop'; Config = 'phone';        Expect = 'SHOWN'; LockedAtStart = $true
       What = 'Remote Control file left by a Claude that has exited -> ignored, phone push'
       Clicks = @('rcsession test-session-b stale', 'pushes 1') }
    @{ Id = '31'; File = '08-stop.json'; Event = 'stop'; Config = 'phone';        Expect = 'SHOWN'; LockedAtStart = $true
       What = 'two chats need you while locked -> two separate pushes, one per chat'
       Clicks = @('hook 05-permission-prompt.json notification', 'pushes 2 my-api', 'pushhas Refactor_auth') }
    @{ Id = '32'; File = '08-stop.json'; Event = 'stop'; Config = 'phoneslow';    Expect = 'SHOWN'; LockedAtStart = $true
       What = 'you reply in that chat within delaySeconds -> no phone push'
       Clicks = @('queued', 'hook 09-prompt-submit.json prompt', 'nopush 5') }
    @{ Id = '33'; File = '08-stop.json'; Event = 'stop'; Config = 'phoneslow';    Expect = 'SHOWN'; LockedAtStart = $true
       What = 'you unlock within delaySeconds, lock again later -> no phone push (you came back)'
       Clicks = @('queued', 'wait 1', 'unlockonly', 'wait 4', 'lockonly', 'nopush 4'); ExpectLog = 'PHONE \| dropped - you came back' }
    @{ Id = '34'; File = '08-stop.json'; Event = 'stop'; Config = 'phonedetails'; Expect = 'SHOWN'; LockedAtStart = $true
       What = 'includeDetails (own server) -> the push has the start of the reply'
       Clicks = @('pushes 1 TokenVerifier') }
    @{ Id = '35'; File = '08-stop.json'; Event = 'stop'; Config = 'phoneslow';    Expect = 'SHOWN'; LockedAtStart = $true
       What = 'entry older than 60 min (laptop slept) -> dropped, no push'
       Clicks = @('agequeue 61', 'nopush 5'); ExpectLog = 'PHONE \| dropped - nobody away within 60 min' }
    @{ Id = '35b'; File = '08-stop.json'; Event = 'stop'; Config = 'phonewait';   Expect = 'SHOWN'; LockedAtStart = $true
       What = 'laptop sleeps with a push queued (clock jumps 10 min) -> dropped on wake, no push'
       Clicks = @('queued', 'watcherup', 'clockjump 600', 'nopush 5'); ExpectLog = 'PHONE \| dropped - laptop slept' }
    @{ Id = '36'; File = '08-stop.json'; Event = 'stop'; Config = 'phonedown';    Expect = 'SHOWN'; LockedAtStart = $true
       What = 'ntfy server unreachable -> one error, no hang, no retry'
       NoFakeNtfy = $true; Clicks = @('wait 6'); AllowError = 'ntfy failed'; ExpectLog = 'PHONE \| send failed \|' }
    @{ Id = '37'; File = '08-stop.json'; Event = 'stop'; Config = 'phoneslow';    Expect = 'SHOWN'
       What = 'toast dismissed at the laptop, then you walk away -> no phone push'
       Clicks = @('queued', 'dismiss', 'idle 400', 'nopush 6'); ExpectLog = 'PHONE \| dropped - handled at the laptop' }
    @{ Id = '38'; File = '08-stop.json'; Event = 'stop'; Config = 'phonelive';    Expect = 'SHOWN'; LockedAtStart = $true
       What = 'phone pushes turned off while one is queued -> not sent'
       Clicks = @('queued', 'setconfig phonelive phoneoff', 'nopush 6'); ExpectLog = 'PHONE \| dropped - phone notifications are off' }
    @{ Id = '39'; File = '08-stop.json'; Event = 'stop'; Config = 'phoneoverlay'; Expect = 'SHOWN'; LockedAtStart = $true
       What = 'config.local.json turns pushes on, the topic comes from config.json -> push (settings are merged)'
       Clicks = @('pushes 1 "topic":"test"') }
    @{ Id = '40'; File = '08-stop.json'; Event = 'stop'; Config = 'phonelocal';   Expect = 'SHOWN'; LockedAtStart = $true
       What = 'config.local.json appears while the watcher runs -> its settings apply without a restart'
       Clicks = @('queued', 'setconfig phonelocal.local phoneoff', 'nopush 6'); ExpectLog = 'PHONE \| dropped - phone notifications are off' }
    @{ Id = '41'; File = '08-stop.json'; Event = 'stop'; Config = 'phonebroken';  Expect = 'SHOWN'; LockedAtStart = $true
       What = 'broken config.local.json -> logged, config.json still applies'
       Clicks = @('pushes 1'); AllowError = 'phonebroken\.local\.json ignored'; ExpectError = $true }
)
if ($Only) { $cases = @($cases | Where-Object { $_.Id -like "$Only*" }) }

function Get-FileLength([string]$path) { if (Test-Path -LiteralPath $path) { (Get-Item -LiteralPath $path).Length } else { 0 } }
function Get-NewText([string]$path, [long]$from) {
    if (-not (Test-Path -LiteralPath $path)) { return '' }
    # Shared read: hooks and watchers may be writing to the log right now.
    $share  = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
    $stream = New-Object System.IO.FileStream($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
    try { $bytes = New-Object byte[] $stream.Length; $read = $stream.Read($bytes, 0, $bytes.Length); if ($read -lt $bytes.Length) { $bytes = $bytes[0..($read - 1)] } } finally { $stream.Dispose() }
    if ($bytes.Length -le $from) { return '' }
    return $utf8.GetString($bytes, [int]$from, [int]($bytes.Length - $from)).Trim()
}

function Start-Notify([string]$event, [byte[]]$stdin, [string]$configName, [string[]]$extraArgs) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $psExe
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$notify`" -Event $event " + ($extraArgs -join ' ')
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $utf8
    $psi.EnvironmentVariables['CLAUDE_TOAST_DEBUG'] = '1'
    $psi.EnvironmentVariables['CLAUDE_TOAST_CONFIG'] = (Join-Path $cfgDir "$configName.json")
    $psi.EnvironmentVariables['CLAUDE_TOAST_FAKE_LOCK'] = $fakeLock
    $psi.EnvironmentVariables['CLAUDE_TOAST_FAKE_WATCH'] = $fakeWatch
    $psi.EnvironmentVariables['CLAUDE_TOAST_FAKE_IDLE'] = $fakeIdle
    $psi.EnvironmentVariables['CLAUDE_TOAST_SESSIONS_DIR'] = $fakeSessions
    $psi.EnvironmentVariables['CLAUDE_TOAST_FAKE_CLOCK'] = $fakeClock
    if (-not $script:NoFakeNtfy) { $psi.EnvironmentVariables['CLAUDE_TOAST_FAKE_NTFY'] = $fakeNtfy }
    $proc = [System.Diagnostics.Process]::Start($psi)
    $proc.StandardInput.BaseStream.Write($stdin, 0, $stdin.Length)
    $proc.StandardInput.Close()
    [pscustomobject]@{ Proc = $proc; Out = $proc.StandardOutput.ReadToEndAsync(); Err = $proc.StandardError.ReadToEndAsync() }
}

# Click a toast button the way Windows does: open the claude-toast: link.
function Send-Click([string]$sessionId, [string]$spec) {
    $parts = $spec.Split(' ')
    $action = $parts[0]; $q = $parts[1]; $o = if ($parts.Count -gt 2) { $parts[2] } else { '' }
    $sessionFile = Join-Path $stateDir "$sessionId.session.json"
    $eventsDir   = Join-Path $stateDir "$sessionId.events"
    if ($action -eq 'settle') {
        # Wait until the chat's toast is up and the lock watcher runs (a fixed sleep fails on a busy PC).
        $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        $aumid = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
        $m = $null; $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while (-not @([Windows.UI.Notifications.ToastNotificationManager]::History.GetHistory($aumid) | Where-Object { $_.Group -eq "ct-$sessionId" }).Count) {
            if ($sw.Elapsed.TotalSeconds -gt 15) { throw 'toast never appeared' }
            Start-Sleep -Milliseconds 100
        }
        while (-not [System.Threading.Mutex]::TryOpenExisting('Local\claude-toast-lockwatch-test', [ref]$m)) {
            if ($sw.Elapsed.TotalSeconds -gt 20) { throw 'lock watcher never started' }
            Start-Sleep -Milliseconds 100
        }
        $m.Dispose(); Start-Sleep -Milliseconds 600          # one poll of the watcher (500 ms)
        return
    }
    if ($action -eq 'lockonly') { [System.IO.File]::WriteAllText($fakeLock, 'x'); return }
    if ($action -eq 'pushes') {
        # Exactly $q phone pushes (in $fakeNtfy), optionally matching a regex ("_" = space).
        $want = [int]$q
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while ($sw.Elapsed.TotalSeconds -lt 8 -and @(Get-PushLines).Count -lt $want) { Start-Sleep -Milliseconds 100 }
        Start-Sleep -Milliseconds 1000          # and no more after that
        $lines = @(Get-PushLines)
        if ($lines.Count -ne $want) { throw "expected $want phone push(es), got $($lines.Count)" }
        if ($o -and ($lines -join "`n") -notmatch $o.Replace('_', ' ')) { throw "phone push does not match '$($o.Replace('_', ' '))': $($lines -join ' / ')" }
        return
    }
    if ($action -eq 'nopush') {
        Start-Sleep -Milliseconds ([int]([double]$q * 1000))
        $lines = @(Get-PushLines)
        if ($lines.Count) { throw "expected no phone push, got: $($lines -join ' / ')" }
        return
    }
    if ($action -eq 'pushlacks') { if ((@(Get-PushLines) -join "`n") -match $q.Replace('_', ' ')) { throw "phone push should not contain '$q'" }; return }
    if ($action -eq 'pushhas')   { if ((@(Get-PushLines) -join "`n") -notmatch $q.Replace('_', ' ')) { throw "phone push should contain '$q'" }; return }
    if ($action -eq 'idle')      { [System.IO.File]::WriteAllText($fakeIdle, $q); return }
    if ($action -eq 'unlockonly') { Remove-Item -LiteralPath $fakeLock -Force -ErrorAction SilentlyContinue; return }
    if ($action -eq 'dismiss')   { Clear-TestToasts $sessionId; return }
    if ($action -eq 'hook') {
        # Another hook at the same time ("hook <payload> <event>"), e.g. a second chat.
        $text = [System.IO.File]::ReadAllText((Join-Path $testDir "payloads\$q"), $utf8)
        $other = Start-Notify $o ($utf8.GetBytes($text.Replace('__TEST_DIR__', $testDirForJson))) $case.Config
        if (-not $other.Proc.WaitForExit(15000)) { $other.Proc.Kill(); throw "hook $q did not exit" }
        $script:ExtraSessions += ($text | ConvertFrom-Json).session_id
        return
    }
    if ($action -eq 'watcherup') {
        # The phone watcher is running and has done at least one round.
        $m = $null
        for ($i = 0; $i -lt 100 -and -not [System.Threading.Mutex]::TryOpenExisting('Local\claude-toast-phonewatch-test', [ref]$m); $i++) { Start-Sleep -Milliseconds 100 }
        if (-not $m) { throw 'phone watcher never started' }
        $m.Dispose(); Start-Sleep -Milliseconds 1500
        return
    }
    if ($action -eq 'clockjump') { [System.IO.File]::WriteAllText($fakeClock, $q); return }
    if ($action -eq 'rcsession') {
        # Claude Code's status file for session $q: Remote Control on / off, or left by a Claude
        # that has exited (stale: same PID, other start time).
        $me = Get-Process -Id $PID
        $bridge = if ($o -eq 'off') { $null } else { 'session_test' }
        $start = if ($o -eq 'stale') { '1' } else { [string]$me.StartTime.ToFileTimeUtc() }
        $status = [ordered]@{ pid = $PID; sessionId = $q; procStart = $start; bridgeSessionId = $bridge }
        [System.IO.File]::WriteAllText((Join-Path $fakeSessions "$PID.json"), ($status | ConvertTo-Json -Compress), $utf8)
        return
    }
    if ($action -eq 'queued') {
        # Wait until the hook has shown its toast and queued the phone push.
        $glob = Join-Path $stateDir "phone\$sessionId.*.json"
        for ($i = 0; $i -lt 80 -and -not (Test-Path -Path $glob); $i++) { Start-Sleep -Milliseconds 100 }
        if (-not (Test-Path -Path $glob)) { throw 'no queued phone push' }
        return
    }
    if ($action -eq 'agequeue') {
        # The chat's queued phone push was made $q minutes ago (e.g. the laptop slept).
        $glob = Join-Path $stateDir "phone\$sessionId.*.json"
        for ($i = 0; $i -lt 50 -and -not (Test-Path -Path $glob); $i++) { Start-Sleep -Milliseconds 100 }
        $files = @(Get-ChildItem -Path $glob -ErrorAction SilentlyContinue)
        if (-not $files.Count) { throw 'no queued phone push' }
        foreach ($f in $files) {
            $entry = [System.IO.File]::ReadAllText($f.FullName, $utf8) | ConvertFrom-Json
            $entry.createdAt = [DateTime]::UtcNow.AddMinutes(-[double]$q).ToString('o')
            [System.IO.File]::WriteAllText($f.FullName, ($entry | ConvertTo-Json -Depth 5 -Compress), $utf8)
        }
        return
    }
    if ($action -eq 'wait') { Start-Sleep -Milliseconds ([int]([double]$q * 1000)); return }
    if ($action -eq 'watchonly') { [System.IO.File]::WriteAllText($fakeWatch, 'x'); return }      # you switch to the chat
    if ($action -eq 'setconfig') {
        # You edit config.json: "setconfig <config> <other>" gives <config> the settings of <other>.
        [System.IO.File]::WriteAllText((Join-Path $cfgDir "$q.json"), $configs[$o], $utf8)
        return
    }
    if ($action -eq 'still') {
        # The chat's toast must still be up after $q seconds.
        Start-Sleep -Milliseconds ([int]([double]$q * 1000))
        $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        $aumid = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
        if (-not @([Windows.UI.Notifications.ToastNotificationManager]::History.GetHistory($aumid) | Where-Object { $_.Group -eq "ct-$sessionId" }).Count) { throw "toast gone within $q s - it should have stayed" }
        return
    }
    if ($action -eq 'gone') {
        # The chat's toasts must leave the notification list (= the lock screen) within $q seconds.
        $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        $aumid = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while (@([Windows.UI.Notifications.ToastNotificationManager]::History.GetHistory($aumid) | Where-Object { $_.Group -eq "ct-$sessionId" }).Count) {
            if ($sw.Elapsed.TotalSeconds -gt [double]$q) { throw "toast still up after $q s" }
            Start-Sleep -Milliseconds 100
        }
        return
    }
    if ($action -like 'expires-*') {
        # The chat's toast in Windows' notification list: does it expire within / after $q seconds?
        $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        $aumid = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
        $toast = $null
        for ($i = 0; $i -lt 50 -and -not $toast; $i++) {
            $toast = @([Windows.UI.Notifications.ToastNotificationManager]::History.GetHistory($aumid) | Where-Object { $_.Group -eq "ct-$sessionId" }) | Select-Object -Last 1
            if (-not $toast) { Start-Sleep -Milliseconds 100 }
        }
        if (-not $toast) { throw 'no toast of this chat in the notification list' }
        $left = if ($toast.ExpirationTime) { ([DateTimeOffset]$toast.ExpirationTime - [DateTimeOffset]::Now).TotalSeconds } else { [double]::MaxValue }
        if ($action -eq 'expires-within' -and $left -gt [double]$q) { throw ('toast shown while locked expires in {0:N0} s, expected <= {1} s' -f $left, $q) }
        if ($action -eq 'expires-after'  -and $left -lt [double]$q) { throw ('toast shown after unlock expires in {0:N0} s, expected >= {1} s' -f $left, $q) }
        return
    }
    if ($action -eq 'awayunlock') {
        # The hook gave up while "locked": it must have ended (Claude Code waits for its output to
        # close) and left the prompt to the hidden unlock watcher.
        $awayGlob = Join-Path $stateDir "$sessionId.away*.json"
        for ($i = 0; $i -lt 50 -and -not (Test-Path -Path $awayGlob); $i++) { Start-Sleep -Milliseconds 100 }
        if (-not (Test-Path -Path $awayGlob)) { throw 'no hand-over to the unlock watcher (no away*.json)' }
        if (-not $script:CurrentRun.Out.Wait(5000)) { throw 'hook output still open after giving up - Claude Code would keep waiting' }
        Start-Sleep -Milliseconds 1500          # let the hidden watcher start up
        $action = 'unlock'
    }
    for ($i = 0; $action -ne 'unlock' -and $i -lt 60 -and -not (Test-Path -LiteralPath $sessionFile); $i++) { Start-Sleep -Milliseconds 100 }
    if ($action -ne 'unlock' -and -not (Test-Path -LiteralPath $sessionFile)) { throw "hook never started waiting (no $sessionFile)" }
    switch ($action) {
        'lock'   { [System.IO.File]::WriteAllText($fakeLock, 'x'); Start-Sleep -Milliseconds 2500; return }
        'unlock' {
            # Measure how fast the toast comes back after unlocking.
            $logFrom = Get-FileLength $activity
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            Remove-Item $fakeLock -Force
            while ($sw.ElapsedMilliseconds -lt 5000 -and (Get-NewText $activity $logFrom) -notmatch 'RESHOWN') { Start-Sleep -Milliseconds 25 }
            $script:ReshowMs = $sw.ElapsedMilliseconds
            # ...and for the toast itself to be logged (the unlock watcher runs on its own).
            while ($sw.ElapsedMilliseconds -lt 8000 -and (Get-NewText $activity $logFrom) -notmatch '(?s)RESHOWN.*\] SHOWN') { Start-Sleep -Milliseconds 25 }
            return
        }
        'watch'  { [System.IO.File]::WriteAllText($fakeWatch, 'x'); Start-Sleep -Milliseconds 2500; return }
    }
    $token = ([System.IO.File]::ReadAllText($sessionFile, $utf8) | ConvertFrom-Json).token
    if ($action -eq 'forged') { $action = 'pick'; $token = [guid]::NewGuid().ToString('N') }
    $uri = "claude-toast:$action`?s=$sessionId&t=$token&q=$q"
    if ($o) { $uri += "&o=$o" }
    Start-Sleep -Milliseconds 700          # let the toast appear so you can see it being "clicked"
    Start-Process $uri
    # Wait for answer.ps1 to drop the click and for the hook to consume it.
    $deadline = (Get-Date).AddSeconds(8)
    do {
        Start-Sleep -Milliseconds 150
        $pending = @(Get-ChildItem -LiteralPath $eventsDir -Filter '*.evt' -ErrorAction SilentlyContinue).Count
    } while ($pending -gt 0 -and (Get-Date) -lt $deadline)
}

function Get-PushLines {
    if (-not (Test-Path -LiteralPath $fakeNtfy)) { return @() }
    return @([System.IO.File]::ReadAllLines($fakeNtfy, $utf8) | Where-Object { $_ })
}

function Clear-TestToasts([string]$sessionId) {
    try {
        $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        [Windows.UI.Notifications.ToastNotificationManager]::History.RemoveGroup("ct-$sessionId", '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe')
    } catch { }
}

$testDirForJson = $testDir -replace '\\', '/'
$failures = 0
Write-Host "claude-toast test run: $($cases.Count) case(s)`n" -ForegroundColor Cyan

foreach ($case in $cases) {
    $text    = [System.IO.File]::ReadAllText((Join-Path $testDir "payloads\$($case.File)"), $utf8)
    $bytes   = $utf8.GetBytes($text.Replace('__TEST_DIR__', $testDirForJson))
    $session = ''
    try { $session = ($text | ConvertFrom-Json).session_id } catch { }

    $activityStart = Get-FileLength $activity
    $errorStart    = Get-FileLength $errorLog
    $script:ReshowMs = -1
    $script:NoFakeNtfy = [bool]$case.NoFakeNtfy
    $script:ExtraSessions = @()
    Remove-Item -LiteralPath $fakeNtfy, $fakeIdle, $fakeClock -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $fakeSessions) { Remove-Item -LiteralPath $fakeSessions -Recurse -Force }
    $null = New-Item -ItemType Directory -Path $fakeSessions -Force
    if ($case.Config -like 'phone*') {
        # Phone cases: drop queued test pushes, then let the previous phone watcher quit.
        Get-ChildItem -LiteralPath (Join-Path $stateDir 'phone') -Filter 'test-*' -ErrorAction SilentlyContinue | Remove-Item -Force
        $m = $null; $free = 0
        for ($i = 0; $i -lt 200 -and $free -lt 25; $i++) {
            if ([System.Threading.Mutex]::TryOpenExisting('Local\claude-toast-phonewatch-test', [ref]$m)) { $m.Dispose(); $free = 0 } else { $free++ }
            Start-Sleep -Milliseconds 100
        }
    }
    if ($case.FreshLockWatch) {
        # One lock watcher at a time: let the previous case's watcher (its own config) quit first.
        # One may still be starting up (a toast re-shown at the end of the last case), so wait
        # until there has been none for 2.5 s in a row.
        $m = $null; $free = 0
        for ($i = 0; $i -lt 200 -and $free -lt 25; $i++) {
            if ([System.Threading.Mutex]::TryOpenExisting('Local\claude-toast-lockwatch-test', [ref]$m)) { $m.Dispose(); $free = 0 } else { $free++ }
            Start-Sleep -Milliseconds 100
        }
    }
    if ($case.LockedAtStart) { [System.IO.File]::WriteAllText($fakeLock, 'x') }
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $run   = Start-Notify $case.Event $bytes $case.Config
    $script:CurrentRun = $run
    $clickError = $null
    try { foreach ($click in @($case.Clicks)) { if ($click) { Send-Click $session $click } } }
    catch { $clickError = $_.Exception.Message }
    if (-not $run.Proc.WaitForExit(60000)) { $run.Proc.Kill(); $clickError = 'notify.ps1 did not exit within 60 s' }
    $watch.Stop()
    $stdout = $run.Out.Result
    $did    = Get-NewText $activity $activityStart
    $errors = Get-NewText $errorLog $errorStart

    $problems = @()
    if ($clickError) { $problems += $clickError }
    if ($run.Proc.ExitCode -ne 0) { $problems += "exit code $($run.Proc.ExitCode)" }
    $isInteractive = $case.Expect -in @('ANSWERED', 'FALLBACK', 'ALLOW', 'DENY')
    if ($case.Expect -in @('ALLOW', 'DENY')) {
        try {
            $d = ($stdout | ConvertFrom-Json).hookSpecificOutput
            if ($d.hookEventName -ne 'PermissionRequest') { $problems += 'stdout is not a PermissionRequest decision' }
            if ($d.decision.behavior -ne $case.Expect.ToLower()) { $problems += "expected behavior '$($case.Expect.ToLower())', got '$($d.decision.behavior)'" }
        } catch { $problems += "stdout is not the expected JSON: '$stdout'" }
    } elseif ($case.Expect -eq 'NOOP') {
        if ($stdout) { $problems += "expected no stdout, got: $stdout" }
        if ($did -cmatch '\] (SHOWN|RESULT) \|') { $problems += 'expected no toast' }
        if ($watch.ElapsedMilliseconds -gt 5000) { $problems += "slow: $($watch.ElapsedMilliseconds) ms" }
    } elseif ($case.Expect -eq 'CLEARED') {
        if ($stdout) { $problems += "expected no stdout, got: $stdout" }
        if ($did -notmatch 'CLEARED \| ([1-9]\d*) toast') { $problems += 'expected at least one toast to be cleared' }
        $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        $aumid = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
        $left = @([Windows.UI.Notifications.ToastNotificationManager]::History.GetHistory($aumid) | Where-Object { $_.Group -eq "ct-$session" }).Count
        if ($left) { $problems += "$left toast(s) of the chat still on screen" }
    } elseif ($isInteractive) {
        if ($case.Expect -eq 'ANSWERED') {
            try {
                $out = $stdout | ConvertFrom-Json
                $h = $out.hookSpecificOutput
                if ($h.hookEventName -ne 'PreToolUse' -or $h.permissionDecision -ne 'allow') { $problems += 'stdout is not a PreToolUse allow decision' }
                if (-not $h.updatedInput.questions) { $problems += 'updatedInput lost the original questions' }
                foreach ($key in $case.Answers.Keys) {
                    $got = $h.updatedInput.answers.$key
                    if ($got -ne $case.Answers[$key]) { $problems += "answer for '$key': expected '$($case.Answers[$key])', got '$got'" }
                }
            } catch { $problems += "stdout is not the expected JSON: '$stdout'" }
        } elseif ($stdout) { $problems += "expected no stdout (fall back to terminal), got: $stdout" }
        if ($case.Expect -eq 'FALLBACK' -and $did -notmatch 'RESULT \| (terminal|timeout|locked)') { $problems += 'no terminal/timeout result logged' }
    } else {
        $outcome = if ($did -cmatch '\] SHOWN \|') { 'SHOWN' } elseif ($did -cmatch '\] SKIPPED \|') { 'SKIPPED' } elseif ($errors) { 'ERROR' } else { 'NOTHING' }
        if ($stdout) { $problems += "wrote to stdout: $($stdout.Trim())" }
        # Cases with clicks spend time in the clicks themselves (e.g. waiting to unlock).
        if (-not $case.Clicks -and $watch.ElapsedMilliseconds -gt 5000) { $problems += "slow: $($watch.ElapsedMilliseconds) ms" }
        if ($outcome -ne $case.Expect) { $problems += "expected $($case.Expect), got $outcome" }
    }
    if ($case.ExpectError -and $errors -notmatch $case.AllowError) { $problems += "expected '$($case.AllowError)' in error.log" }
    if ($case.AllowError) { $errors = (@($errors -split "`r?`n") | Where-Object { $_ -and $_ -notmatch $case.AllowError }) -join "`n" }
    if ($case.Expect -ne 'ERROR' -and $errors) { $problems += "error.log: $errors" }
    if ($case.ExpectLog -and $did -notmatch $case.ExpectLog) { $problems += "expected a $($case.ExpectLog) entry in the activity log" }
    if ($case.MaxReshowMs) {
        if ($script:ReshowMs -lt 0 -or $script:ReshowMs -gt $case.MaxReshowMs) { $problems += "toast came back $($script:ReshowMs) ms after unlocking (limit $($case.MaxReshowMs) ms)" }
    }
    Remove-Item $fakeLock, $fakeWatch -Force -ErrorAction SilentlyContinue

    $color = if ($problems.Count) { 'Red' } else { 'Green' }
    $mark  = if ($problems.Count) { 'FAIL' } else { 'ok  ' }
    Write-Host ('[{0}] {1} {2}  ({3} ms, exit {4})' -f $mark, $case.Id, $case.File, $watch.ElapsedMilliseconds, $run.Proc.ExitCode) -ForegroundColor $color
    Write-Host ('       {0}' -f $case.What)
    if ($case.MaxReshowMs -and $script:ReshowMs -ge 0) { Write-Host "       re-pop after unlock: $($script:ReshowMs) ms" }
    foreach ($line in ($did -split "`r?`n")) {
        if ($line -match '\] (SHOWN|SKIPPED|RESULT|CLICK|STALE|TERMINAL|CLEARED|RESHOWN|MOVED|AWAY|LOCKSCREEN|CONFIG) \| (.*)$') {
            $kind = $Matches[1]; $rest = $Matches[2]
            if ($kind -eq 'SHOWN') {
                $f = $rest -split ' \| '
                if ($isInteractive) { Write-Host "       toast: $($f[1])  [$(($f[4] -replace '^buttons: '))]"; continue }
                Write-Host  "       title: $($f[0])"
                Write-Host  "       text:  $($f[1])"
                if ($f[2]) { foreach ($block in ($f[2] -split ' ~~ ')) { foreach ($l in ($block -split ' ~ ')) { Write-Host "              $l" } } }
                if ($f[3]) { Write-Host "       small: $($f[3])" }
                if ($f[4]) { Write-Host "       $($f[4])" }
            } else { Write-Host ('       {0}: {1}' -f $kind.ToLower(), $rest) }
        }
    }
    if ($case.Expect -eq 'ANSWERED' -and $stdout -and -not $problems.Count) { Write-Host "       -> Claude Code receives: $(($stdout | ConvertFrom-Json).hookSpecificOutput.updatedInput.answers | ConvertTo-Json -Compress)" }
    if ($case.Expect -in @('ALLOW', 'DENY') -and $stdout -and -not $problems.Count) { Write-Host "       -> Claude Code receives: $stdout" }
    if ($case.Expect -eq 'ERROR' -and $errors) { Write-Host "       logged: $(($errors -split "`r?`n")[-1])" }
    foreach ($p in $problems) { Write-Host "       !! $p" -ForegroundColor Red }
    if ($problems.Count) { $failures++ }
    Write-Host ''
    if ($DelaySeconds -gt 0) { Start-Sleep -Milliseconds ([int]($DelaySeconds * 1000)) }
    # Toasts stay until clicked; clear this case's so the next one can pop up (13's are left for 14 to clear).
    if ($session -and $case.Id -ne '13') { Clear-TestToasts $session }
    foreach ($s in @($script:ExtraSessions)) { Clear-TestToasts $s }
    Remove-Item -LiteralPath $fakeIdle -Force -ErrorAction SilentlyContinue
}

# Test push (phone-setup.ps1 sends it): one push right away, no rules.
if (-not $Only -or 'phonetest' -like "$Only*") {
    $script:NoFakeNtfy = $false
    Remove-Item -LiteralPath $fakeNtfy -Force -ErrorAction SilentlyContinue
    $errorStart = Get-FileLength $errorLog
    $run = Start-Notify 'phonetest' ([byte[]]@()) 'phone'
    $null = $run.Proc.WaitForExit(15000)
    $lines = @(Get-PushLines)
    $errors = Get-NewText $errorLog $errorStart
    $problems = @()
    if ($lines.Count -ne 1) { $problems += "expected 1 phone push, got $($lines.Count)" }
    elseif ($lines[0] -notmatch '"title":"claude-toast"') { $problems += "unexpected push: $($lines[0])" }
    if ($errors) { $problems += "error.log: $errors" }
    $mark = if ($problems.Count) { 'FAIL' } else { 'ok  ' }
    Write-Host ('[{0}] phonetest  test push from phone-setup' -f $mark) -ForegroundColor $(if ($problems.Count) { 'Red' } else { 'Green' })
    foreach ($p in $problems) { Write-Host "       !! $p" -ForegroundColor Red }
    if ($problems.Count) { $failures++ }
    Write-Host ''
}

# Leave no test toasts behind: an unlock watcher may show one again after its case was cleaned up.
for ($i = 0; $i -lt 40; $i++) {
    if (-not @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match '-Event unlock -Session test-' }).Count) { break }
    Start-Sleep -Milliseconds 250
}
try {
    $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
    $aumid = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
    $history = [Windows.UI.Notifications.ToastNotificationManager]::History
    foreach ($group in @($history.GetHistory($aumid) | Where-Object { $_.Group -like 'ct-test-*' } | ForEach-Object { $_.Group } | Select-Object -Unique)) { $history.RemoveGroup($group, $aumid) }
} catch { }

# Remove de-dup markers written by the fake test sessions.
Get-ChildItem -LiteralPath $stateDir -Filter 'test-*' -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force

if ($failures) { Write-Host "$failures case(s) failed." -ForegroundColor Red; exit 1 }
Write-Host 'All cases passed. If you saw no toasts, check Focus Assist / Do Not Disturb (see README).' -ForegroundColor Green
