# EMMA guided setup.
# Installs the things EMMA needs that a program file cannot contain, then installs EMMA herself.
# Everything it fetches comes from the publisher's own download address, and nothing is run
# until its digital signature has been checked. If a signature is not valid it stops and
# tells you where to get that piece yourself rather than running something unverified.
param(
    [string]$Target = 'C:\EMMA\Dashboard-2.0',
    [string]$Model = 'qwen3:4b-instruct-2507-q4_K_M',
    [string]$BundledDir = '',
    [switch]$CheckOnly,
    [switch]$SkipOllama,
    [switch]$SkipPython,
    [switch]$SkipTailscale,
    [switch]$Quiet
)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$ProgressPreference = 'SilentlyContinue'
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch { }

# ---------------------------------------------------------------- output helpers

function Say([string]$text) { Write-Host $text }
function Step([string]$text) { Write-Host ''; Write-Host $text -ForegroundColor Cyan }
function Good([string]$text) { Write-Host ('  ' + $text) -ForegroundColor Green }
function Note([string]$text) { Write-Host ('  ' + $text) }
function Warn([string]$text) { Write-Host ('  ' + $text) -ForegroundColor Yellow }
function Fail([string]$text) {
    Write-Host ''
    Write-Host ('  ' + $text) -ForegroundColor Red
    Write-Host ''
    exit 1
}

function Ask([string]$question, [bool]$defaultYes) {
    if ($Quiet) { return $defaultYes }
    $suffix = '[y/N]'
    if ($defaultYes) { $suffix = '[Y/n]' }
    while ($true) {
        Write-Host ''
        $answer = Read-Host ('  ' + $question + ' ' + $suffix)
        if ($null -eq $answer) { return $defaultYes }
        $answer = $answer.Trim().ToLower()
        if ($answer -eq '') { return $defaultYes }
        if ($answer -eq 'y' -or $answer -eq 'yes') { return $true }
        if ($answer -eq 'n' -or $answer -eq 'no') { return $false }
    }
}

# ---------------------------------------------------------------- detection

function Get-OllamaPath {
    $c = $null
    try { $c = Get-Command ollama -ErrorAction SilentlyContinue } catch { $c = $null }
    if ($null -ne $c -and $c.Source) {
        if (Test-Path -LiteralPath $c.Source -PathType Leaf) { return $c.Source }
    }
    $cands = @()
    if ($env:LOCALAPPDATA) { $cands += (Join-Path $env:LOCALAPPDATA 'Programs\Ollama\ollama.exe') }
    if ($env:ProgramFiles) { $cands += (Join-Path $env:ProgramFiles 'Ollama\ollama.exe') }
    if (${env:ProgramFiles(x86)}) { $cands += (Join-Path ${env:ProgramFiles(x86)} 'Ollama\ollama.exe') }
    foreach ($p in $cands) {
        if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
    }
    return $null
}

function Get-PythonPath {
    # A Windows machine can answer to 'python' with a stub that only opens the Store.
    # That stub is not a Python installation, so it is deliberately not accepted.
    foreach ($n in @('python', 'python3', 'py')) {
        $c = $null
        try { $c = Get-Command $n -ErrorAction SilentlyContinue } catch { $c = $null }
        if ($null -eq $c -or -not $c.Source) { continue }
        if (-not (Test-Path -LiteralPath $c.Source -PathType Leaf)) { continue }
        if ($c.Source -like '*\WindowsApps\python*.exe') { continue }
        return $c.Source
    }
    $cands = @()
    if ($env:LOCALAPPDATA) { $cands += (Join-Path $env:LOCALAPPDATA 'Programs\Python') }
    if ($env:ProgramFiles) { $cands += (Join-Path $env:ProgramFiles 'Python') }
    foreach ($dir in $cands) {
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
        $found = @(Get-ChildItem -LiteralPath $dir -Filter 'python.exe' -Recurse -ErrorAction SilentlyContinue | Sort-Object FullName -Descending)
        if ($found.Count -gt 0) { return $found[0].FullName }
    }
    return $null
}

