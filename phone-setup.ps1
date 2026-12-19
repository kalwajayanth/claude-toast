<#
.SYNOPSIS
  Turns on claude-toast's phone notifications (ntfy) and sends a test push.

.DESCRIPTION
  Writes the ntfy settings and keeps every other setting. Installed by hand they go to
  config.local.json (your own settings, never in git), as a plugin to the config.json in its
  data folder:
    * ntfy.sh (default): a new random topic. Topics on ntfy.sh are public, so the name is the
      only secret, and pushes carry short text only (includeDetails false).
    * Your own ntfy server (-Server, e.g. on a homelab over Tailscale): with -Token for its
      access token; pushes carry the full text (includeDetails true).
  Running it again keeps the topic, so your phone stays subscribed. Pushes are only sent while
  you are away from the laptop; see README, "Phone notifications".

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\phone-setup.ps1
  powershell -NoProfile -ExecutionPolicy Bypass -File .\phone-setup.ps1 -Server https://ntfy.my-homelab.ts.net -Token tk_xxx
#>
param(
    [string]$DataDir,                       # plugin: its data folder; by hand: empty = this folder
    [string]$Server,                        # default: the server you set up before, else ntfy.sh
    [string]$Token,
    [string]$Topic,
    [switch]$NoTestPush
)

$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$dir  = if ($DataDir) { $DataDir.TrimEnd('\', '/') } else { $PSScriptRoot }
$path = Join-Path $dir 'config.json'
. (Join-Path $PSScriptRoot 'lib\config.ps1')

# Plugin: your copy of config.json; the first time, the defaults shipped with claude-toast.
if (-not (Test-Path -LiteralPath $path)) {
    $null = New-Item -ItemType Directory -Path $dir -Force
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'config.json') -Destination $path
}
# What applies now. A broken file stops here, before anything is written.
$current = (Read-MergedConfig $path).ntfy
# Where to write: by hand, git tracks config.json, so your own settings go to config.local.json.
$localPath = Get-LocalConfigPath $path
if (-not $DataDir -or (Test-Path -LiteralPath $localPath)) { $path = $localPath }
$config = Read-ConfigFile $path
if ($null -eq $config) { $config = [pscustomobject]@{} }

function Set-Setting($object, [string]$name, $value) {
    if ($object.PSObject.Properties[$name]) { $object.$name = $value }
    else { $object | Add-Member -NotePropertyName $name -NotePropertyValue $value }
}

if (-not $config.PSObject.Properties['ntfy'] -or $null -eq $config.ntfy) { Set-Setting $config 'ntfy' ([pscustomobject]@{}) }
$ntfy = $config.ntfy
$oldServer = ([string]$current.server).TrimEnd('/')
if (-not $Server) { $Server = if ($oldServer) { $oldServer } else { 'https://ntfy.sh' } }
$Server = $Server.TrimEnd('/')
$serverChanged = $oldServer -and $oldServer -ne $Server
if (-not $Topic) { $Topic = [string]$current.topic }
if (-not $Topic) {
    # Hard to guess: on ntfy.sh anyone who knows the topic can read it.
    $chars = 'abcdefghijklmnopqrstuvwxyz0123456789'
    $bytes = New-Object byte[] 20
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $Topic = 'claude-toast-' + (-join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] }))
}
$ownServer = $Server -ne 'https://ntfy.sh'
Set-Setting $ntfy 'enabled' $true
Set-Setting $ntfy 'server' $Server
Set-Setting $ntfy 'topic' $Topic
if ($Token) { Set-Setting $ntfy 'token' $Token }
elseif ($serverChanged) { Set-Setting $ntfy 'token' '' }          # never send one server's token to another
# Full text only on your own server: decided again whenever the server changes.
if ($serverChanged -or $null -eq $current.includeDetails) { Set-Setting $ntfy 'includeDetails' $ownServer }
[System.IO.File]::WriteAllText($path, ($config | ConvertTo-Json -Depth 10), $utf8)

Write-Output "Phone notifications are on ($path)."
Write-Output ''
Write-Output "  Server: $Server"
Write-Output "  Topic:  $Topic"
Write-Output ''
Write-Output 'On your phone: install the ntfy app, tap +, and enter the topic above.'
if ($ownServer) {
    Write-Output "Tick 'Use another server' and enter $Server (your phone must reach it, e.g. with Tailscale on)."
} else {
    Write-Output 'Topics on ntfy.sh are public: the topic name is the only secret, so pushes show short text only.'
}
Write-Output "In a browser: $Server/$Topic"
Write-Output ''
Write-Output 'You get a push only while you are away from the laptop (locked, or idle for 5 min),'
Write-Output 'and not for a chat that has Remote Control on.'

if ($NoTestPush) { return }
# The test push goes out the same way real ones do (notify.ps1); errors land in logs\error.log.
$errorLog = Join-Path $dir 'logs\error.log'
$before = if (Test-Path -LiteralPath $errorLog) { (Get-Item -LiteralPath $errorLog).Length } else { 0 }
$arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f (Join-Path $PSScriptRoot 'notify.ps1')), '-Event', 'phonetest')
if ($DataDir) { $arguments += @('-DataDir', ('"{0}"' -f $dir)) }
$proc = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') `
    -ArgumentList $arguments -WindowStyle Hidden -PassThru -Wait
$after = if (Test-Path -LiteralPath $errorLog) { (Get-Item -LiteralPath $errorLog).Length } else { 0 }
Write-Output ''
if ($after -gt $before) {
    $fs = [System.IO.File]::Open($errorLog, 'Open', 'Read', 'ReadWrite')
    try { $null = $fs.Seek($before, 'Begin'); $text = (New-Object System.IO.StreamReader($fs, $utf8)).ReadToEnd().Trim() } finally { $fs.Dispose() }
    Write-Output "Test push failed: $text"
    exit 1
}
Write-Output 'Test push sent - check your phone.'
