function Get-LocalCount($label, $path, $pattern, $limit) {
    try {
        $full = [IO.Path]::GetFullPath($path)
        $drive = New-Object IO.DriveInfo -ArgumentList ([IO.Path]::GetPathRoot($full))
        if ($drive.DriveType -ne [IO.DriveType]::Fixed) { throw 'Not a fixed local drive.' }
        $d = New-Object IO.DirectoryInfo -ArgumentList $full
        $cursor = $d
        while ($null -ne $cursor) {
            if (-not $cursor.Exists) {
                return [pscustomobject]@{Category=$label;Count='Unavailable';Latest='-';Status='Folder missing or inaccessible'}
            }
            if ($cursor.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked folder not supported.' }
            $cursor = $cursor.Parent
        }
        $count = 0; $skipped = 0; $seen = 0; $latest = [datetime]::MinValue
        foreach ($f in $d.EnumerateFiles($pattern,[IO.SearchOption]::TopDirectoryOnly)) {
            $seen++
            if ($seen -gt $limit) {
                return [pscustomobject]@{Category=$label;Count="At least $count";Latest='Not established';Status='Local scan limit reached'}
            }
            if ($f.Attributes -band [IO.FileAttributes]::ReparsePoint) { $skipped++; continue }
            $count++
            if ($f.LastWriteTime -gt $latest) { $latest = $f.LastWriteTime }
        }
        $stamp = if ($count -gt 0) { $latest.ToString('yyyy-MM-dd HH:mm:ss') } else { '-' }
        $status = if ($skipped -gt 0) { "$skipped linked files skipped" } else { 'File metadata only' }
        [pscustomobject]@{Category=$label;Count=[string]$count;Latest=$stamp;Status=$status}
    } catch {
        [pscustomobject]@{Category=$label;Count='Unavailable';Latest='-';Status='Unable to inspect safely'}
    }
}

function Get-DashboardLocal {
    $local = [Environment]::GetFolderPath('LocalApplicationData')
    $rows = @(
        Get-LocalCount 'General conversations' 'C:\EMMA\Projects\General\Conversations' 'Conversation-*.txt' 2000
        Get-LocalCount 'Personal Research conversations' 'C:\EMMA\Projects\Personal Research\Conversations' 'Conversation-*.txt' 2000
        Get-LocalCount 'Legacy conversations' 'C:\EMMA\Logs' 'Conversation-*.txt' 2000
        Get-LocalCount 'General knowledge' 'C:\EMMA\Projects\General\Knowledge' 'K-*.json' 2000
        Get-LocalCount 'Personal Research knowledge' 'C:\EMMA\Projects\Personal Research\Knowledge' 'K-*.json' 2000
        Get-LocalCount 'Memory versions' 'C:\EMMA\Memory\Versions' '*.bak' 500
    )
    if ($local) {
        $rows += Get-LocalCount 'Assessment archive' (Join-Path $local 'EMMAUnifiedCasebook') 'Assessment-*.json' 60
        $rows += Get-LocalCount 'Findings journal' (Join-Path $local 'EMMAUnifiedFindings') 'Finding-*.json' 150
    }
    $rows
}

function Get-FixedJson([string]$kind) {
    # No caller-provided host, query, path, credentials or request body.
    switch -CaseSensitive ($kind) {
        'models' { $uri = 'http://127.0.0.1:11434/api/tags' }
        'running' { $uri = 'http://127.0.0.1:11434/api/ps' }
        'public' { $uri = 'https://public.api.bsky.app/xrpc/app.bsky.actor.getProfile?actor=emmaa71.bsky.social' }
        'downloads' { $uri = 'https://api.github.com/repos/guardian-source/emma-desktop/releases?per_page=10' }
        default { throw 'Endpoint not allowed.' }
    }
    $request = [Net.HttpWebRequest][Net.WebRequest]::Create($uri)
    $request.Method = 'GET'
    $request.Proxy = $null
    $request.AllowAutoRedirect = $false
    $request.UseDefaultCredentials = $false
    $request.Timeout = 5000
    $request.ReadWriteTimeout = 5000
    $request.KeepAlive = $false
    $request.Accept = 'application/json'
    # GitHub refuses a request that does not say who is asking, so every fixed request names itself.
    $request.UserAgent = 'EMMA-Desktop/6.4'
    $response = $null; $stream = $null; $memory = $null
    $watch = [Diagnostics.Stopwatch]::StartNew()
    try {
        $response = $request.GetResponse()
        if ([int]$response.StatusCode -ne 200) { throw 'Unexpected HTTP status.' }
        if ($response.ContentLength -gt 262144) { throw 'Response too large.' }
        $stream = $response.GetResponseStream()
        $memory = New-Object IO.MemoryStream
        $buffer = New-Object byte[] 4096
        while (($n = $stream.Read($buffer,0,$buffer.Length)) -gt 0) {
            if (($memory.Length + $n) -gt 262144 -or $watch.ElapsedMilliseconds -gt 8000) { throw 'Response limit reached.' }
            $memory.Write($buffer,0,$n)
        }
        $json = [Text.Encoding]::UTF8.GetString($memory.ToArray()) | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $json) { throw 'Missing JSON.' }
        [pscustomobject]@{Data=$json;Elapsed=[int]$watch.ElapsedMilliseconds}
    } finally {
        if ($memory) { $memory.Dispose() }
        if ($stream) { $stream.Dispose() }
        if ($response) { $response.Dispose() }
        $request.Abort()
    }
}

