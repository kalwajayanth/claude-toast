<#
.SYNOPSIS
  Checks phone-setup.ps1: it writes the ntfy settings into config.json (keeping everything else)
  and sends a test push. Works in a temp data folder; your real config.json is not touched, and
  no push leaves the machine (CLAUDE_TOAST_FAKE_NTFY).

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\test\test-phone-setup.ps1
#>
$ErrorActionPreference = 'Stop'
$root    = Split-Path -Parent $PSScriptRoot
$setup   = Join-Path $root 'phone-setup.ps1'
$psExe   = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$utf8    = New-Object System.Text.UTF8Encoding($false)
$work    = Join-Path $env:TEMP 'claude-toast-phone-setup-test'
$dataDir = Join-Path $work 'data'
$fakeNtfy = Join-Path $work 'fake-ntfy.jsonl'
$shippedText = [System.IO.File]::ReadAllText((Join-Path $root 'config.json'), $utf8)
$shipped = $shippedText | ConvertFrom-Json
$failures = 0

function Reset-Work {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    $null = New-Item -ItemType Directory -Path $dataDir -Force
}
function Invoke-Setup([string]$arguments) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $psExe
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$setup`" -DataDir `"$dataDir`" $arguments"
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.EnvironmentVariables['CLAUDE_TOAST_FAKE_NTFY'] = $fakeNtfy
    $proc = [System.Diagnostics.Process]::Start($psi)
    $out = $proc.StandardOutput.ReadToEndAsync(); $err = $proc.StandardError.ReadToEndAsync()
    if (-not $proc.WaitForExit(30000)) { $proc.Kill(); throw 'phone-setup.ps1 did not exit within 30 s' }
    [pscustomobject]@{ Exit = $proc.ExitCode; Out = $out.Result; Err = $err.Result }
}
# By hand (no -DataDir): claude-toast in its own folder, like a git clone.
$clone = Join-Path $work 'clone'
function Invoke-CloneSetup([string]$arguments) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $psExe
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $clone 'phone-setup.ps1')`" $arguments"
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.EnvironmentVariables['CLAUDE_TOAST_FAKE_NTFY'] = $fakeNtfy
    $proc = [System.Diagnostics.Process]::Start($psi)
    $out = $proc.StandardOutput.ReadToEndAsync(); $err = $proc.StandardError.ReadToEndAsync()
    if (-not $proc.WaitForExit(30000)) { $proc.Kill(); throw 'phone-setup.ps1 did not exit within 30 s' }
    [pscustomobject]@{ Exit = $proc.ExitCode; Out = $out.Result; Err = $err.Result }
}
function Get-Config { return ([System.IO.File]::ReadAllText((Join-Path $dataDir 'config.json'), $utf8) | ConvertFrom-Json) }
function Write-Result([string]$id, [string]$what, [string[]]$problems) {
    $mark = if ($problems.Count) { 'FAIL' } else { 'ok  ' }
    Write-Host ('[{0}] {1} {2}' -f $mark, $id, $what) -ForegroundColor $(if ($problems.Count) { 'Red' } else { 'Green' })
    foreach ($p in $problems) { Write-Host "       !! $p" -ForegroundColor Red }
    if ($problems.Count) { $script:failures++ }
}

Write-Host "claude-toast phone-setup tests`n" -ForegroundColor Cyan

# S1: fresh data folder -> shipped config copied, ntfy on, random topic, short pushes.
Reset-Work
$problems = @()
try {
    $r = Invoke-Setup '-NoTestPush'
    if ($r.Exit -ne 0) { $problems += "exit $($r.Exit): $($r.Err)" }
    $c = Get-Config
    if ($c.ntfy.enabled -ne $true) { $problems += 'ntfy.enabled is not true' }
    if ($c.ntfy.topic -notmatch '^claude-toast-[a-z0-9]{20}$') { $problems += "topic '$($c.ntfy.topic)' is not claude-toast-<20 random>" }
    if ($c.ntfy.server -ne 'https://ntfy.sh') { $problems += "server '$($c.ntfy.server)'" }
    if ($c.ntfy.includeDetails -ne $false) { $problems += 'includeDetails should be false for ntfy.sh' }
    if ($c.sounds.question -ne $shipped.sounds.question) { $problems += 'other settings (sounds) were not kept' }
    if ($r.Out -notmatch [regex]::Escape($c.ntfy.topic)) { $problems += 'output does not show the topic' }
} catch { $problems += $_.Exception.Message }
Write-Result 'S1' 'fresh setup: ntfy on, random topic, details off, other settings kept' $problems
$topic = try { (Get-Config).ntfy.topic } catch { '' }

