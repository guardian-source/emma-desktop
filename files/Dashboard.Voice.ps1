# Local Whisper capture, Piper playback, and asynchronous Ollama conversation.
. (Join-Path $PSScriptRoot 'Dashboard.Voice.Core.ps1')
. (Join-Path $PSScriptRoot 'Dashboard.Memory.ps1')
. (Join-Path $PSScriptRoot 'Dashboard.Guardian.ps1')
$script:voiceRoot=$PSScriptRoot
$script:lastGuardianEvidence=''
$script:voiceEngine=$null
$script:voiceSynth=$null
$script:neuralProc=$null
$script:neuralBusy=$false
$script:neuralPlaying=$false
$script:avatarActive=$false
$script:avatarFaulted=$false
$script:avatarFaultMessage=''
$script:avatarMap=$null
$script:avatarStream=$null
$script:avatarMapName=''
$script:avatarSeq=[long]-1
$script:avatarRendered=$null
$script:avatarSelectedVoice=''
$script:avatarReady=$null
$script:avatarProvider=''
$script:avatarFPS=0
$script:avatarLastFPS=0
$script:avatarSetupProcess=$null
$script:avatarHome=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'EMMACompanion\Avatar64'
$script:avatarSetupText='Visual model not installed. Setup visual AI.'
$script:avatarNextStatus=[datetime]::MinValue
$script:neuralLine=$null
$script:neuralErr=$null
$script:neuralClock=$null
$script:neuralMessage=$null
$script:neuralPython='C:\EMMA\Voice312\Scripts\python.exe'
$script:listenPython='C:\EMMA\Listen312\Scripts\python.exe'
$script:listenActive=$false
$script:listenReady=$false
$script:listenMode='normal'
$script:lastSpokenText=''
$script:recallEnabled=$true
$script:listenLine=$null
$script:listenErr=$null
$script:listenClock=$null
$script:voiceArmed=$false
$script:autoListenPending=$false
$script:autoListenTries=0
$script:autoListenAt=[datetime]::MinValue
$script:interruptCapturing=$false
$script:pendingInterrupt=$null
$script:voiceNext=[datetime]::MinValue
$script:conversation=@()
$script:worker=$null
function Add-EmmaLocalTurn([string]$user,[string]$reply) {
    # A reply she produces without the model still belongs in the conversation she reads back from.
    # Without this, "what did I just say" returned an older turn and the model never saw what had
    # just been agreed locally, so she would answer as though the exchange had not happened.
    if ([string]::IsNullOrWhiteSpace($user) -or [string]::IsNullOrWhiteSpace($reply)) {return}
    $script:conversation+=@{role='user';content=$user}
    $script:conversation+=@{role='assistant';content=$reply}
    $script:conversation=@(Get-BoundedConversation $script:conversation)
}
$script:reviewCancel=$null
$script:speechQueue=[System.Collections.Concurrent.ConcurrentQueue[string]]::new()
$script:workerResult=$null
$script:workerDiscard=$false
$script:pendingMessage=$null
$script:closePending=$false
$script:recognitionMs=$null
$script:replyMs=$null
$script:synthesisMs=$null
$script:sessionMetrics=New-EmmaMetrics
$script:metricsSaved=New-EmmaMetrics
$script:lifetimeMetrics=New-EmmaMetrics
$script:canRate=$false
$script:lastRatePrompt=''
$script:lastRateReply=''
$script:turnClock=$null
$script:loadingAutoPreference=$false
$script:activePhraseRules=@()
$script:routeInProgress=$false
$script:queuedTyped=$null
$script:docRows=@()
$script:preparedUpdate=''
$script:preparedZip=''
$script:preparedHash=''
$script:lastPublicTopic=''
$script:pendingLookupOffer=''
$script:savedPhraseText=''
$script:voiceBoldFont=$null
$voiceTimer=New-Object Windows.Forms.Timer
$voiceTimer.Interval=75



# Shared memory mailbox: one latest JPEG frame from the local neural helper.
# No network, disk-frame cache, microphone, or external browser is involved.
function Reset-EmmaAvatarImage {
    if ($avatarPicture.Image -ne $avatarIdleImage) {$avatarPicture.Image=$avatarIdleImage}
    if ($null -ne $script:avatarRendered) {$script:avatarRendered.Dispose();$script:avatarRendered=$null}
}
function Close-EmmaAvatarMailbox {
    Reset-EmmaAvatarImage
    if ($null -ne $script:avatarStream) {$script:avatarStream.Dispose();$script:avatarStream=$null}
    if ($null -ne $script:avatarMap) {$script:avatarMap.Dispose();$script:avatarMap=$null}
    $script:avatarMapName='';$script:avatarSeq=[long]-1
}
function Open-EmmaAvatarMailbox {
    Close-EmmaAvatarMailbox
    $script:avatarMapName='Local\EmmaAvatar64-'+[guid]::NewGuid().ToString('N')
    $script:avatarMap=[IO.MemoryMappedFiles.MemoryMappedFile]::CreateNew($script:avatarMapName,1048576)
    $script:avatarStream=$script:avatarMap.CreateViewStream(0,1048576,[IO.MemoryMappedFiles.MemoryMappedFileAccess]::Read)
}
function Read-EmmaAvatarFrame {
    if ($null -eq $script:avatarStream) {return}
    $source=$script:avatarStream
    try {
        $header=New-Object byte[] 12
        $source.Position=0
        if ($source.Read($header,0,12) -ne 12) {return}
        $seq=[BitConverter]::ToInt64($header,0)
        $len=[BitConverter]::ToUInt32($header,8)
        if ($seq -le 0 -or $seq % 2 -ne 0 -or $seq -eq $script:avatarSeq -or $len -lt 4 -or $len -gt 1048564) {return}
        $bytes=New-Object byte[] ([int]$len)
        $read=0
        while($read -lt $bytes.Length) {
            $n=$source.Read($bytes,$read,$bytes.Length-$read)
            if ($n -le 0) {return}
            $read+=$n
        }
        $check=New-Object byte[] 8
        $source.Position=0
        if ($source.Read($check,0,8) -ne 8 -or [BitConverter]::ToInt64($check,0) -ne $seq) {return}
        if ($bytes[0] -ne 255 -or $bytes[1] -ne 216) {return}
        $in=[IO.MemoryStream]::new($bytes);$image=$null
        try {
            $image=[Drawing.Image]::FromStream($in)
            if ($image.Width -ne 640 -or $image.Height -ne 640) {return}
            $bitmap=[Drawing.Bitmap]::new($image)
        }finally {if($image){$image.Dispose()};$in.Dispose()}
        $old=$script:avatarRendered
        $script:avatarRendered=$bitmap
        $avatarPicture.Image=$bitmap
        if($null -ne $old){$old.Dispose()}
        $script:avatarSeq=$seq
    } catch {}
}
function Read-EmmaVisualReady {
    try {
        $path=Join-Path $script:avatarHome 'ready.json'
        $py=Join-Path $script:avatarHome 'runtime\Scripts\python.exe'
        $model=Join-Path $script:avatarHome 'wav2lip_gan.onnx'
        if(-not (Test-Path -LiteralPath $path -PathType Leaf) -or -not (Test-Path -LiteralPath $py -PathType Leaf) -or -not (Test-Path -LiteralPath $model -PathType Leaf)){return $null}
        if((Get-Item -LiteralPath $path).Length -gt 10000){return $null}
        $data=[IO.File]::ReadAllText($path)|ConvertFrom-Json -ErrorAction Stop
        if($data.version -ne 64 -or $data.model_sha256 -cne '4e67552e9bb8f981eab6d8a03ab3436fa57c3c450704512969bf51f88ccb2d28' -or $data.voice -isnot [string] -or $data.voice -notmatch '(?i)^[A-Z]:\\.*jenny[^\\]*\.onnx$' -or [int]$data.target_fps -notin @(10,12,15,18,20,24,25) -or -not(Test-Path -LiteralPath $data.voice -PathType Leaf)){return $null}
        return $data
    }catch{return $null}
}
function Refresh-EmmaVisualStatus {
    $new=Read-EmmaVisualReady
    if($null -ne $new -and $null -eq $script:avatarReady) {
        $script:avatarReady=$new
        if(-not $script:avatarFaulted){$avatarAnimate.Checked=$true}
    }else{$script:avatarReady=$new}
    if($null -ne $script:avatarSetupProcess -and $script:avatarSetupProcess.HasExited) {
        $script:avatarSetupProcess.Dispose();$script:avatarSetupProcess=$null
        if($script:avatarReady){$script:avatarFaulted=$false;$avatarAnimate.Checked=$true}
    }
    if($script:avatarReady) {
        $last=if($script:avatarLastFPS -gt 0){' • last '+$script:avatarLastFPS+' fps'}else{''}
        $enabledText=if($avatarAnimate.Checked){'Visual engine ready'}else{'Visual engine available (voice only)'}
        $script:avatarSetupText=$enabledText+' • '+$script:avatarReady.provider+' • target '+$script:avatarReady.target_fps+' fps'+$last
        if($script:avatarFaulted -and $script:avatarFaultMessage){$script:avatarSetupText='Visual playback failed: '+$script:avatarFaultMessage}
    }else{
        $script:avatarSetupText='Visual model not installed. Setup visual AI.'
        $p=Join-Path $script:avatarHome 'setup-status.json'
        try{
            if((Test-Path -LiteralPath $p -PathType Leaf) -and (Get-Item -LiteralPath $p).Length -le 10000){
                $st=[IO.File]::ReadAllText($p)|ConvertFrom-Json -ErrorAction Stop
                if($st.message -is [string]){$script:avatarSetupText=$st.message.Substring(0,[Math]::Min(220,$st.message.Length))}
            }
        }catch{}
    }
}
$avatarTimer=New-Object Windows.Forms.Timer
$avatarTimer.Interval=33
$avatarTimer.Add_Tick({
    if([datetime]::Now -ge $script:avatarNextStatus) {
        $script:avatarNextStatus=[datetime]::Now.AddSeconds(1)
        Refresh-EmmaVisualStatus
        $avatarSetup.Enabled=(-not (Test-EmmaReplyBusy) -and -not $script:voiceArmed -and $null -eq $script:avatarSetupProcess)
        $avatarVoice.Enabled=$avatarSetup.Enabled
        $avatarAnimate.Enabled=($null -ne $script:avatarReady -and -not (Test-EmmaReplyBusy))
    }
    if($script:avatarActive -and $script:neuralPlaying){
        Read-EmmaAvatarFrame
        $avatarState.Text='Speaking • neural '+$script:avatarProvider+' • '+$script:avatarFPS+' fps target'
    }else{
        Reset-EmmaAvatarImage
        $talking=($script:neuralPlaying -or ($null -ne $script:voiceSynth -and $script:voiceSynth.State -eq 'Speaking'))
        $avatarState.Text=if($talking){'Speaking • voice only'}elseif($script:neuralBusy){if($script:avatarActive){'Preparing synchronized audio and neural frames'}else{'Preparing voice'}}elseif($null -ne $script:worker){'Thinking'}elseif($script:listenActive -and $script:listenReady){'Listening'}elseif($script:listenActive){'Recognising speech'}else{$script:avatarSetupText}
    }
})
$avatarAnimate.Add_CheckedChanged({if($avatarAnimate.Checked){$script:avatarFaulted=$false;$script:avatarFaultMessage=''}})
$avatarVoice.Add_Click({
    $pick=New-Object Windows.Forms.OpenFileDialog
    try{
        $pick.Title='Select your existing Jenny Piper ONNX model';$pick.Filter='Jenny ONNX voice (*.onnx)|*.onnx'
        $pick.InitialDirectory='C:\EMMA\Voice'
        if($pick.ShowDialog() -eq 'OK'){
            $path=$pick.FileName
            if($path -notmatch '(?i)^[A-Z]:\\.*jenny[^\\]*\.onnx$' -or -not (Test-Path -LiteralPath ($path+'.json') -PathType Leaf)){
                [void][Windows.Forms.MessageBox]::Show('Choose the installed Jenny .onnx file with its .onnx.json configuration.','Select Jenny voice','OK','Information');return
            }
            $script:avatarSelectedVoice=$path
            Set-VoiceMessage ('Selected '+[IO.Path]::GetFileName($path)+'. Click Setup visual AI to verify it.')
        }
    }finally{$pick.Dispose()}
})
$avatarSetup.Add_Click({
    if($script:voiceArmed -or (Test-EmmaReplyBusy) -or $null -ne $script:avatarSetupProcess){return}
    if(-not (Test-Path -LiteralPath $script:neuralPython -PathType Leaf)){[void][Windows.Forms.MessageBox]::Show('The existing Jenny Voice312 Python environment is missing.','Visual setup','OK','Warning');return}
    $prompt="Install the optional neural talking portrait? This creates a separate local Python environment and downloads binary dependencies from PyPI plus a 145 MB third-party Wav2Lip ONNX model from Hugging Face. The model SHA-256 is pinned; third-party code and models are not independently security audited. Wav2Lip weights are for personal/research use, not commercial use. The installer benchmarks the GPU and tests your existing local Jenny voice. No conversation text, audio, photo from your camera, memory or credentials are uploaded. Continue?"
    if([Windows.Forms.MessageBox]::Show($prompt,'Approve one-time visual setup','YesNo','Question') -ne 'Yes'){return}
    try{
        $script:avatarFaulted=$false
        if($script:avatarActive){Stop-NeuralVoice}
        $psi=New-Object Diagnostics.ProcessStartInfo
        $psi.FileName=$script:neuralPython
        $psi.Arguments='"'+(Join-Path $script:voiceRoot 'Avatar64.py')+'" --setup --home "'+$script:avatarHome+'"'
        if($script:avatarSelectedVoice){$psi.Arguments+=' --voice "'+$script:avatarSelectedVoice+'"'}
        $psi.UseShellExecute=$true
        $script:avatarSetupProcess=[Diagnostics.Process]::Start($psi)
        $avatarSetup.Enabled=$false;$avatarVoice.Enabled=$false
        $script:avatarSetupText='Visual setup running. The separate window shows download and benchmark progress.'
        Set-VoiceMessage 'Visual setup started. Emma remains usable with ordinary voice.'
    }catch{Set-VoiceMessage ('Visual setup could not start: '+$_.Exception.Message)}
})
Refresh-EmmaVisualStatus
$avatarTimer.Start()
$form.Add_FormClosed({
    $avatarTimer.Stop();$avatarTimer.Dispose()
    Close-EmmaAvatarMailbox
    $avatarPicture.Image=$null
    if($avatarIdleImage){$avatarIdleImage.Dispose()}
    if($script:avatarSetupProcess){$script:avatarSetupProcess.Dispose()}
})
function Set-VoiceMessage([string]$message) {$voiceState.Text=$message}
function Refresh-EmmaKnowledgeUI {
    try {$knowledgeList.Text=Format-EmmaKnowledge (Read-EmmaKnowledge)}catch{$knowledgeList.Text='Knowledge unavailable; inspect the local file before editing. Existing notes are unchanged.'}
}
function Refresh-EmmaMetricsUI {
    try {$metricsBox.Text=(Format-EmmaMetrics $script:sessionMetrics 'THIS SESSION')+"`r`n`r`n"+(Format-EmmaMetrics $script:lifetimeMetrics 'SAVED AGGREGATES (last manual save)')+"`r`n`r`nNo conversation text or research query is stored in these totals."}catch{$metricsBox.Text='Performance totals unavailable.'}
    $rateHelpful.Enabled=$script:canRate
    $rateCorrection.Enabled=$script:canRate
}
function Apply-EmmaKnowledgeCommand($command) {
    if ($null -eq $command -or $command.Action -eq 'Invalid') {
        Set-VoiceMessage 'Use teach: method = lesson, remember preference: key = value, or forget knowledge: key.'
        return
    }
    try {
        $data=Read-EmmaKnowledge
        $prior=@($data.entries | Where-Object {$_.key -ceq $command.Key})
        if ($command.Action -eq 'Remove') {
            if (-not $prior.Count) {Set-VoiceMessage 'That structured knowledge key does not exist.';return}
            $prompt="Remove this current personal knowledge entry?`r`n`r`n"+$command.Key+' = '+$prior[0].value+"`r`n`r`nOlder saved chats or free-form notes are not changed."
            if ([Windows.Forms.MessageBox]::Show($prompt,'Approve knowledge removal','YesNo','Question') -ne 'Yes') {Set-VoiceMessage 'Knowledge unchanged.';return}
            $next=Remove-EmmaKnowledgeEntry $data $command.Key
            Write-EmmaKnowledge $next
            $reply='I removed that structured knowledge entry. Older saved chat or free-form notes may still contain it.'
        } else {
            $next=Set-EmmaKnowledgeEntry $data $command.Key $command.Value $command.Category
            $old=if($prior.Count){"`r`nReplacing: "+$prior[0].value}else{''}
            $prompt="Save this explicitly confirmed knowledge or learning method locally?`r`n`r`n"+$command.Category+' | '+$command.Key+' = '+$command.Value+$old+"`r`n`r`nStored as unencrypted local text. Do not store passwords, API keys or confidential credentials."
            if ([Windows.Forms.MessageBox]::Show($prompt,'Approve personal knowledge','YesNo','Question') -ne 'Yes') {Set-VoiceMessage 'Knowledge unchanged.';return}
            Write-EmmaKnowledge $next
            $reply=if($command.Category -eq 'lesson'){'I saved that learning method. I will recall it in future relevant local conversations and reviews. It is guidance, not factual proof.'}else{'I saved your confirmed knowledge entry. The current value replaces any older value for that key.'}
        }
        Refresh-EmmaKnowledgeUI
        Add-ConversationLine 'Emma' $reply
        Set-VoiceMessage 'Personal knowledge updated locally; microphone off.'
        Speak-VoiceReply $reply
    }catch{Set-VoiceMessage ('Knowledge not changed: '+$_.Exception.Message)}
}
# A correction is only useful if it says what should have happened, so the button
# asks. The answer is saved as a learning note and she recalls it when a similar
# question comes up; nothing leaves the machine.
function Show-EmmaCorrectionDialog([string]$question,[string]$reply) {
    $asked=($question -replace '\s+',' ').Trim()
    if ($asked.Length -gt 360) {$asked=$asked.Substring(0,360)+'...'}
    $given=($reply -replace '\s+',' ').Trim()
    if ($given.Length -gt 400) {$given=$given.Substring(0,400)+'...'}
    $dlg=New-Object Windows.Forms.Form
    $dlg.Text='What should she have said?'
    $dlg.ClientSize=New-Object Drawing.Size(620,470)
    $dlg.FormBorderStyle='FixedDialog'
    $dlg.MaximizeBox=$false;$dlg.MinimizeBox=$false;$dlg.ShowInTaskbar=$false
    $dlg.StartPosition='CenterParent'
    $dlg.BackColor=$bg;$dlg.ForeColor=$fg
    $makeLabel={param($text,$x,$y,$w,$h)
        $l=New-Object Windows.Forms.Label
        $l.Text=$text;$l.Location=New-Object Drawing.Point($x,$y)
        $l.Size=New-Object Drawing.Size($w,$h);$l.ForeColor=$muted
        $l
    }
    $askedHead=& $makeLabel 'The question you asked' 14 12 580 18
    $dlg.Controls.Add($askedHead)
    $askedBox=New-Object Windows.Forms.TextBox
    $askedBox.Multiline=$true;$askedBox.ReadOnly=$true;$askedBox.ScrollBars='Vertical'
    $askedBox.Location=New-Object Drawing.Point(14,32);$askedBox.Size=New-Object Drawing.Size(580,64)
    $askedBox.Text=$asked;$askedBox.BackColor=$surface;$askedBox.ForeColor=$fg
    $dlg.Controls.Add($askedBox)
    $givenHead=& $makeLabel 'What she said' 14 104 580 18
    $dlg.Controls.Add($givenHead)
    $givenBox=New-Object Windows.Forms.TextBox
    $givenBox.Multiline=$true;$givenBox.ReadOnly=$true;$givenBox.ScrollBars='Vertical'
    $givenBox.Location=New-Object Drawing.Point(14,124);$givenBox.Size=New-Object Drawing.Size(580,84)
    $givenBox.Text=$given;$givenBox.BackColor=$surface;$givenBox.ForeColor=$fg
    $dlg.Controls.Add($givenBox)
    $noteHead=& $makeLabel 'What she should do instead, or remember for next time (up to 300 characters)' 14 218 580 18
    $dlg.Controls.Add($noteHead)
    $noteBox=New-Object Windows.Forms.TextBox
    $noteBox.Multiline=$true;$noteBox.ScrollBars='Vertical';$noteBox.MaxLength=300
    $noteBox.Location=New-Object Drawing.Point(14,238);$noteBox.Size=New-Object Drawing.Size(580,140)
    $noteBox.BackColor=$surface;$noteBox.ForeColor=$fg
    $dlg.Controls.Add($noteBox)
    $caution=& $makeLabel 'Saved locally in plain text and recalled for similar questions. Leave out passwords, keys and confidential detail.' 14 386 500 34
    $dlg.Controls.Add($caution)
    $save=New-Object Windows.Forms.Button
    $save.Text='Save note';$save.AutoSize=$false
    $save.Location=New-Object Drawing.Point(416,424);$save.Size=New-Object Drawing.Size(90,30)
    $save.BackColor=$accent;$save.ForeColor=$fg
    $dlg.Controls.Add($save)
    $cancel=New-Object Windows.Forms.Button
    $cancel.Text='Cancel';$cancel.AutoSize=$false
    $cancel.Location=New-Object Drawing.Point(514,424);$cancel.Size=New-Object Drawing.Size(90,30)
    $cancel.BackColor=$surface;$cancel.ForeColor=$fg
    $dlg.Controls.Add($cancel)
    $save.Add_Click({
        if ($noteBox.Text.Trim().Length -lt 4) {
            [Windows.Forms.MessageBox]::Show('Please describe the better answer in a few words.','Correction needs detail','OK','Information') | Out-Null
            return
        }
        $dlg.Tag=$noteBox.Text
        $dlg.DialogResult=[Windows.Forms.DialogResult]::OK
        $dlg.Close()
    })
    $cancel.Add_Click({$dlg.DialogResult=[Windows.Forms.DialogResult]::Cancel;$dlg.Close()})
    $dlg.CancelButton=$cancel
    $note=''
    if ($dlg.ShowDialog($form) -eq [Windows.Forms.DialogResult]::OK) {$note=[string]$dlg.Tag}
    $dlg.Dispose()
    return $note.Trim()
}

