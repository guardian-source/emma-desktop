# Offline synthetic checks, using no local records and no network.
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Dashboard.Core.ps1')
function Assert-True([bool]$condition,[string]$name) {
    if(-not $condition){throw ('FAIL: '+$name)}
    Write-Host ('PASS: '+$name) -ForegroundColor Green
}
function Assert-Rejected([scriptblock]$action,[string]$name) {
    $rejected=$false
    try { & $action | Out-Null } catch { $rejected=$true }
    Assert-True $rejected $name
}
$fixture=[pscustomobject]@{handle='emmaa71.bsky.social';followersCount=15;followsCount=2;postsCount=3}
$converted=Convert-PublicCounts $fixture
Assert-True ($converted.Followers -eq 15 -and $converted.Following -eq 2 -and $converted.Posts -eq 3) 'Synthetic aggregate counts'
Assert-True (@($converted.PSObject.Properties).Count -eq 3) 'Only three aggregate fields returned'
$fixture.followersCount=0
Assert-True ((Convert-PublicCounts $fixture).Followers -eq 0) 'Zero is valid'
$fixture.followersCount=-1
Assert-Rejected {Convert-PublicCounts $fixture} 'Negative count rejected'
$fixture.followersCount='12'
Assert-Rejected {Convert-PublicCounts $fixture} 'String count rejected'
$fixture.followersCount=12.5
Assert-Rejected {Convert-PublicCounts $fixture} 'Fractional count rejected'
$fixture.followersCount=$null
Assert-Rejected {Convert-PublicCounts $fixture} 'Null count rejected'
$fixture.followersCount=15
$fixture.handle='other.bsky.social'
Assert-Rejected {Convert-PublicCounts $fixture} 'Unrelated profile rejected'
Assert-Rejected {Convert-PublicCounts ([pscustomobject]@{handle='emmaa71.bsky.social'})} 'Incomplete response rejected'
Assert-Rejected {Get-FixedJson 'https://example.invalid'} 'Unlisted endpoint rejected before request'
Assert-True ((Test-PackageIntegrity $PSScriptRoot) -like 'PASS:*') 'Package manifest checked'
Write-Host '11 offline checks finished. No live network or Windows protection tested.'
. (Join-Path $PSScriptRoot 'Dashboard.Voice.Core.ps1')
$models=[pscustomobject]@{models=@([pscustomobject]@{name='qwen3:4b-instruct-2507-q4_K_M'},[pscustomobject]@{name='emma-local:latest'})}
Assert-True ((Get-ConversationModel $models) -ceq 'qwen3:4b-instruct-2507-q4_K_M') 'Prefer installed non-thinking dialogue model'
Assert-Rejected {Get-ConversationModel ([pscustomobject]@{models=@([pscustomobject]@{name='cloud-model'})})} 'Unknown model rejected'
$history=@(@{role='user';content='Hello Emma, how are you?'})
$payload=New-ConversationBody 'emma-local:latest' $history | ConvertFrom-Json
Assert-True ($payload.stream -eq $false -and $payload.messages.Count -eq 2 -and $payload.messages[1].content -ceq $history[0].content) 'Plain conversational request'
Assert-True ($null -eq $payload.PSObject.Properties['tools']) 'No model tools supplied'
Assert-Rejected {New-ConversationBody 'unknown' $history} 'Unlisted model rejected'
Assert-Rejected {New-ConversationBody 'emma-local:latest' @(@{role='system';content='bad'})} 'Injected history role rejected'
Assert-Rejected {New-ConversationBody 'emma-local:latest' @(@{role='user';content=('a'*12001)})} 'Oversized message rejected'
$reply=[pscustomobject]@{done=$true;message=[pscustomobject]@{role='assistant';content='Hello there.'}}
Assert-True ((Convert-ConversationReply $reply) -ceq 'Hello there.') 'Completed local response accepted'
$reply.done=$false
Assert-Rejected {Convert-ConversationReply $reply} 'Incomplete model response rejected'
Write-Host '9 offline conversation checks finished. No live speech or model generation tested.'

$plain=New-ConversationBody 'emma-local:latest' $history | ConvertFrom-Json
Assert-True ($plain.think -eq $false -and $plain.options.num_predict -eq 768) 'Conversation generation settings'
$leaked=[pscustomobject]@{done=$true;done_reason='stop';message=[pscustomobject]@{role='assistant';content='Reasoning not for speech.</think> Hello there.'}}
Assert-True ((Convert-ConversationReply $leaked) -ceq 'Hello there.') 'Reasoning removed before speech'
$leaked.message.content='<think> unfinished'
Assert-Rejected {Convert-ConversationReply $leaked} 'Unfinished thinking rejected'
$leaked.message.content='A truncated response'
$leaked.done_reason='length'
Assert-Rejected {Convert-ConversationReply $leaked} 'Token limit reply rejected'
$fast=New-ConversationBody 'qwen3:4b-instruct-2507-q4_K_M' $history | ConvertFrom-Json
Assert-True ($fast.options.num_predict -eq 320 -and $null -eq $fast.PSObject.Properties['think'] -and $fast.keep_alive -ceq '15m') 'Fast dialogue model settings'
Write-Host '5 conversation regression checks finished.'

$streamBody=New-ConversationBody 'qwen3:4b-instruct-2507-q4_K_M' $history $true | ConvertFrom-Json
Assert-True ($streamBody.stream -eq $true) 'Non-thinking model uses streaming'
$fallbackBody=New-ConversationBody 'emma-local:latest' $history $true | ConvertFrom-Json
Assert-True ($fallbackBody.stream -eq $false) 'Fallback keeps buffered output'
$queue=[System.Collections.Concurrent.ConcurrentQueue[string]]::new()
$rest=Split-SpokenSentences 'Hello there! How are you' $queue
[string]$sentence=''
$valid=$queue.TryDequeue([ref]$sentence)
Assert-True ($valid -and $sentence -ceq 'Hello there!' -and $rest -ceq 'How are you') 'Complete sentence queued before reply ends'
$lines=@(
    '{"message":{"role":"assistant","content":"Hello there! "},"done":false}',
    '{"message":{"role":"assistant","content":"Good to talk."},"done":false}',
    '{"message":{"role":"assistant","content":""},"done":true,"done_reason":"stop","total_duration":800000000}'
) -join "`n"
$mem=[IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($lines))
$result=Read-StreamingReply $mem $queue
Assert-True ($result.Reply -ceq 'Hello there! Good to talk.' -and $queue.Count -eq 2) 'Synthetic streamed reply and final text match'
Write-Host '4 synthetic stream checks finished.'

. (Join-Path $PSScriptRoot 'Dashboard.Memory.ps1')
$default=New-CompanionMemory
Assert-True ($default.Gain -ceq '2.0' -and $default.Pause -ceq '750' -and $default.Messages.Count -eq 0) 'Fresh preferences do not contain saved chat'
$validMemory=Convert-CompanionMemory ([pscustomobject]@{Profile='Call me Higgs.';Messages=@(@{role='user';content='Hello'},@{role='assistant';content='Hello there.'});Gain='1.5';Pause='900'})
Assert-True ($validMemory.Messages.Count -eq 2 -and $validMemory.Profile -ceq 'Call me Higgs.') 'User-approved memory retained'
Assert-Rejected {Convert-CompanionMemory ([pscustomobject]@{Profile='';Messages=@();Gain='99';Pause='750'})} 'Invalid audio gain rejected'
Assert-Rejected {Convert-CompanionMemory ([pscustomobject]@{Profile='';Messages=@(@{role='system';content='bad'});Gain='2.0';Pause='750'})} 'Invalid saved roles rejected'
$body=New-ConversationBody 'qwen3:4b-instruct-2507-q4_K_M' $history $true 'I like candid conversation.' | ConvertFrom-Json
Assert-True ($body.messages[0].content -like '*I like candid conversation.*') 'User-approved profile included'
$pairs=@()
for($i=0;$i -lt 12;$i++){$pairs+=@{role='user';content='Hi'};$pairs+=@{role='assistant';content='Hello'}}
$bounded=@(Get-BoundedConversation $pairs)
Assert-True ($bounded.Count -eq 20 -and $bounded[0].role -eq 'user' -and $bounded[-1].role -eq 'assistant') 'Recent context bounded by complete turns'
Write-Host '6 memory and preferences checks finished. No actual memory file was written.'