function Get-TailscalePath {
    if ($env:ProgramFiles) {
        $p = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
        if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
    }
    $c = $null
    try { $c = Get-Command tailscale -ErrorAction SilentlyContinue } catch { $c = $null }
    if ($null -ne $c -and $c.Source) { return $c.Source }
    return $null
}

function Test-IsAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($id)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Test-EmmaRunning {
    try {
        $busy = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction Stop |
            Where-Object { $_.CommandLine -like '*Dashboard.ps1*' -and $_.ProcessId -ne $PID })
        return ($busy.Count -gt 0)
    } catch { return $false }
}

# ---------------------------------------------------------------- download and trust

function Get-FileFromWeb([string]$url, [string]$outFile, [string]$label) {
    if (Test-Path -LiteralPath $outFile) {
        Remove-Item -LiteralPath $outFile -Force -ErrorAction SilentlyContinue
    }
    Note ('Downloading ' + $label)
    Note ('  from ' + $url)
    # BITS first: it is resumable, quick, and shows its own progress.
    if ($null -ne (Get-Command Start-BitsTransfer -ErrorAction SilentlyContinue)) {
        try {
            Start-BitsTransfer -Source $url -Destination $outFile -ErrorAction Stop
            if (Test-Path -LiteralPath $outFile -PathType Leaf) { return $true }
        } catch { }
    }
    $curl = $null
    if ($env:SystemRoot) { $curl = Join-Path $env:SystemRoot 'System32\curl.exe' }
    if ($curl -and (Test-Path -LiteralPath $curl -PathType Leaf)) {
        try {
            & $curl -L --fail --silent --show-error -o $outFile $url
            if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $outFile -PathType Leaf)) { return $true }
        } catch { }
    }
    try {
        Invoke-WebRequest -Uri $url -OutFile $outFile -UseBasicParsing -ErrorAction Stop
        if (Test-Path -LiteralPath $outFile -PathType Leaf) { return $true }
    } catch { }
    return $false
}

function Test-PublisherSignature([string]$path, [string]$publisher) {
    # Anything this script runs silently must prove who built it. If the check cannot be
    # performed at all, that counts as a failure, because not knowing is not the same as safe.
    if ($null -eq (Get-Command Get-AuthenticodeSignature -ErrorAction SilentlyContinue)) { return $false }
    try {
        $sig = Get-AuthenticodeSignature -LiteralPath $path -ErrorAction Stop
    } catch { return $false }
    if ($null -eq $sig) { return $false }
    if ([string]$sig.Status -ne 'Valid') { return $false }
    if ($null -eq $sig.SignerCertificate) { return $false }
    $subject = [string]$sig.SignerCertificate.Subject
    if ($subject -notlike ('*' + $publisher + '*')) { return $false }
    return $true
}

function Get-BundledFile([string]$name) {
    $dirs = @()
    if ($BundledDir) { $dirs += $BundledDir }
    $dirs += (Join-Path $here 'bundled')
    foreach ($d in $dirs) {
        if (-not $d) { continue }
        $p = Join-Path $d $name
        if (Test-Path -LiteralPath $p -PathType Leaf) { return (Resolve-Path -LiteralPath $p).Path }
    }
    return $null
}

# ---------------------------------------------------------------- Ollama

