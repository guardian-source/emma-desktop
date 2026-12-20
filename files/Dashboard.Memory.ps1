# Explicitly saved, local-only preferences and conversation snapshots.
function New-CompanionMemory {
    [pscustomobject]@{Profile='';Messages=@();Gain='2.0';Pause='750';Clarity=$true;Continuous=$true;WaitSeconds='90';MaxSpeech='60';LibraryEnabled=$true;ReadSources=$true;IntelligentResearch=$true;ChallengeResearch=$true}
}

function Convert-CompanionMemory($data) {
    if ($null -eq $data -or $data.Profile -isnot [string] -or $data.Profile.Length -gt 3000 -or
        [string]$data.Gain -cnotin @('1.0','1.5','2.0','2.5','3.0','4.0','6.0') -or
        [string]$data.Pause -cnotin @('600','750','900','1200','1600','2000','2500','3500','5000')) {throw 'Invalid saved preferences.'}
    $messages=@()
    if ($null -ne $data.Messages) {
        $messages=@($data.Messages)
        if ($messages.Count -gt 20 -or $messages.Count % 2 -ne 0) {throw 'Invalid saved conversation size.'}
        for ($i=0;$i -lt $messages.Count;$i++) {
            $expected=if ($i % 2 -eq 0) {'user'}else{'assistant'}
            $limit=if($expected -eq 'user'){12000}else{2000}
            if ($messages[$i].role -cne $expected -or $messages[$i].content -isnot [string] -or
                [string]::IsNullOrWhiteSpace($messages[$i].content) -or $messages[$i].content.Length -gt $limit) {throw 'Invalid saved conversation message.'}
        }
    }
    $clarity=$true
    if ($null -ne $data.PSObject.Properties['Clarity']) {
        if ($data.Clarity -isnot [bool]) {throw 'Invalid saved clarity preference.'}
        $clarity=$data.Clarity
    }
    $pref=@{Continuous=$true;WaitSeconds='90';MaxSpeech='60';LibraryEnabled=$true;ReadSources=$true;IntelligentResearch=$true;ChallengeResearch=$true}
    foreach($name in @('Continuous','LibraryEnabled','ReadSources','IntelligentResearch','ChallengeResearch')) {
        if ($null -ne $data.PSObject.Properties[$name]) {
            if ($data.$name -isnot [bool]) {throw ('Invalid saved '+$name+' preference.')}
            $pref[$name]=$data.$name
        }
    }
    if ($null -ne $data.PSObject.Properties['WaitSeconds']) {
        if ([string]$data.WaitSeconds -cnotin @('45','90','180')) {throw 'Invalid listening wait.'}
        $pref.WaitSeconds=[string]$data.WaitSeconds
    }
    if ($null -ne $data.PSObject.Properties['MaxSpeech']) {
        if ([string]$data.MaxSpeech -cnotin @('30','60','90')) {throw 'Invalid speech limit.'}
        $pref.MaxSpeech=[string]$data.MaxSpeech
    }
    [pscustomobject]@{Profile=$data.Profile;Messages=$messages;Gain=[string]$data.Gain;Pause=[string]$data.Pause;Clarity=$clarity;Continuous=$pref.Continuous;WaitSeconds=$pref.WaitSeconds;MaxSpeech=$pref.MaxSpeech;LibraryEnabled=$pref.LibraryEnabled;ReadSources=$pref.ReadSources;IntelligentResearch=$pref.IntelligentResearch;ChallengeResearch=$pref.ChallengeResearch}
}

function Get-CompanionMemoryPath {
    $root=[Environment]::GetFolderPath('LocalApplicationData')
    if ([string]::IsNullOrWhiteSpace($root)) {throw 'Local settings folder unavailable.'}
    $folder=Join-Path $root 'EMMACompanion'
    if (Test-Path -LiteralPath $folder) {
        $item=Get-Item -LiteralPath $folder -Force
        if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'Unsafe memory folder.'}
    }
    $path=Join-Path $folder 'memory.json'
    if (Test-Path -LiteralPath $path) {
        $item=Get-Item -LiteralPath $path -Force
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'Unsafe memory file.'}
    }
    $path
}