function Rate-EmmaLastReply([bool]$helpful) {
    if (-not $script:canRate) {return}
    if ($helpful) {
        $script:sessionMetrics.Helpful++
        $script:canRate=$false
        Refresh-EmmaMetricsUI
        Set-VoiceMessage 'Noted as helpful.'
        return
    }
    $question=[string]$script:lastRatePrompt
    $reply=[string]$script:lastRateReply
    if ([string]::IsNullOrWhiteSpace($question) -or [string]::IsNullOrWhiteSpace($reply)) {
        Set-VoiceMessage 'No finished reply is available to correct.'
        return
    }
    $note=Show-EmmaCorrectionDialog $question $reply
    if ([string]::IsNullOrWhiteSpace($note)) {Set-VoiceMessage 'Correction cancelled; nothing was saved.';return}
    try {
        $saved=Save-EmmaCorrectionNote $question $note
        $script:sessionMetrics.NeedsCorrection++
        $script:canRate=$false
        Refresh-EmmaMetricsUI
        Refresh-EmmaKnowledgeUI
        Add-ConversationLine 'Session' ('Learning note saved: '+$saved.Value)
        Set-VoiceMessage 'Correction saved as a learning note. She recalls it when a similar question comes up.'
    } catch {
        Set-VoiceMessage ('Correction not saved: '+$_.Exception.Message)
    }
}

function Test-EmmaReplyBusy {
    return ($null -ne $script:worker -or $script:neuralBusy -or -not $script:speechQueue.IsEmpty -or ($null -ne $script:voiceSynth -and $script:voiceSynth.State -ne 'Ready') -or $script:interruptCapturing -or [bool]$script:pendingInterrupt)
}
function Update-VoiceControls {
    $idle=(-not (Test-EmmaReplyBusy) -and -not $script:queuedTyped -and -not $script:routeInProgress)
    $listen.Enabled=($idle -and -not $script:voiceArmed)
    $stopListen.Enabled=($script:voiceArmed -or (Test-EmmaReplyBusy) -or [bool]$script:queuedTyped)
    $voiceInput.ReadOnly=[bool]$script:queuedTyped
    $voiceRun.Enabled=(-not $script:routeInProgress -and -not $script:closePending -and ((Get-EmmaTypedDisposition $voiceInput.Text (Test-EmmaReplyBusy) ([bool]$script:queuedTyped)) -ne 'Reject'))
    $typedStatus.Text=if($script:queuedTyped){'Queued - sends after reply'}elseif($voiceInput.TextLength -gt 12000){'Too long: '+$voiceInput.TextLength+' / 12,000'}else{([string]$voiceInput.TextLength+' / 12,000')}
    $voiceRun.Text=if(Test-EmmaReplyBusy){'Queue message'}else{'Send message'}
    $guardianRun.Enabled=($idle -and -not $script:voiceArmed)
    $restartRun.Enabled=($idle -and -not $script:voiceArmed)
    $bargeIn.Enabled=(-not $script:voiceArmed)
    $interruptReply.Enabled=($null -ne $script:worker -or $script:neuralBusy -or -not $script:speechQueue.IsEmpty -or ($null -ne $script:voiceSynth -and $script:voiceSynth.State -ne 'Ready'))
    $voiceTest.Enabled=($idle -and -not $script:voiceArmed)
    $voiceClear.Enabled=($idle -and -not $script:voiceArmed)
    $memorySaveProfile.Enabled=$true
    $memorySaveChat.Enabled=$true
    $memoryForget.Enabled=($idle -and -not $script:voiceArmed)
    $knowledgeApply.Enabled=($idle -and -not $script:voiceArmed)
    $phraseSave.Enabled=$true
    $phraseReload.Enabled=$true
    $docImport.Enabled=($idle -and -not $script:voiceArmed)
    $docRemove.Enabled=($idle -and -not $script:voiceArmed)
    $docReload.Enabled=($idle -and -not $script:voiceArmed)
    $updatePrepare.Enabled=($idle -and -not $script:voiceArmed)
    $updateOpen.Enabled=($idle -and -not $script:voiceArmed -and [bool]$script:preparedUpdate)
    $phrasePreview.Enabled=$true
}

function Speak-WindowsReply([string]$message) {
    if (-not $voiceReplies.Checked -or $script:interruptCapturing -or ($script:listenActive -and -not $bargeIn.Checked)) {return}
    $message=Convert-EmmaSpeechText $message
    if ([string]::IsNullOrWhiteSpace($message)) {return}
    $script:lastSpokenText=$message
    try {
        Add-Type -AssemblyName System.Speech
        if ($null -eq $script:voiceSynth) {
            $script:voiceSynth=New-Object System.Speech.Synthesis.SpeechSynthesizer
            $english=@($script:voiceSynth.GetInstalledVoices() | Where-Object {
                $_.Enabled -and $_.VoiceInfo.Culture.TwoLetterISOLanguageName -eq 'en'})
            $femaleGB=@($english | Where-Object {$_.VoiceInfo.Culture.Name -eq 'en-GB' -and $_.VoiceInfo.Gender -eq 'Female'})
            $british=@($english | Where-Object {$_.VoiceInfo.Culture.Name -eq 'en-GB'})
            $female=@($english | Where-Object {$_.VoiceInfo.Gender -eq 'Female'})
            if ($femaleGB.Count -gt 0) {$script:voiceSynth.SelectVoice($femaleGB[0].VoiceInfo.Name)}
            elseif ($british.Count -gt 0) {$script:voiceSynth.SelectVoice($british[0].VoiceInfo.Name)}
            elseif ($female.Count -gt 0) {$script:voiceSynth.SelectVoice($female[0].VoiceInfo.Name)}
            elseif ($english.Count -gt 0) {$script:voiceSynth.SelectVoice($english[0].VoiceInfo.Name)}
            $script:voiceSynth.Rate=0
        }
        $script:voiceSynth.SpeakAsyncCancelAll()
        [void]$script:voiceSynth.SpeakAsync($message)
    } catch {Set-VoiceMessage 'Spoken output unavailable. The conversation text is still on screen.'}
}

function Stop-NeuralVoice {
    if ($null -ne $script:neuralProc) {
        try {
            if (-not $script:neuralProc.HasExited) {
                $script:neuralProc.Kill()
                [void]$script:neuralProc.WaitForExit(1000)
            }
        } catch {}
        $script:neuralProc.Dispose()
        $script:neuralProc=$null
    }
    $script:neuralBusy=$false
    $script:neuralPlaying=$false
    $script:avatarActive=$false
    Close-EmmaAvatarMailbox
    $script:neuralLine=$null
    $script:neuralErr=$null
    $script:neuralClock=$null
    $script:neuralMessage=$null
}

function Speak-VoiceReply([string]$message) {
    if (-not $voiceReplies.Checked -or $script:interruptCapturing -or ($script:listenActive -and -not $bargeIn.Checked)) {
        try {Write-EmmaLifecycleLog ('speech skipped: replies='+[bool]$voiceReplies.Checked+' interrupt='+[bool]$script:interruptCapturing+' listening='+[bool]$script:listenActive+' bargeIn='+[bool]$bargeIn.Checked)} catch {}
        return
    }
    $message=Convert-EmmaSpeechText $message
    if ([string]::IsNullOrWhiteSpace($message)) {return}
    $script:lastSpokenText=$message
    # Recorded because a reply that reaches the voice and then stays silent leaves no trace.
    try {Write-EmmaLifecycleLog ('speech starting: '+$message.Substring(0,[Math]::Min(40,$message.Length)))} catch {}
    $useVisual=($avatarAnimate.Checked -and -not $script:avatarFaulted -and $null -ne $script:avatarReady)
    if ($script:neuralBusy -or ($null -ne $script:neuralProc -and ($script:neuralProc.HasExited -or $script:avatarActive -ne $useVisual))) {Stop-NeuralVoice}
    if ($null -ne $script:voiceSynth) {try {$script:voiceSynth.SpeakAsyncCancelAll()}catch{}}
    if (-not (Test-Path -LiteralPath $script:neuralPython -PathType Leaf)) {
        Set-VoiceMessage 'Neural voice not installed; using the Windows voice.'
        Speak-WindowsReply $message
        return
    }
    try {
        if ($null -eq $script:neuralProc) {
            $helper=Join-Path $script:voiceRoot 'NeuralVoice.py'
            $psi=New-Object Diagnostics.ProcessStartInfo
            if($useVisual) {
                Open-EmmaAvatarMailbox
                $script:avatarActive=$true
                $psi.FileName=Join-Path $script:avatarHome 'runtime\Scripts\python.exe'
                $psi.Arguments='"'+(Join-Path $script:voiceRoot 'Avatar64.py')+'" --serve --home "'+$script:avatarHome+'" --map "'+$script:avatarMapName+'" --voice "'+$script:avatarReady.voice+'"'
            }else{
                $script:avatarActive=$false
                $psi.FileName=$script:neuralPython
                # The pace chosen in the Audio tab travels with the voice when it starts.
                $speechSpeed=(Get-EmmaSpeechSpeed).ToString('0.00',[Globalization.CultureInfo]::InvariantCulture)
                $psi.Arguments='"'+$helper+'" --speed '+$speechSpeed
            }
            $psi.UseShellExecute=$false
            $psi.CreateNoWindow=$true
            $psi.RedirectStandardInput=$true
            $psi.RedirectStandardOutput=$true
            $psi.RedirectStandardError=$true
            $script:neuralProc=[Diagnostics.Process]::Start($psi)
            $script:neuralLine=$script:neuralProc.StandardOutput.ReadLineAsync()
            $script:neuralErr=$script:neuralProc.StandardError.ReadToEndAsync()
        }
        $encoded=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($message))
        $script:neuralProc.StandardInput.WriteLine($encoded)
        $script:neuralProc.StandardInput.Flush()
        $script:neuralBusy=$true
        $script:neuralPlaying=$false
        $script:neuralMessage=$message
        $script:neuralClock=[Diagnostics.Stopwatch]::StartNew()
        if ($bargeIn.Checked -and $script:voiceArmed) {Set-VoiceMessage 'Emma is replying. Headphone interruptions enabled.'}else{Set-VoiceMessage 'Emma is replying using the local Jenny voice. Microphone paused.'}
        Update-VoiceControls
    } catch {
        $wasVisual=$script:avatarActive -or $useVisual
        Stop-NeuralVoice
        if($wasVisual){$script:avatarFaulted=$true;$script:avatarFaultMessage=$_.Exception.Message;$avatarAnimate.Checked=$false;Set-VoiceMessage ('Visual renderer unavailable: '+$script:avatarFaultMessage+'. Retrying ordinary Jenny.');Speak-VoiceReply $message;return}
        Set-VoiceMessage 'Neural voice unavailable; using the Windows voice.'
        Speak-WindowsReply $message
    }
}