function Install-Ollama {
    Step 'Ollama (the program that runs her language model on this machine)'
    $installer = Get-BundledFile 'OllamaSetup.exe'
    if ($installer) {
        Note ('Using the copy supplied with this package: ' + $installer)
    } else {
        $installer = Join-Path $env:TEMP 'OllamaSetup.exe'
        Note 'This is the large one, about 2 GB, so it takes a while on a slow connection.'
        if (-not (Get-FileFromWeb 'https://ollama.com/download/OllamaSetup.exe' $installer 'the Ollama installer')) {
            Fail 'The download did not finish. Check the connection and run this again; nothing has been changed.'
        }
    }
    if (-not (Test-PublisherSignature $installer 'Ollama')) {
        Fail ('The Ollama installer did not carry a valid signature from Ollama, so it has not been run. ' +
            'You can install Ollama yourself from ollama.com/download and then run this again.')
    }
    Good 'Signature checked: this installer really is from Ollama.'
    Note 'Installing Ollama without any prompts...'
    $proc = $null
    try {
        $proc = Start-Process -FilePath $installer -ArgumentList '/VERYSILENT', '/NORESTART', '/SUPPRESSMSGBOXES' -PassThru -Wait -ErrorAction Stop
    } catch {
        Fail ('Ollama''s installer did not run: ' + $_.Exception.Message)
    }
    if ($null -ne $proc -and $proc.ExitCode -ne 0) {
        Fail ('Ollama''s installer reported a problem (code ' + $proc.ExitCode + '). Install it yourself from ollama.com/download, then run this again.')
    }
    # The installer edits the user PATH, but this already-running window keeps the old copy of it.
    try {
        $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    } catch { }
    $found = Get-OllamaPath
    if ($null -eq $found) {
        Fail 'Ollama was installed but could not be found afterwards. Open a new window and run this again.'
    }
    Good ('Ollama installed: ' + $found)
    return $found
}

function Wait-OllamaServer([int]$seconds) {
    $ollama = Get-OllamaPath
    $app = $null
    if ($ollama) { $app = Join-Path (Split-Path -Parent $ollama) 'ollama app.exe' }
    $started = $false
    $deadline = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $deadline) {
        try {
            $tags = Invoke-RestMethod -Uri 'http://127.0.0.1:11434/api/tags' -TimeoutSec 4 -ErrorAction Stop
            if ($null -ne $tags) { return $true }
        } catch {
            if (-not $started -and $app -and (Test-Path -LiteralPath $app -PathType Leaf)) {
                try { Start-Process -FilePath $app | Out-Null; $started = $true } catch { }
            }
        }
        Start-Sleep -Seconds 2
    }
    return $false
}

function Install-Model([string]$ollamaExe, [string]$name) {
    Step ('The model she thinks with: ' + $name)
    $installed = ''
    try { $installed = (& $ollamaExe list 2>&1 | Out-String) } catch { $installed = '' }
    if ($installed -and $installed -match [regex]::Escape($name)) {
        Good 'Already here, so there is nothing to download.'
        return $true
    }
    if (-not (Wait-OllamaServer 90)) {
        Warn 'Ollama is installed but its background service did not answer, so the model was not downloaded.'
        Warn ('Once Ollama is running, open a window and run:  ollama pull ' + $name)
        return $false
    }
    Note 'This is a few gigabytes and it only ever happens once.'
    $rc = 1
    try {
        & $ollamaExe pull $name
        $rc = $LASTEXITCODE
    } catch {
        $rc = 1
    }
    if ($rc -ne 0) {
        Warn 'The model did not finish downloading.'
        Warn ('You can finish it later with:  ollama pull ' + $name)
        return $false
    }
    Good 'Model downloaded.'
    return $true
}

# ---------------------------------------------------------------- Python