function Read-CompanionMemory {
    $path=Get-CompanionMemoryPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {return (New-CompanionMemory)}
    if ((Get-Item -LiteralPath $path).Length -gt 262144) {throw 'Saved memory exceeds the size limit.'}
    Convert-CompanionMemory ([IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop)
}

function Write-CompanionMemory($data) {
    $clean=Convert-CompanionMemory $data
    $path=Get-CompanionMemoryPath
    $folder=Split-Path -Parent $path
    if (-not (Test-Path -LiteralPath $folder)) {[void][IO.Directory]::CreateDirectory($folder)}
    $path=Get-CompanionMemoryPath
    $temp=Join-Path $folder ('memory-'+[guid]::NewGuid().ToString('N')+'.tmp')
    try {
        $json=$clean | ConvertTo-Json -Depth 8
        [IO.File]::WriteAllText($temp,$json,[Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($path)) {[IO.File]::Replace($temp,$path,($temp+'.bak')); [IO.File]::Delete($temp+'.bak')}
        else {[IO.File]::Move($temp,$path)}
    } finally {if ([IO.File]::Exists($temp)) {[IO.File]::Delete($temp)}}
}

function Clear-CompanionMemory {
    $path=Get-CompanionMemoryPath
    $archive=Get-CompanionAuxPath 'conversations.jsonl'
    $profile=Get-CompanionAuxPath 'Emma.Profile.txt'
    $knowledge=Get-CompanionAuxPath 'personal-knowledge.json'
    $metrics=Get-CompanionAuxPath 'performance-totals.json'
    foreach($file in @($path,$archive,$profile,$knowledge,$metrics)) {if ([IO.File]::Exists($file)) {[IO.File]::Delete($file)}}
}

function Get-BoundedConversation($messages) {
    # Keep most recent complete exchanges, bounded for fast inference.
    $list=@($messages | Select-Object -Last 20)
    $size=0
    foreach($m in $list) {$size+=$m.content.Length}
    while($list.Count -gt 2 -and $size -gt 28000) {
        $size-=$list[0].content.Length+$list[1].content.Length
        $list=@($list | Select-Object -Skip 2)
    }
    $list
}

# Private files in the same validated local account folder.
function Get-CompanionAuxPath([string]$name) {
    if ($name -cnotin @('conversations.jsonl','Emma.Profile.txt','personal-knowledge.json','performance-totals.json','online-preferences.json','web-phrases.json','document-library.json')) {throw 'Unknown memory file.'}
    $folder=Split-Path -Parent (Get-CompanionMemoryPath)
    $path=Join-Path $folder $name
    if (Test-Path -LiteralPath $path) {
        $item=Get-Item -LiteralPath $path -Force
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'Unsafe memory file.'}
    }
    $path
}
function Get-SharedEmmaProfile {
    $path=Get-CompanionAuxPath 'Emma.Profile.txt'
    if (-not [IO.File]::Exists($path)) {return ''}
    if ((Get-Item -LiteralPath $path).Length -gt 12000) {throw 'Emma profile is too large.'}
    $value=[IO.File]::ReadAllText($path)
    return $value.Substring(0,[Math]::Min(2200,$value.Length))
}
function Add-CompanionArchive([string]$user,[string]$reply,[string]$researchSources='') {
    if ([string]::IsNullOrWhiteSpace($user) -or [string]::IsNullOrWhiteSpace($reply) -or $user.Length -gt 12000 -or $reply.Length -gt 2000) {throw 'Invalid archive turn.'}
    $path=Get-CompanionAuxPath 'conversations.jsonl'
    $folder=Split-Path -Parent $path
    if (-not [IO.Directory]::Exists($folder)) {[void][IO.Directory]::CreateDirectory($folder)}
    $path=Get-CompanionAuxPath 'conversations.jsonl'
    if ($researchSources.Length -gt 8000) {throw 'Research source report exceeds archive limit.'}
    $record=@{time=(Get-Date).ToString('o');user=$user;emma=$reply}
    if ($researchSources) {$record.researchSources=$researchSources}
    $entry=$record | ConvertTo-Json -Compress
    [IO.File]::AppendAllText($path,$entry+[Environment]::NewLine,[Text.UTF8Encoding]::new($false))
}
function Get-MemoryWords([string]$value) {
    $ignore=@('the','and','for','are','was','not','you','our','can','but','had','has','did','get','how','who','why','yes','all','one','two','too','say','use','new','out','any','now','she','him','her','his','its','got','put','let','about','after','again','also','always','anything','because','before','being','could','doing','emma','every','everything','first','going','higgs','hello','having','know','like','many','might','more','much','never','other','please','really','remember','said','same','should','something','still','talk','tell','than','that','their','them','then','there','these','they','thing','things','think','this','those','time','today','very','want','were','what','when','where','which','while','will','with','would','your','youre')
    @([regex]::Matches($value.ToLowerInvariant(),'[\p{L}\p{N}]{3,}') | ForEach-Object {
        $token=$_.Value
        switch -Exact ($token) {
            'favorite' {'favourite'}
            'favorites' {'favourite'}
            'favourites' {'favourite'}
            default {$token}
        }
    } | Where-Object {$_ -notin $ignore} | Select-Object -Unique -First 32)
}
function Find-CompanionRecall([string]$query,$recent) {
    $path=Get-CompanionAuxPath 'conversations.jsonl'
    if (-not [IO.File]::Exists($path)) {return ''}
    $words=@(Get-MemoryWords $query)
    if ($words.Count -eq 0) {return ''}
    $seen=@($recent | Where-Object {$_.role -eq 'user'} | ForEach-Object {$_.content})
    $ranked=@();$index=0
    # Search the entire archive lazily, retaining only a small ranked set.
    foreach($line in [IO.File]::ReadLines($path,[Text.Encoding]::UTF8)) {
        $index++
        if ($line.Length -gt 100000) {continue}
        try {$entry=$line | ConvertFrom-Json -ErrorAction Stop} catch {continue}
        if ($entry.user -isnot [string] -or $entry.emma -isnot [string] -or $entry.user -in $seen) {continue}
        $userWords=@(Get-MemoryWords $entry.user);$answerWords=@(Get-MemoryWords $entry.emma)
        $score=0
        foreach($word in $words){if ($word -in $userWords) {$score+=3} elseif ($word -in $answerWords) {$score++}}
        if ($score -lt 3) {continue}
        $ranked=@($ranked | Where-Object {$_.User -cne $entry.user})
        $when='Date not recorded'
        try {$stamp=[DateTimeOffset]::Parse([string]$entry.time);$when=$stamp.ToString('yyyy-MM-dd')}catch{}
        # Prefer phrases and multiple user-authored word matches, not model guesses.
        if ($words.Count -ge 2 -and $entry.user -match [regex]::Escape(($words -join ' '))) {$score+=4}
        $ranked+= [pscustomobject]@{Score=$score;Index=$index;User=$entry.user;Reply=$entry.emma;Date=$when}
        if ($ranked.Count -ge 24) {
            $ranked=@($ranked | Sort-Object -Property @{Expression='Score';Descending=$true},@{Expression='Index';Descending=$true} | Select-Object -First 12)
        }
    }
    $clips=@();$used=@{}
    foreach($hit in ($ranked | Sort-Object -Property @{Expression='Score';Descending=$true},@{Expression='Index';Descending=$true} | Select-Object -First 12)) {
        if ($used.ContainsKey($hit.User)) {continue};$used[$hit.User]=$true
        $u=$hit.User.Substring(0,[Math]::Min(230,$hit.User.Length));$a=$hit.Reply.Substring(0,[Math]::Min(230,$hit.Reply.Length))
        $clips+=('Saved conversation '+$hit.Date+" `nHiggs: "+$u+"`nEmma: "+$a)
        if ($clips.Count -ge 3) {break}
    }
    return ($clips -join "`n---`n")
}

# Explicitly approved profile notes; ordinary completed exchanges still enter the local archive.
function Get-EmmaMemoryNote([string]$message) {
    if ($message -match '(?i)^(?:emma[, ]+)?(?:remember that\s+|remember\s*:\s*|correction\s*:\s*)(.+)$') {
        $note=$Matches[1].Trim()
        if ($note.Length -ge 3 -and $note.Length -le 500 -and $note -notmatch '[\x00-\x1f\x7f]') {return $note}
    }
    return ''
}
function Get-EmmaPersonalFact([string]$message) {
    # Something the person says about themselves, such as where they live or when a birthday is,
    # is only offered for keeping, never written down on its own. The sentence has to be a plain
    # statement about the person, short and whole, so a question, a request or a remark with more
    # than one clause is left to the normal conversation instead of being carved up.
    if ([string]::IsNullOrWhiteSpace($message)) {return $null}
    $t=$message.Trim()
    if ($t.Length -lt 10 -or $t.Length -gt 200) {return $null}
    if ($t -match '\?') {return $null}
    if ($t -match '[.!]\s') {return $null}
    # A sentence often opens with a joining word, as in "And secondly, my preference would be Earl
    # Grey", which is the same statement as the plain form and was being missed. The copula is
    # widened for the same reason: "would be" states a preference as plainly as "is".
    $lead='(?:(?:and|so|also|but|then|well|ok|okay|firstly|secondly|thirdly|finally)[,]?\s+){0,2}'
    if ($t -match ('(?i)^'+$lead+'(?:my|our)\s+([\p{L}\p{Nd}][\p{L}\p{Nd} ''_-]{1,47}?)\s+(?:is|are|was|were|would be|will be)\s+(\S.{0,199})$')) {
        $rawKey=$Matches[1];$value=$Matches[2].Trim().TrimEnd('.','!')
        if ($value.Length -lt 2) {return $null}
        $key=Get-EmmaKnowledgeKey ($rawKey -replace "'",'')
        if (-not $key) {return $null}
        $category=if ($key -match '(?i)favou?rite') {'preference'} else {'fact'}
        $stated=($t.TrimEnd('.','!') -replace ('(?i)^'+$lead+'(?:my|our)\s+'),'your ')
        return [pscustomobject]@{Key=$key;Value=$value;Category=$category;Sentence=$stated}
    }
    # A preference is often stated without naming what it belongs to: "I prefer Earl Grey" has no
    # "my ... is ..." to take a key from, so it used to pass by unoffered. The leading and trailing
    # words of what they like become part of the key, so two different tastes cannot overwrite each
    # other, and words that only point at something ("I like that") are left alone.
    if ($t -match ('(?i)^'+$lead+'I\s+(?:really\s+|also\s+|actually\s+|just\s+|generally\s+|usually\s+)?(?:prefer|like|love|enjoy|favour|favor)\s+(\S.{0,199})$')) {
        $value=($Matches[1].Trim()).TrimEnd('.','!').Trim()
        if ($value -match '^(?i)(?:a|an|the)\s+(\S.*)$') {$value=$Matches[1].Trim()}
        if ($value.Length -lt 4) {return $null}
        $words=@([regex]::Matches($value,'[\p{L}\p{Nd}]+') | ForEach-Object {$_.Value.ToLowerInvariant()})
        if ($words.Count -eq 0) {return $null}
        $pointers=@('it','that','this','these','those','them','him','her','you','me','us','how','what','when','why','where','who','which','if','whether','my','your','his','their','our','being','doing','getting','going','having','there','then')
        if ($words[0] -in $pointers) {return $null}
        $tail=$words[$words.Count-1]
        if ($tail -in $pointers) {return $null}
        $keyWords=if ($words[0] -ceq $tail) {$words[0]} else {$words[0]+' '+$tail}
        $key=Get-EmmaKnowledgeKey $keyWords
        if (-not $key) {return $null}
        $stated=('you '+($t.TrimEnd('.','!') -replace ('(?i)^'+$lead+'I\s+'),''))
        return [pscustomobject]@{Key=$key;Value=$value;Category='preference';Sentence=$stated}
    }
    return $null
}
function Add-EmmaProfileNote([string]$profile,[string]$note) {
    if ($note.Length -lt 3 -or $note.Length -gt 500 -or $note -match '[\x00-\x1f\x7f]') {throw 'Invalid memory note.'}
    $line='- '+$note
    if ($line -in ($profile -split '\r?\n')) {return $profile}
    $updated=($profile.TrimEnd()+[Environment]::NewLine+$line).Trim()
    if ($updated.Length -gt 3000) {throw 'The personal profile is full. Edit or consolidate notes in Memory before adding another.'}
    return $updated
}

# EMMA 5.0: canonical, user-confirmed knowledge. No inference or automatic
# profile writes are performed. Updating a key replaces (not appends to) it.
function New-EmmaKnowledge { [pscustomobject]@{version=1;entries=@()} }
function Get-EmmaKnowledgeKey([string]$value) {
    $key=($value.Trim() -replace '\s+',' ').ToLowerInvariant()
    if ($key.Length -lt 2 -or $key.Length -gt 64 -or $key -notmatch '^[\p{L}\p{Nd}][\p{L}\p{Nd} _-]*$' -or $key -match '(?i)\b(?:password|passcode|api key|access token|secret|pin|card number|private key|recovery phrase)\b') {return ''}
    return ($key -replace '\bfavorite\b','favourite')
}
function Convert-EmmaKnowledge($data) {
    if ($null -eq $data -or $data.version -ne 1) {throw 'Invalid personal knowledge file.'}
    $entries=@();$seen=@{}
    if ($null -ne $data.entries) {
        $items=@($data.entries)
        if ($items.Count -gt 200) {throw 'Personal knowledge limit reached.'}
        foreach($e in $items) {
            if ($e.key -isnot [string] -or $e.value -isnot [string] -or $e.category -cnotin @('preference','interest','goal','fact','style','correction','lesson') -or $e.source -cne 'user-confirmed') {throw 'Invalid personal knowledge entry.'}
            $key=Get-EmmaKnowledgeKey $e.key
            $value=$e.value.Trim()
            if (-not $key -or $seen.ContainsKey($key) -or $value.Length -lt 1 -or $value.Length -gt 400 -or $value -match '[\x00-\x1f\x7f]') {throw 'Invalid personal knowledge content.'}
            $date=[DateTimeOffset]::MinValue
            if (-not [DateTimeOffset]::TryParse([string]$e.updated,[ref]$date)) {throw 'Invalid knowledge timestamp.'}
            $seen[$key]=$true
            $entries+=@([pscustomobject]@{key=$key;value=$value;category=[string]$e.category;updated=$date.ToUniversalTime().ToString('o');source='user-confirmed'})
        }
    }
    return [pscustomobject]@{version=1;entries=$entries}
}
function Read-EmmaKnowledge {
    $path=Get-CompanionAuxPath 'personal-knowledge.json'
    if (-not [IO.File]::Exists($path)) {return (New-EmmaKnowledge)}
    if ((Get-Item -LiteralPath $path).Length -gt 524288) {throw 'Personal knowledge exceeds its file limit.'}
    return (Convert-EmmaKnowledge ([IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop))
}
function Write-EmmaLocalJson([string]$name,$data) {
    if ($name -cnotin @('personal-knowledge.json','performance-totals.json','online-preferences.json','web-phrases.json','document-library.json')) {throw 'Unsupported local record.'}
    $path=Get-CompanionAuxPath $name
    $folder=Split-Path -Parent $path
    if (-not [IO.Directory]::Exists($folder)) {[void][IO.Directory]::CreateDirectory($folder)}
    $path=Get-CompanionAuxPath $name
    $tmp=Join-Path $folder ('record-'+[guid]::NewGuid().ToString('N')+'.tmp')
    try {
        [IO.File]::WriteAllText($tmp,($data | ConvertTo-Json -Depth 6),[Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($path)) {[IO.File]::Replace($tmp,$path,($tmp+'.bak'));[IO.File]::Delete($tmp+'.bak')}else{[IO.File]::Move($tmp,$path)}
    }finally{if([IO.File]::Exists($tmp)){[IO.File]::Delete($tmp)}}
}
function Write-EmmaKnowledge($data) {Write-EmmaLocalJson 'personal-knowledge.json' (Convert-EmmaKnowledge $data)}
function Set-EmmaKnowledgeEntry($data,[string]$key,[string]$value,[string]$category,[DateTimeOffset]$now=[DateTimeOffset]::UtcNow) {
    $clean=Convert-EmmaKnowledge $data
    $canonical=Get-EmmaKnowledgeKey $key
    if (-not $canonical -or $category -cnotin @('preference','interest','goal','fact','style','correction','lesson') -or $value.Trim().Length -lt 1 -or $value.Length -gt 400 -or $value -match '[\x00-\x1f\x7f]') {throw 'Invalid approved knowledge entry.'}
    $entries=@($clean.entries | Where-Object {$_.key -cne $canonical})
    $entries+=@([pscustomobject]@{key=$canonical;value=$value.Trim();category=$category;updated=$now.ToUniversalTime().ToString('o');source='user-confirmed'})
    return (Convert-EmmaKnowledge ([pscustomobject]@{version=1;entries=$entries}))
}
function Remove-EmmaKnowledgeEntry($data,[string]$key) {
    $clean=Convert-EmmaKnowledge $data
    $canonical=Get-EmmaKnowledgeKey $key
    if (-not $canonical) {throw 'Invalid knowledge key.'}
    return [pscustomobject]@{version=1;entries=@($clean.entries | Where-Object {$_.key -cne $canonical})}
}
function Get-EmmaKnowledgeCommand([string]$message) {
    $text=$message.Trim() -replace '(?i)^emma[,\s]+',''
    $category='';$key='';$value=''
    if ($text -match '(?i)^forget knowledge\s*:\s*(.+)$') {
        $key=Get-EmmaKnowledgeKey $Matches[1]
        $action=if($key){'Remove'}else{'Invalid'}
        return [pscustomobject]@{Action=$action;Key=$key;Value='';Category=''}
    }
    if ($text -match '(?i)^(?:teach|remember lesson)\s*:\s*([^=]+)=(.+)$') {
        $category='lesson';$rawKey=$Matches[1];$value=$Matches[2].Trim();$key=Get-EmmaKnowledgeKey $rawKey
    } elseif ($text -match '(?i)^teach lesson\s+([^=]{2,64}?)\s+equals\s+(.+)$') {
        $category='lesson';$rawKey=$Matches[1];$value=$Matches[2].Trim();$key=Get-EmmaKnowledgeKey $rawKey
    } elseif ($text -match '(?i)^(?:teach|remember lesson)\b') {
        return [pscustomobject]@{Action='Invalid';Key='';Value='';Category=''}
    } elseif ($text -match '(?i)^remember\s+(preference|interest|goal|fact|style|correction)\s*:\s*([^=]+)=(.+)$') {
        $category=$Matches[1].ToLowerInvariant();$rawKey=$Matches[2];$value=$Matches[3].Trim();$key=Get-EmmaKnowledgeKey $rawKey
    } elseif ($text -match '(?i)^correction\s*:\s*([^=]+)=(.+)$') {
        $category='correction';$rawKey=$Matches[1];$value=$Matches[2].Trim();$key=Get-EmmaKnowledgeKey $rawKey
    } elseif ($text -match '(?i)^(remember that|correction:)\s+my\s+([\p{L}\p{Nd} _-]{2,64})\s+is\s+(.+)$') {
        $verb=$Matches[1];$rawKey=$Matches[2];$value=$Matches[3].Trim()
        $category=if($verb -match '^correction'){'correction'}elseif($rawKey -match '(?i)favou?rite'){'preference'}else{'fact'}
        $key=Get-EmmaKnowledgeKey $rawKey
    } elseif ($text -match '(?i)^remember\s+(?:preference|interest|goal|fact|style|correction)\s*:') {
        return [pscustomobject]@{Action='Invalid';Key='';Value='';Category=''}
    } else {return $null}
    $valid=($key -and $value.Length -ge 1 -and $value.Length -le 400 -and $value -notmatch '[\x00-\x1f\x7f]')
    $action=if($valid){'Set'}else{'Invalid'}
    return [pscustomobject]@{Action=$action;Key=$key;Value=$value;Category=$category}
}
# People rarely reuse the exact wording they stored: "preferred" for a saved "preference",
# or "teas" for "tea". Matching on the shared word stem lets those line up without lowering the
# score threshold that keeps unrelated entries out of the conversation.
function Test-EmmaWordMatch([string]$left,[string]$right) {
    if ([string]::IsNullOrEmpty($left) -or [string]::IsNullOrEmpty($right)) {return $false}
    $a=$left.ToLowerInvariant();$b=$right.ToLowerInvariant()
    if ($a -ceq $b) {return $true}
    if ($a.Length -ge 4 -and $a.EndsWith('s') -and $a.Substring(0,$a.Length-1) -ceq $b) {return $true}
    if ($b.Length -ge 4 -and $b.EndsWith('s') -and $b.Substring(0,$b.Length-1) -ceq $a) {return $true}
    $short=[Math]::Min($a.Length,$b.Length)
    if ($short -lt 5) {return $false}
    $i=0
    while($i -lt $short -and $a[$i] -ceq $b[$i]) {$i++}
    return ($i -ge 5)
}
# A pointed question names what it is about ("do I like tea"), which can be answered from a saved
# entry even when the relevance score was too low to hand that entry over. The subject word is
# looked for across everything saved, so only a genuinely unrecorded thing is turned away.
function Test-EmmaPreferenceSubjectHeld($data,[string]$question) {
    $generic=@('like','love','prefer','preferred','preference','favourite','favorite','enjoy','favour','favor','want','else','thing','things','kind','sort','type','even','actually','really')
    $words=@(Get-MemoryWords $question | Where-Object {$_ -notin $generic})
    if ($words.Count -eq 0) {return $true}
    $blob=((@($data.entries) | ForEach-Object {([string]$_.key+' '+[string]$_.value)}) -join ' ').ToLowerInvariant()
    # Words are compared with the same stemming recall uses, so "secondary" finds a saved
    # "second preference" rather than being treated as a subject that was never recorded.
    $blobWords=@($blob -split '[^a-z0-9'']+' | Where-Object {$_})
    foreach($w in $words) {foreach($b in $blobWords) {if (Test-EmmaWordMatch $w $b) {return $true}}}
    return $false
}
function Find-EmmaKnowledgeContext($data,[string]$query,[bool]$includeStyle=$true,[bool]$allowPersonal=$true) {
    $clean=Convert-EmmaKnowledge $data
    $words=@(Get-MemoryWords $query)
    $personalOverview=$query -match '(?i)\b(?:what do you know about me|what have you learned about me|what do you remember about me)\b'
    $preferenceOverview=$query -match '(?i)\b(?:what|which) (?:else )?(?:do|did) i (?:like|love|prefer|enjoy|favou?r)\b|\bwhat are my (?:preferences|likes|favou?rites)\b'
    # Asked about one named taste, a saved entry that names it back is the answer even when the
    # wording of the question shares no key with it: "do I like tea" against "Yorkshire Tea".
    $pointedPreference=$query -match '(?i)\b(?:what|which) (?:is|are|was|were) my (?:\w+ )?(?:favou?rite|preferred|preference)\b|\bdo i (?:like|love|prefer|enjoy|favou?r)\b|\bwhat \w+ do i (?:like|love|prefer|enjoy|favou?r)\b'
    # A question about a saved taste answered with the style note attached produced remarks about
    # her own answering instructions, offered as though they were the person's preferences.
    $preferenceAsk=$preferenceOverview -or $pointedPreference -or ($query -match '(?i)\bwhat (?:other|else) (?:\w+ ){1,3}do i (?:like|love|prefer|enjoy|favou?r)\b')
    $ranked=@()
    foreach($entry in $clean.entries) {
        if ($entry.category -eq 'lesson') {continue}
        if ($preferenceAsk -and $entry.category -eq 'style') {continue}
        if ((-not $allowPersonal -and $entry.category -ne 'style') -or (-not $includeStyle -and $entry.category -eq 'style')) {continue}
        $score=0
        $keys=@(Get-MemoryWords $entry.key)
        $values=@(Get-MemoryWords $entry.value)
        foreach($word in $words) {
            $keyHit=$false
            foreach($k in $keys) {if (Test-EmmaWordMatch $word $k) {$keyHit=$true;break}}
            if ($keyHit) {$score+=4;continue}
            $valuePoints=if ($pointedPreference) {2} else {1}
            foreach($v in $values) {if (Test-EmmaWordMatch $word $v) {$score+=$valuePoints;break}}
        }
        if ($personalOverview) {$score+=4}
        # Asked what they like in general, every taste held is relevant even though the wording
        # names none of them, which is why such a question used to reach her carrying nothing.
        if ($preferenceOverview -and $entry.category -notin @('style','lesson')) {$score+=4}
        if ($includeStyle -and $entry.category -eq 'style') {$score+=2}
        if ($score -lt 2) {continue}
        $ranked+=@([pscustomobject]@{score=$score;entry=$entry;updated=$entry.updated})
    }
    $lines=@()
    foreach($hit in @($ranked | Sort-Object @{Expression='score';Descending=$true},@{Expression='updated';Descending=$true} | Select-Object -First 5)) {
        $e=$hit.entry
        $line=$e.category+' | '+$e.key+' = '+$e.value+' | confirmed '+$e.updated.Substring(0,10)
        if ((($lines -join "`n").Length+$line.Length+1) -gt 1400) {break}
        $lines+=@($line)
    }
    return ($lines -join "`n")
}

# Three most relevant user-approved methods are recalled, latest wins ties.
# Teaching notes never enter public request plans or factual evidence.
function Find-EmmaLessonContext($data,[string]$query) {
    $clean=Convert-EmmaKnowledge $data
    $words=@(Get-MemoryWords $query)
    $ranked=@()
    foreach($entry in @($clean.entries | Where-Object {$_.category -eq 'lesson'})) {
        $score=0;$keys=@(Get-MemoryWords $entry.key);$values=@(Get-MemoryWords $entry.value)
        foreach($word in $words) {if($word -in $keys){$score+=4}elseif($word -in $values){$score++}}
        $ranked+=@([pscustomobject]@{entry=$entry;score=$score;updated=$entry.updated})
    }
    $lines=@()
    foreach($hit in @($ranked | Sort-Object @{Expression='score';Descending=$true},@{Expression='updated';Descending=$true} | Select-Object -First 3)) {
        $line=$hit.entry.key+': '+$hit.entry.value
        if ((($lines -join "`n").Length+$line.Length+1) -gt 1000) {continue}
        $lines+=@($line)
    }
    return ($lines -join "`n")
}
# A correction captured from the feedback buttons becomes a learning note, the same
# kind of user-approved guidance she already recalls. The question is folded into the
# value so the note carries its own context and can be judged relevant or not.
function Format-EmmaCorrectionQuestion([string]$question) {
    $q=($question -replace '[\x00-\x1f\x7f]',' ')
    $q=($q -replace '\s+',' ').Trim()
    if ($q.Length -gt 70) {
        $cut=$q.Substring(0,70)
        $space=$cut.LastIndexOf(' ')
        if ($space -gt 30) {$cut=$cut.Substring(0,$space)}
        $q=$cut.Trim()+'...'
    }
    return $q
}
function Get-EmmaCorrectionKey([string]$question) {
    $clean=$question -replace '[^\p{L}\p{Nd} _-]',' '
    $clean=($clean -replace '\s+',' ').Trim()
    if ($clean.Length -gt 60) {
        $cut=$clean.Substring(0,60)
        $space=$cut.LastIndexOf(' ')
        if ($space -gt 20) {$cut=$cut.Substring(0,$space)}
        $clean=$cut.Trim()
    }
    if ($clean.Length -lt 2) {return ''}
    if ($clean -notmatch '^[\p{L}\p{Nd}]') {$clean=('topic '+$clean)}
    if ($clean.Length -gt 64) {$clean=$clean.Substring(0,64)}
    return $clean
}
function Save-EmmaCorrectionNote([string]$question,[string]$note) {
    $clean=$note -replace '[\x00-\x1f\x7f]',' '
    $clean=($clean -replace '\s+',' ').Trim()
    if ($clean.Length -lt 4) {throw 'Describe the better answer in at least a few words.'}
    if ($clean.Length -gt 300) {throw 'Keep the correction to 300 characters or fewer.'}
    $label=Format-EmmaCorrectionQuestion $question
    if ([string]::IsNullOrWhiteSpace($label)) {throw 'The question being corrected is unavailable.'}
    $value=('When asked about "'+$label+'", '+$clean).Trim()
    if ($value.Length -gt 400) {throw 'That correction is too long to store.'}
    $data=Read-EmmaKnowledge
    $key=Get-EmmaKnowledgeKey (Get-EmmaCorrectionKey $question)
    if (-not $key) {$key=Get-EmmaKnowledgeKey ('feedback lesson '+[DateTimeOffset]::UtcNow.ToString('yyyy-MM-dd'))}
    if (-not $key) {throw 'That correction cannot be stored under a safe key.'}
    $next=Set-EmmaKnowledgeEntry $data $key $value 'lesson'
    Write-EmmaKnowledge $next
    return [pscustomobject]@{Key=$key;Value=$value}
}
function Format-EmmaKnowledge($data) {
    $clean=Convert-EmmaKnowledge $data
    $lines=@('USER-CONFIRMED KNOWLEDGE AND LEARNING GUIDANCE','The current value for each key replaces the old one. Older chat/profile copies may remain until separately deleted.','')
    foreach($e in @($clean.entries | Sort-Object key)) {$lines+=@(($e.category+' | '+$e.key+' = '+$e.value),('Confirmed: '+$e.updated),'')}
    if (-not $clean.entries.Count) {$lines+='No structured entries yet. Existing free-form notes and archive are unchanged.'}
    return ($lines -join [Environment]::NewLine)
}
# Aggregate performance contains counts and milliseconds only, no messages,
# query terms, URLs, names, model output, audio or credentials.
function Get-EmmaMetricFields {return @('Completed','Failed','Discarded','Research','Critical','Knowledge','ReplyMs','Helpful','NeedsCorrection')}
function New-EmmaMetrics {
    $o=[ordered]@{version=1}
    foreach($key in (Get-EmmaMetricFields)) {$o[$key]=[long]0}
    return [pscustomobject]$o
}
function Convert-EmmaMetrics($data) {
    if ($null -eq $data -or $data.version -ne 1) {throw 'Invalid performance totals.'}
    $result=New-EmmaMetrics
    foreach($key in (Get-EmmaMetricFields)) {
        $v=$data.$key
        if ($null -eq $v -or $v -is [string] -or $v -is [bool] -or $v -isnot [ValueType] -or $v -lt 0 -or $v -gt 1000000000000 -or [math]::Floor([double]$v) -ne [double]$v) {throw 'Invalid numeric performance total.'}
        $result.$key=[long]$v
    }
    return $result
}
function Add-EmmaMetrics($baseline,$session,$alreadySaved) {
    $result=Convert-EmmaMetrics $baseline
    $current=Convert-EmmaMetrics $session
    $old=Convert-EmmaMetrics $alreadySaved
    foreach($key in (Get-EmmaMetricFields)) {
        if ($current.$key -lt $old.$key) {throw 'Invalid session metric delta.'}
        $result.$key+=$current.$key-$old.$key
    }
    return (Convert-EmmaMetrics $result)
}
function Read-EmmaMetrics {
    $path=Get-CompanionAuxPath 'performance-totals.json'
    if (-not [IO.File]::Exists($path)) {return (New-EmmaMetrics)}
    if ((Get-Item -LiteralPath $path).Length -gt 8192) {throw 'Performance totals too large.'}
    return (Convert-EmmaMetrics ([IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop))
}
function Write-EmmaMetrics($data) {Write-EmmaLocalJson 'performance-totals.json' (Convert-EmmaMetrics $data)}
function Format-EmmaMetrics($data,[string]$label) {
    $d=Convert-EmmaMetrics $data
    $average=if($d.Completed){[math]::Round($d.ReplyMs/1000.0/$d.Completed,2).ToString()+' s'}else{'not measured'}
    return (@($label,('Completed model/diagnostic replies: '+$d.Completed),('Failed: '+$d.Failed+' | interrupted/discarded: '+$d.Discarded),
       ('Research/page replies: '+$d.Research+' | critical online reviews: '+$d.Critical),
       ('Replies with structured memory context supplied: '+$d.Knowledge),
       ('Mean completed reply processing time, mixed modes: '+$average),
       ('User rated helpful: '+$d.Helpful+' | needs correction: '+$d.NeedsCorrection),'Ratings are subjective feedback, not independently measured accuracy.') -join [Environment]::NewLine)
}

# A separate, local-only network preference. Invalid settings fail closed.
function Read-EmmaAutoResearchPreference {
    $path=Get-CompanionAuxPath 'online-preferences.json'
    if (-not [IO.File]::Exists($path)) {return $true}
    if ((Get-Item -LiteralPath $path).Length -gt 1024) {throw 'Invalid online preference size.'}
    $data=[IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop
    if ($data.version -ne 1 -or $data.autoPublicResearch -isnot [bool]) {throw 'Invalid online preference.'}
    return [bool]$data.autoPublicResearch
}
function Write-EmmaAutoResearchPreference([bool]$enabled) {
    Write-EmmaLocalJson 'online-preferences.json' ([pscustomobject]@{version=1;autoPublicResearch=$enabled})
}

function Read-EmmaPhraseText {
    $path=Get-CompanionAuxPath 'web-phrases.json'
    if (-not [IO.File]::Exists($path)) {return ''}
    if ((Get-Item -LiteralPath $path).Length -gt 80000) {throw 'Phrase settings exceed their file limit.'}
    $data=[IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop
    if ($data.version -ne 1 -or $data.text -isnot [string]) {throw 'Invalid phrase settings.'}
    [void](Convert-EmmaPhraseRules $data.text)
    return $data.text
}
function Write-EmmaPhraseText([string]$text) {
    [void](Convert-EmmaPhraseRules $text)
    Write-EmmaLocalJson 'web-phrases.json' ([pscustomobject]@{version=1;text=$text})
}

# Documents are explicitly imported and stored locally. No program, macro or link is executed.
function New-EmmaDocumentLibrary {return [pscustomobject]@{version=1;documents=@()}}
function Convert-EmmaDocumentLibrary($data) {
    if ($null -eq $data -or $data.version -ne 1) {throw 'Invalid document library.'}
    $docs=@();$seen=@{};$total=0
    foreach($d in @($data.documents)) {
        if ($null -eq $d) {throw 'Invalid document entry.'}
        if ($d.id -isnot [string] -or $d.id -notmatch '^[a-f0-9]{32}$' -or $seen.ContainsKey($d.id) -or $d.name -isnot [string] -or $d.name.Length -lt 1 -or $d.name.Length -gt 180 -or $d.name -match '[\\/:\x00-\x1f\x7f]' -or $d.text -isnot [string] -or [string]::IsNullOrWhiteSpace($d.text) -or $d.text.Length -gt 60000 -or $d.text -match '[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]') {throw 'Invalid document record.'}
        $seen[$d.id]=$true;$total+=$d.text.Length
        if ($total -gt 600000 -or $docs.Count -ge 20) {throw 'Library limit: 20 documents and 600,000 total characters.'}
        $docs+=@([pscustomobject]@{id=$d.id;name=$d.name;text=$d.text})
    }
    return [pscustomobject]@{version=1;documents=$docs}
}
function Read-EmmaDocumentLibrary {
    $path=Get-CompanionAuxPath 'document-library.json'
    if (-not [IO.File]::Exists($path)) {return (New-EmmaDocumentLibrary)}
    if ((Get-Item -LiteralPath $path).Length -gt 5000000) {throw 'Document library file exceeds safe limit.'}
    return (Convert-EmmaDocumentLibrary ([IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop))
}
function Write-EmmaDocumentLibrary($data) {Write-EmmaLocalJson 'document-library.json' (Convert-EmmaDocumentLibrary $data)}
function Add-EmmaDocument($data,[string]$name,[string]$text) {
    $clean=Convert-EmmaDocumentLibrary $data
    $clean.documents=@($clean.documents)+@([pscustomobject]@{id=[guid]::NewGuid().ToString('N');name=$name;text=$text})
    return (Convert-EmmaDocumentLibrary $clean)
}
function Import-EmmaDocument([string]$path) {
    $item=Get-Item -LiteralPath $path -Force
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $item.Length -gt 240000 -or $item.Extension -notin @('.txt','.md','.csv','.json','.ps1','.py','.js','.ts','.html','.xml','.ini','.log','.sql')) {throw 'Choose a local plain-text document under 240 KB; no binary, link, PDF or Office document.'}
    $encoding=[Text.UTF8Encoding]::new($false,$true)
    $text=[IO.File]::ReadAllText($item.FullName,$encoding)
    return (Add-EmmaDocument (Read-EmmaDocumentLibrary) $item.Name $text)
}
function Remove-EmmaDocument($data,[string]$id) {
    $clean=Convert-EmmaDocumentLibrary $data
    if ($id -notmatch '^[a-f0-9]{32}$') {throw 'Invalid document ID.'}
    $clean.documents=@($clean.documents | Where-Object {$_.id -cne $id})
    return $clean
}
function Find-EmmaDocumentContext($data,[string]$query,[bool]$explicit=$false) {
    $clean=Convert-EmmaDocumentLibrary $data
    $words=@(Get-MemoryWords $query | Where-Object {$_ -notin @('library','documents','document','knowledge','base','consult','search','file','files')})
    if (-not $words.Count) {return ''}
    $hits=@()
    foreach($d in $clean.documents) {
        for($offset=0;$offset -lt $d.text.Length;$offset+=600) {
            $chunk=$d.text.Substring($offset,[Math]::Min(900,$d.text.Length-$offset))
            $tokens=@(Get-MemoryWords ($d.name+' '+$chunk))
            $matches=@($words | Where-Object {$_ -in $tokens})
            $minimum=if($explicit -or $words.Count -eq 1){1}else{2}
            if ($matches.Count -lt $minimum) {continue}
            $score=$matches.Count*4
            foreach($word in $matches){if ($word -match '^[a-z0-9]+$' -and $d.name -match [regex]::Escape($word)){$score+=2}}
            $hits+=@([pscustomobject]@{Name=$d.name;Id=$d.id;Offset=$offset;Score=$score;Text=$chunk})
        }
    }
    $out=@();$seen=@{};$count=0
    foreach($hit in @($hits | Sort-Object Score -Descending)) {
        if ($seen.ContainsKey($hit.Id)) {continue}
        $seen[$hit.Id]=$true;$count++
        $excerpt=($hit.Text -replace '[\p{C}\s]+',' ').Trim()
        $excerpt=$excerpt.Substring(0,[Math]::Min(440,$excerpt.Length))
        $entry='[L'+$count+'] '+$hit.Name+' (character '+$hit.Offset+') | '+$excerpt
        if ((($out -join "`n").Length+$entry.Length+1) -gt 1850) {break}
        $out+=@($entry)
        if ($count -ge 3) {break}
    }
    return ($out -join "`n")
}