function Release-VoiceCapture {
    if ($null -ne $script:voiceEngine) {
        try {
            if (-not $script:voiceEngine.HasExited) {
                $script:voiceEngine.Kill()
                [void]$script:voiceEngine.WaitForExit(1000)
            }
        } catch {}
        $script:voiceEngine.Dispose()
        $script:voiceEngine=$null
    }
    $script:listenActive=$false
    $script:listenReady=$false
    $script:listenLine=$null
    $script:listenErr=$null
    $script:listenClock=$null
}

function Stop-HandsFree {
    try {Write-EmmaLifecycleLog ('hands-free stopped, called from '+[string](Get-PSCallStack)[1].Command)} catch {}
    $script:voiceArmed=$false
    # Cancel a queued send but leave its still-visible draft in the editor.
    $script:queuedTyped=$null
    $script:interruptCapturing=$false
    $script:pendingInterrupt=$null
    $script:speechQueue=[System.Collections.Concurrent.ConcurrentQueue[string]]::new()
    Release-VoiceCapture
    Stop-NeuralVoice
    if ($null -ne $script:worker) {$script:workerDiscard=$true;if ($script:reviewCancel) {$script:reviewCancel.Cancel()}}
    if ($null -ne $script:voiceSynth) {try {$script:voiceSynth.SpeakAsyncCancelAll()}catch{}}
    Update-VoiceControls
    if ($null -ne $script:worker) {
        Set-VoiceMessage 'Microphone off. Waiting for the already-started local reply to finish; it will be discarded.'
    }else{Set-VoiceMessage 'Microphone off.'}
}

# A local interaction only pauses capture; Stop-HandsFree is reserved for
# explicit stops, errors, browser navigation and disabled continuous mode.
function Pause-EmmaAction {
    if (-not $continuous.Checked) {Stop-HandsFree;return}
    if ($script:listenActive) {Release-VoiceCapture}
    $script:voiceNext=[datetime]::Now.AddMilliseconds(500)
}
function Start-VoiceCapture {
    if (-not $script:voiceArmed -or $script:queuedTyped -or $script:listenActive -or $script:pendingInterrupt -or ((-not $bargeIn.Checked) -and ($null -ne $script:worker -or $script:neuralBusy))) {return}
    try {
        if (-not (Test-Path -LiteralPath $script:listenPython -PathType Leaf)) {throw 'Whisper listening environment is missing.'}
        if ($null -ne $script:voiceEngine -and $script:voiceEngine.HasExited) {Release-VoiceCapture}
        if ($null -eq $script:voiceEngine) {
            $helper=Join-Path $script:voiceRoot 'WhisperListen.py'
            $psi=New-Object Diagnostics.ProcessStartInfo
            $psi.FileName=$script:listenPython
            $psi.Arguments='"'+$helper+'"'
            $psi.UseShellExecute=$false
            $psi.CreateNoWindow=$true
            $psi.RedirectStandardInput=$true
            $psi.RedirectStandardOutput=$true
            $psi.RedirectStandardError=$true
            $script:voiceEngine=[Diagnostics.Process]::Start($psi)
            $script:listenLine=$script:voiceEngine.StandardOutput.ReadLineAsync()
            $script:listenErr=$script:voiceEngine.StandardError.ReadToEndAsync()
        }
        $listenCommand='listen '+[string]$gainChoice.SelectedItem+' '+[string]$pauseChoice.SelectedItem
        $script:listenMode='normal'
        if ($bargeIn.Checked -and ($null -ne $script:worker -or $script:neuralBusy -or -not $script:speechQueue.IsEmpty -or ($null -ne $script:voiceSynth -and $script:voiceSynth.State -ne 'Ready'))) {$listenCommand+=' interrupt';$script:listenMode='interrupt'}
        if ($clarityBoost.Checked) {$listenCommand+=' clarity'}
        $listenCommand+=' wait='+[string]$waitChoice.SelectedItem+' limit='+[string]$speechLimitChoice.SelectedItem
        $script:listenReady=$false
        $micIndex=Get-EmmaMicDevice
        if ($null -ne $micIndex) {$listenCommand+=' device='+[string]$micIndex}
        try {Write-EmmaLifecycleLog ('capture started: '+$listenCommand)} catch {}
        $script:voiceEngine.StandardInput.WriteLine($listenCommand)
        $script:voiceEngine.StandardInput.Flush()
        $script:listenActive=$true
        $script:listenClock=[Diagnostics.Stopwatch]::StartNew()
        Set-VoiceMessage 'Opening microphone. Wait for Listening.'
        Update-VoiceControls
    } catch {
        $problem=$_.Exception.Message
        Stop-HandsFree
        Set-VoiceMessage ('Speech unavailable: '+$problem+' You can type instead.')
    }
}

function Get-EmmaEvidenceSummary([string]$sources) {
    # The full evidence block is long, repetitive and often several screens tall, so the conversation
    # keeps one compact line naming the records. Nothing is lost: the same block is written to the
    # Sources tab, which is where the detail belongs.
    if ([string]::IsNullOrWhiteSpace($sources)) {return 'Evidence recorded; see the Sources tab.'}
    $count=([regex]::Matches($sources,'(?m)^\[\d+\]')).Count
    $titles=New-Object System.Collections.Generic.List[string]
    foreach($m in [regex]::Matches($sources,'(?m)^\[\d+\][^\r\n]*?\|[^\r\n]*?\|\s*([^\r\n]+)')){
        $title=$m.Groups[1].Value.Trim()
        if($title -and -not $titles.Contains($title)) {$titles.Add($title)}
    }
    if ($count -le 0 -and $titles.Count -eq 0) {return 'Evidence recorded; see the Sources tab.'}
    $label=if ($count -eq 1) {'1 record'} elseif ($count -gt 1) {('{0} records' -f $count)} else {'evidence'}
    $text=$label
    if ($titles.Count -gt 0) {
        $take=@($titles | Select-Object -First 3)
        $text=$text+' - '+($take -join '; ')
        if ($titles.Count -gt 3) {$text=$text+('; and {0} more' -f ($titles.Count-3))}
    }
    return $text+'. Full evidence is in the Sources tab.'
}

function Add-ConversationLine([string]$speaker,[string]$message) {
    # Speaker turns are coloured so her answer reads as an answer, not as one more line in a log.
    # Evidence and session notes are muted on purpose so they never compete with what she said.
    $labelColour=[Drawing.Color]::FromArgb(160,224,215)
    $bodyColour=$fg
    switch -Exact ($speaker) {
        'Emma' {$labelColour=[Drawing.Color]::FromArgb(232,241,250)}
        'You' {$labelColour=[Drawing.Color]::FromArgb(130,196,188)}
        'Sources' {$labelColour=[Drawing.Color]::FromArgb(128,148,170);$bodyColour=[Drawing.Color]::FromArgb(140,160,180)}
        'Local document excerpts' {$labelColour=[Drawing.Color]::FromArgb(128,148,170);$bodyColour=[Drawing.Color]::FromArgb(140,160,180)}
        'Session' {$labelColour=[Drawing.Color]::FromArgb(186,166,120);$bodyColour=[Drawing.Color]::FromArgb(186,166,120)}
    }
    if ($null -eq $script:voiceBoldFont) {$script:voiceBoldFont=New-Object Drawing.Font($voiceList.Font,[Drawing.FontStyle]::Bold)}
    # A phone turn mirrors the same lines so the phone reads exactly what the desk reads.
    try {if ($script:phoneTurnActive) {Add-EmmaPhoneLine $speaker $message}} catch {}
    $voiceList.SelectionStart=$voiceList.TextLength
    $voiceList.SelectionLength=0
    $voiceList.SelectionColor=$labelColour
    $voiceList.SelectionFont=$script:voiceBoldFont
    $voiceList.AppendText($speaker+': ')
    $voiceList.SelectionStart=$voiceList.TextLength
    $voiceList.SelectionLength=0
    $voiceList.SelectionColor=$bodyColour
    $voiceList.SelectionFont=$voiceList.Font
    $voiceList.AppendText($message+"`r`n`r`n")
    # Keep the visible session bounded as well as the model context.
    if ($voiceList.TextLength -gt 120000) {$voiceList.Text=$voiceList.Text.Substring($voiceList.TextLength-100000)}
    $voiceList.SelectionStart=$voiceList.TextLength
    $voiceList.ScrollToCaret()
}