# S2: run again -> same topic (your phone stays subscribed).
$problems = @()
try {
    $null = Invoke-Setup '-NoTestPush'
    if ((Get-Config).ntfy.topic -ne $topic) { $problems += 'topic changed on the second run' }
} catch { $problems += $_.Exception.Message }
Write-Result 'S2' 'second run keeps the topic' $problems

# S3: own server -> server and token set, full text on.
Reset-Work
$problems = @()
try {
    $r = Invoke-Setup '-Server https://ntfy.example.ts.net -Token tk_test -NoTestPush'
    $c = Get-Config
    if ($c.ntfy.server -ne 'https://ntfy.example.ts.net') { $problems += "server '$($c.ntfy.server)'" }
    if ($c.ntfy.token -ne 'tk_test') { $problems += 'token not set' }
    if ($c.ntfy.includeDetails -ne $true) { $problems += 'includeDetails should be true for an own server' }
} catch { $problems += $_.Exception.Message }
Write-Result 'S3' 'own server: server + token set, includeDetails on' $problems

# S4: includeDetails already chosen -> kept, even with an own server.
$problems = @()
try {
    $c = Get-Config
    $c.ntfy.includeDetails = $false
    [System.IO.File]::WriteAllText((Join-Path $dataDir 'config.json'), ($c | ConvertTo-Json -Depth 10), $utf8)
    $null = Invoke-Setup '-Server https://ntfy.example.ts.net -NoTestPush'
    if ((Get-Config).ntfy.includeDetails -ne $false) { $problems += 'includeDetails you set was overwritten' }
} catch { $problems += $_.Exception.Message }
Write-Result 'S4' 'includeDetails you chose is kept' $problems

# S5: test push -> exactly one push, reported as sent.
Reset-Work
$problems = @()
try {
    $r = Invoke-Setup ''
    $lines = @(if (Test-Path -LiteralPath $fakeNtfy) { [System.IO.File]::ReadAllLines($fakeNtfy, $utf8) | Where-Object { $_ } })
    if ($lines.Count -ne 1) { $problems += "expected 1 test push, got $($lines.Count)" }
    elseif ($lines[0] -notmatch '"title":"claude-toast"') { $problems += "unexpected push: $($lines[0])" }
    if ($r.Out -notmatch 'Test push sent') { $problems += "output does not say the test push was sent: $($r.Out)" }
} catch { $problems += $_.Exception.Message }
Write-Result 'S5' 'test push sent and reported' $problems

# S6: own server set up, then run again without arguments -> stays on your server, token kept.
Reset-Work
$problems = @()
try {
    $null = Invoke-Setup '-Server https://ntfy.example.ts.net -Token tk_test -NoTestPush'
    $null = Invoke-Setup '-NoTestPush'
    $c = Get-Config
    if ($c.ntfy.server -ne 'https://ntfy.example.ts.net') { $problems += "server switched to '$($c.ntfy.server)' (your token would go there)" }
    if ($c.ntfy.token -ne 'tk_test') { $problems += 'token lost' }
} catch { $problems += $_.Exception.Message }
Write-Result 'S6' 'second run without -Server stays on your own server' $problems

# S7: switching from your own server to ntfy.sh -> token removed, full text off.
$problems = @()
try {
    $null = Invoke-Setup '-Server https://ntfy.sh -NoTestPush'
    $c = Get-Config
    if ($c.ntfy.token) { $problems += 'own-server token kept for ntfy.sh' }
    if ($c.ntfy.includeDetails -ne $false) { $problems += 'includeDetails still on for public ntfy.sh' }
} catch { $problems += $_.Exception.Message }
Write-Result 'S7' 'switch to ntfy.sh drops the token and full text' $problems