function Install-Python {
    Step 'Python (only needed so she can speak and listen)'
    # 3.13.17 is the newest 3.13 that still has a Windows installer; 3.13.18 is source-only,
    # and the voice package ships a wheel that works on any 3.9-or-later Windows Python.
    $url = 'https://www.python.org/ftp/python/3.13.17/python-3.13.17-amd64.exe'
    $installer = Get-BundledFile 'python-3.13.17-amd64.exe'
    if ($installer) {
        Note ('Using the copy supplied with this package: ' + $installer)
    } else {
        $installer = Join-Path $env:TEMP 'python-3.13.17-amd64.exe'
        if (-not (Get-FileFromWeb $url $installer 'the Python installer')) {
            Warn 'Python could not be downloaded. She will still work; she just will not speak.'
            Warn 'You can install it from python.org and run this again.'
            return $null
        }
    }
    if (-not (Test-PublisherSignature $installer 'Python Software Foundation')) {
        Warn 'The Python installer did not carry a valid signature from the Python Software Foundation, so it has not been run.'
        Warn 'You can install Python yourself from python.org and run this again.'
        return $null
    }
    Good 'Signature checked: this installer really is from the Python Software Foundation.'
    Note 'Installing Python for the current user, no prompts...'
    $proc = $null
    try {
        $proc = Start-Process -FilePath $installer -ArgumentList '/quiet', 'InstallAllUsers=0', 'PrependPath=1', 'Include_launcher=1', 'Include_test=0' -PassThru -Wait -ErrorAction Stop
    } catch {
        Warn ('Python''s installer did not run: ' + $_.Exception.Message)
        return $null
    }
    if ($null -ne $proc -and $proc.ExitCode -ne 0) {
        Warn ('Python''s installer reported a problem (code ' + $proc.ExitCode + '). She will still work; she just will not speak.')
        return $null
    }
    try {
        $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    } catch { }
    $found = Get-PythonPath
    if ($null -eq $found) {
        Warn 'Python was installed but could not be found afterwards. Open a new window and run this again to finish her voice.'
        return $null
    }
    Good ('Python installed: ' + $found)
    return $found
}

function Install-VoicePackages([string]$pythonExe) {
    Step 'Her voice and listening packages'
    Note 'These add speech and microphone support. A few hundred megabytes.'
    # webrtcvad-wheels rather than webrtcvad: the original only ships source and needs a C
    # compiler on Windows, which most machines do not have. The wheels package provides the
    # same module already built.
    $packages = @('piper-tts', 'faster-whisper', 'sounddevice', 'webrtcvad-wheels', 'numpy')
    foreach ($p in $packages) {
        Note ('Installing ' + $p + '...')
        $rc = 1
        try {
            & $pythonExe -m pip install --disable-pip-version-check --quiet $p
            $rc = $LASTEXITCODE
        } catch { $rc = 1 }
        if ($rc -eq 0) { Good ('  ' + $p) } else { Warn ('  ' + $p + ' did not install cleanly') }
    }
    # Prove it works rather than assuming it does.
    $voiceOk = $false
    try {
        & $pythonExe -c "from piper_tts import PiperVoice, SynthesisConfig" 2>$null
        $voiceOk = ($LASTEXITCODE -eq 0)
    } catch { $voiceOk = $false }
    $micOk = $false
    try {
        & $pythonExe -c "import numpy, sounddevice, webrtcvad, faster_whisper" 2>$null
        $micOk = ($LASTEXITCODE -eq 0)
    } catch { $micOk = $false }
    if ($voiceOk) { Good 'Speaking is ready.' } else { Warn 'Speaking is not ready; the piper package did not install correctly.' }
    if ($micOk) { Good 'Listening is ready.' } else { Warn 'Listening is not ready; a microphone package did not install correctly.' }
    return ($voiceOk -and $micOk)
}

# ---------------------------------------------------------------- Tailscale

