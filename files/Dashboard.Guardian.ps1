# Fixed, read-only local Windows evidence collection. No remediation, tools from AI, or remote requests.
function Test-GuardianRequest([string]$message) {
    return ($message.Trim() -match '(?i)^(?:emma[ ,]+)?(?:please\s+)?(?:assess|check|audit)\s+(?:(?:my|this|the)\s+)?(?:computer(?:''s)?|pc(?:''s)?|windows)\s+(?:security|security status)(?:\s+please)?[.!?]?$')
}
function New-GuardianRow([string]$name,[string]$status,[string]$evidence,[string]$source,[string]$meaning) {
    [pscustomobject]@{Name=$name;Status=$status;Evidence=$evidence;Source=$source;Meaning=$meaning}
}
function Convert-GuardianBool($value,[string]$name,[string]$source,[string]$falseMeaning) {
    if ($value -isnot [bool]) {return (New-GuardianRow $name 'UNKNOWN' 'Not reported' $source 'Check the source directly; missing data is not a pass.')}
    if ($value) {return (New-GuardianRow $name 'OBSERVED' 'Enabled' $source 'Reported enabled at collection time; not a guarantee of protection.')}
    New-GuardianRow $name 'REVIEW' 'Disabled' $source $falseMeaning
}
function Test-RestartRequest([string]$message) {
    return ($message.Trim() -match '(?i)^(?:emma[ ,]+)?(?:please\s+)?(?:(?:investigate|analyse|analyze|check|explain)\s+(?:(?:my|the|recent|unexpected)\s+)*(?:restarts|restart events|shutdowns|shutdown events|unexpected restarts)|how many (?:unexpected )?(?:restart|shutdown) incidents(?: do (?:we|the logs) (?:suggest|show))?)(?:\s+please)?[.!?]?$')
}
# Records are grouped by the host, never by generated text. Pairs are a transparent heuristic, not an incident-root-cause detector.
function Convert-RestartCorrelation($events,[bool]$limited=$false) {
    $rows=@();$index=0
    foreach($e in @($events)) {
        if ($null -eq $e -or $e.TimeCreated -isnot [datetime]) {continue}
        $id=[int]$e.Id;$provider=[string]$e.ProviderName
        if (-not (($id -eq 41 -and $provider -ieq 'Microsoft-Windows-Kernel-Power') -or ($id -in @(6006,6008) -and $provider -ieq 'EventLog') -or ($id -eq 1074 -and $provider -ieq 'User32') -or ($id -eq 1001 -and $provider -in @('Microsoft-Windows-WER-SystemErrorReporting','BugCheck','WER-SystemErrorReporting')))) {continue}
        $index++
        $code='Not reported';$button='Not reported'
        if ($id -eq 41) {
            try {
                $xml=[xml]$e.ToXml()
                foreach($d in @($xml.Event.EventData.Data)) {
                    if ($d.Name -eq 'BugcheckCode' -and $null -ne $d.'#text') {$code=[string]$d.'#text'}
                    if ($d.Name -eq 'PowerButtonTimestamp' -and $null -ne $d.'#text') {$button=[string]$d.'#text'}
                }
            } catch {}
        }
        $rows+=[pscustomobject]@{Index=$index;RecordId=[string]$e.RecordId;Time=$e.TimeCreated;Id=$id;Provider=$provider;Bugcheck=$code;PowerButton=$button;Raw=$e}
    }
    $a=@($rows | Where-Object {$_.Id -eq 41});$b=@($rows | Where-Object {$_.Id -eq 6008})
    $candidates=@()
    foreach($x in $a) {foreach($y in $b) {
        $gap=[math]::Abs(($x.Time-$y.Time).TotalSeconds)
        if ($gap -le 120) {$candidates+=[pscustomobject]@{Left=$x;Right=$y;Gap=$gap}}
    }}
    $usedA=@{};$usedB=@{};$pairs=@()
    foreach($c in @($candidates | Sort-Object Gap,@{Expression={$_.Left.Time}},@{Expression={$_.Right.Time}})) {
        if ($usedA.ContainsKey($c.Left.Index) -or $usedB.ContainsKey($c.Right.Index)) {continue}
        $usedA[$c.Left.Index]=$true;$usedB[$c.Right.Index]=$true;$pairs+=$c
    }
    $unpaired=@($a | Where-Object {-not $usedA.ContainsKey($_.Index)})+@($b | Where-Object {-not $usedB.ContainsKey($_.Index)})
    [pscustomobject]@{Available=$true;Limited=$limited;Rows=@($rows | Sort-Object Time -Descending);UnexpectedRecords=($a.Count+$b.Count);Pairs=@($pairs | Sort-Object @{Expression={$_.Left.Time}} -Descending);Unpaired=@($unpaired)}
}
function Get-RestartCorrelation {
    try {
        $events=@(Get-WinEvent -FilterHashtable @{LogName='System';ID=41,6008,6006,1074,1001;StartTime=(Get-Date).AddDays(-7)} -MaxEvents 100 -ErrorAction Stop)
        return (Convert-RestartCorrelation $events ($events.Count -ge 100))
    } catch {
        if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') {return (Convert-RestartCorrelation @() $false)}
        return [pscustomobject]@{Available=$false;Limited=$false;Rows=@();UnexpectedRecords=$null;Pairs=@();Unpaired=@()}
    }
}
function Format-RestartSummary($r) {
    if (-not $r.Available) {return 'Restart event history was unavailable; no count or cause can be established.'}
    $text='In the returned records: '+$r.UnexpectedRecords+' unexpected-shutdown markers, '+$r.Pairs.Count+' probable paired reboot incidents, '+$r.Unpaired.Count+' unpaired markers. '
    if ($r.Limited) {$text+='The 100-record limit was reached, so this is not a complete seven-day count. '}
    if ($r.Unpaired.Count) {$text+='Unpaired markers may represent additional or incomplete observations. '}
    return ($text+'Root cause remains undetermined. A zero bugcheck code means no stop code was recorded, not proof of power loss or no crash.')
}
function Format-RestartEvidence($r) {
    $lines=@('RESTART INVESTIGATION - WINDOWS SYSTEM LOG',('Collected: '+(Get-Date).ToString('o')),'Window: past seven days; up to 100 records; provider-filtered.','Pair method: closest one-to-one Kernel-Power 41 and EventLog 6008 within 120 seconds, representing a probable related reboot, not proven incident identity.','', (Format-RestartSummary $r),'')
    if ($r.Available) {
        $i=0
        foreach($p in $r.Pairs) {
            $i++
            $lines+=('Pair '+$i+': event 41 at '+$p.Left.Time.ToString('yyyy-MM-dd HH:mm:ss')+' (record '+$p.Left.RecordId+'); event 6008 at '+$p.Right.Time.ToString('yyyy-MM-dd HH:mm:ss')+' (record '+$p.Right.RecordId+'); gap '+[math]::Round($p.Gap,1)+' sec; BugcheckCode='+$p.Left.Bugcheck+'; PowerButtonTimestamp='+$p.Left.PowerButton)
        }
        foreach($u in $r.Unpaired) {$lines+=('UNPAIRED: '+$u.Time.ToString('yyyy-MM-dd HH:mm:ss')+' id '+$u.Id+' record '+$u.RecordId)}
        $lines+=@('','Complete returned, provider-filtered timeline:')
        foreach($e in $r.Rows) {$lines+=($e.Time.ToString('yyyy-MM-dd HH:mm:ss')+' | '+$e.Id+' | '+$e.Provider+' | record '+$e.RecordId+' | BugcheckCode='+$e.Bugcheck)}
    }
    $lines+=@('','Interpretation: 41 is recorded at startup after an improper shutdown; 6008 marks an unexpected prior shutdown; 6006 is an orderly Event Log shutdown; 1074 is a shutdown/restart request; 1001 from a bugcheck provider is crash-report evidence. Recorded event times are not necessarily the actual power-loss times. None alone proves an intrusion.','Next evidence: correlate preceding System/Application warnings, crash dump availability and relevant hardware/power observations. Do not assume cause.')
    return ($lines -join [Environment]::NewLine)
}
# Detailed read-only correlation. Missing/ambiguous data remains unknown.
function Get-EventFields($event) {
    $fields=[ordered]@{}
    try {
        foreach($d in @(([xml]$event.ToXml()).Event.EventData.Data)) {
            if ($d -and $d.Name) {$fields[[string]$d.Name]=[string]$d.'#text'}
        }
    } catch {}
    return $fields
}
function Convert-BootStatus([string]$value) {
    [uint32]$n=0
    if ([uint32]::TryParse($value,[ref]$n)) {return ('0x{0:X8}' -f $n)}
    return 'Not reported'
}
function Get-ReportedShutdown($event) {
    # EventLog 6008 insertion strings are the reported local time and date.
    # Fall back to unknown rather than guessing when parsing fails.
    try {
        if ($event.Id -ne 6008 -or $event.ProviderName -ne 'EventLog') {return $null}
        $values=@($event.Properties)
        if ($values.Count -lt 2) {return $null}
        $time=([string]$values[0].Value) -replace '[\u200e\u200f\u202a-\u202e]',''
        $date=([string]$values[1].Value) -replace '[\u200e\u200f\u202a-\u202e]',''
        [datetime]$stamp=[datetime]::MinValue
        if ([datetime]::TryParse(($date+' '+$time),[Globalization.CultureInfo]::CurrentCulture,[Globalization.DateTimeStyles]::AllowWhiteSpaces,[ref]$stamp)) {
            if ($stamp -le $event.TimeCreated -and $stamp -ge $event.TimeCreated.AddDays(-7)) {return $stamp}
        }
    } catch {}
    return $null
}
function Get-BoundedRestartEvents([string]$log,[datetime]$start,[datetime]$end) {
    try {
        $events=@(Get-WinEvent -FilterHashtable @{LogName=$log;StartTime=$start;EndTime=$end} -MaxEvents 500 -ErrorAction Stop)
        return [pscustomobject]@{Available=$true;Limited=($events.Count -ge 500);Events=$events}
    } catch {
        $empty=$_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*'
        return [pscustomobject]@{Available=$empty;Limited=$false;Events=@()}
    }
}
function Get-RestartEventLine($e) {
    $msg=''
    try {$msg=([string]$e.Message -replace '\s+',' ').Trim()} catch {}
    if ($msg.Length -gt 280) {$msg=$msg.Substring(0,280)+'...'}
    return ($e.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss')+' | '+$e.ProviderName+' '+$e.Id+' | record '+$e.RecordId+' | '+$msg)
}
function Resolve-RestartDetail($pair,$system,$application,$reported) {
    $fields=Get-EventFields $pair.Left.Raw
    $hex=Convert-BootStatus ([string]$fields['BootAppStatus'])
    $boot=@($system.Events | Where-Object {$_.ProviderName -eq 'Microsoft-Windows-Kernel-General' -and $_.Id -eq 12 -and [math]::Abs(($_.TimeCreated-$pair.Left.Time).TotalSeconds) -le 120} | Sort-Object @{Expression={[math]::Abs(($_.TimeCreated-$pair.Left.Time).TotalSeconds)}} | Select-Object -First 1)
    $prior=@()
    if ($boot.Count) {
        $prior=@($system.Events | Where-Object {$_.TimeCreated -lt $boot[0].TimeCreated -and [long]$_.RecordId -lt [long]$boot[0].RecordId} | Sort-Object RecordId -Descending | Select-Object -First 1)
    }
    $conflict=($null -ne $reported -and $prior.Count -gt 0 -and $prior[0].TimeCreated -gt $reported)
    $fast=@($system.Events | Where-Object {$_.ProviderName -eq 'Microsoft-Windows-Kernel-Boot' -and $_.Id -eq 29 -and [math]::Abs(($_.TimeCreated-$pair.Left.Time).TotalSeconds) -le 120})
    $match=$false
    if ($hex -ne 'Not reported' -and $hex -ne '0x00000000') {
        foreach($e in $fast) {try {if ([string]$e.Message -match ('(?i)\b'+[regex]::Escape($hex)+'\b')) {$match=$true}} catch {}}
    }
    $power=@($system.Events | Where-Object {($_.ProviderName -eq 'Microsoft-Windows-Kernel-Power' -and $_.Id -in @(42,107,109,506,507)) -or ($_.ProviderName -eq 'Microsoft-Windows-Power-Troubleshooter' -and $_.Id -eq 1) -or ($_.ProviderName -eq 'Microsoft-Windows-Kernel-General' -and $_.Id -eq 1)} | Sort-Object TimeCreated -Descending | Select-Object -First 12)
    $appAfter=@()
    if ($null -ne $reported -and $boot.Count) {
        $appAfter=@($application.Events | Where-Object {$_.TimeCreated -gt $reported -and $_.TimeCreated -lt $boot[0].TimeCreated} | Sort-Object TimeCreated -Descending | Select-Object -First 5)
    }
    $warnings=@(@($system.Events)+@($application.Events) | Where-Object {$_.Level -in @(1,2,3) -and $_.TimeCreated -lt $pair.Left.Time} | Sort-Object TimeCreated -Descending | Select-Object -First 10)
    return [pscustomobject]@{Fields=$fields;Hex=$hex;Boot=$boot;Prior=$prior;Conflict=$conflict;Fast=$fast;Match=$match;Power=$power;AppAfter=$appAfter;Warnings=$warnings;Reported=$reported;System=$system;Application=$application}
}
function Format-RestartDetailSummary($d) {
    $lines=@()
    if ($null -ne $d.Reported) {$lines+=('Event 6008 reported prior shutdown: '+$d.Reported.ToString('yyyy-MM-dd HH:mm:ss'))} else {$lines+='Event 6008 prior shutdown timestamp unavailable or unparseable.'}
    if ($d.Boot.Count) {$lines+=('Boot anchor: '+(Get-RestartEventLine $d.Boot[0]))} else {$lines+='No matching Kernel-General 12 boot anchor in returned records.'}
    if ($d.Prior.Count) {$lines+=('Latest returned pre-boot System record: '+(Get-RestartEventLine $d.Prior[0]))}
    if ($d.Conflict) {$lines+='TIMESTAMP CONFLICT: pre-boot System activity is later than the 6008 reported shutdown. Do not assume continuous downtime or exact failure time.'}
    $buttonTime='Not reported'
    [long]$buttonValue=0
    if ([long]::TryParse([string]$d.Fields['PowerButtonTimestamp'],[ref]$buttonValue) -and $buttonValue -gt 0) {
        try {$buttonTime=[datetime]::FromFileTimeUtc($buttonValue).ToString('o')} catch {}
    }
    $lines+=('PowerButtonTimestamp decoded UTC: '+$buttonTime+'; not proof of a long press or cause.')
    $lines+=('BootAppStatus: '+$d.Hex+'; SleepInProgress='+[string]$d.Fields['SleepInProgress']+'; LongPowerButtonPressDetected='+[string]$d.Fields['LongPowerButtonPressDetected']+'; WHEABootErrorCount='+[string]$d.Fields['WHEABootErrorCount']+'. Missing fields are unknown, zero is not proof of no fault.')
    if ($d.Match) {$lines+='BOOT STATUS CORRELATION: identical nonzero hexadecimal status also appears in a nearby Kernel-Boot 29 message; root cause not established.'}
    elseif ($d.Fast.Count) {$lines+='Kernel-Boot 29 observed near reboot; exact status match not established.'}
    if (-not $d.System.Available -or -not $d.Application.Available) {$lines+='One or more detailed logs unavailable.'}
    if ($d.System.Limited -or $d.Application.Limited) {$lines+='Detailed log query capped; timeline may be incomplete.'}
    return ($lines -join [Environment]::NewLine)
}
function Format-RestartDetailRaw($d) {
    $lines=@('Event 41 named XML fields:')
    foreach($key in $d.Fields.Keys) {$lines+=([string]$key+'='+[string]$d.Fields[$key])}
    $lines+='Nearby Kernel-Boot 29:'
    foreach($e in $d.Fast) {$lines+=Get-RestartEventLine $e}
    $lines+='Power transitions and clock-change records in queried interval (not necessarily causal):'
    foreach($e in $d.Power) {$lines+=Get-RestartEventLine $e}
    $lines+='Application records dated between reported shutdown and boot (timestamps may reflect queued records):'
    foreach($e in $d.AppAfter) {$lines+=Get-RestartEventLine $e}
    $lines+='Selected preceding warnings/errors (includes possible boot-stage events):'
    foreach($e in $d.Warnings) {$lines+=Get-RestartEventLine $e}
    return ($lines -join [Environment]::NewLine)
}
function Invoke-RestartInvestigation($speechQueue,$correlation=$null) {
    $watch=[Diagnostics.Stopwatch]::StartNew();$r=$correlation
    if ($null -eq $r) {$r=Get-RestartCorrelation}
    $details=@();$raw=@();$conflicts=0;$matches=0;$i=0
    foreach($p in @($r.Pairs | Select-Object -First 6)) {
        $i++
        $reported=Get-ReportedShutdown $p.Right.Raw
        $start=$p.Left.Time.AddHours(-2);$end=$p.Left.Time.AddMinutes(2)
        $sys=Get-BoundedRestartEvents 'System' $start $end
        $app=Get-BoundedRestartEvents 'Application' $start $end
        $d=Resolve-RestartDetail $p $sys $app $reported
        if ($d.Conflict) {$conflicts++}
        if ($d.Match) {$matches++}
        $details+=('Incident '+$i+' - '+$p.Left.Time.ToString('yyyy-MM-dd HH:mm:ss')+"`r`n"+(Format-RestartDetailSummary $d))
        $raw+=('Incident '+$i+' detail'+"`r`n"+(Format-RestartDetailRaw $d))
    }
    $reply=Format-RestartSummary $r
    if ($i) {$reply+=' Detailed correlation: '+$i+' paired incidents examined, '+$conflicts+' timestamp conflicts and '+$matches+' exact boot-status matches. See Guardian for evidence. These are diagnostic clues, not proof of the original cause.'}
    if ($r.Pairs.Count -gt $i) {$reply+=' Detailed analysis limited to the six newest pairs.'}
    $states='Unavailable'
    try {
        $output=@(& (Join-Path $env:SystemRoot 'System32\powercfg.exe') /a 2>&1)
        if ($LASTEXITCODE -eq 0) {$states=($output -join [Environment]::NewLine)}
    } catch {}
    $report=@('EMMA GUARDIAN 4.0 - AUTOMATED EVIDENCE CORRELATION',('Collected: '+(Get-Date).ToString('o')),$reply,'Detailed window: 2 hours before to 2 minutes after Event 41, maximum 500 records per log per pair; six newest pairs. Event 6008 time parsed using current local culture. No causal claim or intrusion finding.','',($details -join "`r`n`r`n"),'','CURRENT SUPPORTED POWER STATES (not historical configuration):',$states,'',($raw -join "`r`n`r`n"),'',(Format-RestartEvidence $r)) -join [Environment]::NewLine
    if ($null -ne $speechQueue) {$speechQueue.Enqueue($reply)}
    [pscustomobject]@{Model='Guardian 4.0 evidence correlation';Reply=$reply;Seconds=[math]::Round($watch.Elapsed.TotalSeconds,2);Report=$report}
}
function Get-GuardianEvidence {
    $rows=@()
    try {
        $os=Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $rows+=New-GuardianRow 'Windows build' 'OBSERVED' ([string]$os.Caption+' '+[string]$os.Version+' build '+[string]$os.BuildNumber) 'Win32_OperatingSystem' 'Build recorded only; current patch compliance was not verified.'
    } catch {$rows+=New-GuardianRow 'Windows build' 'UNKNOWN' 'Query unavailable' 'Win32_OperatingSystem' 'Version not established.'}
    try {
        $mp=Get-MpComputerStatus -ErrorAction Stop
        $rows+=Convert-GuardianBool $mp.AntivirusEnabled 'Defender antivirus' 'Get-MpComputerStatus.AntivirusEnabled' 'Review Windows Security and any other antivirus provider; Defender may be passive.'
        $rows+=Convert-GuardianBool $mp.RealTimeProtectionEnabled 'Defender real-time protection' 'Get-MpComputerStatus.RealTimeProtectionEnabled' 'Review Windows Security and other antivirus provider status; this is not proof of compromise.'
        $rows+=Convert-GuardianBool $mp.IsTamperProtected 'Defender tamper protection' 'Get-MpComputerStatus.IsTamperProtected' 'Review whether tamper protection should be enabled on this PC.'
        if ($mp.AntivirusSignatureLastUpdated -is [datetime] -and $mp.AntivirusSignatureLastUpdated.Year -gt 2000) {
            $stamp=$mp.AntivirusSignatureLastUpdated
            $age=((Get-Date)-$stamp).TotalDays
            $state=if($age -lt 0){'REVIEW'}elseif($age -gt 7){'REVIEW'}else{'OBSERVED'}
            $rows+=New-GuardianRow 'Defender signature timestamp' $state ($stamp.ToString('yyyy-MM-dd HH:mm:ss')+'; age '+[math]::Round($age,1)+' days') 'Get-MpComputerStatus.AntivirusSignatureLastUpdated' 'Local seven-day review threshold only; does not verify the latest available definitions.'
        } else {$rows+=New-GuardianRow 'Defender signature timestamp' 'UNKNOWN' 'Not reported' 'Get-MpComputerStatus' 'Signature freshness not established.'}
    } catch {$rows+=New-GuardianRow 'Defender status' 'UNKNOWN' 'Query unavailable or access denied' 'Get-MpComputerStatus' 'Other antivirus providers are not assessed. Check Windows Security.'}
    try {
        $profiles=@(Get-NetFirewallProfile -PolicyStore ActiveStore -ErrorAction Stop)
        if (-not $profiles.Count) {throw 'No profiles returned'}
        foreach($p in $profiles) {
            $value=$null
            if ([string]$p.Enabled -eq 'True') {$value=$true} elseif ([string]$p.Enabled -eq 'False') {$value=$false}
            $rows+=Convert-GuardianBool $value ('Windows Firewall '+[string]$p.Name) 'Get-NetFirewallProfile -PolicyStore ActiveStore' 'Review this profile and any alternative firewall; profile may not currently be active.'
        }
    } catch {$rows+=New-GuardianRow 'Windows Firewall profiles' 'UNKNOWN' 'Query unavailable or access denied' 'Get-NetFirewallProfile' 'Firewall configuration not established.'}
    try {
        $detections=@(Get-MpThreatDetection -ErrorAction Stop)
        $recent=@($detections | Where-Object {$_.InitialDetectionTime -is [datetime] -and $_.InitialDetectionTime -ge (Get-Date).AddDays(-7)})
        $status=if($recent.Count -gt 0){'REVIEW'}else{'OBSERVED'}
        $rows+=New-GuardianRow 'Defender detection history' $status ('Records returned: '+$detections.Count+'; dated in past 7 days: '+$recent.Count) 'Get-MpThreatDetection' 'Historical detections may be remediated. Zero records is not proof there was no malware. Inspect protection history for any detections.'
    } catch {$rows+=New-GuardianRow 'Defender detection history' 'UNKNOWN' 'Query unavailable or access denied' 'Get-MpThreatDetection' 'Detection history not established.'}
    $restart=Get-RestartCorrelation
    $status=if(-not $restart.Available){'UNKNOWN'}elseif($restart.UnexpectedRecords -gt 0 -or $restart.Limited){'REVIEW'}else{'OBSERVED'}
    $rows=@(New-GuardianRow 'Recent unexpected restart events' $status (Format-RestartSummary $restart) 'Windows System event IDs 41,6008,6006,1074,1001; bounded past seven days' 'Correlation is a heuristic. Unexpected shutdown is a reliability signal, not proof of intrusion.')+@($rows)

    [pscustomobject]@{Captured=(Get-Date).ToString('o');Rows=@($rows);Restart=$restart}
}
function Format-GuardianEvidence($report) {
    $lines=@('LOCAL WINDOWS SECURITY ASSESSMENT',('Collected: '+$report.Captured),'Read-only; not a malware scan, incident investigation or proof of safety.','')
    foreach($r in $report.Rows){$lines+=@(('['+$r.Status+'] '+$r.Name),('Evidence: '+$r.Evidence),('Source: '+$r.Source),('Interpretation: '+$r.Meaning),'')}
    $lines -join [Environment]::NewLine
}
function Invoke-GuardianAssessment($speechQueue) {
    $watch=[Diagnostics.Stopwatch]::StartNew()
    $report=Get-GuardianEvidence
    $review=@($report.Rows | Where-Object {$_.Status -eq 'REVIEW'})
    $unknown=@($report.Rows | Where-Object {$_.Status -eq 'UNKNOWN'})
    $observed=@($report.Rows | Where-Object {$_.Status -eq 'OBSERVED'})
    $reply='I collected real local Windows evidence. '+$observed.Count+' observations, '+$review.Count+' items for review, and '+$unknown.Count+' unavailable checks. '
    if ($review.Count) {$reply+='Review: '+(($review | ForEach-Object {$_.Name}) -join ', ')+'. '}
    if ($report.Restart.Available -and $report.Restart.UnexpectedRecords -gt 0) {$reply+=('The restart evidence shows '+$report.Restart.UnexpectedRecords+' event markers and '+$report.Restart.Pairs.Count+' probable paired incidents. Cause undetermined. ')}
    $fullReport=Format-GuardianEvidence $report
    if ($report.Restart.Available -and $report.Restart.Pairs.Count -gt 0) {
        $detailResult=Invoke-RestartInvestigation $null $report.Restart
        $reply+='I also automatically investigated the paired reboots. '+$detailResult.Reply+' '
        # Put correlation first so the bounded model context retains the key findings.
        $fullReport=$detailResult.Report + [Environment]::NewLine + [Environment]::NewLine + $fullReport
    }
    $reply+='The Guardian tab contains the actual results and sources. This is not proof that your computer is safe or compromised.'
    if ($null -ne $speechQueue) {$speechQueue.Enqueue($reply)}
    [pscustomobject]@{Model='Guardian 4.0 read-only evidence engine';Reply=$reply;Seconds=[math]::Round($watch.Elapsed.TotalSeconds,2);Report=$fullReport}
}
