# claude-toast phone pushes via ntfy (https://ntfy.sh). Dot-sourced by notify.ps1, whose helpers
# (Get-ConfigValue, Write-ActivityLog, Limit-Text, Get-BlockText, ...) it uses.

# ------------------------------------------------------------------ sending

# One push. Tests set CLAUDE_TOAST_FAKE_NTFY: the push is appended to that file instead.
# Throws on failure (callers log it).
function Send-Ntfy([string]$title, [string]$message, [int]$priority, [string[]]$tags) {
    $topic = [string](Get-ConfigValue 'ntfy.topic' '')
    if (-not $topic) { throw 'ntfy.enabled is true but ntfy.topic is empty' }
    $server = ([string](Get-ConfigValue 'ntfy.server' 'https://ntfy.sh')).TrimEnd('/')
    $push = [ordered]@{ topic = $topic; title = $title; message = $message; priority = $priority; tags = @($tags) }
    $json = ConvertTo-Json $push -Compress
    if ($env:CLAUDE_TOAST_FAKE_NTFY) {
        [System.IO.File]::AppendAllText($env:CLAUDE_TOAST_FAKE_NTFY, $json + "`n", $script:Utf8)
        return
    }
    $headers = @{}
    $token = [string](Get-ConfigValue 'ntfy.token' '')
    if ($token) { $headers['Authorization'] = "Bearer $token" }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $null = Invoke-RestMethod -Uri $server -Method Post -Body $script:Utf8.GetBytes($json) -Headers $headers `
        -ContentType 'application/json; charset=utf-8' -TimeoutSec 3 -UseBasicParsing
}

# What the push says. Short by default (ntfy.sh is a public server); with $details (own server)
# also the toast's text.
function Get-PhoneText([string]$kind, [string]$body, $blocks, [string]$tool, [bool]$details) {
    $short = switch ($kind) {
        'question'   { 'Claude has a question' }
        'permission' { if ($tool) { "Claude needs your permission - $tool" } else { 'Claude needs your permission' } }
        default      { 'Claude finished' }
    }
    if (-not $details) { return $short }
    $text = @($short, $body, (Get-BlockText $blocks "`n" "`n`n")) | Where-Object { $_ }
    return (Limit-Text ($text -join "`n") 1000)
}

function Get-PhoneTags([string]$kind) {
    switch ($kind) {
        'question'   { return @('question') }
        'permission' { return @('lock') }
        default      { return @('white_check_mark') }
    }
}

# Claude is stuck waiting for you: higher priority than "Claude finished".
function Get-PhonePriority([string]$kind) { if ($kind -eq 'ready') { return 3 }; return 4 }

# phone-setup.ps1: one push right away, to check the phone gets it.
function Invoke-PhoneTest {
    Send-Ntfy 'claude-toast' 'Phone notifications are on.' 3 @('white_check_mark')
    Write-ActivityLog 'PHONE | test push sent'
}

# ------------------------------------------------------------------ queue
# A hook doesn't push by itself: it leaves state\phone\<session>.<slot>.json and starts the hidden
# phone watcher, which pushes once you are away and the entry is delaySeconds old. One file per
# chat and slot: "wait" (Claude is stuck: question, permission) and "ready" (Claude finished).
# Each chat gets its own push, like separate apps; nothing is combined.

function Get-PhoneDir { return (Join-Path $script:StateDir 'phone') }
function Get-PhoneQueuePath([string]$safeId, [string]$slot) { return (Join-Path (Get-PhoneDir) ('{0}.{1}.json' -f $safeId, $slot)) }

function Add-PhonePush($ctx, [string]$kind, [string]$body, $blocks, [string]$tool) {
    if ((Get-ConfigValue 'ntfy.enabled' $false) -ne $true) { return }
    $dir = Get-PhoneDir
    if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
    $slot = 'wait'
    if ($kind -eq 'ready') {
        $slot = 'ready'
        Remove-Item -LiteralPath (Get-PhoneQueuePath $ctx.SafeId 'wait') -Force -ErrorAction SilentlyContinue   # Claude got past it
    }
    $plain = foreach ($block in @($blocks)) {
        if ($null -ne $block) { [ordered]@{ Heading = [string]$block.Heading; Lines = @($block.Lines); Caption = [string]$block.Caption } }
    }
    Write-JsonFile (Get-PhoneQueuePath $ctx.SafeId $slot) ([ordered]@{
        sessionId = $ctx.SafeId; chatName = $ctx.ChatName; kind = $kind; body = $body; blocks = @($plain); tool = $tool
        createdAt = [DateTime]::UtcNow.ToString('o'); timedOut = $false
    })
    Write-ActivityLog ('PHONE | queued | {0} | {1}' -f $kind, $ctx.ChatName)
    try { Start-PhoneWatch } catch { Write-ErrorLog ('phone watcher failed: ' + (Format-ErrorRecord $_)) }
}