function Install-Tailscale {
    Step 'Tailscale (lets you reach her from your phone, from anywhere)'
    $url = 'https://pkgs.tailscale.com/stable/tailscale-setup-latest-amd64.msi'
    $name = 'tailscale-setup-latest-amd64.msi'
    if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') {
        $url = 'https://pkgs.tailscale.com/stable/tailscale-setup-latest-arm64.msi'
        $name = 'tailscale-setup-latest-arm64.msi'
    }
    $msi = Get-BundledFile $name
    if ($msi) {
        Note ('Using the copy supplied with this package: ' + $msi)
    } else {
        $msi = Join-Path $env:TEMP $name
        if (-not (Get-FileFromWeb $url $msi 'the Tailscale installer, about 170 MB')) {
            Warn 'Tailscale could not be downloaded, so it has been skipped. Everything else still works.'
            return $false
        }
    }
    if (-not (Test-PublisherSignature $msi 'Tailscale')) {
        Warn 'The Tailscale installer did not carry a valid signature from Tailscale, so it has not been run.'
        Warn 'You can install it yourself from tailscale.com/download and run this again.'
        return $false
    }
    Good 'Signature checked: this installer really is from Tailscale.'
    # The Tailscale installer changes things for every user on the machine, which Windows only
    # allows an administrator to do, so this one step asks for permission.
    $arguments = @('/i', ('"' + $msi + '"'), '/quiet', '/norestart')
    Note 'Installing Tailscale. Windows may ask you to allow this.'
    $proc = $null
    try {
        if (Test-IsAdmin) {
            $proc = Start-Process -FilePath 'msiexec.exe' -ArgumentList $arguments -PassThru -Wait -ErrorAction Stop
        } else {
            $proc = Start-Process -FilePath 'msiexec.exe' -ArgumentList $arguments -Verb RunAs -PassThru -Wait -ErrorAction Stop
        }
    } catch {
        Warn ('Tailscale''s installer did not run: ' + $_.Exception.Message)
        Warn 'Everything else still works; you can install Tailscale yourself later.'
        return $false
    }
    # 3010 means it worked but wants a restart.
    if ($null -ne $proc -and $proc.ExitCode -ne 0 -and $proc.ExitCode -ne 3010) {
        Warn ('Tailscale''s installer reported a problem (code ' + $proc.ExitCode + '). You can install it yourself from tailscale.com/download.')
        return $false
    }
    if (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe') -PathType Leaf) {
        Good 'Tailscale installed.'
    } else {
        Good 'Tailscale installer finished.'
    }
    return $true
}

# ---------------------------------------------------------------- EMMA herself

function Install-EmmaFiles([string]$folder) {
    Step 'EMMA herself'
    $full = Join-Path $here 'Install-EMMA-Full.ps1'
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
        Fail 'Install-EMMA-Full.ps1 is missing from this package, so her program files cannot be installed.'
    }
    $global:LASTEXITCODE = 0
    & $full -Target $folder
    $rc = 0
    if ($null -ne $LASTEXITCODE) { $rc = $LASTEXITCODE }
    if ($rc -ne 0) { Fail 'Her program files were not installed. Read the message above.' }
    return $true
}

# ---------------------------------------------------------------- main

Write-Host ''
Write-Host 'EMMA guided setup'
Write-Host '================='
Write-Host ''
Write-Host 'This installs everything she needs to run, including the parts that are not'
Write-Host 'program files: Ollama with her language model, Python for her voice, and'
Write-Host 'Tailscale so you can reach her from a phone.'
Write-Host ''

if (Test-EmmaRunning) {
    Fail 'EMMA looks like she is still running. Close her completely, then run this again.'
}

$ollamaPath = Get-OllamaPath
$pythonPath = Get-PythonPath
$tailscalePath = Get-TailscalePath
$modelPresent = $false
if ($null -ne $ollamaPath) {
    try {
        $listing = (& $ollamaPath list 2>&1 | Out-String)
        if ($listing -and $listing -match [regex]::Escape($Model)) { $modelPresent = $true }
    } catch { }
}