function Convert-PublicCounts($data) {
    if ($null -eq $data -or $data.handle -cne 'emmaa71.bsky.social') { throw 'Unexpected profile.' }
    foreach ($field in @('followersCount','followsCount','postsCount')) {
        $p = $data.PSObject.Properties[$field]
        if ($null -eq $p -or ($p.Value -isnot [int] -and $p.Value -isnot [long]) -or $p.Value -lt 0) {
            throw 'Missing or invalid count.'
        }
    }
    [pscustomobject]@{Followers=$data.followersCount;Following=$data.followsCount;Posts=$data.postsCount}
}

function Convert-DownloadTotals($data) {
    # GitHub answers with a list of releases, each holding its files and how often each was
    # fetched. Only those counts are read, and anything unexpected is refused rather than guessed at,
    # so a changed response can never be shown as a number that is not real.
    if ($null -eq $data) { throw 'Missing release list.' }
    $rows = @()
    $total = 0
    foreach ($release in @($data)) {
        if ($null -eq $release) { throw 'Malformed release entry.' }
        $tag = $release.PSObject.Properties['tag_name']
        if ($null -eq $tag -or $tag.Value -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$tag.Value)) { throw 'Missing release tag.' }
        $assets = $release.PSObject.Properties['assets']
        if ($null -eq $assets -or $null -eq $assets.Value) { throw 'Missing release assets.' }
        $sum = 0
        $lines = @()
        foreach ($asset in @($assets.Value)) {
            if ($null -eq $asset) { throw 'Malformed asset entry.' }
            $count = $asset.PSObject.Properties['download_count']
            if ($null -eq $count -or ($count.Value -isnot [int] -and $count.Value -isnot [long]) -or $count.Value -lt 0) { throw 'Missing or invalid download count.' }
            $name = $asset.PSObject.Properties['name']
            if ($null -eq $name -or $name.Value -isnot [string]) { throw 'Missing asset name.' }
            $sum += [long]$count.Value
            $lines += ('  ' + [string]$name.Value + ': ' + [string]$count.Value)
        }
        $total += $sum
        $rows += [pscustomobject]@{ Tag = [string]$tag.Value; Count = $sum; Assets = $lines }
    }
    [pscustomobject]@{ Total = $total; Releases = $rows }
}

function Get-ModelSummary {
    $lines = @()
    foreach ($kind in @('models','running')) {
        try {
            $result = Get-FixedJson $kind
            if ($null -eq $result.Data.PSObject.Properties['models'] -or $result.Data.models -isnot [array]) { throw 'Unexpected model list.' }
            $names = @($result.Data.models | ForEach-Object { $_.name })
            foreach ($model in @('emma-local','qwen3:4b-instruct-2507-q4_K_M')) {
                $present = ($names -ccontains $model) -or ($names -ccontains ($model + ':latest'))
                $state = if ($present) {'Reported present'} else {'Not reported'}
                $lines += ('{0} | {1}: {2}' -f $kind,$model,$state)
            }
            $lines += ('{0} endpoint response: {1} ms (not generation speed)' -f $kind,$result.Elapsed)
        } catch { $lines += "$kind endpoint: unavailable or invalid response" }
    }
    $lines -join [Environment]::NewLine
}

function Test-PackageIntegrity([string]$root) {
    $required = @('Dashboard.ps1','Dashboard.Core.ps1','Dashboard.Voice.ps1','Dashboard.Voice.Core.ps1','Dashboard.Memory.ps1','Dashboard.Guardian.ps1','NeuralVoice.py','WhisperListen.py','Install.ps1','Install-Dashboard.cmd','Start-Dashboard.cmd','Guardian.ico','README.txt','Test-Dashboard.ps1','Avatar64.py','AvatarPortrait.jpg','AvatarBlink.jpg')
    # Patches replace program files without rewriting this manifest, so a changed
    # checksum on one of these is expected after an update rather than damage.
    $updatable = @('Dashboard.ps1','Dashboard.Core.ps1','Dashboard.Voice.ps1','Dashboard.Voice.Core.ps1','Dashboard.Memory.ps1','Dashboard.Guardian.ps1','NeuralVoice.py','WhisperListen.py','Test-Dashboard.ps1','Avatar64.py','Install.ps1','Install-Dashboard.cmd','Start-Dashboard.cmd','README.txt')
    # Pictures arrive with a full install, so an older install can legitimately lack them.
    $optional = @('AvatarWarm.jpg','AvatarConcern.jpg','AvatarBright.jpg',
        'IconMic.png','IconSend.png','IconShield.png','IconFiles.png','IconRefresh.png','IconDoc.png','IconSpeaker.png','IconGear.png')
    $manifest = Join-Path $root 'SHA256SUMS.txt'
    $seen = @{}
    $changed = 0
    foreach ($line in [IO.File]::ReadAllLines($manifest)) {
        if ($line -cnotmatch '^([a-f0-9]{64})  ([A-Za-z0-9_.-]+)$') { throw 'Invalid manifest.' }
        $hash = $Matches[1]; $name = $Matches[2]
        if (($name -cnotin $required) -and ($name -cnotin $optional)) { throw 'Unexpected or duplicate manifest entry.' }
        if ($seen.ContainsKey($name)) { throw 'Unexpected or duplicate manifest entry.' }
        $file = Join-Path $root $name
        $item = Get-Item -LiteralPath $file -ErrorAction Stop
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Linked or non-file package entry.' }
        if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ine $hash) {
            if ($name -cin $updatable) { $changed++ } else { throw "Hash mismatch: $name" }
        }
        $seen[$name] = $true
    }
    foreach ($need in $required) { if (-not $seen.ContainsKey($need)) { throw ('Incomplete manifest: missing ' + $need) } }
    if ($changed -eq 0) { return 'PASS: package files match bundled SHA-256 manifest. Not a publisher signature.' }
    return ('PASS: all package files present. {0} match the bundled manifest; {1} differ, which is normal once an update has replaced them. Not a publisher signature.' -f ($seen.Count - $changed), $changed)
}
