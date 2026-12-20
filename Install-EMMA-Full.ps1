# EMMA full installation: installs every program file, verified against SHA256SUMS.txt.
param(
    [string]$Target = 'C:\EMMA\Dashboard-2.0',
    [switch]$Rollback
)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$pkg = Join-Path $here 'files'
$manifestPath = Join-Path $here 'SHA256SUMS.txt'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

function Bad($text) {
    Write-Host ''
    Write-Host ('  ' + $text) -ForegroundColor Red
    Write-Host ''
    exit 1
}

Write-Host ''
Write-Host 'EMMA full installation'
Write-Host '======================'
Write-Host ''

if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { Bad 'SHA256SUMS.txt is missing from this package.' }
if (-not (Test-Path -LiteralPath $pkg -PathType Container)) { Bad 'The "files" folder is missing from this package.' }

$entries = @()
foreach ($line in [IO.File]::ReadAllLines($manifestPath)) {
    if ($line -match '^\s*$') { continue }
    if ($line -cnotmatch '^([a-f0-9]{64})  ([A-Za-z0-9_.-]+)$') { Bad ('Package manifest line is malformed: ' + $line) }
    $entries += [pscustomobject]@{ Hash = $Matches[1]; Name = $Matches[2] }
}
if ($entries.Count -ne 28) { Bad ('Expected 28 files in the package, found ' + $entries.Count + '.') }

Write-Host 'Checking the package before changing anything:'
foreach ($e in $entries) {
    $src = Join-Path $pkg $e.Name
    if (-not (Test-Path -LiteralPath $src -PathType Leaf)) { Bad ('Missing packaged file: ' + $e.Name) }
    $got = (Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash.ToLower()
    if ($got -ne $e.Hash) { Bad ('Packaged file does not match its checksum: ' + $e.Name) }
    Write-Host ('  verified  ' + $e.Name)
}

$busy = @()
try {
    $busy = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction Stop |
        Where-Object { $_.CommandLine -like '*Dashboard.ps1*' -and $_.ProcessId -ne $PID })
} catch { $busy = @() }
if ($busy.Count -gt 0) { Bad 'EMMA looks like she is still running. Close her completely, then run this again.' }

if ($Rollback) {
    if (-not (Test-Path -LiteralPath $Target -PathType Container)) { Bad ('Nothing to roll back; that folder was not found: ' + $Target) }
    $done = 0
    foreach ($e in $entries) {
        $dest = Join-Path $Target $e.Name
        $bak = @(Get-ChildItem -LiteralPath $Target -Filter ($e.Name + '.bak-*') -File -ErrorAction SilentlyContinue | Sort-Object Name -Descending)
        if ($bak.Count -gt 0) {
            Copy-Item -LiteralPath $bak[0].FullName -Destination $dest -Force
            Write-Host ('  restored  ' + $e.Name + '  from  ' + $bak[0].Name)
            $done++
        }
    }
    if ($done -eq 0) { Bad 'No backups were found to restore in that folder.' }
    Write-Host ''
    Write-Host ('Restored ' + $done + ' file(s). Start EMMA again to use them.')
    Write-Host ''
    exit 0
}

$madeFolder = $false
if (-not (Test-Path -LiteralPath $Target -PathType Container)) {
    Write-Host ''
    Write-Host ('Creating the installation folder: ' + $Target)
    try {
        New-Item -ItemType Directory -Path $Target -Force | Out-Null
        $madeFolder = $true
    } catch {
        Bad ('Could not create that folder. If it is under C:\ root, run this as administrator, or use -Target to choose a folder you can write to. Details: ' + $_.Exception.Message)
    }
}
$root = Get-Item -LiteralPath $Target -Force
if (-not $root.PSIsContainer) { Bad 'The target path exists but is not a folder.' }

Write-Host ''
Write-Host 'Comparing with what is already installed:'
$states = @()
foreach ($e in $entries) {
    $dest = Join-Path $Target $e.Name
    $state = 'new'
    if (Test-Path -LiteralPath $dest -PathType Leaf) {
        $got = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash.ToLower()
        if ($got -eq $e.Hash) { $state = 'current' } else { $state = 'update' }
    }
    $states += [pscustomobject]@{ Hash = $e.Hash; Name = $e.Name; State = $state }
}
$nCurrent = @($states | Where-Object { $_.State -eq 'current' }).Count
$nUpdate = @($states | Where-Object { $_.State -eq 'update' }).Count
$nNew = @($states | Where-Object { $_.State -eq 'new' }).Count
Write-Host ('  already current : ' + $nCurrent)
Write-Host ('  will update    : ' + $nUpdate)
Write-Host ('  will add       : ' + $nNew)