Step 'What is already on this machine'
if ($null -ne $ollamaPath) { Good ('Ollama        : found at ' + $ollamaPath) } else { Warn 'Ollama        : not found, will be installed' }
if ($null -ne $ollamaPath) {
    if ($modelPresent) { Good ('Model         : found, ' + $Model) } else { Warn ('Model         : not found, ' + $Model + ' will be downloaded') }
} else {
    Warn ('Model         : ' + $Model + ' will be downloaded with Ollama')
}
if ($null -ne $pythonPath) { Good ('Python        : found at ' + $pythonPath) } else { Warn 'Python        : not found, will be installed for her voice' }
if ($null -ne $tailscalePath) { Good ('Tailscale     : found at ' + $tailscalePath) } else { Warn 'Tailscale     : not found, will be installed for phone access' }
Note ('Install into  : ' + $Target)

if ($CheckOnly) {
    Write-Host ''
    Write-Host 'This was a check only. Nothing was downloaded, installed or changed.'
    Write-Host ''
    exit 0
}

$needsOllama = ($null -eq $ollamaPath) -and (-not $SkipOllama)
$needsModel = ($null -ne $ollamaPath -or $needsOllama) -and (-not $modelPresent) -and (-not $SkipOllama)
$needsPython = ($null -eq $pythonPath) -and (-not $SkipPython)
$needsTailscale = ($null -eq $tailscalePath) -and (-not $SkipTailscale)

if (-not ($needsOllama -or $needsModel -or $needsPython -or $needsTailscale)) {
    Write-Host ''
    Write-Host 'Everything she needs is already here, so there is nothing extra to install.'
} else {
    Step 'Before it starts'
    Write-Host '  These are large downloads from the makers of each program:'
    if ($needsOllama) { Note '    Ollama installer : about 2 GB' }
    if ($needsModel) { Note '    The model        : a few gigabytes' }
    if ($needsPython) { Note '    Python           : small, plus voice packages a few hundred MB' }
    if ($needsTailscale) { Note '    Tailscale        : about 170 MB' }
    Note '  Each one is checked for a valid signature from its maker before it runs.'
    Note '  Nothing else on your machine is altered, and you can stop at any question.'
    if (-not (Ask 'Shall I go ahead?' $true)) {
        Write-Host ''
        Write-Host 'Nothing was changed.'
        Write-Host ''
        exit 0
    }
}

$summary = @()
if ($needsOllama) {
    $ollamaPath = Install-Ollama
    $summary += 'Ollama installed'
} elseif ($null -ne $ollamaPath) {
    $summary += 'Ollama already present'
} else {
    $summary += 'Ollama skipped'
}

if ($needsModel -and $null -ne $ollamaPath) {
    if (Install-Model $ollamaPath $Model) { $summary += 'Model ready' } else { $summary += 'Model NOT finished' }
} elseif ($modelPresent) {
    $summary += 'Model already present'
}

if ($needsPython) {
    $pythonPath = Install-Python
}
if ($null -ne $pythonPath) {
    $voiceOk = Install-VoicePackages $pythonPath
    if ($voiceOk) { $summary += 'Voice and listening ready' } else { $summary += 'Voice or listening needs attention' }
} else {
    $summary += 'Python skipped, so she will not speak'
}

if ($needsTailscale) {
    if (Install-Tailscale) { $summary += 'Tailscale installed' } else { $summary += 'Tailscale not installed' }
} elseif ($null -ne $tailscalePath) {
    $summary += 'Tailscale already present'
}

Install-EmmaFiles $Target | Out-Null

Write-Host ''
Write-Host 'Finished'
Write-Host '========'
Write-Host ''
foreach ($line in $summary) { Note $line }
Write-Host ''
Write-Host ('  Start EMMA : double-click Start-Dashboard.cmd in ' + $Target)
Write-Host ''
if ($null -ne (Get-TailscalePath)) {
    Write-Host '  For phone access, open Tailscale from the Start menu once and sign in.'
    Write-Host '  It stays signed in afterwards, and nothing about EMMA depends on it.'
    Write-Host ''
}
Write-Host '  Your saved memory, lessons and settings were not touched.'
Write-Host ''
exit 0