function Show-EmmaMailBalloon([string]$title,[string]$text) {
    try {
        if ($null -eq $script:mailIcon) {return}
        if ($text.Length -gt 240) {$text=$text.Substring(0,240)+'...'}
        $script:mailIcon.Visible=$true
        $script:mailIcon.BalloonTipTitle=$title
        $script:mailIcon.BalloonTipText=$text
        $script:mailIcon.ShowBalloonTip(10000)
        try {[System.Media.SystemSounds]::Exclamation.Play()} catch {}
    } catch {}
}
function Invoke-EmmaMailCheck([bool]$manual) {
    # Runs on the timer or on demand. Only the mailbox count and newest headers are read.
    $cred=Get-EmmaMailCredential
    if ($null -eq $cred) {
        if ($manual) {$mailStatus.Text='No credential saved. Enter your Gmail address and app password above, then save them.'}
        return
    }
    if ($manual) {$mailStatus.Text='Checking the inbox...'}
    $snap=Get-EmmaMailboxSnapshot $cred 3
    if (-not $snap.Ok) {
        Add-EmmaMailLog 'inbox' 'check failed' ([string]$snap.Message)
        if ($manual) {$mailStatus.Text=$snap.Message}
        return
    }
    $state=Read-EmmaMailState
    $fresh=0
    if ($state.Count -ge 0 -and $snap.Total -gt $state.Count) {$fresh=$snap.Total-$state.Count}
    Save-EmmaMailState $snap.Total
    Add-EmmaMailLog 'inbox' 'check' ('total='+$snap.Total+' unread='+$snap.Unread+' fresh='+$fresh)
    if ($state.Count -lt 0) {
        $mailStatus.Text=('Watching the inbox. '+$snap.Total+' message(s) present, '+$snap.Unread+' unread. Arrivals from now on will be announced.')
        return
    }
    if ($fresh -le 0) {
        if ($manual) {$mailStatus.Text=('No new email. '+$snap.Total+' message(s) in the inbox, '+$snap.Unread+' unread.')}
        return
    }
    $lines=@()
    foreach ($item in @($snap.New | Select-Object -First $fresh)) {
        $who=if($item.From){$item.From}else{'unknown sender'}
        $what=if($item.Subject){$item.Subject}else{'no subject'}
        $lines+=($who+' - '+$what)
    }
    $summary=[string]$fresh+' new email'
    if ($fresh -ne 1) {$summary=$summary+'s'}
    $detail=$lines -join "`r`n"
    $mailStatus.Text=($summary+'. '+($lines -join ' | '))
    Show-EmmaMailBalloon $summary $detail
    if ($voiceReplies.Checked -and @($snap.New).Count -gt 0) {
        $first=@($snap.New)[0]
        $spoken=$summary
        if ($first.From) {$spoken=$spoken+' from '+$first.From}
        try {Speak-VoiceReply $spoken} catch {}
    }
}
function Update-EmmaPlannerView {
    # The same three lists the conversation reports, so the planner can be read at a glance.
    try {
        $data=Read-EmmaOrganiser
        $lines=@()
        $tasks=@($data.Tasks | Where-Object {-not [bool]$_.Done})
        $lines+=('Tasks ('+$tasks.Count+')')
        if ($tasks.Count -eq 0) {$lines+='  none'} else {foreach ($t in $tasks) {$lines+=('  - '+[string]$t.Text)}}
        $lines+=''
        $alarms=@($data.Alarms | Where-Object {-not [bool]$_.Fired} | Sort-Object {(ConvertTo-EmmaOrganiserTime $_.When)})
        $lines+=('Alarms ('+$alarms.Count+')')
        if ($alarms.Count -eq 0) {$lines+='  none'} else {foreach ($a in $alarms) {$lines+=('  - '+(Format-EmmaOrganiserTime (ConvertTo-EmmaOrganiserTime $a.When))+'  '+[string]$a.Text)}}
        $lines+=''
        $events=@($data.Events | Sort-Object {(ConvertTo-EmmaOrganiserTime $_.Start)})
        $lines+=('Calendar ('+$events.Count+')')
        if ($events.Count -eq 0) {$lines+='  none'} else {foreach ($e in $events) {$lines+=('  - '+(Format-EmmaOrganiserTime (ConvertTo-EmmaOrganiserTime $e.Start))+'  '+[string]$e.Title)}}
        $plannerBox.Text=($lines -join "`r`n")
    } catch {}
}
function Invoke-EmmaOrganiserTick {
    # Runs on a timer while EMMA is open. An alarm that came due while she was closed is announced
    # once as missed instead of ringing as though it had only just arrived.
    try {
        $data=Read-EmmaOrganiser
        $due=@($data.Alarms | Where-Object {-not [bool]$_.Fired -and (ConvertTo-EmmaOrganiserTime $_.When) -le (Get-Date)})
        if ($due.Count -eq 0) {return}
        foreach ($a in $due) {
            $when=ConvertTo-EmmaOrganiserTime $a.When
            $label=[string]$a.Text
            if ([string]::IsNullOrWhiteSpace($label) -or $label -eq 'Alarm') {$label='the alarm you set'}
            $late=((Get-Date)-$when).TotalMinutes
            $line=if ($late -gt 10) {'You missed an alarm. '+$label+' was due at '+$when.ToString('HH:mm')+'.'} else {'Alarm. '+$label+'.'}
            Show-EmmaMailBalloon 'EMMA alarm' $line
            Add-ConversationLine 'Emma' $line
            Speak-VoiceReply $line
            $a.Fired=$true
        }
        Save-EmmaOrganiser $data
        Update-EmmaPlannerView
    } catch {}
}
function Start-Conversation([string]$message) {
    # Recorded because a request that arrives and is then dropped leaves no other trace.
    $probe=if ([string]::IsNullOrWhiteSpace($message)) {'(empty)'} else {$message.Substring(0,[Math]::Min(40,$message.Length))}
    if ($script:routeInProgress -or $null -ne $script:worker -or [string]::IsNullOrWhiteSpace($message)) {
        try {Write-EmmaLifecycleLog ('turn refused: routing='+[bool]$script:routeInProgress+' worker='+($null -ne $script:worker)+' text='+$probe)} catch {}
        return
    }
    try {Write-EmmaLifecycleLog ('turn requested: '+$probe)} catch {}
    $script:speechGateLogged=$false
    $script:routeInProgress=$true
    try {
    $isPassage=Test-EmmaPassage $message
    if (-not $isPassage) {$message=$message.Trim()}
    if ($message.Length -gt 12000) {Set-VoiceMessage 'Please keep typed messages at or below 12,000 characters.';return}
    if ($script:listenActive) {Release-VoiceCapture}
    if ($script:neuralBusy -or $script:avatarActive) {Stop-NeuralVoice}
    if ($null -ne $script:voiceSynth) {try {$script:voiceSynth.SpeakAsyncCancelAll()}catch{}}
    Select-EmmaPage $voicePage
    # A spoken email request is collected here, one question at a time, before any model turn.
    # The whole message is still shown in the approval dialog, and nothing leaves the machine
    # until that dialog says Send now.
    if ($null -ne $script:mailDraft -or (Test-EmmaMailRequest $message)) {
        Pause-EmmaAction
        if ($null -eq $script:mailDraft) {
            $script:mailDraft=New-EmmaMailDraft $message
            Add-ConversationLine 'You' $message
        } else {
            if (Test-EmmaMailDraftCancel $message) {
                $script:mailDraft=$null
                Add-ConversationLine 'You' $message
                $reply='Email cancelled. Nothing was sent.'
                Add-ConversationLine 'Emma' $reply
                Set-VoiceMessage 'Email draft cancelled.'
                Add-EmmaLocalTurn $message $reply
                Speak-VoiceReply $reply
                return
            }
            $mailStage=Get-EmmaMailDraftStage $script:mailDraft
            $mailValue=ConvertTo-EmmaMailAnswer $message $mailStage
            Add-ConversationLine 'You' $message
            if ($mailStage -eq 'To' -and -not (Test-EmmaMailAddress $mailValue)) {
                # Saying what she heard shows whether the address was misheard or misspoken,
                # which a flat rejection hides.
                $heard=([string]$mailValue).Trim()
                if ($heard.Length -gt 80) {$heard=$heard.Substring(0,80)}
                $reply='I had "'+$heard+'" as the address, and that is not a full one. Say it as name at domain dot com, or type it in the box, or say cancel.'
                Add-ConversationLine 'Emma' $reply
                Set-VoiceMessage 'Waiting for a full email address.'
                Add-EmmaLocalTurn $message $reply
                Speak-VoiceReply $reply
                return
            }
            if ([string]::IsNullOrWhiteSpace($mailValue)) {
                $reply=Get-EmmaMailDraftQuestion $mailStage
                Add-ConversationLine 'Emma' $reply
                Set-VoiceMessage 'Composing an email; waiting for your answer.'
                Add-EmmaLocalTurn $message $reply
                Speak-VoiceReply $reply
                return
            }
            if ($mailStage -eq 'To') {$script:mailDraft.To=$mailValue}
            elseif ($mailStage -eq 'Subject') {$script:mailDraft.Subject=$mailValue}
            else {$script:mailDraft.Body=$mailValue}
        }
        try {
            $mailTo.Text=[string]$script:mailDraft.To
            $mailSubject.Text=[string]$script:mailDraft.Subject
            $mailBody.Text=[string]$script:mailDraft.Body
        } catch {}
        $mailStage=Get-EmmaMailDraftStage $script:mailDraft
        if ($mailStage -ne 'Ready') {
            $reply=Get-EmmaMailDraftQuestion $mailStage
            Add-ConversationLine 'Emma' $reply
            Set-VoiceMessage 'Composing an email; waiting for your answer.'
            Add-EmmaLocalTurn $message $reply
            Speak-VoiceReply $reply
            return
        }
        $cred=Get-EmmaMailCredential
        if ($null -eq $cred) {
            $script:mailDraft=$null
            $reply='I cannot send that yet because no Gmail login is saved on this computer. Open the Mail tab, save your address and app password, then ask me again.'
            Add-ConversationLine 'Emma' $reply
            Set-VoiceMessage 'Email not sent: no saved Gmail login.'
            Add-EmmaLocalTurn $message $reply
            Speak-VoiceReply $reply
            return
        }
        $approved=Show-EmmaMailApproval $cred.Address ([string]$script:mailDraft.To) ([string]$script:mailDraft.Subject) ([string]$script:mailDraft.Body)
        if (-not $approved) {
            $script:mailDraft=$null
            $reply='Email cancelled. Nothing was sent.'
            Add-ConversationLine 'Emma' $reply
            Set-VoiceMessage 'Email cancelled at the approval step.'
            Add-EmmaLocalTurn $message $reply
            Speak-VoiceReply $reply
            return
        }
        Set-VoiceMessage 'Sending the approved email.'
        $sent=Send-EmmaMailMessage ([string]$script:mailDraft.To) ([string]$script:mailDraft.Subject) ([string]$script:mailDraft.Body)
        $mailRecipient=[string]$script:mailDraft.To
        $script:mailDraft=$null
        try {$mailStatus.Text=$sent.Message} catch {}
        $reply=if($sent.Ok){'Sent to '+$mailRecipient+'. '+$sent.Message}else{'I could not send it. '+$sent.Message}
        Add-ConversationLine 'Emma' $reply
        Set-VoiceMessage $reply
        Add-EmmaLocalTurn $message $reply
        Speak-VoiceReply $reply
        return
    }
    # Tasks, alarms and calendar entries are handled here in plain words, before any model turn.
    # Removing something asks first, because a deletion cannot be undone.
    $organiser=Invoke-EmmaOrganiserRequest $message
    if ($null -ne $organiser) {
        Pause-EmmaAction
        Add-ConversationLine 'You' $message
        if ($organiser.Ask) {
            $answer=[Windows.Forms.MessageBox]::Show([string]$organiser.Question,'EMMA planner','YesNo','Question')
            if ($answer -eq 'Yes') {
                $reply=Remove-EmmaOrganiserTargets $organiser.Targets
                Add-ConversationLine 'Emma' $reply
                Set-VoiceMessage 'Removed the item you asked me to remove.'
            } else {
                $reply='I have left it alone.'
                Add-ConversationLine 'Emma' $reply
                Set-VoiceMessage 'No change made.'
            }
        } else {
            $reply=[string]$organiser.Reply
            Add-ConversationLine 'Emma' $reply
            Set-VoiceMessage 'Answered from your own tasks, alarms and calendar; no model call.'
            Speak-VoiceReply $reply
        }
        Update-EmmaPlannerView
        return
    }
    $topic='';$approvedPagePlan=$null;$researchPlan=$null;$customRoute=''
    # Only short single-line requests participate in host command routing.
    if (-not $isPassage) {
    # A message about harming the person is answered here with the fixed supportive reply, before
    # any routing, research or model call, so its wording cannot drift or be missed.
    $safetyReply=Get-EmmaSafetyReply $message
    if ($safetyReply) {
        Pause-EmmaAction
        Add-ConversationLine 'You' $message
        Add-ConversationLine 'Emma' $safetyReply
        Add-EmmaLocalTurn $message $safetyReply
        Set-VoiceMessage 'Safety reply answered locally with the fixed supportive template.'
        Speak-VoiceReply $safetyReply
        return
    }
    $knowledgeCommand=Get-EmmaKnowledgeCommand $message
    if ($null -ne $knowledgeCommand) {
        Pause-EmmaAction
        Add-ConversationLine 'You' $message
        Apply-EmmaKnowledgeCommand $knowledgeCommand
        return
    }

    # A fact about the person is offered back in their own words and kept only if they agree, so
    # nothing personal is written down on her own initiative and they can hear what she understood
    # before it is stored. A different message retires the offer rather than leaving it hanging.
    if ($script:pendingPersonalNote -and (Test-EmmaLookupAcceptance $message)) {
        Pause-EmmaAction
        Add-ConversationLine 'You' $message
        $kept=$script:pendingPersonalNote
        $script:pendingPersonalNote=$null
        try {
            $stored=Set-EmmaKnowledgeEntry (Read-EmmaKnowledge) $kept.Key $kept.Value $kept.Category
            Write-EmmaKnowledge $stored
            $reply='Kept: '+$kept.Sentence
        } catch {
            $reply='I could not keep that. Her memory file may be full.'
        }
        Add-ConversationLine 'Emma' $reply
        Set-VoiceMessage 'Personal note answered locally; saved only with agreement.'
        Add-EmmaLocalTurn $message $reply
        Speak-VoiceReply $reply
        return
    }
    if ($script:pendingPersonalNote -and $message.Trim().Length -le 40 -and $message -match '(?i)^(?:no|nope|nah|not now|leave it|forget it)(?:[ .!]*)$') {
        Pause-EmmaAction
        Add-ConversationLine 'You' $message
        $script:pendingPersonalNote=$null
        $reply='Left it out.'
        Add-ConversationLine 'Emma' $reply
        Set-VoiceMessage 'Personal note offer declined.'
        Add-EmmaLocalTurn $message $reply
        Speak-VoiceReply $reply
        return
    }
    $script:pendingPersonalNote=$null
    # Nothing is offered while personal recall is switched off, so the feature cannot quietly
    # collect things the person has asked her not to keep.
    $personalFact=if ($script:recallEnabled -and ($null -eq $memoryPersonalRecall -or $memoryPersonalRecall.Checked)) {Get-EmmaPersonalFact $message} else {$null}
    if ($personalFact) {
        $already=$false
        # Comparing the key as well as the value stored the same preference again whenever it was
        # said differently, so "I prefer Earl Grey" could add a third copy of Earl Grey. The value
        # is what the person actually told her, so that is what decides it is already known.
        try {foreach ($entry in (Read-EmmaKnowledge).entries) {if (([string]$entry.value).Trim() -ieq ([string]$personalFact.Value).Trim()) {$already=$true}}} catch {}
        if (-not $already) {
            Pause-EmmaAction
            Add-ConversationLine 'You' $message
            $script:pendingPersonalNote=$personalFact
            $reply='I can remember that '+$personalFact.Sentence+'. Shall I?'
            Add-ConversationLine 'Emma' $reply
            Set-VoiceMessage 'Personal note offered; nothing saved yet.'
            Add-EmmaLocalTurn $message $reply
            Speak-VoiceReply $reply
            return
        } else {
            # Saying it again when it is already saved used to fall through to the model, which
            # answered with commentary and claimed to have noted it. Nothing was being noted.
            Pause-EmmaAction
            Add-ConversationLine 'You' $message
            $reply='I already have that saved: '+$personalFact.Sentence+'.'
            Add-ConversationLine 'Emma' $reply
            Set-VoiceMessage 'Personal note already saved; nothing new offered.'
            Add-EmmaLocalTurn $message $reply
            Speak-VoiceReply $reply
            return
        }
    }

    # A question about their own taste is answered from something they saved or not at all. Left to
    # the model, the gap gets filled with something plausible, which is how a car nobody ever
    # mentioned came to be described as theirs. This runs here, on the thread that can speak back,
    # rather than inside the background worker where it could never answer.
    if ($script:recallEnabled) {
        $prefKind=Get-EmmaPreferenceQuestionKind $message
        if ($prefKind) {
            $reply=''
            if (-not ($null -eq $memoryPersonalRecall -or $memoryPersonalRecall.Checked)) {
                $reply='Personal recall is switched off in Memory, so I cannot check what I have saved about that.'
            } else {
                $saved=$false
                try {
                    $held=Read-EmmaKnowledge
                    if ($prefKind -eq 'List') {
                        $values=@()
                        foreach ($entry in $held.entries) {
                            if ($entry.category -in @('style','lesson')) {continue}
                            $value=[string]$entry.value
                            if ($values -notcontains $value) {$values+=$value}
                        }
                        $saved=$values.Count -gt 0
                        if ($saved) {$reply='From what you have saved: '+($values -join '; ')+'.'}
                    } elseif ($prefKind -eq 'Broad') {
                        foreach ($entry in $held.entries) {if ($entry.category -notin @('style','lesson')) {$saved=$true;break}}
                    } else {
                        $saved=Test-EmmaPreferenceSubjectHeld $held $message
                    }
                } catch {}
                if (-not $saved) {$reply="I don't have that recorded. If you tell me, I can keep it."}
            }
            if ($reply) {
                Pause-EmmaAction
                Add-ConversationLine 'You' $message
                Add-ConversationLine 'Emma' $reply
                Set-VoiceMessage 'Answered from saved records; no model call.'
                Add-EmmaLocalTurn $message $reply
                Speak-VoiceReply $reply
                return
            }
        }
    }

    # The system clock is authoritative, so answer clock questions here with no model turn and
    # no commentary about the hour. This replaces hoping the model keeps to the wording.
    if (Test-EmmaClockQuestion $message) {
        Pause-EmmaAction
        Add-ConversationLine 'You' $message
        $now=Get-Date
        $reply=if ($message -match '(?i)\b(?:time|clock)\b') {'It is '+$now.ToString('HH:mm')+' on '+$now.ToString('dddd d MMMM yyyy')+'.'} else {'Today is '+$now.ToString('dddd d MMMM yyyy')+'.'}
        Add-ConversationLine 'Emma' $reply
        Set-VoiceMessage 'Clock answered from the local system time; no model call.'
        Add-EmmaLocalTurn $message $reply
        Speak-VoiceReply $reply
        return
    }

    # Asked what they said a moment ago, she reads it back from the transcript rather than guessing.
    if (Test-EmmaRecallLastSaid $message) {
        Pause-EmmaAction
        Add-ConversationLine 'You' $message
        $lastSaid=''
        for ($i=@($script:conversation).Count-1; $i -ge 0; $i--) {
            if ([string]$script:conversation[$i].role -eq 'user') {$lastSaid=([string]$script:conversation[$i].content).Trim();break}
        }
        # Reading back a question as something you said sounds as though she was not listening.
        $recallVerb=if ($message -match '(?i)\b(?:ask|asked|question)\b') {'asked'} else {'said'}
        $reply=if ($lastSaid) {'You '+$recallVerb+': "'+$lastSaid+'"'} else {'Nothing yet. That was your first message this session.'}
        Add-ConversationLine 'Emma' $reply
        Set-VoiceMessage 'Previous remark read back from the saved conversation; no model call.'
        Add-EmmaLocalTurn $message $reply
        Speak-VoiceReply $reply
        return
    }
    # A postcode cannot be looked up locally, so answer it here instead of letting the model guess a place.
    $postcodeAsk=Get-EmmaPostcodeQuestion $message
    if ($postcodeAsk) {
        Pause-EmmaAction
        Add-ConversationLine 'You' $message
        $reply='I cannot look up postcodes, so I cannot tell you which area '+$postcodeAsk+' is in or what council tax band applies to it. The official GOV.UK council tax checker at https://www.gov.uk/council-tax-bands will give you the band once you enter the full address.'
        Add-ConversationLine 'Emma' $reply
        Set-VoiceMessage 'Postcode question answered locally; no lookup or model guess.'
        Add-EmmaLocalTurn $message $reply
        Speak-VoiceReply $reply
        return
    }
    $routeMessage=$message
    if ((Get-EmmaWebCommandText $routeMessage) -match '(?i)^(?:status report|system status|emma status report|give me a status report)[.!?]*$') {
        Pause-EmmaAction
        Add-ConversationLine 'You' $message
        $lessonCount=0
        try {$lessonCount=@((Read-EmmaKnowledge).entries | Where-Object {$_.category -eq 'lesson'}).Count}catch{}
        $researchMode=if($autoPublicResearch.Checked){'Automatic public research enabled'}else{'Public research requires approval'}
        $visualMode=if($script:avatarReady -and $avatarAnimate.Checked){'Neural visual replies configured; target '+$script:avatarReady.target_fps+' frames per second'}else{'Ordinary voice; neural visual replies not enabled'}
        $voiceMode=if(Test-Path -LiteralPath $script:neuralPython -PathType Leaf){'Jenny voice environment present'}else{'Jenny voice environment not found'}
        $reply='Status report, Higgs. '+$voiceMode+'. '+$researchMode+'. '+$visualMode+'. '+$lessonCount+' saved learning method(s). No new internet or hardware diagnostic was run for this report.'
        Add-ConversationLine 'Emma' $reply
        Set-VoiceMessage 'Local co-pilot status report.'
        Add-EmmaLocalTurn $message $reply
        Speak-VoiceReply $reply
        return
    }
    $customRoute=Resolve-EmmaPhrase $message $script:activePhraseRules
    if ($customRoute) {$routeMessage=$customRoute;Add-ConversationLine 'Command' $routeMessage}
    if (-not $customRoute -and $message -match '(?i)^(?:okay|ok|yes|alright|sure)[.!?]*$' -and $script:conversation.Count -ge 2 -and (Test-EmmaUnconfirmedWebClaim ([string]$script:conversation[-1].content))) {
        Add-ConversationLine 'You' $message
        $reply=Get-EmmaNoWebActionReply
        Add-ConversationLine 'Emma' $reply;Set-VoiceMessage 'No browser search pending.';Add-EmmaLocalTurn $message $reply;Speak-VoiceReply $reply;return
    }
    if (Test-EmmaInternetCapabilityQuestion $routeMessage) {
        Pause-EmmaAction
        Add-ConversationLine 'You' $message
        $reply='I can use online research, read supported GOV.UK, English Wikipedia, Nissan global release and NBER paper pages, and open real Google searches in your browser. I cannot see Google results or control the browser. I have not tested a network connection for this question.'
        Add-ConversationLine 'Emma' $reply
        Set-VoiceMessage 'Internet capability explanation; no network request.'
        Add-EmmaLocalTurn $message $reply
        Speak-VoiceReply $reply
        return
    }
    $website=Get-EmmaWebsiteRequest $routeMessage $researchBox.Text
    $approvedPagePlan=$null
    if ($null -ne $website) {
        Pause-EmmaAction
        if ($website.Action -eq 'Clarify') {
            Add-ConversationLine 'You' $message
            $reply='What public topic should I search Google for? Say Google followed by the exact topic.'
            Add-ConversationLine 'Emma' $reply;Set-VoiceMessage 'Search topic needed; no request sent.';Add-EmmaLocalTurn $message $reply;Speak-VoiceReply $reply;return
        }
        if ($website.Action -eq 'Invalid') {Set-VoiceMessage 'Use a public HTTPS address, a supported website name, or a source number shown in Research sources.';return}
        if ($website.Action -eq 'Read') {
            $api=Get-EmmaResearchUri $website.Page.Provider $website.Page.Topic
            $confirm="Read a bounded public excerpt from this supported source?`r`n`r`n"+$website.Url+"`r`n`r`nPublic request:`r`n"+$api+"`r`n`r`nOnly this public request and ordinary network metadata are sent. The retrieved excerpt remains local."
            if (-not (Test-EmmaAutoWebsite ([bool]$autoPublicResearch.Checked) $website) -and [Windows.Forms.MessageBox]::Show($confirm,'Approve public page read','YesNo','Question') -ne 'Yes') {Set-VoiceMessage 'Page read cancelled; nothing sent.';return}
            $approvedPagePlan=$website.Page
        } else {
            $confirm="Open the following address in your normal browser?`r`n`r`n"+$website.Url+"`r`n`r`nYour browser may send its usual cookies and connection metadata. Emma cannot read, sign in to or control the browser tab."
            if ($website.Action -eq 'Google') {$confirm="Open a real Google Search in your browser for:`r`n`r`n"+$website.Query+"`r`n`r`n"+$confirm}
            if ($website.Action -eq 'BrowserOnly') {$confirm="Automatic reading is not supported for this site. You can inspect it in your browser instead.`r`n`r`n"+$confirm}
            if (-not (Test-EmmaAutoWebsite ([bool]$autoPublicResearch.Checked) $website) -and [Windows.Forms.MessageBox]::Show($confirm,'Approve browser navigation','YesNo','Question') -ne 'Yes') {Set-VoiceMessage 'Browser navigation cancelled.';return}
            Stop-HandsFree
            Add-ConversationLine 'You' $message
            try {
                $launch=[Diagnostics.ProcessStartInfo]::new()
                $launch.FileName=[string]$website.Url
                $launch.UseShellExecute=$true
                [void][Diagnostics.Process]::Start($launch)
                $reply=if($website.Action -eq 'Google'){'I have requested a Google search in your browser. I cannot see its results. You can ask me to read a supported result URL, or paste an excerpt you have permission to use.'}elseif($website.Action -eq 'BrowserOnly'){'I have requested the website in your browser. I cannot automatically read this site. You can paste an excerpt you have permission to use.'}else{'I have requested that website in your browser. I have not read the page.'}
                Add-ConversationLine 'Emma' $reply
                Set-VoiceMessage 'Browser request sent; microphone off.'
                Speak-VoiceReply $reply
            } catch {Add-ConversationLine 'Emma' 'I could not open the browser. Check your default Windows browser.';Set-VoiceMessage 'Browser launch failed.'}
            return
        }
    }
    $topic=if($approvedPagePlan){''}else{Get-EmmaResearchTopic $routeMessage}
    # A short yes after that offer searches for the question that produced it. The offer is
    # cleared on every message so a stale one cannot be accepted much later and search for
    # something the person has moved on from.
    if (-not $topic -and -not $approvedPagePlan -and $script:pendingLookupOffer -and (Test-EmmaLookupAcceptance $routeMessage) -and (Test-EmmaOrdinaryPublicText ([string]$script:pendingLookupOffer))) {
        $topic=[string]$script:pendingLookupOffer
        Add-ConversationLine 'Command' ('Look up the offered topic: '+$topic)
    }
    $script:pendingLookupOffer=''
    if (-not $approvedPagePlan -and -not $topic -and $script:lastPublicTopic -and (Get-EmmaWebCommandText $routeMessage) -match '(?i)^(?:research more|search again|search online again|research that again)[.!?]*$' -and (Test-EmmaOrdinaryPublicText $script:lastPublicTopic)) {
        $topic=$script:lastPublicTopic
        Add-ConversationLine 'Command' ('Repeat public research: '+$topic)
    }
    $note=if($approvedPagePlan){''}else{Get-EmmaMemoryNote $message}
    $researchPlan=$null
    if (-not $approvedPagePlan -and -not $topic -and (Get-EmmaWebCommandText $routeMessage) -match '(?i)^(?:research\b|search (?:the )?(?:web|internet|online)\b|look up online\b|check online\b)') {
        Add-ConversationLine 'You' $message;Add-ConversationLine 'Emma' 'Please name the public topic to search for. No request has been sent.';Set-VoiceMessage 'Search topic needed.';Speak-VoiceReply 'Please name the public topic to search for.';return
    }
    if (-not $approvedPagePlan -and -not $note -and $message -match '(?i)^(?:emma[, ]+)?(?:remember that|remember\s*:|correction\s*:)') {
        Set-VoiceMessage 'Use remember that followed by a note of 3 to 500 characters.';return
    }
    if ($topic -or $note) {
        # Standing permission only applies to ordinary public search. Memory still requires confirmation.
        Pause-EmmaAction
        Select-EmmaPage $voicePage
        if ($topic) {
            $hasBrave=-not [string]::IsNullOrWhiteSpace([Environment]::GetEnvironmentVariable('EMMA_BRAVE_SEARCH_KEY'))
            $researchPlan=@(Get-EmmaResearchPlan $topic $hasBrave $true)
            $planLines=@($researchPlan | ForEach-Object {$_.Provider+': '+$_.Topic+' (window: '+$_.Days+' days; 0 = background)'})
            $confirm="Approve these exact public search queries?`r`n`r`n"+($planLines -join "`r`n")+"`r`n`r`nOnly the listed queries and standard connection metadata are sent. Do not send personal or confidential information."
            if ($hasBrave) {$confirm+="`r`nBrave uses your configured key and may consume paid quota."}
            if ($readSources.Checked) {$confirm+="`r`nUp to two already returned, supported GOV.UK/Wikipedia content API excerpts may also be retrieved. If standing public research is enabled, one reference-list request and one supported original page may be attempted."}
            if (-not (Test-EmmaAutoResearch ([bool]$autoPublicResearch.Checked) $message $topic $researchPlan) -and [Windows.Forms.MessageBox]::Show($confirm,'Approve public research','YesNo','Question') -ne 'Yes') {Set-VoiceMessage 'Research cancelled. No request sent.';return}
            if (Test-EmmaOrdinaryPublicText $topic) {$script:lastPublicTopic=$topic}else{$script:lastPublicTopic=''}
        } else {
            $confirm="Add this note and save any current edits to your local personal profile?`r`n`r`n$note`r`n`r`nThe profile is stored as unencrypted local text."
            if ([Windows.Forms.MessageBox]::Show($confirm,'Approve personal memory','YesNo','Question') -ne 'Yes') {Set-VoiceMessage 'Memory not changed.';return}
            try {
                $updated=Add-EmmaProfileNote $profileNotes.Text $note
                $saved=Read-CompanionMemory
                $saved.Profile=$updated
                Write-CompanionMemory $saved
                $profileNotes.Text=$updated
                $memoryStatus.Text='Approved note saved. Edit or remove it in Memory.'
                Add-ConversationLine 'Emma' 'I have saved that in your personal profile. You can edit it in Memory.'
                Set-VoiceMessage 'Personal memory saved locally; microphone off.'
                Speak-VoiceReply 'I have saved that in your personal profile.'
            } catch {Set-VoiceMessage ('Memory not saved: '+$_.Exception.Message)}
            return
        }
    }
    } # end short command routing; passages go straight to local generation
    $script:interruptCapturing=$false
    $script:pendingInterrupt=$null
    $autoDecision=(-not $isPassage -and [bool]$autoPublicResearch.Checked -and [bool]$intelligentResearch.Checked -and -not $customRoute -and -not $topic -and -not $approvedPagePlan)
    $primaryApproved=([bool]$autoPublicResearch.Checked -and [bool]$topic -and (Test-EmmaAutoResearch $true $message $topic $researchPlan))
    $extraApproved=([bool]$challengeResearch.Checked -and [bool]$autoPublicResearch.Checked -and [bool]$topic -and (Test-EmmaAutoResearch $true $message $topic $researchPlan))
    $script:pendingMessage=$message
    $script:workerDiscard=$false
    $script:turnClock=[Diagnostics.Stopwatch]::StartNew()
    $script:canRate=$false;Refresh-EmmaMetricsUI
    $script:reviewCancel=[System.Threading.CancellationTokenSource]::new()
    $script:speechQueue=[System.Collections.Concurrent.ConcurrentQueue[string]]::new()
    $context=@(Get-BoundedConversation $script:conversation)
    $context+=@{role='user';content=$message}
    Add-ConversationLine 'You' $message
    try {
        $script:worker=[PowerShell]::Create()
        $workScript={
            param($root,$history,$queue,$profile,$guardianEvidence,$useDeep,$cancel,$recallEnabled,$personalRecall,$researchTopic,$approvedResearchPlan,$pagePlan,$critical,$enrich,$useLibrary,$autoDecision,$extraApproved,$challengeEnabled,$primaryApproved)
            $ErrorActionPreference='Stop'
            . (Join-Path $root 'Dashboard.Core.ps1')
            . (Join-Path $root 'Dashboard.Voice.Core.ps1')
            . (Join-Path $root 'Dashboard.Memory.ps1')
            . (Join-Path $root 'Dashboard.Guardian.ps1')
            $guidance=''
            if ($recallEnabled -and $personalRecall -and -not (Test-GuardianTopic ([string]$history[-1].content))) {
                try {$guidance=Find-EmmaLessonContext (Read-EmmaKnowledge) ([string]$history[-1].content)}catch{}
            }
            if (Test-EmmaPassage ([string]$history[-1].content)) {return (Invoke-LocalConversation $history $queue '' '' '' '' '' '' '' $guidance)}
            if ($pagePlan) {return (Invoke-EmmaPageRead $pagePlan $queue $cancel $critical $guidance)}
            if ($researchTopic) {return (Invoke-EmmaResearch $researchTopic $queue $cancel $approvedResearchPlan $critical $enrich $extraApproved $false $true $primaryApproved $guidance)}
            if (Test-EmmaSelfTestRequest ([string]$history[-1].content)) {return (Invoke-EmmaSelfTest $queue)}
            if (Test-RestartRequest ([string]$history[-1].content)) {return (Invoke-RestartInvestigation $queue)}
            if (Test-GuardianRequest ([string]$history[-1].content)) {return (Invoke-GuardianAssessment $queue)}
            if ($autoDecision) {
                $decision=Get-EmmaIntelligentResearchPlan ([string]$history[-1].content) $true $cancel $true
                if ($decision) {return (Invoke-EmmaResearch $decision.Topic $queue $cancel $decision.Plan $critical $enrich $challengeEnabled $true $true $true $guidance)}
            }
            $passageFollowUp=($history.Count -ge 3 -and (Test-EmmaPassage ([string]$history[-3].content)) -and (Test-EmmaFollowUp ([string]$history[-1].content)))
            if (-not $passageFollowUp -and ((Test-DeepReasoningRequest ([string]$history[-1].content)) -or ($useDeep -and -not (Test-CasualReviewBypass ([string]$history[-1].content))))) {return (Invoke-DeepReasoning $history $queue $guardianEvidence $cancel $guidance)}
            $shared='';$recalled='';$localDocuments=''
            try {$shared=Get-SharedEmmaProfile} catch {}
            if ($recallEnabled -and ((Test-ExplicitRecall ([string]$history[-1].content)) -or ($personalRecall -and (Test-PersonalRecall ([string]$history[-1].content))))) {try {$recalled=Find-CompanionRecall ([string]$history[-1].content) $history} catch {}}
            if ($recallEnabled -and $personalRecall -and (Test-EmmaFollowUp ([string]$history[-1].content)) -and $history.Count -ge 3 -and -not (Test-GuardianTopic ([string]$history[-3].content))) {
                try {$recalled=Find-CompanionRecall ([string]$history[-3].content+' '+[string]$history[-1].content) $history} catch {}
            }
            if ($useLibrary -and -not (Test-GuardianTopic ([string]$history[-1].content))) {
                try {
                    $q=[string]$history[-1].content
                    if ((Test-EmmaFollowUp $q) -and $history.Count -ge 3) {$q+=' '+[string]$history[-3].content}
                    $explicit=$q -match '(?i)\b(?:my documents|knowledge library|knowledge base|local documents|consult my files)\b'
                    $localDocuments=Find-EmmaDocumentContext (Read-EmmaDocumentLibrary) $q $explicit
                }catch{}
            }
            $knowledge=''
            if ($recallEnabled -and $personalRecall -and -not (Test-GuardianTopic ([string]$history[-1].content))) {
                try {
                    $q=[string]$history[-1].content
                    if ((Test-EmmaFollowUp $q) -and $history.Count -ge 3) {$q+=' '+[string]$history[-3].content}
                    $usePersonal=(Test-PersonalRecall $q) -or (Test-ExplicitRecall $q)
                    $knowledge=Find-EmmaKnowledgeContext (Read-EmmaKnowledge) $q $true $usePersonal
                } catch {}
            }
            Invoke-LocalConversation $history $queue $profile $shared $recalled $guardianEvidence '' $knowledge $localDocuments $guidance
        }
        [void]$script:worker.AddScript($workScript.ToString()).AddArgument($script:voiceRoot).AddArgument($context).AddArgument($script:speechQueue).AddArgument($profileNotes.Text).AddArgument($script:lastGuardianEvidence).AddArgument([bool]$deepReasoning.Checked).AddArgument($script:reviewCancel).AddArgument([bool]$script:recallEnabled).AddArgument([bool]$memoryPersonalRecall.Checked).AddArgument($topic).AddArgument($researchPlan).AddArgument($approvedPagePlan).AddArgument([bool]$criticalResearch.Checked).AddArgument([bool]$readSources.Checked).AddArgument([bool]$docEnabled.Checked).AddArgument([bool]$autoDecision).AddArgument([bool]$extraApproved).AddArgument([bool]$challengeResearch.Checked).AddArgument([bool]$primaryApproved)
        $script:workerResult=$script:worker.BeginInvoke()
        Update-VoiceControls
        if ($approvedPagePlan) {Set-VoiceMessage 'Reading public page excerpt; conversation resumes when ready.'}
        elseif ($topic) {Set-VoiceMessage 'Fetching public research; conversation resumes when ready.'}
        if (($approvedPagePlan -or $topic) -and $criticalResearch.Checked) {Set-VoiceMessage 'Online research with three local evidence-review passes; this may take longer.'}
        elseif ($isPassage) {Set-VoiceMessage 'Reading your passage locally. Conversation will resume after the reply.'}
        elseif ($autoDecision -and (Test-EmmaIntelligentResearchCandidate $message)) {Set-VoiceMessage 'Assessing locally whether public research is needed; conversation resumes after the reply.'}
        elseif (-not $approvedPagePlan -and -not $topic -and ($deepReasoning.Checked -or (Test-DeepReasoningRequest $message))) {Set-VoiceMessage 'Deep reasoning: checking two separate assessments and synthesising a conclusion.'}elseif (-not $approvedPagePlan -and -not $topic){Set-VoiceMessage 'Waiting for the local model. Microphone paused.'}
    } catch {
        if ($null -ne $script:worker) {$script:worker.Dispose()}
        $script:worker=$null;$script:workerResult=$null;$script:pendingMessage=$null
        if ($script:reviewCancel) {$script:reviewCancel.Dispose();$script:reviewCancel=$null}
        Stop-HandsFree
        $script:sessionMetrics.Failed++;$script:turnClock=$null;Refresh-EmmaMetricsUI
        Set-VoiceMessage 'Could not start the local conversation. Check Ollama.'
    }
    } finally {
        $script:routeInProgress=$false
        if ($script:voiceArmed) {$script:voiceNext=[datetime]::Now.AddMilliseconds(500)}
        Update-VoiceControls
    }
}

