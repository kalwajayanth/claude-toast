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