# S8: installed by hand -> settings go to config.local.json, the shipped config.json stays as it
#     is (git tracks it), and the push uses the topic from config.local.json.
Reset-Work
$problems = @()
$localPath = Join-Path $clone 'config.local.json'
try {
    $null = New-Item -ItemType Directory -Path $clone -Force
    foreach ($f in 'phone-setup.ps1', 'notify.ps1', 'config.json') { Copy-Item -LiteralPath (Join-Path $root $f) -Destination $clone }
    [System.IO.File]::WriteAllText((Join-Path $clone 'config.json'), $shippedText, $utf8)
    Copy-Item -LiteralPath (Join-Path $root 'lib') -Destination $clone -Recurse
    $r = Invoke-CloneSetup ''
    if ($r.Exit -ne 0) { $problems += "exit $($r.Exit): $($r.Out) $($r.Err)" }
    if ([System.IO.File]::ReadAllText((Join-Path $clone 'config.json'), $utf8) -cne $shippedText) { $problems += 'config.json was changed (git tracks it)' }
    $local = [System.IO.File]::ReadAllText($localPath, $utf8) | ConvertFrom-Json
    if ((@($local.PSObject.Properties.Name) -join ',') -ne 'ntfy') { $problems += "config.local.json should only hold ntfy, has: $($local.PSObject.Properties.Name -join ', ')" }
    if ($local.ntfy.topic -notmatch '^claude-toast-[a-z0-9]{20}$') { $problems += "topic '$($local.ntfy.topic)'" }
    $lines = @(if (Test-Path -LiteralPath $fakeNtfy) { [System.IO.File]::ReadAllLines($fakeNtfy, $utf8) | Where-Object { $_ } })
    if ($lines.Count -ne 1) { $problems += "expected 1 test push, got $($lines.Count)" }
    elseif (($lines[0] | ConvertFrom-Json).topic -ne $local.ntfy.topic) { $problems += 'the test push used another topic' }
} catch { $problems += $_.Exception.Message }
Write-Result 'S8' 'by hand: settings in config.local.json, config.json untouched' $problems

# S9: again, with another setting of yours in config.local.json -> both are kept.
$problems = @()
try {
    $local = [System.IO.File]::ReadAllText($localPath, $utf8) | ConvertFrom-Json
    $before = $local.ntfy.topic
    $local | Add-Member -NotePropertyName 'lockScreenSeconds' -NotePropertyValue 7
    [System.IO.File]::WriteAllText($localPath, ($local | ConvertTo-Json -Depth 10), $utf8)
    $null = Invoke-CloneSetup '-NoTestPush'
    $local = [System.IO.File]::ReadAllText($localPath, $utf8) | ConvertFrom-Json
    if ($local.ntfy.topic -ne $before) { $problems += 'topic changed' }
    if ($local.lockScreenSeconds -ne 7) { $problems += 'your other setting was lost' }
} catch { $problems += $_.Exception.Message }
Write-Result 'S9' 'by hand, second run: topic and your other settings kept' $problems

# S10: broken config.local.json -> setup stops and leaves the file alone.
$problems = @()
try {
    [System.IO.File]::WriteAllText($localPath, '{ "ntfy": ', $utf8)
    $r = Invoke-CloneSetup '-NoTestPush'
    if ($r.Exit -eq 0) { $problems += 'exit 0 although config.local.json is broken' }
    if ([System.IO.File]::ReadAllText($localPath, $utf8) -cne '{ "ntfy": ') { $problems += 'the broken file was overwritten' }
} catch { $problems += $_.Exception.Message }
Write-Result 'S10' 'by hand, broken config.local.json: setup stops, file left alone' $problems

Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ''
if ($failures) { Write-Host "$failures case(s) failed." -ForegroundColor Red; exit 1 }
Write-Host 'All phone-setup cases passed.' -ForegroundColor Green