function Update-TimingLabel {
    $recognition=if ($null -eq $script:recognitionMs) {'-'}else{[string]$script:recognitionMs+' ms'}
    $reply=if ($null -eq $script:replyMs) {'-'}else{[string]$script:replyMs+' ms'}
    $voice=if ($null -eq $script:synthesisMs) {'-'}else{[string]$script:synthesisMs+' ms'}
    $timingLabel.Text='Latest processing: recognition '+$recognition+' | generation '+$reply+' | first audio '+$voice
}

function Save-MemoryFromUI([bool]$includeChat) {
    try {
        $saved=Read-CompanionMemory
        if ($includeChat) {
            if ([Windows.Forms.MessageBox]::Show('Save recent complete conversation turns and preferences as unencrypted local text? Only choose Yes if you want them loaded on your next session.','Save local memory','YesNo','Question') -ne 'Yes'){return}
            $saved.Messages=@(Get-BoundedConversation $script:conversation)
        }
        $saved.Profile=$profileNotes.Text
        $saved.Gain=[string]$gainChoice.SelectedItem
        $saved.Pause=[string]$pauseChoice.SelectedItem
        $saved.Clarity=[bool]$clarityBoost.Checked
        $saved.Continuous=[bool]$continuous.Checked
        $saved.WaitSeconds=[string]$waitChoice.SelectedItem
        $saved.MaxSpeech=[string]$speechLimitChoice.SelectedItem
        $saved.LibraryEnabled=[bool]$docEnabled.Checked
        $saved.ReadSources=[bool]$readSources.Checked
        $saved.IntelligentResearch=[bool]$intelligentResearch.Checked
        $saved.ChallengeResearch=[bool]$challengeResearch.Checked
        Write-CompanionMemory $saved
        $memoryStatus.Text=if ($includeChat) {'Preferences and recent conversation saved locally.'}else{'Preferences saved. Existing saved chat unchanged.'}
    }catch{$memoryStatus.Text='Memory not saved: '+$_.Exception.Message}
}