if ($nUpdate -eq 0 -and $nNew -eq 0) {
    Write-Host ''
    Write-Host 'EMMA is already installed here at exactly this version.' -ForegroundColor Green
    Write-Host ('  Location : ' + $Target)
    Write-Host '  Nothing was changed and no backups were made.'
    Write-Host ''
    exit 0
}

Write-Host ''
Write-Host 'Installing:'
$placed = @()
try {
    foreach ($e in $states) {
        if ($e.State -eq 'current') { Write-Host ('  current   ' + $e.Name); continue }
        $dest = Join-Path $Target $e.Name
        $existed = Test-Path -LiteralPath $dest -PathType Leaf
        $bak = ''
        if ($existed) {
            $bak = $dest + '.bak-' + $stamp
            Copy-Item -LiteralPath $dest -Destination $bak -Force
            Write-Host ('  update    ' + $e.Name)
        }
        Copy-Item -LiteralPath (Join-Path $pkg $e.Name) -Destination $dest -Force
        try { Unblock-File -LiteralPath $dest -ErrorAction Stop } catch { }
        $placed += [pscustomobject]@{ Dest = $dest; Backup = $bak; Existed = $existed }
    }
    foreach ($e in $entries) {
        $dest = Join-Path $Target $e.Name
        $got = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash.ToLower()
        if ($got -ne $e.Hash) { throw ('Installed file does not match its checksum: ' + $e.Name) }
    }
    Write-Host ('  ' + ($nUpdate + $nNew) + ' file(s) written; all 28 verified')
} catch {
    $reason = $_.Exception.Message
    foreach ($p in $placed) {
        if ($p.Existed -and $p.Backup) { try { Copy-Item -LiteralPath $p.Backup -Destination $p.Dest -Force } catch { } }
        elseif (-not $p.Existed) { try { Remove-Item -LiteralPath $p.Dest -Force } catch { } }
    }
    if ($madeFolder) { try { Remove-Item -LiteralPath $Target -Force -Recurse } catch { } }
    Bad ('Installation failed and has been undone: ' + $reason)
}

$sumPath = Join-Path $Target 'SHA256SUMS.txt'
if (Test-Path -LiteralPath $sumPath -PathType Leaf) {
    try { Copy-Item -LiteralPath $sumPath -Destination ($sumPath + '.bak-' + $stamp) -Force } catch { }
}
$lines = @()
foreach ($e in $entries) { $lines += ($e.Hash + '  ' + $e.Name) }
try { [IO.File]::WriteAllLines($sumPath, [string[]]$lines) } catch { }

Write-Host ''
Write-Host 'Checking the parts this installer cannot bundle:'
Write-Host ('  PowerShell version : ' + $PSVersionTable.PSVersion.ToString())
$ollama = Get-Command ollama -ErrorAction SilentlyContinue
if ($null -ne $ollama) {
    Write-Host '  Ollama             : found. Emma needs the qwen3:4b-instruct model present;'
    Write-Host '                       check with:  ollama list'
} else {
    Write-Host '  Ollama             : NOT found. Install it from ollama.com, then run:'
    Write-Host '                       ollama pull qwen3:4b-instruct-2507-q4_K_M'
}
$py = Get-Command python -ErrorAction SilentlyContinue
if ($null -ne $py) {
    Write-Host '  Python             : found. Needed for spoken replies and neural visual replies.'
} else {
    Write-Host '  Python             : NOT found. Only needed for voice and neural visual replies.'
}

Write-Host ''
Write-Host 'Done.'
Write-Host ('  Installed into : ' + $Target)
Write-Host ('  Start EMMA     : double-click Start-Dashboard.cmd in that folder')
Write-Host '  Undo this      : run this installer again with -Rollback'
Write-Host ''
Write-Host 'This installer only wrote the 28 program files and a checksum list.'
Write-Host 'Your saved memory, lessons and settings were not touched.'
Write-Host ''
exit 0
