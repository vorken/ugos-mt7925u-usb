# SPDX-License-Identifier: MIT
# Shared helpers: read nas-config.psd1 and run a shell script on the NAS over SSH with sudo.
# The script travels base64-encoded on the command line, so nothing is copied to the NAS beforehand.

function Get-NasConfig {
    param([Parameter(Mandatory)][string]$Dir)
    $file = Join-Path $Dir 'nas-config.psd1'
    if (-not (Test-Path $file)) {
        throw "Settings file missing: copy nas-config.example.psd1 to nas-config.psd1 and fill in the NAS address, user and work folder."
    }
    $cfg = Import-PowerShellDataFile $file
    foreach ($k in 'Nas', 'User', 'WorkDir') {
        if (-not $cfg[$k]) { throw "nas-config.psd1: '$k' is empty." }
    }
    if ($cfg.WorkDir -notmatch '^/volume\d+/[A-Za-z0-9._/-]+$') {
        throw "nas-config.psd1: WorkDir must be a folder on a data volume, e.g. /volume1/docker/kbuild (letters, digits, . _ - / only)."
    }
    if ($cfg.KeyPath) { $cfg.KeyPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($cfg.KeyPath) }
    $cfg
}

function Invoke-NasScript {
    param(
        [Parameter(Mandatory)][hashtable]$Config,
        [Parameter(Mandatory)][string]$Script,
        [Parameter(Mandatory)][string]$Tag
    )
    $body = ($Script -replace "`r", '').Replace('__WORK__', $Config.WorkDir)
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($body))
    $sshArgs = @('-t')
    if ($Config.KeyPath -and (Test-Path $Config.KeyPath)) { $sshArgs += @('-i', $Config.KeyPath) }
    $tmp = "/tmp/ugos-mt7925u-$Tag.sh"
    ssh @sshArgs "$($Config.User)@$($Config.Nas)" "echo $b64 | base64 -d > $tmp; sudo sh $tmp; rm -f $tmp"
}

function Get-GzB64 {
    param([Parameter(Mandatory)][string]$Path)
    $bytes = [Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw $Path) -replace "`r", ''))
    $ms = New-Object IO.MemoryStream
    $gz = New-Object IO.Compression.GZipStream($ms, [IO.Compression.CompressionMode]::Compress)
    $gz.Write($bytes, 0, $bytes.Length); $gz.Close()
    [Convert]::ToBase64String($ms.ToArray())
}