function Save-CompletedConversation([string]$researchSources='') {
    if (-not $memoryAutoSave.Checked) {return}
    $issues=@()
    try {Add-CompanionArchive $script:pendingMessage ([string]$script:conversation[-1].content) $researchSources} catch {$issues+=('Archive: '+$_.Exception.Message)}
    try {
        $saved=Read-CompanionMemory
        $saved.Messages=@(Get-BoundedConversation $script:conversation)
        Write-CompanionMemory $saved
    } catch {$issues+=('Recent memory: '+$_.Exception.Message)}
    if ($issues.Count) {
        $memoryStatus.Text='Save problem: '+($issues -join '; ')
        Add-ConversationLine 'Session' $memoryStatus.Text
    } else {$memoryStatus.Text='Completed exchange archived and recent memory saved locally.'}
}
$memoryEditProfile.Add_Click({
    try {
        $path=Get-CompanionAuxPath 'Emma.Profile.txt'
        $folder=Split-Path -Parent $path
        if (-not [IO.Directory]::Exists($folder)) {[void][IO.Directory]::CreateDirectory($folder)}
        if (-not [IO.File]::Exists($path)) {[IO.File]::WriteAllText($path,'',[Text.UTF8Encoding]::new($true))}
        Start-Process -FilePath (Join-Path $env:WINDIR 'System32\notepad.exe') -ArgumentList ('"'+$path+'"')
    } catch {$memoryStatus.Text='Profile unavailable: '+$_.Exception.Message}
})
$memoryViewArchive.Add_Click({
    try {
        $path=Get-CompanionAuxPath 'conversations.jsonl'
        if (-not [IO.File]::Exists($path)) {$memoryStatus.Text='No saved conversation archive yet.';return}
        Start-Process -FilePath (Join-Path $env:WINDIR 'System32\notepad.exe') -ArgumentList ('"'+$path+'"')
    } catch {$memoryStatus.Text='Archive unavailable: '+$_.Exception.Message}
})
$knowledgeApply.Add_Click({
    if ($null -ne $script:worker -or $script:voiceArmed) {return}
    $cmd=Get-EmmaKnowledgeCommand $knowledgeInput.Text
    if ($null -eq $cmd -or $cmd.Action -eq 'Invalid') {Set-VoiceMessage 'Enter a structured command, e.g. remember goal: project = build Emma.';return}
    $knowledgeInput.Clear()
    Apply-EmmaKnowledgeCommand $cmd
})
$rateHelpful.Add_Click({Rate-EmmaLastReply $true})
$rateCorrection.Add_Click({Rate-EmmaLastReply $false})
$saveMetrics.Add_Click({
    try {
        $baseline=Read-EmmaMetrics
        $next=Add-EmmaMetrics $baseline $script:sessionMetrics $script:metricsSaved
        Write-EmmaMetrics $next
        $script:lifetimeMetrics=$next
        $script:metricsSaved=Convert-EmmaMetrics $script:sessionMetrics
        Refresh-EmmaMetricsUI
        Set-VoiceMessage 'Numeric totals saved locally. No conversation content saved by this action.'
    }catch{Set-VoiceMessage ('Totals not saved: '+$_.Exception.Message)}
})
$clearMetrics.Add_Click({
    if ($null -ne $script:worker) {Set-VoiceMessage 'Wait until the current reply finishes.';return}
    if ([Windows.Forms.MessageBox]::Show('Clear the current session counts and locally saved aggregate performance totals?','Clear totals','YesNo','Question') -ne 'Yes') {return}
    try {
        $path=Get-CompanionAuxPath 'performance-totals.json'
        if ([IO.File]::Exists($path)) {[IO.File]::Delete($path)}
        $script:sessionMetrics=New-EmmaMetrics;$script:metricsSaved=New-EmmaMetrics;$script:lifetimeMetrics=New-EmmaMetrics;$script:canRate=$false
        Refresh-EmmaMetricsUI
        Set-VoiceMessage 'Performance counts cleared.'
    }catch{Set-VoiceMessage ('Totals not cleared: '+$_.Exception.Message)}
})
try {$autoPublicResearch.Checked=Read-EmmaAutoResearchPreference}
catch {$autoPublicResearch.Checked=$false;Set-VoiceMessage 'Online preference unreadable; automatic research disabled until you choose it.'}
$autoPublicResearch.Add_CheckedChanged({
    if ($script:loadingAutoPreference) {return}
    try {
        Write-EmmaAutoResearchPreference ([bool]$autoPublicResearch.Checked)
        if ($autoPublicResearch.Checked) {Set-VoiceMessage 'Automatic public research enabled and saved.'}
        else {Set-VoiceMessage 'Ask before every online request enabled and saved.'}
    }catch{
        $script:loadingAutoPreference=$true
        try {$autoPublicResearch.Checked=$false}finally{$script:loadingAutoPreference=$false}
        Set-VoiceMessage 'Could not save online preference; automatic research is off for this session.'
    }
})
function Reload-EmmaPhraseUI {
    try {
        $value=Read-EmmaPhraseText
        $next=@(Convert-EmmaPhraseRules $value)
        $script:activePhraseRules=$next;$script:savedPhraseText=$value;$phraseEditor.Text=$value
        $phraseStatus.Text=($next.Count.ToString()+' active rules. No restart needed.')
    } catch {
        $script:activePhraseRules=@()
        $phraseStatus.Text='Saved phrases could not be validated; custom routing disabled. No file overwritten.'
    }
}
$phraseSave.Add_Click({
    try {
        $next=@(Convert-EmmaPhraseRules $phraseEditor.Text)
        Write-EmmaPhraseText $phraseEditor.Text
        $script:activePhraseRules=$next;$script:savedPhraseText=$phraseEditor.Text
        $phraseStatus.Text=($next.Count.ToString()+' active rules. Saved and refreshed. No restart needed.')
        Set-VoiceMessage 'Custom phrases refreshed.'
    } catch {$phraseStatus.Text=('Rules not changed: '+$_.Exception.Message)}
})
$phraseReload.Add_Click({
    if ($phraseEditor.Text -cne $script:savedPhraseText -and $script:voiceArmed) {Stop-HandsFree}
    if ($phraseEditor.Text -cne $script:savedPhraseText -and [Windows.Forms.MessageBox]::Show('Discard unsaved phrase edits and reload your saved rules?','Reload phrases','YesNo','Question') -ne 'Yes') {return}
    Reload-EmmaPhraseUI
    $script:loadingAutoPreference=$true
    try {$autoPublicResearch.Checked=Read-EmmaAutoResearchPreference}
    catch{$autoPublicResearch.Checked=$false;$phraseStatus.Text+=' Web preference invalid; approval restored.'}
    finally{$script:loadingAutoPreference=$false}
    try {
        $audioSettings=Read-CompanionMemory
        $gainChoice.SelectedItem=$audioSettings.Gain
        $pauseChoice.SelectedItem=$audioSettings.Pause
        $clarityBoost.Checked=$audioSettings.Clarity
        $continuous.Checked=$audioSettings.Continuous
        $waitChoice.SelectedItem=$audioSettings.WaitSeconds
        $speechLimitChoice.SelectedItem=$audioSettings.MaxSpeech
        $docEnabled.Checked=$audioSettings.LibraryEnabled
        $readSources.Checked=$audioSettings.ReadSources
        $intelligentResearch.Checked=$audioSettings.IntelligentResearch
        $challengeResearch.Checked=$audioSettings.ChallengeResearch
    } catch {$phraseStatus.Text+=' Saved audio settings could not be loaded.'}
    Refresh-EmmaKnowledgeUI
})
$phrasePreview.Add_Click({
    try {
        $rules=@(Convert-EmmaPhraseRules $phraseEditor.Text)
        $resolved=Resolve-EmmaPhrase $phraseSample.Text $rules
        if ($resolved) {$phraseStatus.Text='Preview only: '+$resolved}
        else {$phraseStatus.Text='No custom phrase matches this text. Built-in routing is unchanged.'}
    }catch{$phraseStatus.Text=('Invalid rule: '+$_.Exception.Message)}
})
Reload-EmmaPhraseUI
Refresh-EmmaKnowledgeUI
try {$script:lifetimeMetrics=Read-EmmaMetrics}catch{Set-VoiceMessage 'Saved performance totals unavailable; nothing overwritten.'}
Refresh-EmmaMetricsUI
$memorySaveProfile.Add_Click({Save-MemoryFromUI $false})
$memorySaveChat.Add_Click({Save-MemoryFromUI $true})
$memoryForget.Add_Click({
    if ([Windows.Forms.MessageBox]::Show('Delete saved memory, complete archive, editable profile, structured knowledge and numeric totals, and clear this conversation?','Forget memory','YesNo','Question') -ne 'Yes'){return}
    try {
        Clear-CompanionMemory
        $script:lastPublicTopic=''
        $script:sessionMetrics=New-EmmaMetrics;$script:metricsSaved=New-EmmaMetrics;$script:lifetimeMetrics=New-EmmaMetrics;$script:canRate=$false
        Refresh-EmmaKnowledgeUI;Refresh-EmmaMetricsUI
        $memoryAutoSave.Checked=$false;$profileNotes.Clear();$script:conversation=@();$voiceList.Clear();$script:lastGuardianEvidence='';$guardianBox.Clear();$guardianCopy.Enabled=$false;$reasoningBox.Clear();$researchBox.Clear()
        $gainChoice.SelectedItem='2.0';$pauseChoice.SelectedItem='750';$clarityBoost.Checked=$true;$continuous.Checked=$true;$waitChoice.SelectedItem='90';$speechLimitChoice.SelectedItem='60';$docEnabled.Checked=$true;$readSources.Checked=$true;$intelligentResearch.Checked=$true;$challengeResearch.Checked=$true
        $memoryStatus.Text='Saved memory deleted and current chat cleared.'
    }catch{$memoryStatus.Text='Could not delete memory: '+$_.Exception.Message}
})
try {
    $saved=Read-CompanionMemory
    $profileNotes.Text=$saved.Profile
    $gainChoice.SelectedItem=$saved.Gain
    $pauseChoice.SelectedItem=$saved.Pause
    $clarityBoost.Checked=$saved.Clarity
    $continuous.Checked=$saved.Continuous
    $waitChoice.SelectedItem=$saved.WaitSeconds
    $speechLimitChoice.SelectedItem=$saved.MaxSpeech
    $docEnabled.Checked=$saved.LibraryEnabled
    $readSources.Checked=$saved.ReadSources
    $intelligentResearch.Checked=$saved.IntelligentResearch
    $challengeResearch.Checked=$saved.ChallengeResearch
    $script:conversation=@($saved.Messages)
    if ($script:conversation.Count -gt 0) {
        Add-ConversationLine 'Session' 'Restored saved conversation context.'
        foreach($message in $script:conversation) {
            $speaker=if ($message.role -eq 'user') {'You'}else{'Emma'}
            Add-ConversationLine $speaker $message.content
        }
    }
    if (Test-Path -LiteralPath (Get-CompanionMemoryPath)) {$memoryStatus.Text='Saved preferences and any saved chat restored locally.'}
}catch{$memoryStatus.Text='Saved memory unavailable: '+$_.Exception.Message}
$listen.Add_Click({
    if ($script:voiceArmed -or $null -ne $script:worker) {return}
    [void](Set-EmmaAutoListen $true)
    Select-EmmaPage $voicePage
    $script:voiceArmed=$true
    $script:voiceNext=[datetime]::Now
    Update-VoiceControls
    Set-VoiceMessage 'Starting hands-free conversation...'
})
$stopListen.Add_Click({[void](Set-EmmaAutoListen $false);$script:autoListenPending=$false;Stop-HandsFree})
$interruptReply.Add_Click({
    $script:workerDiscard=$true
    if ($script:reviewCancel) {$script:reviewCancel.Cancel()}
    $script:speechQueue=[System.Collections.Concurrent.ConcurrentQueue[string]]::new()
    Stop-NeuralVoice
    if ($null -ne $script:voiceSynth) {try {$script:voiceSynth.SpeakAsyncCancelAll()}catch{}}
    $script:voiceNext=[datetime]::Now.AddMilliseconds(500)
    Set-VoiceMessage 'Reply interrupted. Hands-free listening resumes if conversation is active.'
    Update-VoiceControls
})
$guardianRun.Add_Click({Start-Conversation 'Assess this computer security'})
$restartRun.Add_Click({Start-Conversation 'Investigate unexpected restarts'})
$guardianCopy.Add_Click({try{[Windows.Forms.Clipboard]::SetText($guardianBox.Text);Set-VoiceMessage 'Assessment report copied locally.'}catch{Set-VoiceMessage 'Clipboard unavailable.'}})
$voiceInput.Add_TextChanged({Update-VoiceControls})
$voiceRun.Add_Click({
    if ($script:routeInProgress -or $script:closePending) {return}
    $message=$voiceInput.Text
    $action=Get-EmmaTypedDisposition $message (Test-EmmaReplyBusy) ([bool]$script:queuedTyped)
    if ($action -eq 'Reject') {return}
    if ($action -eq 'Stop') {$voiceInput.Clear();Stop-HandsFree;return}
    # Typing is a second input method, not a second simultaneous model request.
    # The microphone is released without disarming the current conversation.
    if ($script:listenActive) {Release-VoiceCapture}
    $script:interruptCapturing=$false
    if ($action -eq 'Queue') {
        $script:queuedTyped=$message
        Update-VoiceControls
        Set-VoiceMessage 'Typed message queued. Listening will resume after the queued reply.'
        return
    }
    $voiceInput.Clear()
    Start-Conversation $message
})
$voiceInput.Add_KeyDown({
    if ($_.KeyCode -eq 'Enter' -and $_.Control) {
        $_.SuppressKeyPress=$true
        if ($voiceRun.Enabled) {$voiceRun.PerformClick()}
    }
})
$voiceClear.Add_Click({
    $script:recallEnabled=$false
    $script:lastPublicTopic=''
    $script:conversation=@()
    $voiceList.Clear();$script:lastGuardianEvidence='';$guardianBox.Clear();$guardianCopy.Enabled=$false;$reasoningBox.Clear();$researchBox.Clear()
    Set-VoiceMessage 'Session cleared; archived recall paused until restart. Saved files not deleted.'
})
$voiceTest.Add_Click({Speak-VoiceReply 'Good evening, Higgs. My visual systems are ready to test. Please watch my lips while I pronounce blue, red, five, and mathematics. Now a short pause. How can I help?'})
$voiceReplies.Add_CheckedChanged({
    if (-not $voiceReplies.Checked) {Stop-NeuralVoice}
    if (-not $voiceReplies.Checked -and $null -ne $script:voiceSynth) {
        try {$script:voiceSynth.SpeakAsyncCancelAll()}catch{}
    }
})
function Poll-VoiceCapture {
    if (-not $script:listenActive) {return}
    if ($script:listenClock.Elapsed.TotalSeconds -ge ([int]$waitChoice.SelectedItem+[int]$speechLimitChoice.SelectedItem+180)) {
        Stop-HandsFree
        Set-VoiceMessage 'The local microphone/transcription timed out. Please try again.'
        return
    }
    if ($null -eq $script:listenLine -or -not $script:listenLine.IsCompleted) {return}
    try {
        $line=$script:listenLine.Result
        if ($null -eq $line) {
            $detail='Whisper stopped before returning a result.'
            if ($null -ne $script:listenErr -and $script:listenErr.IsCompleted) {
                $err=$script:listenErr.Result.Trim()
                if ($err.Length -gt 0) {$detail=$err.Substring([Math]::Max(0,$err.Length-300))}
            }
            Stop-HandsFree
            Set-VoiceMessage ('Speech unavailable: '+$detail)
            return
        }
        $script:listenLine=$script:voiceEngine.StandardOutput.ReadLineAsync()
        try {$eventData=$line | ConvertFrom-Json -ErrorAction Stop}catch{return}
        switch -Exact ($eventData.state) {
            'listening' {$script:listenReady=$true;if ($bargeIn.Checked -and ($script:neuralBusy -or $null -ne $script:worker)) {Set-VoiceMessage 'Microphone active during reply (headphones).'}else{Set-VoiceMessage 'Listening (local Whisper). Speak naturally; pause to finish.'}}
            'speech_start' {
                if ($script:listenMode -eq 'interrupt') {
                    # Only emitted after the raw-level plus sustained VAD gate.
                    # Stop playback immediately but do not save unrecognised audio.
                    $script:interruptCapturing=$true
                    $script:listenReady=$false
                    # Hearing speech is not yet a reason to throw her answer away. The transcription
                    # may come back with no usable words, and if her reply finished in the meantime the
                    # discard would leave you with a notice and no answer. The verdict is taken below,
                    # once a phrase has actually been recognised.
                    $script:speechQueue=[System.Collections.Concurrent.ConcurrentQueue[string]]::new()
                    Stop-NeuralVoice
                    if ($null -ne $script:voiceSynth) {try {$script:voiceSynth.SpeakAsyncCancelAll()}catch{}}
                    Set-VoiceMessage 'Speech detected during reply. Listening for your interruption.'
                }
            }
            'transcribing' {$script:listenReady=$false;Set-VoiceMessage 'Recognising your speech locally. Microphone paused.'}
            'result' {
                $phrase=[string]$eventData.text
                $script:recognitionMs=[int]$eventData.recognition_ms
                if ($eventData.PSObject.Properties['recommended_gain']) {
                    $micLevel.Text=('Last speech: '+[math]::Round([double]$eventData.raw_rms*100,2)+'% RMS; peak '+[math]::Round([double]$eventData.raw_peak*100,2)+'%. Suggested gain '+[string]$eventData.recommended_gain+' (adjust only if needed).')
                }
                $script:replyMs=$null;$script:synthesisMs=$null
                Update-TimingLabel
                $script:listenActive=$false
                $script:listenReady=$false
                try {Write-EmmaLifecycleLog ('heard ['+$phrase+'] worker='+($null -ne $script:worker)+' neural='+$script:neuralBusy+' queued='+$script:speechQueue.Count+' mode='+$script:listenMode)} catch {}
                $wasInterrupt=($script:listenMode -eq 'interrupt' -and $script:interruptCapturing)
                $script:interruptCapturing=$false
                if ($script:listenMode -eq 'interrupt' -and (-not $wasInterrupt -or (Test-PlaybackEcho $phrase $script:lastSpokenText))) {
                    Set-VoiceMessage 'Unconfirmed or matching playback audio ignored.'
                    $script:voiceNext=[datetime]::Now.AddMilliseconds(400)
                    return
                }
                if ([string]::IsNullOrWhiteSpace($phrase) -or $phrase.Length -gt 2000) {
                    $script:voiceNext=[datetime]::Now.AddMilliseconds(400)
                } elseif (Test-EmmaEndConversation $phrase) {
                    Stop-HandsFree
                    Add-ConversationLine 'Session' 'Conversation stopped by voice command.'
                } elseif (Test-VoiceNeedsConfirmation $phrase) {
                    Stop-HandsFree
                    # Spoken distress gets the same fixed supportive reply as typed distress. The
                    # transcription itself is still not saved or sent to the model, because speech
                    # recognition can mishear, but the person still hears a warm answer rather than
                    # being told to type it again.
                    $safetyReply=Get-EmmaSafetyReply $phrase
                    if (-not $safetyReply) {$safetyReply=Get-EmmaSafetyTemplate}
                    Add-ConversationLine 'Session' 'A potentially concerning voice transcription was not saved or sent to the model. The fixed supportive reply was spoken instead.'
                    Add-ConversationLine 'Emma' $safetyReply
                    Select-EmmaPage $voicePage
                    Speak-VoiceReply $safetyReply
                    Set-VoiceMessage 'Voice transcription needs confirmation; the fixed safety reply was spoken.'
                } elseif ($wasInterrupt -and (Test-VoiceStopCommand $phrase $script:lastSpokenText)) {
                    # An explicit stop still ends the reply in flight, as it always has.
                    if ($null -ne $script:worker) {$script:workerDiscard=$true;if ($script:reviewCancel) {$script:reviewCancel.Cancel()}}
                    Add-ConversationLine 'Session' 'Voice stop command confirmed. Ready for your next turn.'
                    $script:voiceNext=[datetime]::Now.AddMilliseconds(400)
                } elseif ($wasInterrupt) {
                    # The interruption is the user's next request, so it must never be dropped. While a
                    # request is still running it waits for that result to be discarded; once the reply has
                    # finished generating and is only being spoken, playback stops and the request is sent
                    # on the next idle tick instead of being waved off as overlapping audio.
                    $script:pendingInterrupt=$phrase
                    try {Write-EmmaLifecycleLog ('interruption held for the next idle moment: '+$phrase.Substring(0,[Math]::Min(40,$phrase.Length)))} catch {}
                    if ($null -ne $script:worker) {
                        # Only a recognised replacement request now discards a reply in flight.
                        $script:workerDiscard=$true
                        if ($script:reviewCancel) {$script:reviewCancel.Cancel()}
                        Set-VoiceMessage 'Interruption recognised; waiting for previous local request to finish.'
                    } else {
                        $script:speechQueue=[System.Collections.Concurrent.ConcurrentQueue[string]]::new()
                        Stop-NeuralVoice
                        if ($null -ne $script:voiceSynth) {try {$script:voiceSynth.SpeakAsyncCancelAll()}catch{}}
                        Set-VoiceMessage 'Interruption recognised; sending your new request.'
                    }
                } elseif ($null -ne $script:worker -or $script:neuralBusy -or -not $script:speechQueue.IsEmpty) {
                    Set-VoiceMessage 'Overlapping audio ignored.'
                } else {Start-Conversation $phrase}
            }
            'empty' {
                # A detected sound that yields no words must not cost you her answer. The reply was
                # only marked for discard because speech was heard; with nothing recognised there is
                # no correction to send, so the answer is kept instead of being thrown away.
                if ($script:interruptCapturing -and $script:workerDiscard -and $null -ne $script:worker) {
                    $script:workerDiscard=$false
                }
                $script:listenActive=$false
                $script:listenReady=$false
                $script:interruptCapturing=$false
                $script:voiceNext=[datetime]::Now.AddMilliseconds(200)
                Set-VoiceMessage 'No clear speech detected. Resuming listening.'
            }
            'error' {
                $detail=[string]$eventData.message
                Stop-HandsFree
                Set-VoiceMessage ('Whisper unavailable: '+$detail)
            }
        }
    }catch {
        $detail=$_.Exception.Message
        Stop-HandsFree
        Set-VoiceMessage ('Speech stopped: '+$detail)
    }
}
$voiceTimer.Add_Tick({
    if($script:autoListenPending -and -not $script:voiceArmed -and $null -eq $script:worker -and $script:autoListenTries -lt 8 -and [datetime]::Now -ge $script:autoListenAt -and $null -ne $gainChoice.SelectedItem -and $null -ne $pauseChoice.SelectedItem){
        # She opens ready to talk. This loop runs many times a second, so anything that switches
        # her microphone off early is retried shortly afterwards instead of leaving her waiting.
        $script:autoListenTries=[int]$script:autoListenTries+1
        $script:autoListenAt=[datetime]::Now.AddMilliseconds(1500)
        $script:voiceArmed=$true
        $script:voiceNext=[datetime]::Now
        try {Write-EmmaLifecycleLog ('auto-listen: conversation started automatically, attempt '+$script:autoListenTries)} catch {}
        try {Update-VoiceControls} catch {}
        try {Set-VoiceMessage 'Listening. She opens ready to talk; press Stop listening to turn the microphone off.'} catch {}
    }
    if($script:voiceArmed -and $script:autoListenTries -ne 0){$script:autoListenTries=0;try {Write-EmmaLifecycleLog 'auto-listen: she is listening'} catch {}}
    if ($script:routeInProgress) {return}
    # An interruption captured just as the previous reply finished has no worker left to wait for,
    # so send it as soon as the pipeline is idle rather than treating it as overlapping audio.
    if ($script:pendingInterrupt -and $null -eq $script:worker -and -not $script:neuralBusy -and $script:speechQueue.IsEmpty -and -not $script:interruptCapturing) {
        $correction=$script:pendingInterrupt;$script:pendingInterrupt=$null;Start-Conversation $correction;return
    }
    if (-not $script:queuedTyped -and $script:voiceArmed -and $bargeIn.Checked -and -not $script:listenActive -and -not $script:pendingInterrupt -and -not $script:interruptCapturing -and ($null -ne $script:worker -or $script:neuralBusy -or -not $script:speechQueue.IsEmpty -or ($null -ne $script:voiceSynth -and $script:voiceSynth.State -ne 'Ready'))) {Start-VoiceCapture}
    if ($script:listenActive) {Poll-VoiceCapture}

    if ($script:neuralBusy) {
        $timedOut=($script:neuralClock.Elapsed.TotalSeconds -ge 240)
        $visualPlayed=$script:neuralPlaying
        $failed=$timedOut
        $visualIssue=if($timedOut){'Visual playback timed out.'}else{'Visual worker stopped without a message.'}
        if (-not $timedOut) {
            if ($null -eq $script:neuralLine -or -not $script:neuralLine.IsCompleted) {
                if (-not $script:neuralProc.HasExited) {return}
                $failed=$true
            } else {
                try {
                    $line=$script:neuralLine.Result
                    if ($null -eq $line) {$failed=$true}
                    else {
                        $script:neuralLine=$script:neuralProc.StandardOutput.ReadLineAsync()
                        $voiceEvent=$line | ConvertFrom-Json -ErrorAction Stop
                        if ($voiceEvent.state -eq 'started') {
                            $script:neuralPlaying=$true
                            if($script:avatarActive){$script:avatarProvider=[string]$voiceEvent.provider;$script:avatarFPS=[int]$voiceEvent.target_fps}
                            $script:synthesisMs=[int]$voiceEvent.synthesis_ms
                            Update-TimingLabel
                            return
                        }
                        elseif ($voiceEvent.state -eq 'done') {
                            if($script:avatarActive -and $voiceEvent.PSObject.Properties['shown_fps']){$script:avatarLastFPS=[double]$voiceEvent.shown_fps}
                            if($script:avatarActive -and $voiceEvent.warning){Set-VoiceMessage ([string]$voiceEvent.warning)}
                            $script:neuralBusy=$false;$script:neuralPlaying=$false
                        }
                        elseif ($voiceEvent.state -eq 'error') {$failed=$true;if($voiceEvent.PSObject.Properties['message']){$visualIssue=[string]$voiceEvent.message};if($voiceEvent.PSObject.Properties['played']){$visualPlayed=($voiceEvent.played -eq $true)}}
                        else {return}
                    }
                }catch{$failed=$true}
            }
        }
        $message=$script:neuralMessage
        if ($failed) {
            $wasVisual=$script:avatarActive
            Stop-NeuralVoice
            if($wasVisual){
                $script:avatarFaulted=$true;$script:avatarFaultMessage=$visualIssue;$avatarAnimate.Checked=$false
                if(-not $visualPlayed){Set-VoiceMessage ('Visual rendering failed: '+$visualIssue+'. Retrying ordinary Jenny.');Speak-VoiceReply $message;return}
                Set-VoiceMessage 'Visual or audio playback ended early. Enable visual replies to retry; no duplicate speech was started.'
            }else{Set-VoiceMessage 'Jenny voice failed; using the Windows voice.';Speak-WindowsReply $message}
        } elseif (-not $script:voiceArmed) {
            Set-VoiceMessage 'Spoken reply finished. Microphone off.'
        }
        $script:neuralMessage=$null
        $script:voiceNext=[datetime]::Now.AddMilliseconds(200)
        Update-VoiceControls
    }
    if ($null -ne $script:worker -and $script:workerResult.IsCompleted) {
        $answer=$null;$problem=$null
        try {
            $results=@($script:worker.EndInvoke($script:workerResult))
            if ($script:worker.HadErrors -or $results.Count -ne 1) {throw 'Local model did not complete a reply.'}
            $answer=$results[0]
        }catch{$problem=$_.Exception.Message}
        finally {
            $script:worker.Dispose();$script:worker=$null;$script:workerResult=$null
            if ($script:reviewCancel) {$script:reviewCancel.Dispose();$script:reviewCancel=$null}
        }
        $finishedLen=0
        if ($null -ne $answer -and $null -ne $answer.PSObject.Properties['Reply']) {$finishedLen=([string]$answer.Reply).Length}
        try {Write-EmmaLifecycleLog ('worker finished: problem='+[bool]$problem+' replychars='+$finishedLen)} catch {}
        if ($script:workerDiscard) {
            $script:sessionMetrics.Discarded++
            Add-ConversationLine 'Session' 'Previous reply discarded.'
            if ($script:voiceArmed) {Set-VoiceMessage 'Listening for your correction.'}else{Set-VoiceMessage 'Microphone off.'}
        }elseif ($problem) {
            $script:sessionMetrics.Failed++
            if ($problem -match 'unfinished reply|no finished reply') {
                Add-ConversationLine 'Session' 'Local model did not finish its answer. Please try again.'
                Set-VoiceMessage 'Incomplete answer. You can try again.'
                $script:speechQueue.Enqueue('Sorry, I did not finish that reply. Could you say that again?')
                $script:voiceNext=[datetime]::Now.AddMilliseconds(200)
            } else {
                Stop-HandsFree
                Add-ConversationLine 'Session' ('Local model unavailable: '+$problem)
                Set-VoiceMessage 'Check Ollama and the Models tab, then try again.'
            }
        }else{
            $script:sessionMetrics.Completed++
            if ($script:turnClock) {$script:sessionMetrics.ReplyMs+=[long]$script:turnClock.ElapsedMilliseconds}
            if ($answer.PSObject.Properties['ResearchSources']) {$script:sessionMetrics.Research++}
            if ($answer.PSObject.Properties['CriticalReviewCompleted'] -and $answer.CriticalReviewCompleted) {$script:sessionMetrics.Critical++}
            if ($answer.PSObject.Properties['KnowledgeContextUsed'] -and $answer.KnowledgeContextUsed) {$script:sessionMetrics.Knowledge++}
            $script:lastRatePrompt=[string]$script:pendingMessage
            $script:lastRateReply=[string]$answer.Reply
            $script:canRate=$true
            # A specific claim about a named place, organisation or person with no retrieved records
            # behind it is model memory and can be invented, so it is marked plainly as unchecked
            # rather than left to read as verified. Detected facts stay in one place: the core test.
            # Her own memories of the person are not public claims, so the caveat and the offer to
            # look them up are skipped: the source for those is the person who told her.
            if (-not $answer.PSObject.Properties['ResearchSources'] -and -not $answer.PSObject.Properties['LibrarySources'] -and -not (Test-EmmaPersonalMemoryQuestion ([string]$script:pendingMessage)) -and (Test-EmmaUnverifiedSpecifics ([string]$script:pendingMessage) ([string]$answer.Reply))) {
                # A caveat on its own leaves the person holding an admission and no way to settle
                # the question. Where a subject can be taken from what they asked, the caveat ends
                # with an offer to look it up, and accepting that offer runs a search through the
                # normal approval prompt rather than an automatic one.
                $lookupTopic=Get-EmmaLookupTopic ([string]$script:pendingMessage)
                if ($lookupTopic) {
                    $script:pendingLookupOffer=$lookupTopic
                    $answer.Reply=[string]$answer.Reply+' I have not checked that against a public source. Shall I look that up for you?'
                    if ($voiceReplies.Checked) {$script:speechQueue.Enqueue('I have not checked that against a public source. Shall I look that up for you?')}
                } else {
                    $script:pendingLookupOffer=''
                    $answer.Reply=[string]$answer.Reply+' I have not checked that against a public source.'
                    if ($voiceReplies.Checked) {$script:speechQueue.Enqueue('I have not checked that against a public source.')}
                }
            }
            $script:conversation+=@{role='user';content=$script:pendingMessage}
            $script:conversation+=@{role='assistant';content=[string]$answer.Reply}
            $script:conversation=@(Get-BoundedConversation $script:conversation)
            Add-ConversationLine 'Emma' $answer.Reply
            if ($answer.PSObject.Properties['Report']) {$guardianBox.Text=$answer.Report;$script:lastGuardianEvidence=$answer.Report.Substring(0,[Math]::Min(4000,$answer.Report.Length));$guardianCopy.Enabled=$true;Select-EmmaPage $guardianPage}
            if ($answer.PSObject.Properties['ReviewReport']) {$reasoningBox.Text=$answer.ReviewReport;Select-EmmaPage $reasoningPage}
            $sources=''
            if ($answer.PSObject.Properties['ResearchSources']) {
                $sources=[string]$answer.ResearchSources
                $researchBox.Text=$sources
                if ($answer.PSObject.Properties['ResearchTopic'] -and (Test-EmmaOrdinaryPublicText ([string]$answer.ResearchTopic))) {$script:lastPublicTopic=[string]$answer.ResearchTopic}
                Add-ConversationLine 'Sources' (Get-EmmaEvidenceSummary $sources)
            }
            if ($answer.PSObject.Properties['LibrarySources']) {
                Add-ConversationLine 'Local document excerpts' ([string]$answer.LibrarySources)
            }
            Save-CompletedConversation $sources
            $script:replyMs=[int]([double]$answer.Seconds*1000)
            Update-TimingLabel
            $guideStatus=if($answer.PSObject.Properties['GuidanceContextUsed'] -and $answer.GuidanceContextUsed){' Saved learning methods supplied.'}else{''}
            Set-VoiceMessage ('Reply from '+$answer.Model+' ('+$answer.Seconds+' seconds).'+$guideStatus)
            $script:voiceNext=[datetime]::Now.AddMilliseconds(250)
        }
        $script:pendingMessage=$null
        $script:turnClock=$null;Refresh-EmmaMetricsUI
        Update-VoiceControls
        if ($script:closePending) {$form.Close();return}
        if ($script:pendingInterrupt) {$correction=$script:pendingInterrupt;$script:pendingInterrupt=$null;Start-Conversation $correction;return}
    }
    if ($script:interruptCapturing) {return}
    if (-not $script:speechQueue.IsEmpty) {
        if (-not $script:queuedTyped -and $script:voiceArmed -and $bargeIn.Checked -and -not $script:listenReady) {
            # Said once per turn: sentences are ready but the microphone has not reported ready,
            # so nothing is spoken. Repeating it every tick would bury the log.
            if (-not $script:speechGateLogged) {$script:speechGateLogged=$true;try {Write-EmmaLifecycleLog 'speech waiting: the microphone is not ready, so her answer is held'} catch {}}
            return
        }
        if ($null -ne $script:voiceSynth -and $script:voiceSynth.State -ne 'Ready') {return}
        [string]$nextSentence=''
        if ($script:speechQueue.TryDequeue([ref]$nextSentence)) {
            if (-not $script:workerDiscard -and $voiceReplies.Checked) {Speak-VoiceReply $nextSentence}
            $script:voiceNext=[datetime]::Now.AddMilliseconds(200)
            Update-VoiceControls
        }
        return
    }
    if ($null -ne $script:worker) {return}
    if ($script:queuedTyped) {
        if ($null -ne $script:voiceSynth -and $script:voiceSynth.State -ne 'Ready') {return}
        $nextTyped=$script:queuedTyped
        $script:queuedTyped=$null
        $voiceInput.Clear()
        Update-VoiceControls
        Start-Conversation $nextTyped
        return
    }
    if (-not $script:voiceArmed) {if ($voiceRun.Text -eq 'Queue message' -or -not $listen.Enabled) {Update-VoiceControls};return}
    if ($script:listenActive -and $script:listenMode -eq 'interrupt' -and ($null -eq $script:voiceSynth -or $script:voiceSynth.State -eq 'Ready')) {
        Release-VoiceCapture
        $script:voiceNext=[datetime]::Now.AddMilliseconds(500)
        return
    }
    if (-not $script:listenActive) {
        if ($null -ne $script:voiceSynth -and $script:voiceSynth.State -ne 'Ready') {
            $script:voiceNext=[datetime]::Now.AddMilliseconds(250)
            return
        }
        if ([datetime]::Now -ge $script:voiceNext) {Start-VoiceCapture}
        return
    }

})
# Library management and offline verified update workflow. No network or model
# actions occur during import or verification.
function Refresh-EmmaDocumentUI {
    try {
        $script:docRows=@((Read-EmmaDocumentLibrary).documents)
        $docList.Items.Clear()
        foreach($d in $script:docRows) {[void]$docList.Items.Add($d.name+' ('+$d.text.Length+' characters)')}
        $docStatus.Text=($script:docRows.Count.ToString()+' locally stored documents. Files imported as text; no web transmission.')
    }catch{$docStatus.Text='Library unavailable: '+$_.Exception.Message}
}
$docImport.Add_Click({
    if ($script:voiceArmed -or $null -ne $script:worker) {return}
    $dialog=New-Object Windows.Forms.OpenFileDialog
    $dialog.Filter='Text and code (*.txt;*.md;*.csv;*.json;*.ps1;*.py;*.js;*.ts;*.html;*.xml;*.ini;*.log;*.sql)|*.txt;*.md;*.csv;*.json;*.ps1;*.py;*.js;*.ts;*.html;*.xml;*.ini;*.log;*.sql'
    try {
        if ($dialog.ShowDialog() -ne 'OK') {return}
        $next=Import-EmmaDocument $dialog.FileName
        Write-EmmaDocumentLibrary $next
        Refresh-EmmaDocumentUI
    }catch{$docStatus.Text='Not imported: '+$_.Exception.Message}
    finally{$dialog.Dispose()}
})
$docRemove.Add_Click({
    if ($script:voiceArmed -or $null -ne $script:worker -or $docList.SelectedIndex -lt 0 -or $docList.SelectedIndex -ge $script:docRows.Count) {return}
    $d=$script:docRows[$docList.SelectedIndex]
    if ([Windows.Forms.MessageBox]::Show(('Remove local library copy of '+$d.name+'? The original source file is unchanged.'),'Remove document','YesNo','Question') -ne 'Yes') {return}
    try {Write-EmmaDocumentLibrary (Remove-EmmaDocument (Read-EmmaDocumentLibrary) $d.id);Refresh-EmmaDocumentUI}
    catch{$docStatus.Text='Not removed: '+$_.Exception.Message}
})
$docReload.Add_Click({Refresh-EmmaDocumentUI})
Refresh-EmmaDocumentUI
$updatePrepare.Add_Click({
    if ($script:voiceArmed -or $null -ne $script:worker) {return}
    $dialog=New-Object Windows.Forms.OpenFileDialog;$dialog.Filter='Emma update ZIP (*.zip)|*.zip'
    try {
        if ($dialog.ShowDialog() -ne 'OK') {return}
        $script:preparedUpdate='';$script:preparedZip='';$script:preparedHash='';$updateOpen.Enabled=$false
        $updateStatus.Text='Verifying SHA-256 and package manifest...';$form.Refresh()
        $script:preparedUpdate=Prepare-EmmaVerifiedUpdate $dialog.FileName $updateHash.Text.Trim()
        $script:preparedZip=$dialog.FileName;$script:preparedHash=$updateHash.Text.Trim()
        $updateStatus.Text='Verified. Review the opened package, then click Close Emma and launch verified installer. The ZIP will be reverified before launch.'
        Invoke-Item -LiteralPath $script:preparedUpdate
        $updateOpen.Enabled=$true
    }catch{$updateStatus.Text=('Update not prepared: '+$_.Exception.Message)}
    finally{$dialog.Dispose();Update-VoiceControls}
})
$updateOpen.Add_Click({
    if ($script:voiceArmed -or $null -ne $script:worker -or -not $script:preparedUpdate) {return}
    try {
        if ([Windows.Forms.MessageBox]::Show('Reverify the selected ZIP, close Emma and run its installer now? No execution policy will be weakened.','Launch verified update','YesNo','Question') -ne 'Yes') {return}
        $fresh=Prepare-EmmaVerifiedUpdate $script:preparedZip $script:preparedHash
        $launcher=Join-Path $fresh 'START-INSTALL.cmd'
        if (-not (Test-Path -LiteralPath $launcher -PathType Leaf)) {throw 'Verified installer missing.'}
        Start-Process -FilePath $launcher -WorkingDirectory $fresh
        $form.Close()
    }catch{$updateStatus.Text='Verified installer not launched: '+$_.Exception.Message}
})
$form.Add_FormClosing({
    $keepInTray=$false
    $askedClose=$false
    try {$prefs=Read-EmmaTrayPrefs;$keepInTray=[bool]$prefs.KeepInTray;$askedClose=[bool]$prefs.AskedClose} catch {}
    $trayReady=($null -ne $script:trayIcon)
    Write-EmmaLifecycleLog ('window closing: keepInTray='+$keepInTray+' askedClose='+$askedClose+' trayIcon='+$trayReady+' exit='+$script:trayExit+' busy='+($null -ne $script:worker))
    if ($script:trayExit -ne $true -and $null -eq $script:worker -and -not $keepInTray -and -not $askedClose) {
        # Closing her window is the one action most likely to be misunderstood, so it is asked
        # about once rather than silently ending her alarms, mail watch and phone access.
        $prompt=if ($trayReady) {'Keep EMMA running in the notification area? Her alarms, the inbox watch and your phone page keep working. Choose No to close her completely.'} else {'The notification area icon is unavailable, so EMMA would keep running minimised in the taskbar instead. Keep her running? Her alarms, the inbox watch and your phone page keep working. Choose No to close her completely.'}
        $answer=[Windows.Forms.MessageBox]::Show($prompt,'EMMA',[Windows.Forms.MessageBoxButtons]::YesNo,[Windows.Forms.MessageBoxIcon]::Question)
        [void](Set-EmmaTrayAskedClose)
        if ($answer -eq [Windows.Forms.DialogResult]::Yes) {
            [void](Set-EmmaKeepInTray $true)
            try {Update-EmmaTrayMenu} catch {}
            $keepInTray=$true
        }
    }
    if ($script:trayExit -ne $true -and $null -eq $script:worker -and $keepInTray) {
        # Closing the window is a request to move her to the notification area, not to stop
        # her, so alarms, the inbox watch and the phone page carry on working.
        $_.Cancel=$true
        # She stays in the taskbar rather than hiding. A hidden window with no icon she can be
        # brought back from is indistinguishable from having quit, and has looked like a crash.
        try {$form.ShowInTaskbar=$true;$form.WindowState='Minimized'} catch {}
        Set-VoiceMessage 'EMMA is still running. She is minimised in the taskbar so you can always bring her back.'
        Write-EmmaLifecycleLog 'kept running, minimised in taskbar'
        return
    }
    Stop-HandsFree
    $voiceTimer.Stop()
    if ($null -ne $script:worker) {
        # Do not force-terminate a running request or the user's model.
        # Keep window open until bounded request finishes; its reply is discarded.
        $script:closePending=$true
        $_.Cancel=$true
        Set-VoiceMessage 'Microphone off. Waiting for the local request to finish before closing.'
        $voiceTimer.Start()
        return
    }
    if ($null -ne $script:voiceSynth) {
        try {$script:voiceSynth.Dispose()}catch{}
        $script:voiceSynth=$null
    }
    $voiceTimer.Dispose()
    $script:conversation=@()
})
$voiceTimer.Start()
Update-VoiceControls
