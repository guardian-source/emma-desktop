# Runs as the current Windows user. No elevation or permanent policy changes.
$ErrorActionPreference='Stop'
try {
    if ($PSVersionTable.PSVersion.Major -ne 5 -or $PSVersionTable.PSVersion.Minor -lt 1) {throw 'Use Windows PowerShell 5.1.'}
    $folder=Get-Item -LiteralPath $PSScriptRoot
    $drive=New-Object IO.DriveInfo -ArgumentList ([IO.Path]::GetPathRoot($folder.FullName))
    if($drive.DriveType -ne [IO.DriveType]::Fixed){throw 'Extract to a fixed local drive.'}
    while($null -ne $folder){
        if($folder.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Linked package folder not supported.'}
        $folder=$folder.Parent
    }
    foreach($name in @('Dashboard.ps1','Dashboard.Core.ps1','Dashboard.Voice.ps1','Dashboard.Voice.Core.ps1','Dashboard.Memory.ps1','Test-Dashboard.ps1','Install.ps1')){
        $tokens=$null;$errors=$null
        [void][System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot $name),[ref]$tokens,[ref]$errors)
        if(@($errors).Count -gt 0){throw ('Syntax error in '+$name+': '+($errors -join '; '))}
    }
    Write-Host 'PASS: Windows PowerShell parser' -ForegroundColor Green
    . (Join-Path $PSScriptRoot 'Dashboard.Core.ps1')
    Write-Host (Test-PackageIntegrity $PSScriptRoot)
    & (Join-Path $PSScriptRoot 'Test-Dashboard.ps1')
    $desktop=[Environment]::GetFolderPath('DesktopDirectory')
    if([string]::IsNullOrWhiteSpace($desktop)){throw 'Windows desktop location unavailable.'}
    $path=Join-Path $desktop 'Emma 2.0.lnk'
    $shell=New-Object -ComObject WScript.Shell
    $shortcut=$shell.CreateShortcut($path)
    $shortcut.TargetPath=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $shortcut.Arguments='-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "'+(Join-Path $PSScriptRoot 'Dashboard.ps1')+'"'
    $shortcut.WorkingDirectory=$PSScriptRoot
    $shortcut.IconLocation=(Join-Path $PSScriptRoot 'Guardian.ico')+',0'
    $shortcut.Description='EMMA Guardian local records, optional public metrics and hands-free local conversation and neural voice'
    $shortcut.Save()
    if(-not [IO.File]::Exists($path)){throw 'Shortcut was not created.'}
    Write-Host 'SUCCESS: EMMA Guardian Dashboard desktop shortcut created.' -ForegroundColor Green
    & (Join-Path $PSScriptRoot 'Dashboard.ps1')
} catch {
    Write-Host ('NOT COMPLETED: '+$_.Exception.Message) -ForegroundColor Red
    exit 1
}