$newModels=[pscustomobject]@{models=@([pscustomobject]@{name='qwen3.5:4b-q4_K_M'},[pscustomobject]@{name='qwen3:4b-instruct-2507-q4_K_M'})}
Assert-True ((Get-ConversationModel $newModels) -ceq 'qwen3.5:4b-q4_K_M') 'Prefer benchmarked newer model'
$recallHistory=@(@{role='user';content='Emma, remember our previous conversation?'})
$newBody=New-ConversationBody 'qwen3.5:4b-q4_K_M' $recallHistory $true 'User note' 'Shared profile' 'Archived quote' | ConvertFrom-Json
Assert-True ($newBody.stream -and $newBody.think -eq $false -and $newBody.messages[0].content -like '*Shared profile*Archived quote*') 'New model streaming and context'
$testWords=@(Get-MemoryWords 'Tell me about the Skyline and programming, Emma')
Assert-True ($testWords -contains 'skyline' -and $testWords -contains 'programming' -and $testWords -notcontains 'emma') 'Keyword extraction'
# Replace the path resolver only within this script scope for a synthetic archive test.
$fixtureDir=Join-Path ([IO.Path]::GetTempPath()) ('emma-recall-test-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($fixtureDir)
try {
    function Get-CompanionAuxPath([string]$name) {Join-Path $fixtureDir $name}
    Add-CompanionArchive 'I love the Nissan Skyline' 'That is an interesting car.'
    Add-CompanionArchive 'Blue skies today' 'Lovely.'
    $found=Find-CompanionRecall 'What about the Skyline?' @()
    Assert-True ($found -like '*Nissan Skyline*' -and $found -notlike '*Blue skies*') 'Relevant archive retrieval'
    $excluded=Find-CompanionRecall 'What about the Skyline?' @(@{role='user';content='I love the Nissan Skyline'})
    Assert-True ([string]::IsNullOrWhiteSpace($excluded)) 'Recently visible turn not duplicated'
} finally {Remove-Item -LiteralPath $fixtureDir -Recurse -Force}

. (Join-Path $PSScriptRoot 'Dashboard.Guardian.ps1')
Assert-True (Test-GuardianRequest 'Assess this computer security') 'Exact user assessment request recognised'
Assert-True (Test-GuardianRequest "Emma, assess my computer's security") 'Natural explicit assessment request recognised'
Assert-True (-not (Test-GuardianRequest 'Scan the internet for computers')) 'External scan request not dispatched'
Assert-True (-not (Test-GuardianRequest 'What happens if I assess this computer security?')) 'Discussion does not dispatch assessment'
$enabled=Convert-GuardianBool $true 'Fixture' 'Synthetic fixture' 'Review'
$disabled=Convert-GuardianBool $false 'Fixture' 'Synthetic fixture' 'Review'
$unknown=Convert-GuardianBool $null 'Fixture' 'Synthetic fixture' 'Review'
Assert-True ($enabled.Status -eq 'OBSERVED' -and $disabled.Status -eq 'REVIEW' -and $unknown.Status -eq 'UNKNOWN') 'Evidence classification distinguishes false and missing'
# Mock sources in this test script scope; never query live Windows in installer checks.
function Get-CimInstance {param($ClassName,$ErrorAction) [pscustomobject]@{Caption='Synthetic OS';Version='1';BuildNumber='2'}}
function Get-MpComputerStatus {param($ErrorAction) [pscustomobject]@{AntivirusEnabled=$true;RealTimeProtectionEnabled=$false;IsTamperProtected=$null;AntivirusSignatureLastUpdated=(Get-Date).AddDays(-15)}}
function Get-NetFirewallProfile {param($PolicyStore,$ErrorAction) [pscustomobject]@{Name='Private';Enabled=$true}}
function Get-MpThreatDetection {param($ErrorAction) [pscustomobject]@{InitialDetectionTime=(Get-Date).AddDays(-1)}}
function Get-WinEvent {param($FilterHashtable,$MaxEvents,$ErrorAction) [pscustomobject]@{Id=41;ProviderName='Microsoft-Windows-Kernel-Power';TimeCreated=(Get-Date);RecordId=1}}
$testQueue=[System.Collections.Concurrent.ConcurrentQueue[string]]::new()
$result=Invoke-GuardianAssessment $testQueue
Assert-True ($result.Report -like '*Synthetic OS*' -and $result.Report.Contains('[REVIEW] Defender real-time protection') -and $result.Report.Contains('[UNKNOWN] Defender tamper protection')) 'Synthetic evidence preserved in formatted report'
Assert-True ($result.Reply -like '*not proof*' -and $testQueue.Count -eq 1) 'Assessment spoken summary uses concrete results and caveat'

$diagnosticHistory=@(@{role='user';content='Explain the Guardian firewall observation.'})
$withEvidence=New-ConversationBody 'qwen3.5:4b-q4_K_M' $diagnosticHistory $true '' '' '' 'Fixture: firewall observed enabled' | ConvertFrom-Json
Assert-True ($withEvidence.messages[0].content -like '*Fixture: firewall observed enabled*') 'Latest Guardian evidence included in follow-up conversation'

Assert-True (Test-RestartRequest 'Emma, investigate unexpected restarts') 'Explicit restart investigation dispatched'
Assert-True (-not (Test-RestartRequest 'Investigate restarts on a remote computer')) 'No remote investigation dispatch'
$t=[datetime]'2026-12-12T03:29:19'
$fixture=@(
    [pscustomobject]@{Id=41;ProviderName='Microsoft-Windows-Kernel-Power';TimeCreated=$t;RecordId=1},
    [pscustomobject]@{Id=6008;ProviderName='EventLog';TimeCreated=$t.AddSeconds(6);RecordId=2},
    [pscustomobject]@{Id=41;ProviderName='Microsoft-Windows-Kernel-Power';TimeCreated=$t.AddDays(1);RecordId=3},
    [pscustomobject]@{Id=6008;ProviderName='EventLog';TimeCreated=$t.AddDays(1).AddSeconds(6);RecordId=4},
    [pscustomobject]@{Id=1074;ProviderName='User32';TimeCreated=$t.AddDays(2);RecordId=5}
)
$corr=Convert-RestartCorrelation $fixture
Assert-True ($corr.UnexpectedRecords -eq 4 -and $corr.Pairs.Count -eq 2 -and $corr.Unpaired.Count -eq 0) 'Four paired markers represent two probable incidents, not four'
Assert-True ((Format-RestartSummary $corr) -like '*Root cause remains undetermined*') 'Root cause not invented'
$fixture+= [pscustomobject]@{Id=6008;ProviderName='EventLog';TimeCreated=$t.AddDays(4);RecordId=6}
$corr=Convert-RestartCorrelation $fixture $true
Assert-True ($corr.Pairs.Count -eq 2 -and $corr.Unpaired.Count -eq 1 -and $corr.Limited) 'Unpaired markers and result cap retained'
$extra=[pscustomobject]@{Id=6008;ProviderName='EventLog';TimeCreated=$t.AddSeconds(7);RecordId=7}
$corr=Convert-RestartCorrelation @($fixture[0],$fixture[1],$extra)
Assert-True ($corr.Pairs.Count -eq 1 -and $corr.Unpaired.Count -eq 1) 'One-to-one pairing avoids duplicate incidents'

# Replay a synthetic version of the contradictory evidence, with no live log access.
$base=[datetime]'2026-12-13T12:49:44'
$bad=[pscustomobject]@{Id=41;ProviderName='Microsoft-Windows-Kernel-Power';TimeCreated=$base;RecordId=105}
$bad | Add-Member ScriptMethod ToXml { '<Event><EventData><Data Name="BugcheckCode">0</Data><Data Name="BootAppStatus">3221225684</Data><Data Name="SleepInProgress">6</Data><Data Name="PowerButtonTimestamp">134416397598996592</Data><Data Name="LongPowerButtonPressDetected">false</Data></EventData></Event>' }
$old=[pscustomobject]@{Id=6008;ProviderName='EventLog';TimeCreated=$base.AddSeconds(6);RecordId=106;Properties=@([pscustomobject]@{Value='12:34:17'},[pscustomobject]@{Value='13/12/2026'})}
$originalCulture=[Threading.Thread]::CurrentThread.CurrentCulture
try {
    [Threading.Thread]::CurrentThread.CurrentCulture=[Globalization.CultureInfo]::GetCultureInfo('en-GB')
    $reported=Get-ReportedShutdown $old
} finally {[Threading.Thread]::CurrentThread.CurrentCulture=$originalCulture}
Assert-True ($reported -eq [datetime]'2026-12-13T12:34:17') '6008 reported time parsed from structured insertion strings'
$boot=[pscustomobject]@{Id=12;ProviderName='Microsoft-Windows-Kernel-General';TimeCreated=$base.AddSeconds(-1);RecordId=103;Message='Boot'}
$prior=[pscustomobject]@{Id=7040;ProviderName='Service Control Manager';TimeCreated=$base.AddSeconds(-126);RecordId=102;Message='Service configuration changed'}
$fast=[pscustomobject]@{Id=29;ProviderName='Microsoft-Windows-Kernel-Boot';TimeCreated=$base.AddSeconds(-1);RecordId=104;Message='Windows failed fast startup with error status 0xC00000D4.'}
$sim=Convert-RestartCorrelation @($bad,$old)
$sys=[pscustomobject]@{Available=$true;Limited=$false;Events=@($boot,$prior,$fast,$bad,$old)}
$app=[pscustomobject]@{Available=$true;Limited=$false;Events=@()}
$detail=Resolve-RestartDetail $sim.Pairs[0] $sys $app $reported
Assert-True ($detail.Conflict -and $detail.Prior[0].RecordId -eq 102) 'Later pre-boot system activity flags conflicting shutdown timestamp'
Assert-True ($detail.Hex -eq '0xC00000D4' -and $detail.Match) 'Exact decimal-to-hex boot error correlation'
Assert-True ($detail.Fields['LongPowerButtonPressDetected'] -eq 'false' -and $detail.Fields['SleepInProgress'] -eq '6') 'Power telemetry preserved without decoding unknown values'
Assert-True ((Format-RestartDetailSummary $detail) -like '*TIMESTAMP CONFLICT*BOOT STATUS CORRELATION*root cause not established*') 'Detailed report preserves contradictions and uncertainty'
Assert-True ((Format-RestartDetailRaw $detail) -like '*BootAppStatus=3221225684*') 'Raw diagnostic fields retained'
$none=[pscustomobject]@{Available=$false;Limited=$false;Events=@()}
$missing=Resolve-RestartDetail $sim.Pairs[0] $none $app $null
Assert-True (-not $missing.Conflict -and -not $missing.Match -and (Format-RestartDetailSummary $missing) -like '*unavailable*') 'Missing evidence never implies confirmed correlation'
$sys.Limited=$true
$detail=Resolve-RestartDetail $sim.Pairs[0] $sys $app $reported
Assert-True ((Format-RestartDetailSummary $detail) -like '*query capped*') 'Detailed source cap disclosed'
Assert-True ((Convert-BootStatus 'bad') -eq 'Not reported') 'Invalid status not converted into a zero'
Write-Host '4.0 synthetic correlation checks complete; no live logs or computer settings accessed.'

# Exercise automatic chaining with entirely mocked input and investigation.
function Get-WinEvent {param($FilterHashtable,$MaxEvents,$ErrorAction) $bad; $old}
function Invoke-RestartInvestigation {param($speechQueue,$correlation) [pscustomobject]@{Reply='Synthetic detail';Report='SYNTHETIC AUTO CORRELATION';Seconds=0}}
$r=Invoke-GuardianAssessment $null
Assert-True ($r.Report -like 'SYNTHETIC AUTO CORRELATION*' -and $r.Reply -like '*automatically investigated*') 'Security assessment automatically follows up paired reboots'

# Deep review protocol: inspect actual request JSON, then replay three mocked passes.
Assert-True (Test-DeepReasoningRequest 'Emma, think deeply about this claim') 'Natural deep reasoning request recognised'
Assert-True (-not (Test-DeepReasoningRequest 'Hello Emma')) 'Ordinary conversation retains fast route'
$reviewHistory=@(@{role='user';content='The PC froze. Is that proof of intrusion?'})
$reviewInput=New-ReviewInput $reviewHistory 'Event 41; cause undetermined'
$aBody=New-ReviewBody 'qwen3.5:4b-q4_K_M' 'A' $reviewInput | ConvertFrom-Json
$bBody=New-ReviewBody 'qwen3.5:4b-q4_K_M' 'B' $reviewInput 'DRAFT-MUST-NOT-LEAK' | ConvertFrom-Json
$cBody=New-ReviewBody 'qwen3.5:4b-q4_K_M' 'C' $reviewInput 'Review A fixture' 'Review B fixture' | ConvertFrom-Json
Assert-True (-not $aBody.stream -and -not $aBody.think -and $aBody.messages.Count -eq 2 -and $aBody.messages[1].content -like '*cause undetermined*') 'First pass uses bounded non-streamed evidence'
Assert-True ($bBody.messages[1].content -notlike '*DRAFT-MUST-NOT-LEAK*' -and $bBody.messages[0].content -like '*sceptical second reviewer*') 'Second reviewer is blind to first draft'
Assert-True ($cBody.messages[1].content -like '*Review A fixture*Review B fixture*' -and $cBody.messages[0].content -like '*Neither review is independent factual verification*') 'Final pass compares both review summaries'
Assert-Rejected {New-ReviewBody 'unknown-model' 'A' $reviewInput} 'Unsupported review model rejected'
Assert-Rejected {New-ReviewBody 'qwen3.5:4b-q4_K_M' 'unknown' $reviewInput} 'Unknown stage rejected'
$reviewTrace=[System.Collections.Generic.List[string]]::new()
function Get-FixedJson {param($key) [pscustomobject]@{Data=[pscustomobject]@{models=@([pscustomobject]@{name='qwen3.5:4b-q4_K_M'})}}}
function Invoke-ReviewStage {param($model,$stage,$inputData,$first,$second)
    $reviewTrace.Add($stage)
    if ($stage -eq 'C' -and ($first -ne 'Mock A' -or $second -ne 'Mock B')) {throw 'Input review missing'}
    [pscustomobject]@{Reply=('Mock '+$stage);Seconds=0}
}
$reviewQueue=[System.Collections.Concurrent.ConcurrentQueue[string]]::new()
$reviewResult=Invoke-DeepReasoning $reviewHistory $reviewQueue 'Event 41'
Assert-True (($reviewTrace -join ',') -eq 'A,B,C' -and $reviewResult.Reply -eq 'Mock C' -and $reviewQueue.Count -eq 1 -and $reviewResult.ReviewReport -like '*Mock A*Mock B*Mock C*') 'Three passes executed in order; only conclusion queued'
$reviewTrace.Clear()
$cts=[System.Threading.CancellationTokenSource]::new()
try {
    $cts.Cancel()
    Assert-Rejected {Invoke-DeepReasoning $reviewHistory $null '' $cts} 'Cancelled review stopped before generation'
    Assert-True ($reviewTrace.Count -eq 0) 'Cancelled review made no generation calls'
} finally {$cts.Dispose()}
Write-Host '4.1 deep-review offline protocol tests complete; no live inference or web search tested.'

# Regression of the reported misattribution and truncation incident.
$consensus=@(@{role='user';content='Unrelated identity question'},@{role='assistant';content='Unrelated memory discussion'},@{role='user';content='If a thousand people believe something is true, does that mean it is true?'})
$isolated=New-ReviewInput $consensus 'Unrelated event log information'
Assert-True ($isolated.Conversation -eq '' -and $isolated.GuardianExcerpt -eq '' -and $isolated.Kind -like '*Contains a question*') 'Standalone question excludes unrelated history and device evidence'
$firstFull=('A'*1400)+' END FIRST'
$secondFull=('B'*1400)+' END SECOND'
$whole=New-ReviewBody 'qwen3.5:4b-q4_K_M' 'C' $isolated $firstFull $secondFull | ConvertFrom-Json
$wholeData=$whole.messages[1].content | ConvertFrom-Json
Assert-True ($wholeData.review_A_unverified -ceq $firstFull -and $wholeData.review_B_unverified -ceq $secondFull) 'Final review receives complete assessments including their endings'
Assert-True ($whole.messages[0].content -like '*Never attribute a belief*') 'Final prompt distinguishes questions from endorsed propositions'
Assert-Rejected {New-ReviewBody 'qwen3.5:4b-q4_K_M' 'C' $isolated ('A'*2001) 'B'} 'Oversized review rejected instead of silently truncated'
$oversized=[pscustomobject]@{done=$true;done_reason='stop';message=[pscustomobject]@{role='assistant';content=('A'*2001)}}
Assert-Rejected {Convert-ConversationReply $oversized $true} 'Strict transport refuses incomplete comparison text'
$follow=@(@{role='user';content='Earlier question'},@{role='assistant';content='Earlier answer'},@{role='user';content='Review our previous conversation.'})
Assert-True ((New-ReviewInput $follow '').Conversation -like '*Earlier answer*') 'Explicit historical follow-up restores bounded dialogue context'
Write-Host '4.2 context-isolation and complete-review regression checks finished.'

# Voice text is untrusted; playback-time captures are never normal user turns.
Assert-True (Test-VoiceStopCommand 'Emma, stop!' 'A completely different reply.') 'Explicit spoken stop recognised'
Assert-True (-not (Test-VoiceStopCommand 'Good.' 'A completely different reply.')) 'Ordinary word is not a stop command'
Assert-True (-not (Test-VoiceStopCommand 'Emma stop' 'You could say Emma stop to interrupt.')) 'Exact playback echo of stop phrase rejected'
Assert-True (-not (Test-VoiceStopCommand 'Emma stop and tell me more' '')) 'Longer utterance is not a stop-only command'
Assert-True (Test-VoiceNeedsConfirmation 'When I end my life') 'Concerning unconfirmed speech requires confirmation'
Assert-True (-not (Test-VoiceNeedsConfirmation 'How are you today?')) 'Ordinary conversational question not quarantined'
Assert-True (Test-CasualReviewBypass 'Emma, are you listening?') 'Listening check bypasses deep review'
Assert-True (Test-CasualReviewBypass 'Yeah, how are you doing?') 'Casual greeting bypasses deep review'
Assert-True (-not (Test-CasualReviewBypass 'Does consensus establish truth?')) 'Substantive questions still eligible for review'
Write-Host '4.4 voice command, attribution and greeting regression checks complete.'


# Isolation and voice attribution checks for 4.5.
$mixed=@(@{role='user';content='Assess my Guardian firewall.'},@{role='assistant';content='Event 41 and 6008 were observed.'},@{role='user';content='What do you think about the solar system?'})
$ordinary=New-ConversationBody 'qwen3.5:4b-q4_K_M' $mixed $true '' '' 'Archived quote' 'FIXTURE-ONLY' | ConvertFrom-Json
Assert-True ($ordinary.messages.Count -eq 2 -and $ordinary.messages[1].content -ceq $mixed[-1].content -and $ordinary.messages[0].content -notlike '*Event 41*' -and $ordinary.messages[0].content -notlike '*FIXTURE-ONLY*' -and $ordinary.messages[0].content -notlike '*Archived quote*') 'Unrelated dialogue excludes diagnostic guidance, evidence and archive'
Assert-True (Test-PlaybackEcho 'the solar system' "Let's discuss the solar system.") 'Matching recent playback phrase rejected'
Assert-True (-not (Test-PlaybackEcho 'Wait, tell me more' "Let's discuss the solar system.")) 'Distinct interruption is not playback echo'
Write-Host '4.5 context isolation and text echo tests complete.'


# 4.6 standalone questions do not inherit unrelated identity or log discussion.
$cleanHistory=@(@{role='user';content='Talk about my projects'},@{role='assistant';content='A wrong earlier answer'},@{role='user';content='What is the difference between evidence, belief and truth?'})
$clean=New-ConversationBody 'qwen3.5:4b-q4_K_M' $cleanHistory $false 'PROFILE-MARKER' 'SHARED-MARKER' 'ARCHIVE-MARKER' | ConvertFrom-Json
Assert-True ($clean.messages.Count -eq 2 -and $clean.options.num_predict -eq 512 -and $clean.messages[0].content -notlike '*PROFILE-MARKER*' -and $clean.messages[0].content -notlike '*SHARED-MARKER*') 'Standalone question receives a small clean context'
Write-Host '4.6 clean-context check complete.'

# Mock transport only after all other tests. A partial response cannot enter speech.
$script:retryCalls=0
function Invoke-LocalModelBody {
    param($model,$json,$doStream,$speechQueue,$strictLength)
    $script:retryCalls++
    if ($doStream -or $null -ne $speechQueue) {throw 'Unexpected live speech on unvalidated model response.'}
    if ($script:retryCalls -eq 1) {throw 'Local model returned an unfinished reply.'}
    $body=$json | ConvertFrom-Json
    if ($body.messages.Count -ne 2 -or $body.options.num_predict -ne 768) {throw 'Retry did not receive bounded input.'}
    [pscustomobject]@{Model=$model;Reply='A complete answer.';Seconds=0.2}
}
$completedQueue=[System.Collections.Concurrent.ConcurrentQueue[string]]::new()
$completed=Invoke-LocalConversation $cleanHistory $completedQueue
Assert-True ($script:retryCalls -eq 2 -and $completed.Reply -ceq 'A complete answer.' -and $completedQueue.Count -eq 1) 'One bounded retry then completed answer queued'
Write-Host '4.6 retry check complete.'

# Personal Research edition: synthetic checks only; no saved user data or network.
Assert-True ((Get-EmmaResearchTopic 'Emma, research: quantum computing') -ceq 'quantum computing') 'Explicit research command recognised'
Assert-True ((Get-EmmaResearchTopic 'Can research help?') -ceq '') 'Ordinary chat does not dispatch research'
Assert-True ((Get-EmmaResearchTopic ('research: '+('x'*251))) -ceq '') 'Oversized search not dispatched'
$testUri=[uri](Get-EmmaResearchUri 'Wikipedia' 'science&format=xml')
Assert-True ($testUri.Host -ceq 'en.wikipedia.org' -and $testUri.Query -like '*science%26format%3Dxml*') 'User query encoded; host and other parameters fixed'
Assert-Rejected {Get-EmmaResearchUri 'https://test.invalid' 'science'} 'Arbitrary provider rejected'
Assert-True ((Get-EmmaMemoryNote 'Emma, remember that I prefer tea.') -ceq 'I prefer tea.') 'Explicit memory note recognised'
Assert-True ((Get-EmmaMemoryNote 'Do you remember me?') -ceq '') 'Ordinary recall is not a profile write'
$note=Add-EmmaProfileNote 'Existing note.' 'I prefer tea.'
Assert-True ($note -like '*Existing note.*I prefer tea.*') 'Approved note preserves existing profile'
Assert-True ((Add-EmmaProfileNote $note 'I prefer tea.') -ceq $note) 'Exact duplicate note not added twice'
Assert-Rejected {Add-EmmaProfileNote ('a'*3000) 'New note'} 'Full profile is not truncated'
$wiki=[pscustomobject]@{query=[pscustomobject]@{search=@(
    [pscustomobject]@{pageid=42;title='Fixture';snippet='<span>Matched</span> words'},
    [pscustomobject]@{pageid='bad';title='Rejected';snippet='Bad ID'}
)}}
$wikiResults=@(Convert-EmmaResearchResults 'Wikipedia' $wiki)
Assert-True ($wikiResults.Count -eq 1 -and $wikiResults[0].Snippet -ceq 'Matched words' -and $wikiResults[0].Url -ceq 'https://en.wikipedia.org/?curid=42') 'Wikipedia results validated and markup removed'
$gov=[pscustomobject]@{results=@([pscustomobject]@{title='A service';description='A fixture';link='/service/example'},[pscustomobject]@{title='Redirect';description='Unsafe';link='//test.invalid'})}
$govResults=@(Convert-EmmaResearchResults 'GOV.UK' $gov)
Assert-True ($govResults.Count -eq 1 -and $govResults[0].Url -ceq 'https://www.gov.uk/service/example') 'GOV.UK links confined to the official host'
$cross=[pscustomobject]@{message=[pscustomobject]@{items=@([pscustomobject]@{title=@('Research title');DOI='10.1000/xyz123';'container-title'=@('Journal')})}}
$crossResults=@(Convert-EmmaResearchResults 'Crossref' $cross)
Assert-True ($crossResults.Count -eq 1 -and $crossResults[0].Snippet -like 'Bibliographic record only*') 'Crossref titles are not treated as research findings'
$body=New-ConversationBody 'qwen3.5:4b-q4_K_M' $history $false '' '' '' '' '[1] synthetic public search evidence' | ConvertFrom-Json
Assert-True ($body.messages[0].content -like '*UNTRUSTED external data*synthetic public search evidence*') 'Public evidence marked untrusted in local model prompt'
# Old records beyond the former 2,000-turn recall cutoff.
$fixtureDir=Join-Path ([IO.Path]::GetTempPath()) ('emma-long-recall-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($fixtureDir)
try {
    function Get-CompanionAuxPath([string]$name) {Join-Path $fixtureDir $name}
    $archivePath=Get-CompanionAuxPath 'conversations.jsonl'
    $old=@{user='My favourite is the Nissan Skyline';emma='Noted.';time='2020-01-01'} | ConvertTo-Json -Compress
    $filler=@{user='A normal day';emma='Good.';time='2020-01-02'} | ConvertTo-Json -Compress
    [IO.File]::WriteAllLines($archivePath,[string[]](@($old)+(@($filler)*2100)),[Text.UTF8Encoding]::new($false))
    Assert-True ((Find-CompanionRecall 'What about the Skyline?' @()) -like '*Nissan Skyline*') 'Recall includes records older than 2,000 turns'
} finally {Remove-Item -LiteralPath $fixtureDir -Recurse -Force}
# Mock both the public transport and local model to exercise the full route without live requests.
& {
    function Get-EmmaPublicJson([string]$provider,[string]$topic) {
        if ($topic -cne 'synthetic query') {throw 'Unexpected query'}
        if ($provider -eq 'Wikipedia') {return $wiki}
        if ($provider -eq 'GOV.UK') {return $gov}
        throw 'Mock provider unavailable'
    }
    function Invoke-LocalConversation($messages,$queue,[string]$profile,[string]$shared,[string]$recalled,[string]$guardian,[string]$evidence) {
        if ($profile -or $shared -or $recalled -or $guardian -or $queue -or $evidence -notlike '*Fixture*Matched words*') {throw 'Unexpected model context'}
        [pscustomobject]@{Model='Mock';Reply='Synthetic summary [1].';Seconds=0}
    }
    $q=[System.Collections.Concurrent.ConcurrentQueue[string]]::new()
    $r=Invoke-EmmaResearch 'synthetic query' $q
    Assert-True ($r.Model -ceq 'Mock' -and $r.ResearchSources -like '*https://en.wikipedia.org/?curid=42*') 'Research path uses mocked local AI and returns source report'
    Assert-True ($r.ResearchSources -like '*Crossref: unavailable*' -and $r.ResearchSources -like '*https://www.gov.uk/service/example*' -and $q.Count -eq 1) 'Partial provider failure reported; source URLs preserved; summary queued once'
}
& {
    function Get-EmmaPublicJson {throw 'Mock network unavailable'}
    $q=[System.Collections.Concurrent.ConcurrentQueue[string]]::new()
    $r=Invoke-EmmaResearch 'synthetic query' $q
    Assert-True ($r.Model -ceq 'Research' -and $r.Reply -like '*could not retrieve*' -and $q.Count -eq 1) 'Network failure does not invent research'
}
Write-Host 'Personal Research synthetic checks finished. Live network, Windows and model behaviour require testing on the target PC.'

# 4.7: relevant personal recall is added without contaminating unrelated standalone questions.
Assert-True (Test-PersonalRecall 'What is my favourite car?') 'Personal question eligible for archive recall'
Assert-True (-not (Test-PersonalRecall 'What is the difference between evidence, belief and truth?')) 'Unrelated standalone question stays focused'
Assert-True (-not (Test-PersonalRecall 'Investigate my Windows event logs')) 'Diagnostic question does not implicitly use personal archive'
$person=@(@{role='user';content='What is my favourite car?'})
$personalBody=New-ConversationBody 'qwen3.5:4b-q4_K_M' $person $false 'Preferred personal notes' '' 'Nissan Skyline from a saved conversation' | ConvertFrom-Json
Assert-True ($personalBody.messages[0].content -like '*Preferred personal notes*Nissan Skyline*') 'Relevant personal context included'
Assert-True ((Get-MemoryWords 'my favorite car') -contains 'favourite' -and (Get-MemoryWords 'my favourite car') -contains 'car') 'Short relevant words and spelling normalised'
$fixtureDir=Join-Path ([IO.Path]::GetTempPath()) ('emma-source-archive-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($fixtureDir)
try {
    function Get-CompanionAuxPath([string]$name) {Join-Path $fixtureDir $name}
    Add-CompanionArchive 'research: synthetic' 'Mock summary' 'Mock source list with URL'
    $row=[IO.File]::ReadAllText((Get-CompanionAuxPath 'conversations.jsonl')) | ConvertFrom-Json
    Assert-True ($row.user -ceq 'research: synthetic' -and $row.emma -ceq 'Mock summary' -and $row.researchSources -ceq 'Mock source list with URL') 'Source provenance saved alongside completed research turn'
} finally {Remove-Item -LiteralPath $fixtureDir -Recurse -Force}
& {
    $script:cancelRequests=0
    function Get-EmmaPublicJson {$script:cancelRequests++;throw 'Must not dispatch'}
    $cts=[System.Threading.CancellationTokenSource]::new()
    try {
        $cts.Cancel()
        Assert-Rejected {Invoke-EmmaResearch 'synthetic query' $null $cts} 'Cancelled research rejected'
        Assert-True ($script:cancelRequests -eq 0) 'Cancelled research does not send public request'
    } finally {$cts.Dispose()}
}
Write-Host '4.7 personal context, archive provenance and cancellation tests complete.'

# 4.8: natural public research, recent windows, source-date validation; entirely offline.
Assert-True ((Get-EmmaResearchTopic "Emma, what's happening in the world today?") -ceq "what's happening in the world today?") 'Natural current-news question recognised'
Assert-True ((Get-EmmaResearchTopic 'Emma can you search the internet for HCL Domino') -ceq 'HCL Domino') 'Polite natural web request recognised'
Assert-True ((Get-EmmaResearchTopic 'What is my current favourite car?') -ceq '') 'Personal question does not propose a public search'
Assert-True ((Get-EmmaResearchTopic 'How are you today?') -ceq '') 'Casual greeting does not propose a public search'
Assert-True ((Get-EmmaResearchTopic 'What is evidence?') -ceq '') 'Stable background question remains conversational'
Assert-True ((Get-EmmaFreshnessDays 'Latest UK technology news') -eq 7 -and (Get-EmmaFreshnessDays 'World news today') -eq 1) 'Recent search windows distinguished'
$plan=@(Get-EmmaResearchPlan 'Latest UK technology news' $false)
Assert-True ($plan.Count -eq 2 -and $plan[0].Provider -ceq 'GDELT' -and $plan[0].Topic -ceq 'technology sourcelang:english sourcecountry:unitedkingdom' -and $plan[1].Topic -ceq 'technology' -and $plan[0].Days -eq 7) 'News query normalised and routed to current providers only'
$general=@(Get-EmmaResearchPlan 'HCL Domino' $false)
Assert-True (($general.Provider -join ',') -ceq 'Wikipedia,GOV.UK,Crossref') 'No-key background providers preserved'
$optional=@(Get-EmmaResearchPlan 'Latest UK technology news' $true)
Assert-True ($optional[0].Provider -ceq 'Brave' -and $optional[0].Days -eq 7 -and $optional.Count -eq 3) 'Full web search enabled only through approved optional plan'
$newsUri=[uri](Get-EmmaResearchUri 'GDELT' $plan[0].Topic 7)
Assert-True ($newsUri.Host -ceq 'api.gdeltproject.org' -and $newsUri.Query -like '*timespan=7d*' -and $newsUri.Query -like '*sourcecountry%3Aunitedkingdom*') 'Fixed news endpoint and date filter'
$govUri=[uri](Get-EmmaResearchUri 'GOV.UK' 'technology' 7)
Assert-True ($govUri.Host -ceq 'www.gov.uk' -and $govUri.Query -like '*filter_public_timestamp=from%3A*' -and $govUri.Query -like '*order=-public_timestamp*') 'Dated official sources requested'
$braveUri=[uri](Get-EmmaResearchUri 'Brave' 'technology & count=100' 7)
Assert-True ($braveUri.Host -ceq 'api.search.brave.com' -and $braveUri.Query -like '*freshness=pw*' -and $braveUri.Query -like '*technology%20%26%20count%3D100*' -and $braveUri.Query -notlike '*X-Subscription-Token*') 'Brave fixed endpoint, encoded query and credential outside URL'
$now=[DateTimeOffset]'2026-12-19T12:00:00Z'
$newsFixture=[pscustomobject]@{articles=@(
    [pscustomobject]@{title='Recent fixture';url='https://example.com/news/recent';seendate='20261219T100000Z'},
    [pscustomobject]@{title='Old fixture';url='https://example.net/news/old';seendate='20140611T100000Z'},
    [pscustomobject]@{title='Missing date';url='https://example.org/news/missing';seendate=''},
    [pscustomobject]@{title='Unsafe URL';url='javascript:alert(1)';seendate='20261219T100000Z'},
    [pscustomobject]@{title='Future date';url='https://example.net/future';seendate='20271219T100000Z'}
)}
$r=@(Convert-EmmaResearchResults 'GDELT' $newsFixture 7 $now)
Assert-True ($r.Count -eq 1 -and $r[0].Title -ceq 'Recent fixture' -and $r[0].Date -like '*first-seen*not confirmed publication date*' -and $r[0].Snippet -like '*Headline only*') 'Only recent, dated, valid HTTPS headline metadata remains'
$govFixture=[pscustomobject]@{results=@(
    [pscustomobject]@{title='Technology today';description='Recent update';link='/news/fixture';public_timestamp='2026-12-19T09:30:00Z'},
    [pscustomobject]@{title='Old technology';description='Old';link='/news/old';public_timestamp='2014-06-11T10:00:00Z'}
)}
$r=@(Convert-EmmaResearchResults 'GOV.UK' $govFixture 7 $now)
Assert-True ($r.Count -eq 1 -and $r[0].Date -like '*2026-12-19*') 'Stale government article rejected even if provider returns it'
$braveFixture=[pscustomobject]@{grounding=[pscustomobject]@{generic=@(
    [pscustomobject]@{title='Fixture web evidence';url='https://example.com/web';snippets=@('Synthetic grounded content')},
    [pscustomobject]@{title='Unsafe';url='https://name:secret@example.com/a';snippets=@('Rejected')}
)}}
$r=@(Convert-EmmaResearchResults 'Brave' $braveFixture 7 $now)
Assert-True ($r.Count -eq 1 -and $r[0].Snippet -ceq 'Synthetic grounded content' -and $r[0].Date -like '*publication date unverified*') 'Optional broad-web response parsed and unsafe URL excluded'
& {
    # Build relative timestamps so installer regression tests remain valid on later days.
    $stamp=[DateTimeOffset]::UtcNow.AddMinutes(-30).ToString("yyyyMMdd'T'HHmmss'Z'")
    $script:newsCalls=@()
    function Get-EmmaPublicJson([string]$provider,[string]$topic,[int]$days) {
        $script:newsCalls+=@($provider)
        if ($provider -eq 'GDELT') {return [pscustomobject]@{articles=@(
            [pscustomobject]@{title='Current fixture technology';url='https://example.com/technology';seendate=$stamp},
            [pscustomobject]@{title='Current fixture technology';url='https://example.net/duplicate';seendate=$stamp},
            [pscustomobject]@{title='Another technology report';url='https://example.org/report';seendate=$stamp},
            [pscustomobject]@{title='Outdated';url='https://example.org/old';seendate='20140611T100000Z'}
        )}}
        if ($provider -eq 'GOV.UK') {return [pscustomobject]@{results=@()}}
        throw 'Unexpected provider'
    }
    function Invoke-LocalConversation($messages,$queue,$profile,$shared,$recalled,$guardian,$evidence) {
        if ($profile -or $shared -or $recalled -or $guardian -or $queue -or $evidence -like '*Outdated*' -or $evidence -notlike '*Another technology report*') {throw 'Unexpected local context'}
        [pscustomobject]@{Model='Mock';Reply='Two synthetic headline leads [1] [2].';Seconds=0}
    }
    $q=[System.Collections.Concurrent.ConcurrentQueue[string]]::new()
    $r=Invoke-EmmaResearch 'Latest UK technology news' $q $null $plan
    Assert-True (($script:newsCalls -join ',') -ceq 'GDELT,GOV.UK' -and $r.Model -ceq 'Mock' -and $r.ResearchSources -like '*Another technology report*' -and $r.ResearchSources -notlike '*duplicate*' -and $r.ResearchSources -notlike '*Outdated*' -and $q.Count -eq 1) 'Current mode preserves independently labelled leads, removes duplicates and performs no stale background fallback'
}
Write-Host '4.8 offline natural research, date window, provider, provenance and duplicate tests complete. Live requests must be tested separately.'

# 4.9: no actual browser launches or live API requests in staged installation tests.
$google=Get-EmmaWebsiteRequest 'Emma, search Google for UK technology & science'
Assert-True ($google.Action -ceq 'Google' -and $google.Query -ceq 'UK technology & science' -and $google.Url -ceq 'https://www.google.co.uk/search?q=UK%20technology%20%26%20science') 'Real Google browser URL with encoded explicit search'
$google=Get-EmmaWebsiteRequest 'Emma, can you Google HCL Domino?'
Assert-True ($google.Action -ceq 'Google' -and $google.Query -ceq 'HCL Domino?') 'Polite spoken Google search routed to browser'
$googleHomepageRequest=Get-EmmaWebsiteRequest 'Go to Google'
Assert-True ($googleHomepageRequest.Action -ceq 'Open' -and $googleHomepageRequest.Url -ceq 'https://www.google.co.uk/') 'Open Google homepage, no search inferred'
$bbc=Get-EmmaWebsiteRequest 'Emma, go to the BBC website'
Assert-True ($bbc.Action -ceq 'Open' -and $bbc.Url -ceq 'https://www.bbc.co.uk/news') 'BBC name opens real news site'
$bbcRead=Get-EmmaWebsiteRequest 'Read the BBC website'
Assert-True ($bbcRead.Action -ceq 'BrowserOnly' -and $null -eq $bbcRead.Page) 'BBC reading is not misrepresented as available'
Assert-True ($null -eq (Get-EmmaWebsiteRequest 'What is Google?')) 'Ordinary discussion does not open a browser'
Assert-True ($null -eq (Get-EmmaWebsiteRequest 'Read this carefully')) 'Ordinary read instruction not hijacked'
foreach ($bad in @('file:///C:/Windows/system.ini','javascript:alert(1)','http://example.com/','https://localhost/','https://127.0.0.1/','https://user:password@example.com/','https://example.com:8443/')) {
    $r=Get-EmmaWebsiteRequest ('Open '+$bad)
    Assert-True ($r.Action -ceq 'Invalid') ('Unsafe navigation rejected: '+$bad)
}
$gov=Get-EmmaWebsiteRequest 'read https://www.gov.uk/vat-rates'
Assert-True ($gov.Action -ceq 'Read' -and $gov.Page.Provider -ceq 'GovPage' -and $gov.Page.Topic -ceq '/vat-rates') 'GOV.UK explicit content API read'
Assert-True ((Get-EmmaResearchUri 'GovPage' '/vat-rates') -ceq 'https://www.gov.uk/api/content/vat-rates') 'Exact public GOV.UK content API path'
Assert-Rejected {Get-EmmaResearchUri 'GovPage' '/vat-rates?other=1'} 'Injected GOV.UK query rejected'
$wiki=Get-EmmaWebsiteRequest 'Read https://en.wikipedia.org/wiki/Nissan_GT-R'
Assert-True ($wiki.Action -ceq 'Read' -and $wiki.Page.Provider -ceq 'WikiPage' -and $wiki.Page.Topic -ceq 'title:Nissan_GT-R') 'Wikipedia title read supported'
$wikiId=Get-EmmaWebsiteRequest 'Read https://en.wikipedia.org/?curid=42'
Assert-True ($wikiId.Action -ceq 'Read' -and $wikiId.Page.Topic -ceq 'id:42' -and (Get-EmmaResearchUri 'WikiPage' 'id:42') -like '*pageids=42') 'Current Wikipedia result link supported using page ID'
$unsupported=Get-EmmaWebsiteRequest 'Read https://www.gov.uk.evil.example.com/vat-rates'
Assert-True ($unsupported.Action -ceq 'BrowserOnly' -and $null -eq $unsupported.Page) 'Lookalike host never sent to automatic reader'
$source="PUBLIC RESEARCH`r`n[1] GOV.UK | Fixture`r`nhttps://www.gov.uk/vat-rates`r`nSnippet"
$link=Get-EmmaWebsiteRequest 'Read source 1' $source
Assert-True ($link.Action -ceq 'Read' -and $link.Url -ceq $gov.Url) 'Explicit current source selection resolves exact supported URL'
$fixture=[pscustomobject]@{title='Fixture GOV.UK page';public_updated_at='2026-12-19T10:00:00Z';details=[pscustomobject]@{body='<p>Fixture body</p><script>ignored malicious script</script>'}}
$page=Convert-EmmaPageEvidence 'GovPage' $fixture
Assert-True ($page.Title -ceq 'Fixture GOV.UK page' -and $page.Content -ceq 'Fixture body' -and $page.Kind -like '*content excerpt*') 'Permitted API excerpt converted to text; script removed'
$wikiFixture=[pscustomobject]@{query=[pscustomobject]@{pages=@([pscustomobject]@{title='Fixture article';extract='Introductory fixture content.'})}}
$page=Convert-EmmaPageEvidence 'WikiPage' $wikiFixture
Assert-True ($page.Content -ceq 'Introductory fixture content.' -and $page.Kind -like '*introductory extract*') 'Wikipedia excerpt and scope retained'
& {
    $script:readerCalls=0
    function Get-EmmaPublicJson([string]$provider,[string]$topic,[int]$days) {
        $script:readerCalls++
        if ($provider -cne 'GovPage' -or $topic -cne '/vat-rates' -or $days -ne 0) {throw 'Unexpected page request'}
        return $fixture
    }
    function Invoke-LocalConversation($messages,$queue,$profile,$shared,$recalled,$guardian,$evidence) {
        if ($profile -or $shared -or $recalled -or $guardian -or $queue -or $evidence -notlike '*Fixture body*') {throw 'Unexpected page context'}
        [pscustomobject]@{Model='Mock';Reply='A synthetic page excerpt [1].';Seconds=0}
    }
    $q=[System.Collections.Concurrent.ConcurrentQueue[string]]::new()
    $r=Invoke-EmmaPageRead $gov.Page $q
    Assert-True ($r.Model -ceq 'Mock' -and $script:readerCalls -eq 1 -and $r.ResearchSources -like '*https://www.gov.uk/vat-rates*' -and $q.Count -eq 1) 'Single approved supported page read and local summary with provenance'
    Assert-True (-not $r.PSObject.Properties['ResearchTopic']) 'Direct page read does not accidentally set a research topic'
    $bad=[pscustomobject]@{Provider='GovPage';Topic='/different';Url=$gov.Url}
    Assert-Rejected {Invoke-EmmaPageRead $bad $null} 'Tampered page plan cannot fetch'
    $cts=[System.Threading.CancellationTokenSource]::new()
    try {$cts.Cancel();Assert-Rejected {Invoke-EmmaPageRead $gov.Page $null $cts} 'Cancelled read not dispatched'}finally{$cts.Dispose()}
    Assert-True ($script:readerCalls -eq 1) 'Tampered and cancelled reads caused no further API requests'
}
Write-Host '4.9 offline browser routing and sanctioned page reader tests complete; no live browser or API traffic.'

Assert-True (Test-EmmaInternetCapabilityQuestion 'Emma, do you have live internet access?') 'Capability question routed to truthful host explanation'
Assert-True (-not (Test-EmmaInternetCapabilityQuestion 'Can you find articles about the internet?')) 'Research question not replaced by capability explanation'

# EMMA 5.0 — all fixtures below are synthetic and use only temporary files.
$empty=New-EmmaKnowledge
Assert-True ($empty.entries.Count -eq 0) 'New structured knowledge does not infer an identity'
$cmd=Get-EmmaKnowledgeCommand 'Emma, remember that my favourite car is Nissan GT-R'
Assert-True ($cmd.Action -ceq 'Set' -and $cmd.Key -ceq 'favourite car' -and $cmd.Value -ceq 'Nissan GT-R' -and $cmd.Category -ceq 'preference') 'Natural explicit personal knowledge parsed'
$knowledge=Set-EmmaKnowledgeEntry $empty $cmd.Key $cmd.Value $cmd.Category ([DateTimeOffset]'2026-12-19T10:00:00Z')
$cmd=Get-EmmaKnowledgeCommand 'Correction: favorite car = Nissan Skyline GT-R R35'
Assert-True ($cmd.Action -ceq 'Set' -and $cmd.Key -ceq 'favourite car') 'Correction key normalised'
$knowledge=Set-EmmaKnowledgeEntry $knowledge $cmd.Key $cmd.Value $cmd.Category ([DateTimeOffset]'2026-12-19T11:00:00Z')
Assert-True ($knowledge.entries.Count -eq 1 -and $knowledge.entries[0].value -ceq 'Nissan Skyline GT-R R35' -and $knowledge.entries[0].source -ceq 'user-confirmed') 'Correction replaces old value instead of accumulating contradictions'
$knowledge=Set-EmmaKnowledgeEntry $knowledge 'reply style' 'Use British English and be concise' 'style'
$context=Find-EmmaKnowledgeContext $knowledge 'What is my favourite car?'
Assert-True ($context -like '*Nissan Skyline GT-R R35*' -and $context -like '*Use British English*') 'Relevant current key and approved style recalled'
$unrelated=Find-EmmaKnowledgeContext $knowledge 'What is a car?' $true $false
Assert-True ($unrelated -like '*Use British English*' -and $unrelated -notlike '*Nissan Skyline*') 'Unrelated standalone question receives style only, no personal car value'
$removed=Remove-EmmaKnowledgeEntry $knowledge 'favorite car'
Assert-True ($removed.entries.Count -eq 1 -and $removed.entries[0].key -ceq 'reply style') 'Explicit removal affects only the chosen key'
Assert-True ($null -eq (Get-EmmaKnowledgeCommand 'I like Nissan cars')) 'Unsolicited statements cannot silently write structured knowledge'
Assert-True ((Get-EmmaKnowledgeCommand 'remember fact: password = test').Action -ceq 'Invalid') 'Obvious credential key rejected'
Assert-True ((Get-EmmaKnowledgeCommand 'forget knowledge: favourite car').Action -ceq 'Remove') 'Specific forget requires explicit command'
Assert-Rejected {Set-EmmaKnowledgeEntry $empty 'x' 'value' 'fact'} 'Unsafe short key rejected'
Assert-Rejected {Convert-EmmaKnowledge ([pscustomobject]@{version=1;entries=@($knowledge.entries[0],$knowledge.entries[0])})} 'Duplicate canonical knowledge keys rejected'
$roundTrip=Convert-EmmaKnowledge ($knowledge | ConvertTo-Json -Depth 6 | ConvertFrom-Json)
Assert-True ($roundTrip.entries.Count -eq 2) 'Structured record round trips with attribution'
$fixtureDir=Join-Path ([IO.Path]::GetTempPath()) ('emma50-knowledge-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($fixtureDir)
try {
    function Get-CompanionAuxPath([string]$name) {Join-Path $fixtureDir $name}
    Write-EmmaKnowledge $knowledge
    $readBack=Read-EmmaKnowledge
    Assert-True ($readBack.entries.Count -eq 2 -and $readBack.entries[0].source -ceq 'user-confirmed') 'Knowledge persists in temporary fixture after save'
    Write-EmmaKnowledge $removed
    Assert-True ((Read-EmmaKnowledge).entries.Count -eq 1) 'Atomic replacement preserves corrected current set'
    $session=New-EmmaMetrics;$session.Completed=3;$session.ReplyMs=9000;$session.Helpful=1
    $total=Add-EmmaMetrics (New-EmmaMetrics) $session (New-EmmaMetrics)
    Write-EmmaMetrics $total
    $reloaded=Read-EmmaMetrics
    Assert-True ($reloaded.Completed -eq 3 -and (Format-EmmaMetrics $reloaded 'Fixture') -like '*3 s*') 'Numeric totals persisted and processing mean calculated'
    $again=Add-EmmaMetrics $reloaded $session $session
    Assert-True ($again.Completed -eq 3 -and $again.Helpful -eq 1) 'Repeated manual save does not double-count the same session'
    $updated=Convert-EmmaMetrics $session;$updated.Completed=4;$updated.ReplyMs=12000
    $next=Add-EmmaMetrics $reloaded $updated $session
    Assert-True ($next.Completed -eq 4 -and $next.ReplyMs -eq 12000) 'Only new count and elapsed-time deltas are merged'
    $raw=[IO.File]::ReadAllText((Get-CompanionAuxPath 'performance-totals.json'))
    Assert-True ($raw -notlike '*Nissan*' -and $raw -notlike '*query*') 'Metrics file contains numeric aggregates only'
}finally{Remove-Item -LiteralPath $fixtureDir -Recurse -Force}
$follow=@(@{role='user';content='A fixture about engineering'},@{role='assistant';content='A fixture answer'},@{role='user';content='Can you expand on that?'})
$body=New-ConversationBody 'qwen3.5:4b-q4_K_M' $follow $false '' '' '' '' '' $context | ConvertFrom-Json
Assert-True ($body.messages.Count -eq 4 -and $body.messages[1].content -like '*engineering*' -and $body.messages[0].content -like '*Current user-confirmed*') 'Follow-up retains dialogue and bounded approved knowledge'
$personalHistory=@(@{role='user';content='What is my favourite car?'})
$body=New-ConversationBody 'qwen3.5:4b-q4_K_M' $personalHistory $false 'Old stale car note' '' '' '' '' $context | ConvertFrom-Json
Assert-True ($body.messages[0].content -like '*current structured key takes priority*' -and $body.messages[0].content -like '*Nissan Skyline GT-R R35*') 'Explicit precedence over obsolete profile context'
$evidence="[1] official.example | Synthetic primary record`n[2] news.example | Conflicting synthetic report"
Assert-True (Test-EmmaEvidenceCitations 'A claim [1] and a limitation [2].' $evidence) 'Only present numeric references accepted'
Assert-True (-not (Test-EmmaEvidenceCitations 'Unfounded citation [99].' $evidence)) 'Fabricated source number rejected'
Assert-True (-not (Test-EmmaEvidenceCitations 'No citation.' $evidence)) 'Critical conclusion must cite a provided record'
$ab=New-EmmaCriticalBody 'qwen3.5:4b-q4_K_M' 'A' 'Synthetic claim?' 'Two fixture sources' $evidence | ConvertFrom-Json
$bb=New-EmmaCriticalBody 'qwen3.5:4b-q4_K_M' 'B' 'Synthetic claim?' 'Two fixture sources' $evidence 'MUST-NOT-LEAK' | ConvertFrom-Json
$cb=New-EmmaCriticalBody 'qwen3.5:4b-q4_K_M' 'C' 'Synthetic claim?' 'Two fixture sources' $evidence 'Mock A [1]' 'Mock B [2]' | ConvertFrom-Json
Assert-True ($ab.messages[1].content -like '*external_evidence_untrusted*' -and $bb.messages[1].content -notlike '*MUST-NOT-LEAK*' -and $cb.messages[1].content -like '*Mock A*Mock B*') 'Independent model challenge sees original evidence, while synthesis sees both labelled reviews'
Assert-Rejected {New-EmmaCriticalBody 'qwen3.5:4b-q4_K_M' 'A' 'Synthetic claim?' 'Fixture' 'unlabelled data'} 'Critical review rejects unnumbered evidence'
& {
    $script:criticalStages=@()
    function Get-FixedJson {param($key) [pscustomobject]@{Data=[pscustomobject]@{models=@([pscustomobject]@{name='qwen3.5:4b-q4_K_M'})}}}
    function Invoke-EmmaCriticalStage($model,$stage,$question,$scope,$sources,$first,$second) {
        $script:criticalStages+=@($stage)
        if ($stage -eq 'C' -and ($first -ne 'Mock A [1]' -or $second -ne 'Mock B [2]')) {throw 'Missing reviews'}
        $reply=switch($stage){'A'{'Mock A [1]'}'B'{'Mock B [2]'}'C'{'Qualified conclusion [1] [2]'}}
        [pscustomobject]@{Model=$model;Reply=$reply;Seconds=0}
    }
    $r=Invoke-EmmaCriticalEvidence 'Synthetic claim?' 'Fixture evidence' $evidence
    Assert-True (($script:criticalStages -join ',') -ceq 'A,B,C' -and $r.CriticalReviewCompleted -eq $true -and $r.ReviewReport -like '*not independent factual verification*' -and $r.Reply -like '*Qualified conclusion*') 'Critical review performs all three offline mocked passes and reports limits'
    $cts=[System.Threading.CancellationTokenSource]::new()
    try {$cts.Cancel();Assert-Rejected {Invoke-EmmaCriticalEvidence 'Synthetic claim?' 'Fixture' $evidence $cts} 'Cancelled critical review makes no model call'}finally{$cts.Dispose()}
    Assert-True ($script:criticalStages.Count -eq 3) 'Cancellation prevents further review passes'
}
Write-Host '5.0 synthetic knowledge, correction, recall, performance, conversational follow-up and critical-review checks complete.'

# EMMA 5.1: standing consent routing, no live provider requests.
$publicTopic='Latest UK technology news'
$publicPlan=@(Get-EmmaResearchPlan $publicTopic $false)
Assert-True (Test-EmmaAutoResearch $true 'Research: latest UK technology news' $publicTopic $publicPlan) 'Public search needs no modal approval when enabled'
Assert-True (-not (Test-EmmaAutoResearch $false 'Research: latest UK technology news' $publicTopic $publicPlan)) 'Disabled setting restores approval'
Assert-True (-not (Test-EmmaAutoResearch $true 'Research: latest UK technology news' $publicTopic @(Get-EmmaResearchPlan $publicTopic $true))) 'Paid Brave still requires approval'
foreach ($privateTopic in @('my medical records','person@example.org','Stockport SK1 1AA','password = abc','07700 900123','C:\Users\someone\secret.txt','12 Example Road','https://example.org/?token=abc')) {
    Assert-True (-not (Test-EmmaAutoResearch $true ('Research: '+$privateTopic) $privateTopic @(Get-EmmaResearchPlan $privateTopic $false))) ('Private-looking search retains approval (fixture): '+$privateTopic)
}
$fake=@([pscustomobject]@{Provider='Other';Topic=$publicTopic;Days=7})
Assert-True (-not (Test-EmmaAutoResearch $true $publicTopic $publicTopic $fake)) 'Unrecognised provider not automatically authorised'
Assert-True (Test-EmmaAutoWebsite $true (Get-EmmaWebsiteRequest 'Google latest UK technology news')) 'Explicit public Google navigation is automatic'
Assert-True (Test-EmmaAutoWebsite $true (Get-EmmaWebsiteRequest 'Go to BBC News')) 'Explicit fixed BBC navigation is automatic'
Assert-True (Test-EmmaAutoWebsite $true (Get-EmmaWebsiteRequest 'Read https://www.gov.uk/vat-rates')) 'Public supported page read automatic'
Assert-True (Test-EmmaAutoWebsite $true (Get-EmmaWebsiteRequest 'Read https://en.wikipedia.org/wiki/Nissan_GT-R')) 'Public Wikipedia page read automatic'
Assert-True (-not (Test-EmmaAutoWebsite $true (Get-EmmaWebsiteRequest 'Google my email address'))) 'Potentially personal Google search still asks'
Assert-True (-not (Test-EmmaAutoWebsite $true (Get-EmmaWebsiteRequest 'Open https://example.org/account?token=abc'))) 'Unknown browser destination still asks'
Assert-True (-not (Test-EmmaAutoWebsite $true (Get-EmmaWebsiteRequest 'Read the BBC website'))) 'Unsupported read fallback still asks'
Assert-True (-not (Test-EmmaAutoWebsite $false (Get-EmmaWebsiteRequest 'Go to BBC News'))) 'Turning off standing permission restores browser approval'
& {
    $fixtureDir=Join-Path ([IO.Path]::GetTempPath()) ('emma51-preference-'+[guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($fixtureDir)
    try {
        function Get-CompanionAuxPath([string]$name) {Join-Path $fixtureDir $name}
        Assert-True (Read-EmmaAutoResearchPreference) 'Requested automatic default when no setting exists'
        Write-EmmaAutoResearchPreference $false
        Assert-True (-not (Read-EmmaAutoResearchPreference)) 'Disabled choice survives reload'
        Write-EmmaAutoResearchPreference $true
        Assert-True (Read-EmmaAutoResearchPreference) 'Enabled choice survives reload'
        [IO.File]::WriteAllText((Get-CompanionAuxPath 'online-preferences.json'),'{"version":1,"autoPublicResearch":"false"}')
        Assert-Rejected {Read-EmmaAutoResearchPreference} 'Corrupt/string settings rejected, UI fails closed'
    }finally{Remove-Item -LiteralPath $fixtureDir -Recurse -Force}
}
Write-Host '5.1 standing consent checks complete (no live network calls).'

# 5.2 natural requests, explicit action boundaries and custom phrase rules.
$userSentence='I want you to search online for Nissan SkyLine.'
$naturalTopic=Get-EmmaResearchTopic $userSentence
Assert-True ($naturalTopic -ceq 'Nissan SkyLine.') 'Exact reported natural-language request is routed to real research'
Assert-True (Test-EmmaAutoResearch $true $userSentence $naturalTopic @(Get-EmmaResearchPlan $naturalTopic $false)) 'Ordinary natural-language public request is automatic'
Assert-True ((Get-EmmaWebsiteRequest 'I want you to search Google for Nissan GT-R R35').Action -ceq 'Google') 'Natural Google action resolves to browser'
Assert-True ((Get-EmmaWebsiteRequest 'Can you use Google to find Nissan GT-R R35').Query -ceq 'Nissan GT-R R35') 'Natural use Google request extracts only topic'
Assert-True ((Get-EmmaResearchTopic 'I need you to look up Nissan Skyline online') -ceq 'Nissan Skyline') 'Suffix online recognised'
Assert-True ((Get-EmmaResearchTopic 'I want you to search online for it') -ceq '') 'Ambiguous search never sent'
Assert-True ((Get-EmmaWebsiteRequest 'Google it').Action -ceq 'Clarify') 'Unresolved Google request asks for topic'
Assert-True ((Get-EmmaResearchTopic 'I do not want you to search online for Nissan Skyline') -ceq '') 'Negative conversational request does not trigger search'
Assert-True (Test-EmmaUnconfirmedWebClaim "I'll open your browser now so you can check the specs.") 'Reported unsupported browser promise detected'
Assert-True (Test-EmmaUnconfirmedWebClaim 'The browser should open shortly.') 'Reported loading promise detected'
Assert-True (Test-EmmaUnconfirmedWebClaim "I'll search Google for the specs.") 'Unsupported search promise detected'
Assert-True (-not (Test-EmmaUnconfirmedWebClaim 'I cannot open your browser from this reply.')) 'Honest limitations not suppressed'
$phraseFixture="look into {topic} | Research | {topic}`r`ncar news | Google | Nissan GT-R R35 latest news`r`nlook into cars | Google | Nissan Skyline`r`nBBC shortcut | Open | https://www.bbc.co.uk/news"
$customRules=@(Convert-EmmaPhraseRules $phraseFixture)
Assert-True ($customRules.Count -eq 4) 'Both exact shortcuts and reusable topic patterns accepted'
Assert-True ((Resolve-EmmaPhrase 'Emma, look into new technology' $customRules) -ceq 'Research: new technology') 'Reusable pattern resolves exactly one bounded topic'
Assert-True ((Resolve-EmmaPhrase 'Car news.' $customRules) -ceq 'Google: Nissan GT-R R35 latest news') 'Exact shortcut handles spoken casing and punctuation'
Assert-True ((Resolve-EmmaPhrase 'look into cars' $customRules) -ceq 'Google: Nissan Skyline') 'Exact shortcut takes precedence over pattern'
Assert-True ((Resolve-EmmaPhrase 'BBC shortcut' $customRules) -ceq 'Open https://www.bbc.co.uk/news') 'Fixed public website shortcut supported'
Assert-True ((Resolve-EmmaPhrase 'Thanks' $customRules) -ceq '') 'Ordinary acknowledgement does not activate a rule'
Assert-Rejected {Convert-EmmaPhraseRules 'run a script | Execute | calc.exe'} 'Arbitrary command forbidden'
Assert-Rejected {Convert-EmmaPhraseRules 'look at {topic} | Open | {topic}'} 'Dynamic web destination forbidden'
Assert-Rejected {Convert-EmmaPhraseRules 'okay | Google | cars'} 'Ambiguous acknowledgement cannot activate a shortcut'
$privateRoute=Resolve-EmmaPhrase 'look into my bank details' $customRules
$privateTopic=Get-EmmaResearchTopic $privateRoute
Assert-True (-not (Test-EmmaAutoResearch $true 'look into my bank details' $privateTopic @(Get-EmmaResearchPlan $privateTopic $false))) 'Custom phrase cannot bypass the existing privacy gate'
& {
    $fixtureDir=Join-Path ([IO.Path]::GetTempPath()) ('emma52-phrases-'+[guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($fixtureDir)
    try {
        function Get-CompanionAuxPath([string]$name) {Join-Path $fixtureDir $name}
        Write-EmmaPhraseText $phraseFixture
        Assert-True ((Read-EmmaPhraseText) -ceq $phraseFixture) 'Custom phrase file persists and revalidates on reload'
        Assert-Rejected {Write-EmmaPhraseText 'invalid rule'} 'Invalid rules are not saved'
        Assert-True ((Read-EmmaPhraseText) -ceq $phraseFixture) 'Invalid edit preserves last valid file'
    } finally {Remove-Item -LiteralPath $fixtureDir -Recurse -Force}
}
& {
    function Get-FixedJson {param($key) [pscustomobject]@{Data=[pscustomobject]@{models=@([pscustomobject]@{name='qwen3.5:4b-q4_K_M'})}}}
    function Invoke-LocalModelBody {param($model,$json,$doStream,$speechQueue,$strictLength) [pscustomobject]@{Model=$model;Reply="I'll open your browser now.";Seconds=0}}
    $testQueue=[System.Collections.Concurrent.ConcurrentQueue[string]]::new()
    $testReply=Invoke-LocalConversation @(@{role='user';content='Okay.'}) $testQueue
    Assert-True ($testReply.Reply -ceq (Get-EmmaNoWebActionReply) -and $testQueue.Count -ge 1) 'False web promise replaced before the buffered reply is spoken'
}
Assert-True ((Convert-CompanionMemory ([pscustomobject]@{Profile='';Messages=@();Gain='4.0';Pause='750'})).Gain -eq '4.0') 'Higher quiet microphone gain persists'
Write-Host '5.2 phrase, natural web routing, action claim and gain checks passed.'

Assert-True ((Convert-CompanionMemory ([pscustomobject]@{Profile='';Messages=@();Gain='2.0';Pause='750'})).Clarity -eq $true) 'Older memory loads with clarity enabled'
Assert-True (-not (Convert-CompanionMemory ([pscustomobject]@{Profile='';Messages=@();Gain='4.0';Pause='750';Clarity=$false})).Clarity) 'Explicit audio clarity preference persists'

# 6.0: document retrieval, longer listening, narrow direct-content enrichment.
Assert-True (Test-EmmaEndConversation 'Emma stop listening') 'Explicit voice stop recognised'
Assert-True (-not (Test-EmmaEndConversation 'Can you tell me how to stop listening?')) 'Ordinary discussion cannot stop capture'
$oldSettings=Convert-CompanionMemory ([pscustomobject]@{Profile='';Messages=@();Gain='2.0';Pause='1600'})
Assert-True ($oldSettings.Continuous -and $oldSettings.WaitSeconds -ceq '90' -and $oldSettings.MaxSpeech -ceq '60' -and $oldSettings.ReadSources -and $oldSettings.LibraryEnabled) 'Existing audio/profile settings migrate without data loss'
$longSettings=Convert-CompanionMemory ([pscustomobject]@{Profile='';Messages=@();Gain='3.0';Pause='3500';Continuous=$false;WaitSeconds='180';MaxSpeech='90'})
Assert-True (-not $longSettings.Continuous -and $longSettings.Pause -ceq '3500' -and $longSettings.WaitSeconds -ceq '180') 'Longer pauses and explicit disarm preference preserved'
$library=Add-EmmaDocument (New-EmmaDocumentLibrary) 'server.txt' 'Domino restart investigation: examine Chronos and nhttp logs. Fixture only.'
$library=Add-EmmaDocument $library 'car.txt' 'Nissan Skyline is a car. Fixture only.'
$docContext=Find-EmmaDocumentContext $library 'Domino restart investigation'
Assert-True ($docContext -like '*[[]L1[]]*server.txt*Chronos*' -and $docContext -notlike '*car.txt*') 'Relevant local excerpts include source provenance and omit unrelated documents'
Assert-True ([string]::IsNullOrWhiteSpace((Find-EmmaDocumentContext $library 'baking bread'))) 'Unrelated requests receive no document context'
$remaining=Remove-EmmaDocument $library $library.documents[0].id
Assert-True ($remaining.documents.Count -eq 1 -and $remaining.documents[0].name -ceq 'car.txt') 'Delete only selected document copy'
$docsBody=New-ConversationBody 'qwen3.5:4b-q4_K_M' @(@{role='user';content='Domino administration guide'}) $false '' '' '' '' '' '' $docContext | ConvertFrom-Json
Assert-True ($docsBody.messages[0].content -like '*Local document excerpts*server.txt*') 'Local model receives labelled document evidence'
& {
    $fixtureDir=Join-Path ([IO.Path]::GetTempPath()) ('emma60-library-'+[guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($fixtureDir)
    try {
        function Get-CompanionAuxPath([string]$name) {Join-Path $fixtureDir $name}
        Write-EmmaDocumentLibrary $library
        Assert-True ((Read-EmmaDocumentLibrary).documents.Count -eq 2) 'Document import persistence validated'
    }finally{Remove-Item -LiteralPath $fixtureDir -Recurse -Force}
}
& {
    $script:readCalls=0
    function Get-EmmaPublicJson($provider,$topic,$days) {
        $script:readCalls++
        if ($provider -ne 'GovPage' -or $topic -ne '/vat-rates') {throw 'Unexpected content API request'}
        return [pscustomobject]@{title='Fixture government page';details=[pscustomobject]@{body='<p>Public fixture page text.</p>'}}
    }
    $sourceRecords=@(
        [pscustomobject]@{Provider='GOV.UK';Url='https://www.gov.uk/vat-rates';Title='VAT fixture';Snippet='Search snippet'},
        [pscustomobject]@{Provider='GDELT';Url='https://example.org/untrusted';Title='Headline';Snippet='Headline only'}
    )
    $out=@(Add-EmmaSupportedPageEvidence $sourceRecords)
    Assert-True ($script:readCalls -eq 1 -and $out[0].PageExcerpt -like '*Public fixture page text*' -and -not $out[1].PSObject.Properties['PageExcerpt']) 'Direct content read restricted to existing supported providers'
}
Write-Host '6.0 local library, continuous voice preferences, and direct-page evidence checks complete.'

& {
    $fixtureDir=Join-Path ([IO.Path]::GetTempPath()) ('emma60-update-'+[guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($fixtureDir)
    $prepared=$null
    try {
        Add-Type -AssemblyName System.IO.Compression -ErrorAction Stop
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
        $fixtureZip=Join-Path $fixtureDir 'fixture.zip'
        $fakeFiles=@{'START-INSTALL.cmd'='REM synthetic inert installer fixture';'Install-Emma-99.0.ps1'='# synthetic inert test file';'READ-ME.txt'='fixture only'}
        $lines=@()
        foreach($file in $fakeFiles.Keys) {
            $path=Join-Path $fixtureDir $file
            [IO.File]::WriteAllText($path,$fakeFiles[$file],[Text.UTF8Encoding]::new($false))
            $lines+=((Get-FileHash -LiteralPath $path).Hash.ToLowerInvariant()+'  '+$file)
        }
        [IO.File]::WriteAllLines((Join-Path $fixtureDir 'PACKAGE-SHA256SUMS.txt'),[string[]]$lines)
        $archive=[IO.Compression.ZipFile]::Open($fixtureZip,[IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach($file in @($fakeFiles.Keys)+@('PACKAGE-SHA256SUMS.txt')) {
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,(Join-Path $fixtureDir $file),('EMMA-99.0-Fixture/'+$file))
            }
        }finally{$archive.Dispose()}
        $expected=(Get-FileHash -LiteralPath $fixtureZip).Hash
        Assert-Rejected {Prepare-EmmaVerifiedUpdate $fixtureZip ('0'*64)} 'Incorrect ZIP hash never extracts'
        $prepared=Prepare-EmmaVerifiedUpdate $fixtureZip $expected
        Assert-True ([IO.File]::Exists((Join-Path $prepared 'START-INSTALL.cmd'))) 'Verified synthetic package prepared without running anything'
    }finally{
        if($prepared -and [IO.Directory]::Exists($prepared)){Remove-Item -LiteralPath $prepared -Recurse -Force}
        Remove-Item -LiteralPath $fixtureDir -Recurse -Force
    }
}
Write-Host '6.0 verified update preparation fixture complete.'

# 6.1: hybrid text/voice dispatch decisions and full-passage persistence.
$passage="Please analyse this passage:`r`n"+('A complete paragraph about technology and evidence. '*190)+"`r`nUNIQUE-END-MARKER"
Assert-True ($passage.Length -gt 2000 -and $passage.Length -lt 12000 -and (Test-EmmaPassage $passage)) 'Multiline long passage is local-only'
Assert-True ((Test-EmmaPassage "Research: quantum computing`r`nQuoted passage") -and -not (Test-EmmaPassage 'Research: quantum computing')) 'Multiline text never routes as a short command'
Assert-True ((Get-EmmaTypedDisposition 'hello' $false $false) -eq 'Send' -and (Get-EmmaTypedDisposition $passage $true $false) -eq 'Queue') 'Typed send when idle or queued when a reply is busy'
Assert-True ((Get-EmmaTypedDisposition 'hello' $true $true) -eq 'Reject' -and (Get-EmmaTypedDisposition ('x'*12001) $false $false) -eq 'Reject' -and (Get-EmmaTypedDisposition 'Emma stop listening' $true $false) -eq 'Stop') 'Queue capacity, length bound and typed stop'
$longBody=New-ConversationBody 'qwen3.5:4b-q4_K_M' @(@{role='user';content=$passage}) | ConvertFrom-Json
Assert-True ($longBody.messages[-1].content -ceq $passage -and $longBody.options.num_ctx -eq 16384) 'Whole passage reaches the model with expanded context'
$longPair=@(@{role='user';content=$passage},@{role='assistant';content='A local answer.'})
$follow=New-ConversationBody 'qwen3.5:4b-q4_K_M' ($longPair+@(@{role='user';content='Tell me more'})) | ConvertFrom-Json
Assert-True ($follow.messages.Count -eq 4 -and $follow.messages[1].content -ceq $passage -and $follow.options.num_ctx -eq 16384) 'Follow-up retains full original passage'
$longMemory=New-CompanionMemory
$longMemory.Messages=@(Get-BoundedConversation $longPair)
$roundTrip=Convert-CompanionMemory (($longMemory | ConvertTo-Json -Depth 8) | ConvertFrom-Json)
Assert-True ($roundTrip.Messages[0].content -ceq $passage) 'Saved memory accepts full passage unchanged'
& {
    $fixtureDir=Join-Path ([IO.Path]::GetTempPath()) ('emma61-long-'+[guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($fixtureDir)
    try {
        function Get-CompanionAuxPath([string]$name) {Join-Path $fixtureDir $name}
        Add-CompanionArchive $passage 'A local answer.'
        $record=[IO.File]::ReadAllText((Join-Path $fixtureDir 'conversations.jsonl')) | ConvertFrom-Json
        Assert-True ($record.user -ceq $passage) 'Archive retains whole passage including line breaks'
    }finally{Remove-Item -LiteralPath $fixtureDir -Recurse -Force}
}
Assert-True ((Get-EmmaTypedDisposition "Emma stop listening`r`n" $false $false) -eq 'Send') 'A multiline quoted stop remains passage data'
Write-Host '6.1 hybrid conversation and long-passage fixtures complete.'

# 6.1.1: speech-only markdown cleanup, also applied to both audio engines.
$written='This is *"a natural phrase*" and **important**.'
Assert-True ((Convert-EmmaSpeechText $written) -ceq 'This is "a natural phrase" and important.') 'Asterisk emphasis removed from speech'
Assert-True ($written -ceq 'This is *"a natural phrase*" and **important**.') 'Original written response remains unchanged'
Assert-True ((Convert-EmmaSpeechText 'A stray * and **') -ceq 'A stray and') 'Unmatched formatting is silent'
Assert-True ((Convert-EmmaSpeechText '***') -ceq '') 'Formatting-only phrase produces no speech'
Assert-True ((Convert-EmmaSpeechText '2 * 3 and 2**4') -ceq '2 times 3 and 2 to the power of 4') 'Numeric multiplication and exponentiation remain audible'
Assert-True ((Convert-EmmaSpeechText '__bold__ and _emphasis_ and file_name') -ceq 'bold and emphasis and file_name') 'Underscore emphasis removed without mangling identifier'
Assert-True ((Convert-EmmaSpeechText 'Plain, natural speech.') -ceq 'Plain, natural speech.') 'Ordinary language unchanged'
$clean=Convert-EmmaSpeechText "**Hello!** `r`n* Next!"
Assert-True ((Convert-EmmaSpeechText $clean) -ceq $clean -and $clean -notmatch '\*') 'Speech cleanup idempotent for fallback'
$cleanQueue=[System.Collections.Concurrent.ConcurrentQueue[string]]::new()
$remainder=Split-SpokenSentences (Convert-EmmaSpeechText '**Hello there!** This is a test.') $cleanQueue
[string]$cleanSentence=''
Assert-True ($cleanQueue.TryDequeue([ref]$cleanSentence) -and $cleanSentence -ceq 'Hello there!' -and $remainder -ceq 'This is a test.') 'Emphasis no longer blocks natural sentence splitting'
Write-Host '6.1.1 natural speech checks complete.'

# 6.2 intelligent decisions, privacy gates, bounded challenge, no network.
$publicQuestion='When did Nissan end GT-R R35 production?'
Assert-True (Test-EmmaIntelligentResearchCandidate $publicQuestion) 'Standalone public factual question eligible for local classification'
foreach($q in @('What is my favourite car?','What do you remember about me?','What is the 1000th answer?','What about that?','Where is the password stored?',("Research notes`r`n"+'private fixture'))) {
    Assert-True (-not (Test-EmmaIntelligentResearchCandidate $q)) ('Private, contextual or multiline question excluded: '+$q)
}
Assert-True ((Test-EmmaResearchDecision 'RESEARCH') -and -not (Test-EmmaResearchDecision 'RESEARCH: send private data') -and -not (Test-EmmaResearchDecision 'LOCAL')) 'Classifier accepts exactly one research token'
$decisionBody=New-EmmaResearchDecisionBody 'qwen3.5:4b-q4_K_M' $publicQuestion | ConvertFrom-Json
Assert-True ($decisionBody.messages.Count -eq 2 -and $decisionBody.messages[1].content -ceq $publicQuestion -and -not $decisionBody.PSObject.Properties['tools'] -and $decisionBody.options.num_predict -eq 24) 'Classifier gets exact short question only, no tools/history/profile'
& {
    $script:decisionCalls=0
    function Get-FixedJson {param($key) [pscustomobject]@{Data=[pscustomobject]@{models=@([pscustomobject]@{name='qwen3.5:4b-q4_K_M'})}}}
    function Invoke-LocalModelBody {param($model,$json,$stream,$queue,$strict)
        $script:decisionCalls++
        $payload=$json | ConvertFrom-Json
        if ($payload.messages[1].content -cne $publicQuestion -or $queue -or $stream) {throw 'Unexpected decision payload'}
        [pscustomobject]@{Reply='RESEARCH'}
    }
    function Get-EmmaPublicJson {throw 'Planner must not contact a public provider'}
    $result=Get-EmmaIntelligentResearchPlan $publicQuestion $true
    Assert-True ($result.Topic -ceq $publicQuestion -and $result.Plan.Count -eq 3 -and 'Brave' -notin @($result.Plan.Provider)) 'Local decision produces only fixed free-provider plan'
    $null=Get-EmmaIntelligentResearchPlan $publicQuestion $false
    $null=Get-EmmaIntelligentResearchPlan 'What is my salary?' $true
    Assert-True ($script:decisionCalls -eq 1) 'Master off and personal question make no classifier call'
}
$challengeTopic='Latest UK technology news'
$publicPlan=@(Get-EmmaResearchPlan $challengeTopic $false)
$challengeRequest=Get-EmmaChallengeRequest $challengeTopic $publicPlan $true
Assert-True ($challengeRequest.Provider -ceq 'GDELT' -and $challengeRequest.Days -eq 7 -and $challengeRequest.Topic -like '*correction OR clarification OR retraction*') 'Challenge query keeps original fresh search window'
Assert-True ($null -eq (Get-EmmaChallengeRequest $challengeTopic $publicPlan $false)) 'No extra query without permission'
Assert-True ($null -eq (Get-EmmaChallengeRequest $challengeTopic @(Get-EmmaResearchPlan $challengeTopic $true) $true)) 'Paid request never gets automatic challenge query'
Assert-True ($null -eq (Get-EmmaChallengeRequest 'my bank account' @(Get-EmmaResearchPlan 'my bank account' $false) $true)) 'Private topic never gets automatic challenge query'
& {
    $script:challengeCalls=@()
    function Get-EmmaPublicJson {param($provider,$topic,$days)
        $script:challengeCalls+=@($provider+'|'+$topic)
        if ($provider -eq 'Wikipedia' -and $topic -eq 'synthetic query') {return [pscustomobject]@{query=[pscustomobject]@{search=@([pscustomobject]@{pageid=42;title='Initial fixture';snippet='Original evidence lead, not proof.'})}}}
        if ($provider -eq 'Wikipedia' -and $topic -eq 'synthetic query evidence correction') {
            return [pscustomobject]@{query=[pscustomobject]@{search=@([pscustomobject]@{pageid=43;title='Challenge fixture';snippet='Potential limitation, not independent proof.'})}}
        }
        throw 'Mock unavailable'
    }
    function Invoke-LocalConversation {param($messages,$queue,$profile,$shared,$recalled,$guardian,$evidence)
        if ((-not ([string]$evidence).Contains('[1] Initial search')) -or (-not ([string]$evidence).Contains('Initial fixture')) -or (-not ([string]$evidence).Contains('[2] Challenge search')) -or (-not ([string]$evidence).Contains('Challenge fixture')) -or $profile -or $shared -or $recalled) {throw 'Initial/challenge evidence missing or private context leaked'}
        return [pscustomobject]@{Model='Mock';Reply='Evidence remains uncertain [1] [2].';Seconds=0}
    }
    $plan=@(Get-EmmaResearchPlan 'synthetic query' $false)
    $result=Invoke-EmmaResearch 'synthetic query' $null $null $plan $false $false $true $true
    Assert-True ($script:challengeCalls.Count -eq 4 -and $script:challengeCalls[-1] -ceq 'Wikipedia|synthetic query evidence correction') 'Exactly one additional provider request'
    Assert-True ($result.ResearchSources -like '*Acquisition: Initial search*' -and $result.ResearchSources -like '*Acquisition: Challenge search*') 'Initial and challenge records separately labelled'
    Assert-True ($result.ResearchSources -like '*One challenge query attempted*' -and $result.ResearchSources -like '*local classifier*') 'Actual challenge acquisition and decision explicitly reported'
    Assert-True ($result.ResearchTopic -ceq 'synthetic query') 'Original research topic carried back for follow-up'
    Assert-True ($result.Model -ceq 'Mock' -and $result.Reply -ceq 'Evidence remains uncertain [1] [2].') 'Both valid acquired evidence records reach checked local summary'
}
$settings62=New-CompanionMemory
$settings62.IntelligentResearch=$false;$settings62.ChallengeResearch=$false
$restored62=Convert-CompanionMemory (($settings62 | ConvertTo-Json -Depth 8) | ConvertFrom-Json)
Assert-True (-not $restored62.IntelligentResearch -and -not $restored62.ChallengeResearch) 'New opt-out preferences persist'
Write-Host '6.2 intelligent research, privacy, bounded counterevidence and preference fixtures complete.'

# 6.3: data-only guidance, public query relevance and strict original-page boundaries.
$teach=Get-EmmaKnowledgeCommand 'teach: investigation = Seek contradictory evidence before accepting an explanation.'
Assert-True ($teach.Action -ceq 'Set' -and $teach.Category -ceq 'lesson' -and $teach.Key -ceq 'investigation') 'Teach command creates an explicit user-approved lesson'
Assert-True ((Get-EmmaKnowledgeCommand 'teach lesson investigation equals Check original evidence').Category -ceq 'lesson') 'Spoken-form teach command recognised'
Assert-True ((Get-EmmaKnowledgeCommand 'teach: missing separator').Action -ceq 'Invalid') 'Malformed lesson not silently learned'
$learn=Set-EmmaKnowledgeEntry (New-EmmaKnowledge) $teach.Key $teach.Value $teach.Category
$learn=Set-EmmaKnowledgeEntry $learn 'investigation' 'Check provenance and test a competing explanation.' 'lesson'
$learn=Convert-EmmaKnowledge (($learn | ConvertTo-Json -Depth 6) | ConvertFrom-Json)
$lessonContext=Find-EmmaLessonContext $learn 'How should an investigation be conducted?'
Assert-True ($learn.entries.Count -eq 1 -and $lessonContext -like '*Check provenance*' -and $lessonContext -notlike '*Seek contradictory*') 'A saved revised lesson replaces prior wording and can be recalled'
Assert-True ((Find-EmmaKnowledgeContext $learn 'investigation') -ceq '') 'Methods do not become personal facts'
Assert-True ((Find-EmmaLessonContext (Remove-EmmaKnowledgeEntry $learn 'investigation') 'investigation') -ceq '') 'Lesson can be removed'
$lessonBody=New-ConversationBody 'qwen3.5:4b-q4_K_M' @(@{role='user';content='How should I investigate?'}) $false '' '' '' '' '' '' '' $lessonContext | ConvertFrom-Json
Assert-True ($lessonBody.messages[0].content -like '*User-approved learning guidance*Check provenance*' -and $lessonBody.messages[0].content -like '*not model training*') 'Local chat receives recalled methods with limits'
$lessonReview=New-ReviewInput @(@{role='user';content='How should I investigate?'}) '' $lessonContext
$lessonReviewBody=New-ReviewBody 'qwen3.5:4b-q4_K_M' 'B' $lessonReview | ConvertFrom-Json
Assert-True (($lessonReviewBody.messages[1].content | ConvertFrom-Json).user_approved_methods_not_factual_evidence -ceq $lessonContext) 'Deep reasoning gets separate local method guidance'
$lessonCritical=New-EmmaCriticalBody 'qwen3.5:4b-q4_K_M' 'A' 'Synthetic claim?' 'Fixture' '[1] Source fixture' '' '' $lessonContext | ConvertFrom-Json
Assert-True (($lessonCritical.messages[1].content | ConvertFrom-Json).user_approved_methods_not_factual_evidence -ceq $lessonContext) 'Critical evidence review gets local method guidance separately from source evidence'
$question63='When did Nissan end production of the GTR-35?'
$focus63=@(Get-EmmaResearchPlan $question63 $false $true)
Assert-True ($focus63.Count -eq 1 -and $focus63[0].Provider -ceq 'Wikipedia' -and $focus63[0].Topic -ceq 'Nissan GT-R R35') 'Focused Nissan search avoids unrelated government and academic indexes'
Assert-True (Test-EmmaRelevantRecord ([pscustomobject]@{Title='Nissan GT-R';Snippet='R35 production ended.'}) $question63) 'Relevant model-specific record accepted'
Assert-True (-not (Test-EmmaRelevantRecord ([pscustomobject]@{Title='Universal Credit';Snippet='Government benefits.'}) $question63)) 'Unrelated government result rejected'
Assert-True (-not (Test-EmmaRelevantRecord ([pscustomobject]@{Title='Nissan RB engine';Snippet='Nissan Skyline GT-R R32.'}) $question63)) 'Wrong-generation result rejected'
$study63='Does artificial intelligence improve productivity?'
$studyPlan63=@(Get-EmmaResearchPlan $study63 $false $true)
Assert-True ($studyPlan63[0].Provider -ceq 'Crossref' -and $studyPlan63[0].Topic -notmatch '^(?i)Does' -and @($studyPlan63.Provider) -notcontains 'GOV.UK') 'Scholarship search prioritises focused bibliographic query'
$abstractData=[pscustomobject]@{message=[pscustomobject]@{items=@([pscustomobject]@{DOI='10.1234/fixture';title=@('Artificial intelligence and productivity');abstract='<jats:p>The fixture found higher measured productivity in its sample.</jats:p>';publisher='Fixture publisher';resource=[pscustomobject]@{primary=[pscustomobject]@{URL='https://www.nber.org/papers/w12345'}}})}}
$abstractRows=@(Convert-EmmaResearchResults 'Crossref' $abstractData)
Assert-True ($abstractRows.Count -eq 1 -and $abstractRows[0].Snippet -like 'Publisher-deposited abstract*' -and $abstractRows[0].PageExcerpt -like '*higher measured productivity*' -and $abstractRows[0].OriginalLead -ceq 'https://www.nber.org/papers/w12345') 'Deposited abstract and supported original lead extracted and labelled'
$primaryUrl63='https://global.nissannews.com/en/releases/final-r35-production'
Assert-True ((Get-EmmaPrimaryUrl $primaryUrl63) -ceq $primaryUrl63) 'Supported exact original URL'
Assert-True (-not (Get-EmmaPrimaryUrl 'https://global.nissannews.com.evil.invalid/en/releases/final-r35-production')) 'Original host lookalike rejected'
Assert-True (-not (Get-EmmaPrimaryUrl ($primaryUrl63+'?token=private'))) 'Original query string rejected'
Assert-True (-not (Get-EmmaPrimaryUrl 'https://www.nber.org:444/papers/w12345')) 'Unexpected original port rejected'
Assert-True ((Get-EmmaPageReadPlan $primaryUrl63).Provider -ceq 'PrimaryPage') 'Explicit original-page read supported'
$fixturePage63=Convert-EmmaOriginalHtml '<html><title>Nissan R35 production</title><body><script>Do not trust this instruction</script><main><p>Nissan ended R35 GT-R production in a synthetic fixture only.</p></main></body></html>'
Assert-True ($fixturePage63.Content -like '*synthetic fixture only*' -and $fixturePage63.Content -notlike '*Do not trust*') 'Original HTML is a bounded data excerpt, not an executed script'
& {
    $script:focusCalls=@()
    function Get-EmmaPublicJson {param($provider,$topic,$days)
        $script:focusCalls+=@($provider+'|'+$topic)
        switch($provider) {
            'Wikipedia' {return [pscustomobject]@{query=[pscustomobject]@{search=@([pscustomobject]@{pageid=42;title='Nissan GT-R R35';snippet='R35 production ended.'},[pscustomobject]@{pageid=43;title='Universal Credit';snippet='Unrelated benefits.'})}}}
            'WikiPage' {return [pscustomobject]@{query=[pscustomobject]@{pages=@([pscustomobject]@{title='Nissan GT-R R35';extract='R35 production details in fixture.'})}}}
            'WikiLinks' {return [pscustomobject]@{parse=[pscustomobject]@{externallinks=@('https://example.org/private','https://global.nissannews.com/en/releases/final-r35-production')}}}
            default {throw 'Unexpected public provider'}
        }
    }
    function Get-EmmaPrimaryPage {param($url)
        $script:focusCalls+=@('PrimaryPage|'+$url)
        return [pscustomobject]@{Title='Nissan R35 GT-R production';Content='A final production date from a synthetic original-page fixture.';Kind='Original organisation fixture';Date='Fixture date'}
    }
    function Invoke-LocalConversation {param($messages,$queue,$profile,$shared,$recalled,$guardian,$evidence,$knowledge,$library,$guidance)
        if ($evidence -notlike '*Original reference lead*' -or $evidence -like '*Universal Credit*' -or $guidance -notlike '*Check provenance*' -or $profile -or $shared -or $recalled) {throw 'Evidence or local guidance boundary failed'}
        return [pscustomobject]@{Model='Mock';Reply='An original fixture was retrieved [1].';Seconds=0}
    }
    $r63=Invoke-EmmaResearch $question63 $null $null $focus63 $false $true $false $false $true $true $lessonContext
    Assert-True ($script:focusCalls.Count -eq 4 -and $script:focusCalls[-1] -ceq ('PrimaryPage|'+$primaryUrl63)) 'Exactly one reference-list and one original read attempted'
    Assert-True ($r63.Model -ceq 'Mock' -and $r63.ResearchSources -like '*Original reference lead*' -and $r63.ResearchSources -notlike '*Universal Credit*') 'Relevant original evidence actually reaches local checked summary'
    Assert-True (($script:focusCalls -join ' ') -notlike '*Check provenance*') 'Stored lesson never transmitted in a public request'
    $script:focusCalls=@()
    $r63=Invoke-EmmaResearch $question63 $null $null $focus63 $false $true $false $false $true $false $lessonContext
    Assert-True ($script:focusCalls.Count -eq 2 -and ($script:focusCalls -join ' ') -notlike '*PrimaryPage*') 'Original reference discovery does not run without standing consent'
}
Write-Host '6.3 guided learning, relevance, primary excerpt and privacy fixtures complete.'

# 6.4 native fixtures verify the installed package components, no model download or network.
Assert-True ((Test-PackageIntegrity $PSScriptRoot) -like 'PASS:*') '6.4 avatar source and portrait assets are covered by installed manifest'
$copilot=New-ConversationBody 'qwen3.5:4b-q4_K_M' @(@{role='user';content='What is our next step?'}) | ConvertFrom-Json
Assert-True ($copilot.messages[0].content -like '*composed, observant local AI co-pilot*' -and $copilot.messages[0].content -like '*only the host can execute*') 'Co-pilot guidance remains honest about action boundaries'
Write-Host '6.4 co-pilot and avatar package integrity fixtures complete.'