# The chat was handled at the laptop (you replied, answered, switched to it): nothing to push.
function Clear-PhonePush([string]$safeId) {
    foreach ($slot in 'wait', 'ready') { Remove-Item -LiteralPath (Get-PhoneQueuePath $safeId $slot) -Force -ErrorAction SilentlyContinue }
}

# A question/permission toast timed out: its toast is gone, but Claude still waits in the terminal.
function Set-PhonePushTimedOut([string]$safeId) {
    $path = Get-PhoneQueuePath $safeId 'wait'
    try {
        $entry = [System.IO.File]::ReadAllText($path, $script:Utf8) | ConvertFrom-Json
        $entry.timedOut = $true
        Write-JsonFile $path $entry
    } catch { }
}

# Every queued push, oldest first. Tests and real chats never mix.
function Get-PhoneEntries {
    $test = [bool]$env:CLAUDE_TOAST_FAKE_LOCK
    $entries = foreach ($file in @(Get-ChildItem -LiteralPath (Get-PhoneDir) -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        if ($file.Name.StartsWith('test-') -ne $test) { continue }
        $entry = $null
        try { $entry = [System.IO.File]::ReadAllText($file.FullName, $script:Utf8) | ConvertFrom-Json } catch { continue }   # being written
        $created = [DateTime]::MinValue
        try { $created = [DateTime]::Parse([string]$entry.createdAt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() } catch { }
        [pscustomobject]@{ Path = $file.FullName; Entry = $entry; Created = $created }
    }
    return @($entries | Sort-Object Created)
}

# ------------------------------------------------------------------ are you there?

# Seconds since your last mouse or keyboard input (tests: a file with the number).
function Get-IdleSeconds {
    if ($env:CLAUDE_TOAST_FAKE_IDLE) {
        try { return [double]([System.IO.File]::ReadAllText($env:CLAUDE_TOAST_FAKE_IDLE).Trim()) } catch { return 0 }
    }
    if (-not ('ClaudeToastIdle' -as [type])) {
        Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class ClaudeToastIdle {
    [StructLayout(LayoutKind.Sequential)] struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO info);
    public static double Seconds() {
        LASTINPUTINFO info = new LASTINPUTINFO(); info.cbSize = (uint)Marshal.SizeOf(info);
        if (!GetLastInputInfo(ref info)) return 0;
        return unchecked((uint)Environment.TickCount - info.dwTime) / 1000.0;
    }
}
'@
    }
    return [ClaudeToastIdle]::Seconds()
}

# Away = screen locked, or no input for idleSeconds (you walked off without locking).
function Test-UserAway {
    if (Test-ScreenLocked) { return $true }
    return ((Get-IdleSeconds) -ge [double](Get-ConfigValue 'ntfy.idleSeconds' 300))
}

# Handled at the laptop: none of the chat's toasts is left (you clicked or dismissed it), none
# waits for the unlock, and no hook waits for a click. A question/permission whose toast timed
# out is still open: Claude waits in the terminal.
function Test-PhoneEntryHandled($entry) {
    if ($entry.timedOut -eq $true) { return $false }
    $safeId = [string]$entry.sessionId
    $group = Get-SessionGroup $safeId
    if (@(Get-OurToasts | Where-Object { $_.Group -eq $group }).Count) { return $false }
    if (@(Get-ChildItem -LiteralPath $script:StateDir -Filter ($safeId + '.away*.json') -ErrorAction SilentlyContinue).Count) { return $false }
    if (Test-Path -LiteralPath (Join-Path $script:StateDir ($safeId + '.session.json'))) { return $false }
    return $true
}

# ------------------------------------------------------------------ Remote Control
# Claude Code keeps a status file per running session in ~\.claude\sessions\<pid>.json; while
# Remote Control is on, its bridgeSessionId is set (it clears when Remote Control disconnects).
# The file is Claude Code's own and undocumented: anything unexpected means 'unknown' = push.

function Get-ClaudeSessionsDir {
    if ($env:CLAUDE_TOAST_SESSIONS_DIR) { return $env:CLAUDE_TOAST_SESSIONS_DIR }    # tests
    $base = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }
    return (Join-Path $base 'sessions')
}

