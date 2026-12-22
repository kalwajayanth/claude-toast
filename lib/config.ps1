# claude-toast settings: config.json (the defaults; with a git clone, git tracks it) and, next to
# it, an optional config.local.json with your own settings (never in git). Yours are read on top:
# it only needs the settings that differ.

function Get-LocalConfigPath([string]$path) { return [System.IO.Path]::ChangeExtension($path, '.local.json') }

# One settings file, or $null if there is none. Throws if it isn't valid JSON.
function Read-ConfigFile([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        $raw = [System.IO.File]::ReadAllText($path, (New-Object System.Text.UTF8Encoding($false)))
        return (ConvertFrom-Json -InputObject $raw.TrimStart([char]0xFEFF))
    } catch { throw ('{0} ignored: {1}' -f (Split-Path -Leaf $path), $_.Exception.Message) }
}

# $over on top of $base, block by block ("interactive": { "enabled": false } keeps the other interactive settings).
function Merge-Config($base, $over) {
    if ($over -isnot [System.Management.Automation.PSCustomObject]) { return $base }
    if ($base -isnot [System.Management.Automation.PSCustomObject]) { return $over }
    foreach ($new in $over.PSObject.Properties) {
        $old = $base.PSObject.Properties[$new.Name]
        if (-not $old) { $base | Add-Member -NotePropertyName $new.Name -NotePropertyValue $new.Value }
        elseif ($new.Value -is [System.Management.Automation.PSCustomObject]) { $old.Value = Merge-Config $old.Value $new.Value }
        else { $old.Value = $new.Value }
    }
    return $base
}

# The settings that apply: config.json with config.local.json on top. Throws if either is broken.
function Read-MergedConfig([string]$path) {
    return (Merge-Config (Read-ConfigFile $path) (Read-ConfigFile (Get-LocalConfigPath $path)))
}