# 'on' | 'off' | 'unknown' for the chat with this (safe) session id.
function Get-RemoteControlState([string]$safeId) {
    try {
        foreach ($file in @(Get-ChildItem -LiteralPath (Get-ClaudeSessionsDir) -Filter '*.json' -File -ErrorAction Stop)) {
            $status = $null
            try { $status = [System.IO.File]::ReadAllText($file.FullName, $script:Utf8) | ConvertFrom-Json } catch { continue }
            if ((Get-SafeId ([string]$status.sessionId)) -ne $safeId) { continue }
            # Only a running Claude counts: same PID and the same start time (PIDs get reused).
            $proc = Get-Process -Id ([int]$status.pid) -ErrorAction SilentlyContinue
            if (-not $proc -or [string]$proc.StartTime.ToFileTimeUtc() -ne [string]$status.procStart) { continue }
            if ([string]$status.bridgeSessionId) { return 'on' }
            return 'off'
        }
    } catch { }
    return 'unknown'
}

# ------------------------------------------------------------------ the phone watcher

function Get-PhoneWatchMutexName {
    if ($env:CLAUDE_TOAST_FAKE_LOCK) { return 'Local\claude-toast-phonewatch-test' }   # tests: own watcher
    return 'Local\claude-toast-phonewatch'
}

# Always starts one: a watcher that is just quitting may already have looked at the queue.
# The new one waits for it, or quits if it keeps running (it then sees the new entry).
function Start-PhoneWatch {
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden',
                   '-File', ('"{0}"' -f (Join-Path $script:Root 'notify.ps1')), '-Event', 'phonewatch')
    if ($script:PluginMode) { $arguments += @('-DataDir', ('"{0}"' -f $script:DataDir)) }
    Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') `
        -ArgumentList $arguments -WindowStyle Hidden
}

function Send-PhonePush($entry) {
    $kind = [string]$entry.kind
    $chat = if ($entry.chatName) { [string]$entry.chatName } else { 'Claude Code' }
    $details = (Get-ConfigValue 'ntfy.includeDetails' $false) -eq $true
    try {
        Send-Ntfy $chat (Get-PhoneText $kind ([string]$entry.body) @($entry.blocks) ([string]$entry.tool) $details) (Get-PhonePriority $kind) (Get-PhoneTags $kind)
        Write-ActivityLog ('PHONE | sent | {0} | {1}' -f $kind, $chat)
    } catch {
        Write-ErrorLog ('ntfy failed: ' + (Format-ErrorRecord $_))
        Write-ActivityLog ('PHONE | send failed | {0}' -f $chat)
    }
}

function Invoke-PhoneWatch {
    $mutex = New-Object System.Threading.Mutex($false, (Get-PhoneWatchMutexName))
    $owned = $false
    try { $owned = $mutex.WaitOne(3000) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
    if (-not $owned) { $mutex.Dispose(); return }      # another watcher runs and sees the queue
    try {
        $until = [DateTime]::UtcNow.AddMinutes(61)
        while ([DateTime]::UtcNow -lt $until) {
            Update-Config
            $entries = @(Get-PhoneEntries)
            if (-not $entries.Count) { break }
            $now = [DateTime]::UtcNow
            $delay = [double](Get-ConfigValue 'ntfy.delaySeconds' 30)
            $away = $null                               # looked up once a round, only when needed
            foreach ($e in $entries) {
                $chat = [string]$e.Entry.chatName
                $age = ($now - $e.Created).TotalSeconds
                if ($age -ge 3600) {
                    Remove-Item -LiteralPath $e.Path -Force -ErrorAction SilentlyContinue
                    Write-ActivityLog "PHONE | dropped - nobody away within 60 min | $chat"; continue
                }
                if (Test-PhoneEntryHandled $e.Entry) {
                    Remove-Item -LiteralPath $e.Path -Force -ErrorAction SilentlyContinue
                    Write-ActivityLog "PHONE | dropped - handled at the laptop | $chat"; continue
                }
                if ($age -lt $delay) { continue }
                if ($null -eq $away) { $away = Test-UserAway }
                if (-not $away) { continue }
                Remove-Item -LiteralPath $e.Path -Force -ErrorAction SilentlyContinue
                # Remote Control on: that chat is in the Claude app on your phone already.
                if ((Get-ConfigValue 'ntfy.skipWhenRemoteControl' $true) -eq $true -and (Get-RemoteControlState ([string]$e.Entry.sessionId)) -eq 'on') {
                    Write-ActivityLog "PHONE | skipped - Remote Control is on | $chat"; continue
                }
                Send-PhonePush $e.Entry
            }
            Start-Sleep -Milliseconds 1000
        }
    } finally {
        try { $mutex.ReleaseMutex() } catch { }
        $mutex.Dispose()
    }
}
