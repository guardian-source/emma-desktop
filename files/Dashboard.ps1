# Windows PowerShell 5.1 / Windows Forms. Optional local conversational generation; no model actions.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Dashboard.Core.ps1')
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
$bg=[Drawing.Color]::FromArgb(15,24,36)
$fg=[Drawing.Color]::FromArgb(230,239,247)
$surface=[Drawing.Color]::FromArgb(24,42,58)
$accent=[Drawing.Color]::FromArgb(19,104,113)
$line=[Drawing.Color]::FromArgb(46,68,90)
$muted=[Drawing.Color]::FromArgb(150,170,190)
$hover=[Drawing.Color]::FromArgb(30,54,72)
# The title reports when a patch was last applied, taken from the backup files the patch
# tool writes. A fixed version string was a mistake: it stayed at whichever patch happened
# to set it, so it kept claiming an old number after later updates had replaced the files.
$lastPatch=Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.bak-*' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if($lastPatch){$patchNote='updated '+$lastPatch.LastWriteTime.ToString('dd MMM HH:mm')}else{$patchNote='no updates installed'}
$form=New-Object Windows.Forms.Form
$form.Text='Emma 6.4.1 - Neural Copilot ('+$patchNote+')'
$form.StartPosition='CenterScreen'
$screenBounds=[Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$form.ClientSize=New-Object Drawing.Size(([Math]::Min(1220,$screenBounds.Width-60)),([Math]::Min(850,$screenBounds.Height-95)))
$form.MinimumSize=New-Object Drawing.Size(820,650)
$form.BackColor=$bg; $form.ForeColor=$fg
$form.Font=New-Object Drawing.Font('Segoe UI',10)
$form.Icon=New-Object Drawing.Icon (Join-Path $PSScriptRoot 'Guardian.ico')
$layout=New-Object Windows.Forms.TableLayoutPanel
$layout.Dock='Fill';$layout.ColumnCount=1;$layout.RowCount=6
$layout.Padding=New-Object Windows.Forms.Padding(16)
foreach($h in @(34,0,44,48,-1,40)){
    $r=New-Object Windows.Forms.RowStyle
    if($h -lt 0){$r.SizeType='Percent';$r.Height=100}else{$r.SizeType='Absolute';$r.Height=$h}
    [void]$layout.RowStyles.Add($r)
}
$form.Controls.Add($layout)
$header=New-Object Windows.Forms.Label
$header.Dock='Fill';$header.TextAlign='MiddleLeft'
$header.Font=New-Object Drawing.Font('Segoe UI',13,[Drawing.FontStyle]::Bold)
$header.ForeColor=[Drawing.Color]::FromArgb(160,224,215)
$header.Text='EMMA'
$layout.Controls.Add($header,0,0)
$toolbar=New-Object Windows.Forms.FlowLayoutPanel
$toolbar.Dock='Fill';$toolbar.WrapContents=$true
$layout.Controls.Add($toolbar,0,1)
function New-Button([string]$label){
    $b=New-Object Windows.Forms.Button
    $b.Text=$label;$b.AutoSize=$true;$b.Height=34;$b.BackColor=$accent;$b.ForeColor=$fg;$b.FlatStyle='Flat'
    $toolbar.Controls.Add($b)
    $b
}
$refresh=New-Button 'Refresh local'
$public=New-Button 'Fetch Bluesky totals'
$downloads=New-Button 'Fetch download totals'
$check=New-Button 'Check integrity'
$copy=New-Button 'Copy summary'
$auto=New-Object Windows.Forms.CheckBox
$auto.Text='Auto-refresh local (when not conversing)';$auto.AutoSize=$true;$auto.Checked=$false
$toolbar.Controls.Add($auto)
$voiceBar=New-Object Windows.Forms.FlowLayoutPanel
$voiceBar.Dock='Fill';$voiceBar.WrapContents=$false
$layout.Controls.Add($voiceBar,0,2)
$listen=New-Object Windows.Forms.Button
$listen.Text='Start conversation';$listen.AutoSize=$true;$listen.Height=34
$listen.BackColor=$accent;$listen.ForeColor=$fg;$listen.FlatStyle='Flat'
$voiceBar.Controls.Add($listen)
$stopListen=New-Object Windows.Forms.Button
$stopListen.Text='Stop listening';$stopListen.AutoSize=$true;$stopListen.Height=34
$stopListen.Enabled=$false;$voiceBar.Controls.Add($stopListen)
$voiceReplies=New-Object Windows.Forms.CheckBox
$voiceReplies.Text='Spoken replies';$voiceReplies.AutoSize=$true;$voiceReplies.Checked=$true
$voiceBar.Controls.Add($voiceReplies)
$deepReasoning=New-Object Windows.Forms.CheckBox
$deepReasoning.Text='Deep reasoning';$deepReasoning.AutoSize=$true;$deepReasoning.Checked=$false
$voiceBar.Controls.Add($deepReasoning)
$interruptReply=New-Object Windows.Forms.Button
$interruptReply.Text='Interrupt reply';$interruptReply.AutoSize=$true;$interruptReply.Enabled=$false
$voiceBar.Controls.Add($interruptReply)
$voiceState=New-Object Windows.Forms.Label
$voiceState.Dock='Fill';$voiceState.Text='Microphone off. Start conversation or type in the Conversation tab.'
$voiceState.ForeColor=[Drawing.Color]::FromArgb(160,224,215)
$layout.Controls.Add($voiceState,0,3)
$tabs=New-Object Windows.Forms.TabControl
$tabs.Dock='Fill'
$tabs.Font=New-Object Drawing.Font('Segoe UI',9.25)
$layout.Controls.Add($tabs,0,4)
$toolsTabs=New-Object Windows.Forms.TabControl
$toolsTabs.Font=New-Object Drawing.Font('Segoe UI',9.25)
function New-Page([string]$name,[switch]$InTools){
    $page=New-Object Windows.Forms.TabPage
    $page.Text=$name;$page.BackColor=$bg;$page.ForeColor=$fg
    $page.Padding=New-Object Windows.Forms.Padding(10,0,10,0)
    if($InTools){$toolsTabs.TabPages.Add($page)}else{$tabs.TabPages.Add($page)}
    $page
}
function New-Output($page){
    $box=New-Object Windows.Forms.TextBox
    $box.Dock='Fill';$box.Multiline=$true;$box.ReadOnly=$true;$box.ScrollBars='Vertical'
    $box.BackColor=$surface;$box.ForeColor=$fg;$box.Font=New-Object Drawing.Font('Consolas',11)
    $page.Controls.Add($box)
    $box
}
$voicePage=New-Page 'Conversation'
$memoryPage=New-Page 'Memory'
$audioPage=New-Page 'Audio'
$guardianPage=New-Page 'Guardian' -InTools
$reasoningPage=New-Page 'Reasoning' -InTools
$knowledgePage=New-Page 'Learning'
$knowledgeLayout=New-Object Windows.Forms.TableLayoutPanel
$knowledgeLayout.Dock='Fill';$knowledgeLayout.ColumnCount=1;$knowledgeLayout.RowCount=3
foreach($height in @(76,74,-1)){
    $style=New-Object Windows.Forms.RowStyle
    if($height -lt 0){$style.SizeType='Percent';$style.Height=100}else{$style.SizeType='Absolute';$style.Height=$height}
    [void]$knowledgeLayout.RowStyles.Add($style)
}
$knowledgePage.Controls.Add($knowledgeLayout)
$knowledgeIntro=New-Object Windows.Forms.Label
$knowledgeIntro.Dock='Fill'
$knowledgeIntro.Text='Teach Emma a method: teach: evidence = Check original sources and counterevidence. Same key replaces the old lesson. For personal facts: remember preference: favourite car = Nissan GT-R. Use forget knowledge: key to remove. Never store secrets.'
$knowledgeLayout.Controls.Add($knowledgeIntro,0,0)
$knowledgeTools=New-Object Windows.Forms.FlowLayoutPanel
$knowledgeTools.Dock='Fill';$knowledgeTools.WrapContents=$true
$knowledgeLayout.Controls.Add($knowledgeTools,0,1)
$knowledgeInput=New-Object Windows.Forms.TextBox
$knowledgeInput.Width=440;$knowledgeInput.MaxLength=520
$knowledgeTools.Controls.Add($knowledgeInput)
$knowledgeApply=New-Object Windows.Forms.Button
$knowledgeApply.Text='Review and apply';$knowledgeApply.AutoSize=$true
$knowledgeTools.Controls.Add($knowledgeApply)
$knowledgeList=New-Object Windows.Forms.TextBox
$knowledgeList.Dock='Fill';$knowledgeList.Multiline=$true;$knowledgeList.ReadOnly=$true;$knowledgeList.ScrollBars='Vertical'
$knowledgeList.BackColor=$surface;$knowledgeList.ForeColor=$fg;$knowledgeList.Font=New-Object Drawing.Font('Consolas',10)
$knowledgeLayout.Controls.Add($knowledgeList,0,2)
$intelligencePage=New-Page 'Intelligence'
$intelligenceLayout=New-Object Windows.Forms.TableLayoutPanel
$intelligenceLayout.Dock='Fill';$intelligenceLayout.ColumnCount=1;$intelligenceLayout.RowCount=3
foreach($height in @(96,132,-1)){
    $style=New-Object Windows.Forms.RowStyle
    if($height -lt 0){$style.SizeType='Percent';$style.Height=100}else{$style.SizeType='Absolute';$style.Height=$height}
    [void]$intelligenceLayout.RowStyles.Add($style)
}
$intelligencePage.Controls.Add($intelligenceLayout)
$intelIntro=New-Object Windows.Forms.Label
$intelIntro.Dock='Fill'
$intelIntro.Text='Intelligent research locally classifies eligible public factual questions; only the original short question is searched, never profile or archive text. One optional challenge query seeks contrary evidence or limitations. Both require automatic public research. Private-looking and paid searches retain approval. Filters are imperfect; disable automatic research for sensitive data.'
$intelligenceLayout.Controls.Add($intelIntro,0,0)
$intelTools=New-Object Windows.Forms.FlowLayoutPanel
$intelTools.Dock='Fill';$intelTools.WrapContents=$true
$intelligenceLayout.Controls.Add($intelTools,0,1)
$criticalResearch=New-Object Windows.Forms.CheckBox
$criticalResearch.Text='Critical research (three passes)';$criticalResearch.AutoSize=$true;$criticalResearch.Checked=$true
$intelTools.Controls.Add($criticalResearch)
$autoPublicResearch=New-Object Windows.Forms.CheckBox
$autoPublicResearch.Text='Automatic public research (saved)';$autoPublicResearch.AutoSize=$true;$autoPublicResearch.Checked=$true
$intelTools.Controls.Add($autoPublicResearch)
$intelligentResearch=New-Object Windows.Forms.CheckBox
$intelligentResearch.Text='Intelligent research decisions (local AI)';$intelligentResearch.AutoSize=$true;$intelligentResearch.Checked=$true
$intelTools.Controls.Add($intelligentResearch)
$challengeResearch=New-Object Windows.Forms.CheckBox
$challengeResearch.Text='One bounded counterevidence search';$challengeResearch.AutoSize=$true;$challengeResearch.Checked=$true
$intelTools.Controls.Add($challengeResearch)
$readSources=New-Object Windows.Forms.CheckBox;$readSources.Text='Read supported sources and original leads';$readSources.AutoSize=$true;$readSources.Checked=$true;$intelTools.Controls.Add($readSources)
$rateHelpful=New-Object Windows.Forms.Button;$rateHelpful.Text='Last reply helpful';$rateHelpful.AutoSize=$true;$rateHelpful.Enabled=$false;$intelTools.Controls.Add($rateHelpful)
$rateCorrection=New-Object Windows.Forms.Button;$rateCorrection.Text='Last reply needs correction';$rateCorrection.AutoSize=$true;$rateCorrection.Enabled=$false;$intelTools.Controls.Add($rateCorrection)
$saveMetrics=New-Object Windows.Forms.Button;$saveMetrics.Text='Save numeric totals';$saveMetrics.AutoSize=$true;$intelTools.Controls.Add($saveMetrics)
$clearMetrics=New-Object Windows.Forms.Button;$clearMetrics.Text='Clear totals';$clearMetrics.AutoSize=$true;$intelTools.Controls.Add($clearMetrics)
$metricsBox=New-Object Windows.Forms.TextBox
$metricsBox.Dock='Fill';$metricsBox.Multiline=$true;$metricsBox.ReadOnly=$true;$metricsBox.ScrollBars='Vertical'
$metricsBox.BackColor=$surface;$metricsBox.ForeColor=$fg;$metricsBox.Font=New-Object Drawing.Font('Consolas',10)
$intelligenceLayout.Controls.Add($metricsBox,0,2)
$phrasePage=New-Page 'Phrases'
$phraseLayout=New-Object Windows.Forms.TableLayoutPanel
$phraseLayout.Dock='Fill';$phraseLayout.ColumnCount=1;$phraseLayout.RowCount=5
foreach($h in @(112,-1,42,44,54)){
    $rs=New-Object Windows.Forms.RowStyle
    if($h -lt 0){$rs.SizeType='Percent';$rs.Height=100}else{$rs.SizeType='Absolute';$rs.Height=$h}
    [void]$phraseLayout.RowStyles.Add($rs)
}
$phrasePage.Controls.Add($phraseLayout)
$phraseIntro=New-Object Windows.Forms.Label;$phraseIntro.Dock='Fill'
$phraseIntro.Text="One rule per line: phrase | Research/Google/Open/Read | topic or URL. Examples only:`r`nlook into {topic} | Research | {topic}`r`nfind on google {topic} | Google | {topic}`r`ncar news | Google | Nissan GT-R R35 latest news`r`nopen the BBC | Open | https://www.bbc.co.uk/news"
$phraseLayout.Controls.Add($phraseIntro,0,0)
$phraseEditor=New-Object Windows.Forms.TextBox;$phraseEditor.Dock='Fill';$phraseEditor.Multiline=$true;$phraseEditor.ScrollBars='Vertical';$phraseEditor.MaxLength=20000
$phraseEditor.BackColor=$surface;$phraseEditor.ForeColor=$fg;$phraseEditor.Font=New-Object Drawing.Font('Consolas',11)
$phraseLayout.Controls.Add($phraseEditor,0,1)
$phraseTools=New-Object Windows.Forms.FlowLayoutPanel;$phraseTools.Dock='Fill';$phraseTools.WrapContents=$false
$phraseLayout.Controls.Add($phraseTools,0,2)
$phraseSave=New-Object Windows.Forms.Button;$phraseSave.Text='Save && Refresh Emma';$phraseSave.AutoSize=$true;$phraseTools.Controls.Add($phraseSave)
$phraseReload=New-Object Windows.Forms.Button;$phraseReload.Text='Reload saved phrases + settings';$phraseReload.AutoSize=$true;$phraseTools.Controls.Add($phraseReload)
$phraseTestBar=New-Object Windows.Forms.FlowLayoutPanel;$phraseTestBar.Dock='Fill';$phraseTestBar.WrapContents=$false
$phraseLayout.Controls.Add($phraseTestBar,0,3)
$phraseSample=New-Object Windows.Forms.TextBox;$phraseSample.Width=420;$phraseSample.MaxLength=2000;$phraseTestBar.Controls.Add($phraseSample)
$phrasePreview=New-Object Windows.Forms.Button;$phrasePreview.Text='Preview phrase (no internet)';$phrasePreview.AutoSize=$true;$phraseTestBar.Controls.Add($phrasePreview)
$phraseStatus=New-Object Windows.Forms.Label;$phraseStatus.Dock='Fill';$phraseStatus.Text='Save to activate; existing privacy and paid-search approvals remain.'
$phraseLayout.Controls.Add($phraseStatus,0,4)
$docPage=New-Page 'Library'
$docLayout=New-Object Windows.Forms.TableLayoutPanel;$docLayout.Dock='Fill';$docLayout.ColumnCount=1;$docLayout.RowCount=4
foreach($height in @(66,72,-1,62)){$r=New-Object Windows.Forms.RowStyle;if($height -lt 0){$r.SizeType='Percent';$r.Height=100}else{$r.SizeType='Absolute';$r.Height=$height};[void]$docLayout.RowStyles.Add($r)}
$docPage.Controls.Add($docLayout)
$docIntro=New-Object Windows.Forms.Label;$docIntro.Dock='Fill';$docIntro.Text='Import local UTF-8 text, code, CSV or Markdown. Emma can consult relevant excerpts in local conversations; nothing is uploaded. 20 files, 60,000 characters per file. Never import credentials.'
$docLayout.Controls.Add($docIntro,0,0)
$docTools=New-Object Windows.Forms.FlowLayoutPanel;$docTools.Dock='Fill';$docLayout.Controls.Add($docTools,0,1)
$docImport=New-Object Windows.Forms.Button;$docImport.Text='Import text file';$docImport.AutoSize=$true;$docTools.Controls.Add($docImport)
$docRemove=New-Object Windows.Forms.Button;$docRemove.Text='Remove selected document';$docRemove.AutoSize=$true;$docTools.Controls.Add($docRemove)
$docReload=New-Object Windows.Forms.Button;$docReload.Text='Refresh library';$docReload.AutoSize=$true;$docTools.Controls.Add($docReload)
$docEnabled=New-Object Windows.Forms.CheckBox;$docEnabled.Text='Use relevant local documents';$docEnabled.AutoSize=$true;$docEnabled.Checked=$true;$docTools.Controls.Add($docEnabled)
$docList=New-Object Windows.Forms.ListBox;$docList.Dock='Fill';$docList.BackColor=$surface;$docList.ForeColor=$fg;$docLayout.Controls.Add($docList,0,2)
$docStatus=New-Object Windows.Forms.Label;$docStatus.Dock='Fill';$docStatus.Text='No documents loaded.';$docLayout.Controls.Add($docStatus,0,3)
$updatePage=New-Page 'Updates'
$updatePanel=New-Object Windows.Forms.FlowLayoutPanel;$updatePanel.Dock='Fill';$updatePanel.FlowDirection='TopDown';$updatePanel.WrapContents=$false;$updatePanel.AutoScroll=$true;$updatePage.Controls.Add($updatePanel)
$updateInfo=New-Object Windows.Forms.Label;$updateInfo.AutoSize=$false;$updateInfo.Width=690;$updateInfo.Height=90;$updateInfo.Text='Prepare a downloaded release without a PowerShell command. Paste its trusted SHA-256 from the release message and choose the ZIP. Review the verified folder, then explicitly launch the installer. Emma rechecks the same ZIP before closing; no global execution policy changes.'
$updatePanel.Controls.Add($updateInfo)
$updateHash=New-Object Windows.Forms.TextBox;$updateHash.Width=690;$updateHash.MaxLength=64;$updatePanel.Controls.Add($updateHash)
$updatePrepare=New-Object Windows.Forms.Button;$updatePrepare.Text='Choose ZIP and verify';$updatePrepare.AutoSize=$true;$updatePanel.Controls.Add($updatePrepare)
$updateOpen=New-Object Windows.Forms.Button;$updateOpen.Text='Close Emma and launch verified installer';$updateOpen.AutoSize=$true;$updateOpen.Enabled=$false;$updatePanel.Controls.Add($updateOpen)
$updateStatus=New-Object Windows.Forms.Label;$updateStatus.AutoSize=$false;$updateStatus.Width=690;$updateStatus.Height=90;$updateStatus.Text='No update prepared.';$updatePanel.Controls.Add($updateStatus)
$mailPage=New-Page 'Mail' -InTools
$mailPanel=New-Object Windows.Forms.FlowLayoutPanel;$mailPanel.Dock='Fill';$mailPanel.FlowDirection='TopDown';$mailPanel.WrapContents=$false;$mailPanel.AutoScroll=$true;$mailPage.Controls.Add($mailPanel)
$mailInfo=New-Object Windows.Forms.Label;$mailInfo.AutoSize=$false;$mailInfo.Width=690;$mailInfo.Height=104
$mailInfo.Text='Send email through your own Gmail account. In Google, turn on 2-Step Verification, then create an app password and paste it here once. It is encrypted for your Windows account, never shown to Emma and never sent anywhere. Every email is shown to you in full and leaves only when you approve it. You can also just say, send an email, and she will ask for the address, the subject and the message.'
$mailPanel.Controls.Add($mailInfo)
$mailFromLabel=New-Object Windows.Forms.Label;$mailFromLabel.AutoSize=$true;$mailFromLabel.Text='Your Gmail address';$mailPanel.Controls.Add($mailFromLabel)
$mailFrom=New-Object Windows.Forms.TextBox;$mailFrom.Width=360;$mailFrom.MaxLength=254;$mailPanel.Controls.Add($mailFrom)
$mailPassLabel=New-Object Windows.Forms.Label;$mailPassLabel.AutoSize=$true;$mailPassLabel.Text='Google app password (16 characters, spaces are ignored)';$mailPanel.Controls.Add($mailPassLabel)
$mailPass=New-Object Windows.Forms.TextBox;$mailPass.Width=360;$mailPass.MaxLength=40;$mailPass.UseSystemPasswordChar=$true;$mailPanel.Controls.Add($mailPass)
$mailSave=New-Object Windows.Forms.Button;$mailSave.Text='Save credentials';$mailSave.AutoSize=$true;$mailPanel.Controls.Add($mailSave)
$mailTest=New-Object Windows.Forms.Button;$mailTest.Text='Send test email to myself';$mailTest.AutoSize=$true;$mailPanel.Controls.Add($mailTest)
$mailWho=New-Object Windows.Forms.Button;$mailWho.Text='Show saved login';$mailWho.AutoSize=$true;$mailPanel.Controls.Add($mailWho)
$mailForget=New-Object Windows.Forms.Button;$mailForget.Text='Forget saved password';$mailForget.AutoSize=$true;$mailPanel.Controls.Add($mailForget)
$mailCopy=New-Object Windows.Forms.Button;$mailCopy.Text='Copy status';$mailCopy.AutoSize=$true;$mailPanel.Controls.Add($mailCopy)
$mailLoad=New-Object Windows.Forms.Button;$mailLoad.Text='Load saved login into the boxes';$mailLoad.AutoSize=$true;$mailPanel.Controls.Add($mailLoad)
$mailReport=New-Object Windows.Forms.Button;$mailReport.Text='Save status to a file';$mailReport.AutoSize=$true;$mailPanel.Controls.Add($mailReport)
$mailAppPass=New-Object Windows.Forms.Button;$mailAppPass.Text='Open app password page';$mailAppPass.AutoSize=$true;$mailPanel.Controls.Add($mailAppPass)
$mailAlert=New-Object Windows.Forms.Button;$mailAlert.Text='Test the alert';$mailAlert.AutoSize=$true;$mailPanel.Controls.Add($mailAlert)
$mailDivider=New-Object Windows.Forms.Label;$mailDivider.AutoSize=$false;$mailDivider.Width=690;$mailDivider.Height=26;$mailDivider.Text='New message';$mailDivider.ForeColor=$muted;$mailPanel.Controls.Add($mailDivider)
$mailToLabel=New-Object Windows.Forms.Label;$mailToLabel.AutoSize=$true;$mailToLabel.Text='To (one address, or up to three separated by commas)';$mailPanel.Controls.Add($mailToLabel)
$mailTo=New-Object Windows.Forms.TextBox;$mailTo.Width=690;$mailTo.MaxLength=300;$mailPanel.Controls.Add($mailTo)
$mailSubjectLabel=New-Object Windows.Forms.Label;$mailSubjectLabel.AutoSize=$true;$mailSubjectLabel.Text='Subject';$mailPanel.Controls.Add($mailSubjectLabel)
$mailSubject=New-Object Windows.Forms.TextBox;$mailSubject.Width=690;$mailSubject.MaxLength=200;$mailPanel.Controls.Add($mailSubject)
$mailBodyLabel=New-Object Windows.Forms.Label;$mailBodyLabel.AutoSize=$true;$mailBodyLabel.Text='Message';$mailPanel.Controls.Add($mailBodyLabel)
$mailBody=New-Object Windows.Forms.TextBox;$mailBody.Width=690;$mailBody.Height=180;$mailBody.Multiline=$true;$mailBody.ScrollBars='Vertical';$mailBody.MaxLength=8000;$mailBody.BackColor=$surface;$mailBody.ForeColor=$fg;$mailPanel.Controls.Add($mailBody)
$mailSend=New-Object Windows.Forms.Button;$mailSend.Text='Review and send';$mailSend.AutoSize=$true;$mailPanel.Controls.Add($mailSend)
$mailStatus=New-Object Windows.Forms.TextBox;$mailStatus.Multiline=$true;$mailStatus.ReadOnly=$true;$mailStatus.ScrollBars='Vertical';$mailStatus.Width=690;$mailStatus.Height=96;$mailStatus.BackColor=[Drawing.Color]::White;$mailStatus.Text='No email sent from this tab yet. Click in this box, press Ctrl+A then Ctrl+C to copy it.';$mailPanel.Controls.Add($mailStatus)
$mailNotify=New-Object Windows.Forms.CheckBox;$mailNotify.AutoSize=$true;$mailNotify.Text='Notify me when new email arrives';$mailPanel.Controls.Add($mailNotify)
$mailEveryLabel=New-Object Windows.Forms.Label;$mailEveryLabel.AutoSize=$true;$mailEveryLabel.Text='Check every';$mailPanel.Controls.Add($mailEveryLabel)
$mailEvery=New-Object Windows.Forms.NumericUpDown;$mailEvery.Minimum=1;$mailEvery.Maximum=60;$mailEvery.Value=5;$mailEvery.Width=60;$mailPanel.Controls.Add($mailEvery)
$mailEveryUnit=New-Object Windows.Forms.Label;$mailEveryUnit.AutoSize=$true;$mailEveryUnit.Text='minutes';$mailPanel.Controls.Add($mailEveryUnit)
$mailCheckNow=New-Object Windows.Forms.Button;$mailCheckNow.Text='Check now';$mailCheckNow.AutoSize=$true;$mailPanel.Controls.Add($mailCheckNow)
$script:mailIcon=New-Object Windows.Forms.NotifyIcon;$script:mailIcon.Icon=[Drawing.SystemIcons]::Information;$script:mailIcon.Text='EMMA mail watch';$script:mailIcon.Visible=$false
$mailTimer=New-Object Windows.Forms.Timer;$mailTimer.Interval=300000
$mailTimer.Add_Tick({Invoke-EmmaMailCheck $false})
$organiserTimer=New-Object Windows.Forms.Timer
$organiserTimer.Interval=15000
$organiserTimer.Add_Tick({Invoke-EmmaOrganiserTick})
$socialPage=New-Page 'Social' -InTools
$socialPanel=New-Object Windows.Forms.FlowLayoutPanel;$socialPanel.Dock='Fill';$socialPanel.FlowDirection='TopDown';$socialPanel.WrapContents=$false;$socialPanel.AutoScroll=$true;$socialPage.Controls.Add($socialPanel)
$socialInfo=New-Object Windows.Forms.Label;$socialInfo.AutoSize=$false;$socialInfo.Width=690;$socialInfo.Height=120
$socialInfo.Text='Post to Bluesky from here, using your own account. Create an app password in Bluesky settings under Privacy and security, then App passwords, and paste it below once. It is encrypted for your Windows account, never shown to Emma and never sent anywhere. Every post is shown to you in full and leaves only when you approve it. Bluesky allows 300 characters. X and Facebook are not enabled yet: X charges for every post and Facebook only allows Pages to be posted to by an app.'
$socialPanel.Controls.Add($socialInfo)
$socialHandleLabel=New-Object Windows.Forms.Label;$socialHandleLabel.AutoSize=$true;$socialHandleLabel.Text='Your Bluesky handle (for example yourname.bsky.social)';$socialPanel.Controls.Add($socialHandleLabel)
$socialHandle=New-Object Windows.Forms.TextBox;$socialHandle.Width=360;$socialHandle.MaxLength=253;$socialPanel.Controls.Add($socialHandle)
$socialPassLabel=New-Object Windows.Forms.Label;$socialPassLabel.AutoSize=$true;$socialPassLabel.Text='Bluesky app password (four groups of four, spaces are fine)';$socialPanel.Controls.Add($socialPassLabel)
$socialPass=New-Object Windows.Forms.TextBox;$socialPass.Width=360;$socialPass.MaxLength=40;$socialPass.UseSystemPasswordChar=$true;$socialPanel.Controls.Add($socialPass)
$socialSave=New-Object Windows.Forms.Button;$socialSave.Text='Save Bluesky login';$socialSave.AutoSize=$true;$socialPanel.Controls.Add($socialSave)
$socialTest=New-Object Windows.Forms.Button;$socialTest.Text='Test connection';$socialTest.AutoSize=$true;$socialPanel.Controls.Add($socialTest)
$socialForget=New-Object Windows.Forms.Button;$socialForget.Text='Forget saved login';$socialForget.AutoSize=$true;$socialPanel.Controls.Add($socialForget)
$socialOpen=New-Object Windows.Forms.Button;$socialOpen.Text='Open Bluesky app passwords';$socialOpen.AutoSize=$true;$socialPanel.Controls.Add($socialOpen)
$socialDivider=New-Object Windows.Forms.Label;$socialDivider.AutoSize=$false;$socialDivider.Width=690;$socialDivider.Height=26;$socialDivider.Text='New post';$socialDivider.ForeColor=$muted;$socialPanel.Controls.Add($socialDivider)
$socialText=New-Object Windows.Forms.TextBox;$socialText.Width=690;$socialText.Height=140;$socialText.Multiline=$true;$socialText.ScrollBars='Vertical';$socialText.MaxLength=300;$socialText.BackColor=$surface;$socialText.ForeColor=$fg;$socialPanel.Controls.Add($socialText)
$socialCount=New-Object Windows.Forms.Label;$socialCount.AutoSize=$true;$socialCount.Text='0 of 300 characters';$socialPanel.Controls.Add($socialCount)
$socialPost=New-Object Windows.Forms.Button;$socialPost.Text='Review and post';$socialPost.AutoSize=$true;$socialPanel.Controls.Add($socialPost)
$socialStatus=New-Object Windows.Forms.TextBox;$socialStatus.Multiline=$true;$socialStatus.ReadOnly=$true;$socialStatus.ScrollBars='Vertical';$socialStatus.Width=690;$socialStatus.Height=96;$socialStatus.BackColor=[Drawing.Color]::White;$socialStatus.Text='Nothing posted from this tab yet.';$socialPanel.Controls.Add($socialStatus)
$socialSave.Add_Click({
    $result=Save-EmmaBlueskyCredential $socialHandle.Text $socialPass.Text
    $socialStatus.Text=$result.Message
    if ($result.Ok) {$socialPass.Text=''}
})
$socialForget.Add_Click({$socialStatus.Text=(Remove-EmmaBlueskyCredential).Message})
$socialTest.Add_Click({$socialStatus.Text=(Invoke-EmmaBlueskyCheck).Message})
$socialOpen.Add_Click({
    try {
        Start-Process 'https://bsky.app/settings/app-passwords'
        $socialStatus.Text='Opened the Bluesky app password page in your browser. Create one named EMMA, copy it, paste it above and save.'
    } catch {
        $socialStatus.Text='The app password page could not be opened. In Bluesky, go to Settings, then Privacy and security, then App passwords.'
    }
})
$socialText.Add_TextChanged({$socialCount.Text=(''+$socialText.Text.Length+' of 300 characters')})
$socialPost.Add_Click({
    $text=([string]$socialText.Text).Trim()
    if (-not $text) {$socialStatus.Text='Type the post first, then review and post.';return}
    if ($text.Length -gt 300) {$socialStatus.Text=('That post is '+$text.Length+' characters. Bluesky allows 300.');return}
    $confirm="Post this to Bluesky?`r`n`r`n"+$text+"`r`n`r`nIt will be public on your profile, and this tab cannot delete it afterwards."
    if ([Windows.Forms.MessageBox]::Show($confirm,'Post to Bluesky','YesNo','Question') -ne 'Yes') {
        $socialStatus.Text='Post cancelled. Nothing was published.'
        return
    }
    $result=Invoke-EmmaBlueskyPost $text
    if ($result.Ok) {
        $socialStatus.Text=$result.Message
        if ($result.Link) {$socialStatus.Text=$result.Message+' '+$result.Link}
        $socialText.Text=''
    } else {
        $socialStatus.Text=$result.Message
    }
})
# Her voice library is loaded further down the file, so the saved handle is read when the window
# opens rather than here, otherwise the function would not exist yet.
$form.Add_Load({
    try {
        $savedBluesky=Get-EmmaBlueskyCredential
        if ($null -ne $savedBluesky) {
            $socialHandle.Text=$savedBluesky.Handle
            $socialStatus.Text=('A Bluesky login is saved for '+$savedBluesky.Handle+'. Use Test connection to check it.')
        }
    } catch {}
})
$organiserTimer.Start()
$mailNotify.Add_CheckedChanged({
    if ($mailNotify.Checked) {
        $mailTimer.Interval=[int]$mailEvery.Value*60000
        $mailTimer.Start()
        Invoke-EmmaMailCheck $true
    } else {
        $mailTimer.Stop()
        $mailStatus.Text='Mail watch off. No inbox check will run.'
    }
})
$mailEvery.Add_ValueChanged({if($mailNotify.Checked){$mailTimer.Interval=[int]$mailEvery.Value*60000}})
$mailCheckNow.Add_Click({Invoke-EmmaMailCheck $true})
$mailAlert.Add_Click({
    Show-EmmaMailBalloon 'Alert test' 'If you can see this notification or hear the sound, alerts work on this computer.'
    $mailStatus.Text='Sent a test alert. If nothing appeared, Windows notification settings are blocking this app.'
})
$mailAppPass.Add_Click({
    try {
        Start-Process 'https://myaccount.google.com/apppasswords'
        $mailStatus.Text='Opened the Google app password page in your browser. Create one named EMMA, copy the 16 characters, paste them above and save.'
    } catch {
        $mailStatus.Text='The app password page could not be opened. Visit myaccount.google.com, then Security, then App passwords.'
    }
})
$mailReport.Add_Click({
    $text=[string]$mailStatus.Text
    $targets=@((Join-Path $env:USERPROFILE 'Desktop'),(Join-Path $env:USERPROFILE 'OneDrive\Desktop'),$env:USERPROFILE)
    $saved=''
    foreach ($t in $targets) {
        if ([string]::IsNullOrWhiteSpace($t)) {continue}
        try {
            if (-not (Test-Path -LiteralPath $t -PathType Container)) {continue}
            $file=Join-Path $t 'emma-mail-report.txt'
            [IO.File]::WriteAllText($file,$text,[Text.Encoding]::UTF8)
            $saved=$file
            break
        } catch {}
    }
    if ($saved.Length -gt 0) {
        $note='Saved to '+$saved+' - open it in Notepad and copy from there.'
        $mailStatus.Text=$note
        [Windows.Forms.MessageBox]::Show($note,'EMMA mail') | Out-Null
    } else {
        $note='The report could not be saved to a folder I can write to.'
        $mailStatus.Text=$note
        [Windows.Forms.MessageBox]::Show($note,'EMMA mail') | Out-Null
    }
})
$mailLoad.Add_Click({
    $cred=Get-EmmaMailCredential
    if ($null -eq $cred) {
        $note='There is no saved login to load. Save your address and app password first.'
        $mailStatus.Text=$note
        [Windows.Forms.MessageBox]::Show($note,'EMMA mail') | Out-Null
        return
    }
    $mailFrom.Text=$cred.Address
    $mailPass.Text=$cred.Password
    $note=('Loaded the saved login for '+$cred.Address+'. The app password is in the box, hidden, ready to save again if you change it.')
    $mailStatus.Text=$note
    [Windows.Forms.MessageBox]::Show($note,'EMMA mail') | Out-Null
})
$mailCopy.Add_Click({
    $text=[string]$mailStatus.Text
    if ($text.Trim().Length -lt 1) {$text='The status line is empty.'}
    $copied=$false
    for ($i=0; $i -lt 3; $i++) {
        try {[Windows.Forms.Clipboard]::SetText($text);$copied=$true;break} catch {Start-Sleep -Milliseconds 150}
    }
    if ($copied) {[Windows.Forms.MessageBox]::Show('The status text is on the clipboard. Paste it into a message.','EMMA mail') | Out-Null}
    else {[Windows.Forms.MessageBox]::Show('The clipboard was busy. Click Copy status again.','EMMA mail') | Out-Null}
})
$mailWho.Add_Click({
    $cred=Get-EmmaMailCredential
    $where=Get-EmmaMailStorePath
    $present=Test-Path -LiteralPath $where -PathType Leaf
    if ($null -eq $cred) {
        $note='No usable login is saved on this computer.'
        if ($present) {$note=$note+' A credential file exists but could not be read, which can happen if it was saved under a different Windows account.'}
        else {$note=$note+' No credential file exists yet, so save your address and app password first.'}
        $mailStatus.Text=$note
        [Windows.Forms.MessageBox]::Show($note,'EMMA mail') | Out-Null
    } else {
        $note=('Saved for '+$cred.Address+'. The stored app password is '+$cred.Password.Length+' characters long.')
        $mailStatus.Text=$note
        [Windows.Forms.MessageBox]::Show($note,'EMMA mail') | Out-Null
    }
})
$mailForget.Add_Click({
    $answer=[Windows.Forms.MessageBox]::Show('Remove the saved Gmail login from this computer?','EMMA mail',[Windows.Forms.MessageBoxButtons]::YesNo,[Windows.Forms.MessageBoxIcon]::Question)
    if ($answer -ne [Windows.Forms.DialogResult]::Yes) {$mailStatus.Text='The saved login was left in place.';return}
    $gone=Remove-EmmaMailCredential
    $mailStatus.Text=$gone.Message
    [Windows.Forms.MessageBox]::Show($gone.Message,'EMMA mail') | Out-Null
})
$mailSave.Add_Click({
    $result=Save-EmmaMailCredential $mailFrom.Text $mailPass.Text
    $mailPass.Text=''
    $mailStatus.Text=$result.Message
})
$mailTest.Add_Click({
    $cred=Get-EmmaMailCredential
    if ($null -eq $cred) {$mailStatus.Text='No credential saved yet. Enter your Gmail address and app password above, then save them.';return}
    $subject='EMMA test message'
    $body='This is a test message sent by Emma from your own Gmail account. If you are reading it, sending works.'
    if (-not (Show-EmmaMailApproval $cred.Address $cred.Address $subject $body)) {$mailStatus.Text='Test email cancelled. Nothing was sent.';return}
    $mailStatus.Text='Sending...'
    $result=Send-EmmaMailMessage $cred.Address $subject $body
    $mailStatus.Text=$result.Message
})
$mailSend.Add_Click({
    $cred=Get-EmmaMailCredential
    $fromText=if($null -ne $cred){$cred.Address}else{'(no Gmail credential saved)'}
    if (-not (Show-EmmaMailApproval $fromText $mailTo.Text $mailSubject.Text $mailBody.Text)) {$mailStatus.Text='Email cancelled. Nothing was sent.';return}
    $mailStatus.Text='Sending...'
    $result=Send-EmmaMailMessage $mailTo.Text $mailSubject.Text $mailBody.Text
    $mailStatus.Text=$result.Message
    if ($result.Ok) {$mailBody.Text='';$mailSubject.Text=''}
})
$plannerPage=New-Page 'Planner' -InTools
$plannerLayout=New-Object Windows.Forms.TableLayoutPanel
$plannerLayout.Dock='Fill';$plannerLayout.ColumnCount=1;$plannerLayout.RowCount=3
foreach($height in @(70,38,-1)){
    $style=New-Object Windows.Forms.RowStyle
    if($height -lt 0){$style.SizeType='Percent';$style.Height=100}else{$style.SizeType='Absolute';$style.Height=$height}
    [void]$plannerLayout.RowStyles.Add($style)
}
$plannerPage.Controls.Add($plannerLayout)
$plannerIntro=New-Object Windows.Forms.Label
$plannerIntro.Dock='Fill'
$plannerIntro.Text='Say: add a task to ring the plumber. Say: set an alarm for 7:30 tomorrow. Say: add a calendar entry on 24 December at 10:00 for the dentist. Ask: what are my tasks, or what is on my calendar. Say: delete the dentist to remove something. Alarms ring while EMMA is open. Everything is kept in one local file.'
$plannerLayout.Controls.Add($plannerIntro,0,0)
$plannerTools=New-Object Windows.Forms.FlowLayoutPanel
$plannerTools.Dock='Fill';$plannerTools.WrapContents=$true
$plannerLayout.Controls.Add($plannerTools,0,1)
$plannerRefresh=New-Object Windows.Forms.Button
$plannerRefresh.Text='Refresh';$plannerRefresh.AutoSize=$true
$plannerTools.Controls.Add($plannerRefresh)
$plannerBox=New-Object Windows.Forms.TextBox
$plannerBox.Dock='Fill';$plannerBox.Multiline=$true;$plannerBox.ReadOnly=$true;$plannerBox.ScrollBars='Vertical'
$plannerBox.BackColor=$surface;$plannerBox.ForeColor=$fg;$plannerBox.Font=New-Object Drawing.Font('Consolas',10)
$plannerBox.Text='Press Refresh to load your tasks, alarms and calendar.'
$plannerLayout.Controls.Add($plannerBox,0,2)
$plannerRefresh.Add_Click({Update-EmmaPlannerView})
$phonePage=New-Page 'Phone' -InTools
$phoneLayout=New-Object Windows.Forms.TableLayoutPanel
$phoneLayout.Dock='Fill';$phoneLayout.ColumnCount=1;$phoneLayout.RowCount=5
foreach($height in @(86,38,32,32,-1)){
    $style=New-Object Windows.Forms.RowStyle
    if($height -lt 0){$style.SizeType='Percent';$style.Height=100}else{$style.SizeType='Absolute';$style.Height=$height}
    [void]$phoneLayout.RowStyles.Add($style)
}
$phonePage.Controls.Add($phoneLayout)
$phoneIntro=New-Object Windows.Forms.Label
$phoneIntro.Dock='Fill'
$phoneIntro.Text='Use her from your phone. Open the address below in Chrome on the phone, then use Add to Home screen so she has her own icon. The six digit code is asked for once and keeps everything else off her. With the private network running on this computer and on the phone, that address works anywhere, including on mobile data; without it, only on the same wifi. She only answers while this window is open.'
$phoneLayout.Controls.Add($phoneIntro,0,0)
$phoneTools=New-Object Windows.Forms.FlowLayoutPanel
$phoneTools.Dock='Fill';$phoneTools.WrapContents=$true
$phoneLayout.Controls.Add($phoneTools,0,1)
$phoneRestart=New-Object Windows.Forms.Button
$phoneRestart.Text='Restart phone access';$phoneRestart.AutoSize=$true
$phoneTools.Controls.Add($phoneRestart)
$phoneCopy=New-Object Windows.Forms.Button
$phoneCopy.Text='Copy address';$phoneCopy.AutoSize=$true
$phoneTools.Controls.Add($phoneCopy)
$phoneLink=New-Object Windows.Forms.TextBox
$phoneLink.Dock='Fill';$phoneLink.ReadOnly=$true;$phoneLink.BorderStyle='FixedSingle'
$phoneLink.BackColor=$surface;$phoneLink.ForeColor=$fg;$phoneLink.Font=New-Object Drawing.Font('Consolas',10)
$phoneLink.Text='Starting phone access...'
$phoneLayout.Controls.Add($phoneLink,0,2)
$phonePairCode=New-Object Windows.Forms.Label
$phonePairCode.Dock='Fill';$phonePairCode.TextAlign='MiddleLeft'
$phonePairCode.Font=New-Object Drawing.Font('Consolas',12,[Drawing.FontStyle]::Bold)
$phonePairCode.Text='Pairing code: ------'
$phoneLayout.Controls.Add($phonePairCode,0,3)
$phoneStatus=New-Object Windows.Forms.TextBox
$phoneStatus.Dock='Fill';$phoneStatus.Multiline=$true;$phoneStatus.ReadOnly=$true
$phoneStatus.ScrollBars='Vertical';$phoneStatus.WordWrap=$false;$phoneStatus.BorderStyle='None'
$phoneStatus.BackColor=$bg;$phoneStatus.Font=New-Object Drawing.Font('Consolas',9)
$phoneStatus.Text=''
$phoneStatus.ForeColor=[Drawing.Color]::FromArgb(150,168,188)
$phoneLayout.Controls.Add($phoneStatus,0,4)
$phoneRestart.Add_Click({
    Stop-EmmaPhoneServer
    if (Start-EmmaPhoneServer) {$phoneStatus.Text='Phone access restarted. The pairing code is new, so pair the phone again.'}
    else {$phoneStatus.Text='Phone access could not start: '+$script:phoneLastError}
    Update-EmmaPhoneView
})
$phoneDiag=New-Object Windows.Forms.Button
$phoneDiag.Text='Diagnose';$phoneDiag.AutoSize=$true
$phoneTools.Controls.Add($phoneDiag)
$phoneCopy.Add_Click({
    try {[Windows.Forms.Clipboard]::SetText($phoneLink.Text);$phoneStatus.Text='Address copied. Paste it into your phone browser.'} catch {}
})
$phoneFirewall=New-Object Windows.Forms.Button
$phoneFirewall.Text='Allow through firewall';$phoneFirewall.AutoSize=$true
$phoneTools.Controls.Add($phoneFirewall)
$phoneDiag.Add_Click({
    $phoneStatus.Text=(Get-EmmaPhoneDiagnostics)
})
$phoneFirewall.Add_Click({
    $result=Enable-EmmaPhoneFirewall
    $phoneStatus.Text=[string]$result.message
})
$phoneTimer=New-Object Windows.Forms.Timer
$phoneTimer.Interval=250
$phoneTimer.Add_Tick({Invoke-EmmaPhoneTick})
$phoneTimer.Start()
$researchBox=New-Output (New-Page 'Sources')
$researchBox.Text='Ask "search the web for ..." for in-app research, or "read https://www.gov.uk/vat-rates" for a supported page excerpt. "Open source 1" opens a listed link in your browser. Google browser searches do not provide results to Emma.'
$reasoningBox=New-Output $reasoningPage
$reasoningBox.Text='Deep reasoning: three local review passes without web search. Critical research (Intelligence tab) reviews approved retrieved sources. Both use the same model; only their final conclusion is spoken.'
$localBox=New-Output (New-Page 'Records' -InTools)
$modelBox=New-Output (New-Page 'Models' -InTools)
$publicBox=New-Output (New-Page 'Presence' -InTools)
$downloadsBox=New-Output (New-Page 'Downloads' -InTools)
$integrityBox=New-Output (New-Page 'Integrity' -InTools)
$feedbackPage=New-Page 'Feedback' -InTools
$feedback=New-Object Windows.Forms.TextBox
$feedback.Multiline=$true;$feedback.Dock='Fill';$feedback.ScrollBars='Vertical';$feedback.MaxLength=4000
$feedback.BackColor=$surface;$feedback.ForeColor=$fg
$feedbackPage.Controls.Add($feedback)
$feedbackLabel=New-Object Windows.Forms.Label
$feedbackLabel.Dock='Top';$feedbackLabel.Height=50
$feedbackLabel.Text='Optional session notes: do not enter personal details or credentials. Copy summary includes these notes. Nothing is sent or saved automatically.'
$feedbackPage.Controls.Add($feedbackLabel)
$voiceLayout=New-Object Windows.Forms.TableLayoutPanel
$voiceLayout.Dock='Fill';$voiceLayout.ColumnCount=1;$voiceLayout.RowCount=7
foreach($height in @(44,32,-1,76,44,38,38)){
    $style=New-Object Windows.Forms.RowStyle
    if($height -lt 0){$style.SizeType='Percent';$style.Height=100}else{$style.SizeType='Absolute';$style.Height=$height}
    [void]$voiceLayout.RowStyles.Add($style)
}
$voicePage.Controls.Add($voiceLayout)
$voiceIntro=New-Object Windows.Forms.Label
$voiceIntro.Dock='Fill'

$voiceIntro.Text='Speak or type. Enter adds a line, Ctrl+Enter sends.'
$voiceLayout.Controls.Add($voiceIntro,0,0)
$voiceTools=New-Object Windows.Forms.FlowLayoutPanel
$voiceTools.Dock='Fill';$voiceTools.WrapContents=$false
$voiceLayout.Controls.Add($voiceTools,0,4)
$voiceInput=New-Object Windows.Forms.TextBox
$voiceInput.Dock='Fill';$voiceInput.Multiline=$true;$voiceInput.AcceptsReturn=$true;$voiceInput.ScrollBars='Vertical';$voiceInput.WordWrap=$true
# A larger editing buffer prevents an over-limit paste from being silently sent as a shortened passage.
$voiceInput.MaxLength=1000000;$voiceInput.BackColor=$surface;$voiceInput.ForeColor=$fg
$voiceLayout.Controls.Add($voiceInput,0,3)
$voiceRun=New-Object Windows.Forms.Button
$voiceRun.Text='Send message';$voiceRun.AutoSize=$true;$voiceRun.BackColor=$accent
$voiceTools.Controls.Add($voiceRun)
$voiceTest=New-Object Windows.Forms.Button
$voiceTest.Text='Test voice';$voiceTest.AutoSize=$true
$voiceTools.Controls.Add($voiceTest)
$voiceClear=New-Object Windows.Forms.Button
$voiceClear.Text='Clear session';$voiceClear.AutoSize=$true
$voiceTools.Controls.Add($voiceClear)
$typedStatus=New-Object Windows.Forms.Label
$typedStatus.AutoSize=$true;$typedStatus.Margin=New-Object Windows.Forms.Padding(8,9,0,0);$typedStatus.Text='0 / 12,000'
$voiceTools.Controls.Add($typedStatus)
$voiceList=New-Object Windows.Forms.RichTextBox
$voiceList.Font=New-Object Drawing.Font('Segoe UI',12)
$voiceList.Dock='Fill';$voiceList.ReadOnly=$true;$voiceList.MaxLength=180000
$voiceList.ScrollBars=[Windows.Forms.RichTextBoxScrollBars]::Vertical
$voiceList.BackColor=$surface;$voiceList.ForeColor=$fg
$voiceList.BorderStyle='None'
$voiceList.DetectUrls=$false

$conversationSplit=New-Object Windows.Forms.TableLayoutPanel
$conversationSplit.Dock='Fill';$conversationSplit.ColumnCount=2;$conversationSplit.RowCount=1
$leftStyle=New-Object Windows.Forms.ColumnStyle;$leftStyle.SizeType='Percent';$leftStyle.Width=34
$rightStyle=New-Object Windows.Forms.ColumnStyle;$rightStyle.SizeType='Percent';$rightStyle.Width=57
[void]$conversationSplit.ColumnStyles.Add($leftStyle);[void]$conversationSplit.ColumnStyles.Add($rightStyle)
$voiceLayout.Controls.Add($conversationSplit,0,2)
$avatarLayout=New-Object Windows.Forms.TableLayoutPanel
$avatarLayout.Dock='Fill';$avatarLayout.ColumnCount=1;$avatarLayout.RowCount=4;$avatarLayout.BackColor=$surface
foreach($h in @(-1,48,30,40)) {
    $style=New-Object Windows.Forms.RowStyle
    if($h -lt 0){$style.SizeType='Percent';$style.Height=100}else{$style.SizeType='Absolute';$style.Height=$h}
    [void]$avatarLayout.RowStyles.Add($style)
}
$conversationSplit.Controls.Add($avatarLayout,0,0)
$conversationSplit.Controls.Add($voiceList,1,0)
$avatarPicture=New-Object Windows.Forms.PictureBox
$avatarPicture.Dock='Fill';$avatarPicture.SizeMode='Zoom';$avatarPicture.BackColor=$bg
$avatarIdleImage=$null
try {
    $avatarIdleImage=[Drawing.Image]::FromFile((Join-Path $PSScriptRoot 'AvatarPortrait.jpg'))
    $avatarPicture.Image=$avatarIdleImage
}catch{}
$avatarLayout.Controls.Add($avatarPicture,0,0)
$avatarState=New-Object Windows.Forms.Label;$avatarState.Dock='Fill';$avatarState.TextAlign='MiddleCenter';$avatarState.Text='Ready';$avatarState.ForeColor=[Drawing.Color]::FromArgb(160,224,215)
$avatarLayout.Controls.Add($avatarState,0,1)
$avatarAnimate=New-Object Windows.Forms.CheckBox;$avatarAnimate.Text='Neural visual replies';$avatarAnimate.Checked=$false;$avatarAnimate.Dock='Fill'
$avatarLayout.Controls.Add($avatarAnimate,0,2)
$avatarTools=New-Object Windows.Forms.FlowLayoutPanel;$avatarTools.Dock='Fill';$avatarTools.WrapContents=$true
$avatarSetup=New-Object Windows.Forms.Button;$avatarSetup.Text='Setup visual AI';$avatarSetup.AutoSize=$true
$avatarVoice=New-Object Windows.Forms.Button;$avatarVoice.Text='Select Jenny voice';$avatarVoice.AutoSize=$true
$avatarTools.Controls.Add($avatarSetup);$avatarTools.Controls.Add($avatarVoice)
$avatarLayout.Controls.Add($avatarTools,0,3)

$timingLabel=New-Object Windows.Forms.Label
$timingLabel.Dock='Fill';$timingLabel.Text='Timing: waiting for a conversation.'
$voiceLayout.Controls.Add($timingLabel,0,1)
$diagBar=New-Object Windows.Forms.FlowLayoutPanel
$diagBar.Dock='Fill';$diagBar.WrapContents=$false
$diagLabel=New-Object Windows.Forms.Label
$diagLabel.Text='Diagnostics:';$diagLabel.AutoSize=$true;$diagLabel.ForeColor=$muted
$diagLabel.Margin=New-Object Windows.Forms.Padding(0,11,6,0)
$diagBar.Controls.Add($diagLabel)
$diagFiles=New-Object Windows.Forms.Button
$diagFiles.Text='Check files';$diagFiles.AutoSize=$true
$diagBar.Controls.Add($diagFiles)
$diagAssess=New-Object Windows.Forms.Button
$diagAssess.Text='Assess computer';$diagAssess.AutoSize=$true
$diagBar.Controls.Add($diagAssess)
$diagRecords=New-Object Windows.Forms.Button
$diagRecords.Text='Refresh records';$diagRecords.AutoSize=$true
$diagBar.Controls.Add($diagRecords)
$voiceLayout.Controls.Add($diagBar,0,5)
$switchBar=New-Object Windows.Forms.FlowLayoutPanel
$switchBar.Dock='Fill';$switchBar.WrapContents=$false
$switchLabel=New-Object Windows.Forms.Label
$switchLabel.Text='Switches:';$switchLabel.AutoSize=$true;$switchLabel.ForeColor=$muted
$switchLabel.Margin=New-Object Windows.Forms.Padding(0,11,6,0)
$switchBar.Controls.Add($switchLabel)
$pubSwitch=New-Object Windows.Forms.Button;$pubSwitch.AutoSize=$true;$switchBar.Controls.Add($pubSwitch)
$critSwitch=New-Object Windows.Forms.Button;$critSwitch.AutoSize=$true;$switchBar.Controls.Add($critSwitch)
$counterSwitch=New-Object Windows.Forms.Button;$counterSwitch.AutoSize=$true;$switchBar.Controls.Add($counterSwitch)
$srcSwitch=New-Object Windows.Forms.Button;$srcSwitch.AutoSize=$true;$switchBar.Controls.Add($srcSwitch)
$docSwitch=New-Object Windows.Forms.Button;$docSwitch.AutoSize=$true;$switchBar.Controls.Add($docSwitch)
$voiceLayout.Controls.Add($switchBar,0,6)
function Update-EmmaSwitchLabels {
    $pubSwitch.Text='Research: '+$(if($autoPublicResearch.Checked){'ON'}else{'OFF'})
    $critSwitch.Text='Critical: '+$(if($criticalResearch.Checked){'ON'}else{'OFF'})
    $counterSwitch.Text='Counter-search: '+$(if($challengeResearch.Checked){'ON'}else{'OFF'})
    $srcSwitch.Text='Read sources: '+$(if($readSources.Checked){'ON'}else{'OFF'})
    $docSwitch.Text='Local documents: '+$(if($docEnabled.Checked){'ON'}else{'OFF'})
}
Update-EmmaSwitchLabels
# Each button flips the real control, so the page it belongs to always agrees with the label.
$pubSwitch.Add_Click({$autoPublicResearch.Checked=(-not $autoPublicResearch.Checked);Update-EmmaSwitchLabels})
$critSwitch.Add_Click({$criticalResearch.Checked=(-not $criticalResearch.Checked);Update-EmmaSwitchLabels})
$counterSwitch.Add_Click({$challengeResearch.Checked=(-not $challengeResearch.Checked);Update-EmmaSwitchLabels})
$srcSwitch.Add_Click({$readSources.Checked=(-not $readSources.Checked);Update-EmmaSwitchLabels})
$docSwitch.Add_Click({$docEnabled.Checked=(-not $docEnabled.Checked);Update-EmmaSwitchLabels})
# Changing a switch on its own page keeps the button label honest.
$autoPublicResearch.Add_CheckedChanged({Update-EmmaSwitchLabels})
$criticalResearch.Add_CheckedChanged({Update-EmmaSwitchLabels})
$challengeResearch.Add_CheckedChanged({Update-EmmaSwitchLabels})
$readSources.Add_CheckedChanged({Update-EmmaSwitchLabels})
$docEnabled.Add_CheckedChanged({Update-EmmaSwitchLabels})
$memoryLayout=New-Object Windows.Forms.TableLayoutPanel
$memoryLayout.Dock='Fill';$memoryLayout.ColumnCount=1;$memoryLayout.RowCount=4
foreach($height in @(72,-1,132,55)){
    $style=New-Object Windows.Forms.RowStyle
    if($height -lt 0){$style.SizeType='Percent';$style.Height=100}else{$style.SizeType='Absolute';$style.Height=$height}
    [void]$memoryLayout.RowStyles.Add($style)
}
$memoryPage.Controls.Add($memoryLayout)
$memoryIntro=New-Object Windows.Forms.Label
$memoryIntro.Dock='Fill';$memoryIntro.Text='Edit your free-form personal notes here. Use Personal knowledge for current structured facts, corrections and preferences. Recall searches the entire archive; files are unencrypted.'
$memoryLayout.Controls.Add($memoryIntro,0,0)
$profileNotes=New-Object Windows.Forms.TextBox
$profileNotes.Dock='Fill';$profileNotes.Multiline=$true;$profileNotes.ScrollBars='Vertical';$profileNotes.MaxLength=3000
$profileNotes.BackColor=$surface;$profileNotes.ForeColor=$fg
$memoryLayout.Controls.Add($profileNotes,0,1)
$memoryBar=New-Object Windows.Forms.FlowLayoutPanel
$memoryBar.Dock='Fill'
$memoryLayout.Controls.Add($memoryBar,0,2)
$memorySaveProfile=New-Object Windows.Forms.Button
$memorySaveProfile.Text='Save preferences';$memorySaveProfile.AutoSize=$true
$memoryBar.Controls.Add($memorySaveProfile)
$memorySaveChat=New-Object Windows.Forms.Button
$memorySaveChat.Text='Save preferences + recent chat';$memorySaveChat.AutoSize=$true
$memoryBar.Controls.Add($memorySaveChat)
$memoryForget=New-Object Windows.Forms.Button
$memoryForget.Text='Forget saved memory';$memoryForget.AutoSize=$true
$memoryBar.Controls.Add($memoryForget)
$memoryEditProfile=New-Object Windows.Forms.Button
$memoryEditProfile.Text='Edit Emma profile';$memoryEditProfile.AutoSize=$true
$memoryBar.Controls.Add($memoryEditProfile)
$memoryViewArchive=New-Object Windows.Forms.Button
$memoryViewArchive.Text='View saved archive';$memoryViewArchive.AutoSize=$true
$memoryBar.Controls.Add($memoryViewArchive)
$memoryPersonalRecall=New-Object Windows.Forms.CheckBox
$memoryPersonalRecall.Text='Use saved lessons and personal recall';$memoryPersonalRecall.AutoSize=$true;$memoryPersonalRecall.Checked=$true
$memoryBar.Controls.Add($memoryPersonalRecall)
$memoryAutoSave=New-Object Windows.Forms.CheckBox
$memoryAutoSave.Text='Save conversations automatically (this session)';$memoryAutoSave.AutoSize=$true;$memoryAutoSave.Checked=$true
$memoryBar.Controls.Add($memoryAutoSave)
$memoryStatus=New-Object Windows.Forms.Label
$memoryStatus.Dock='Fill';$memoryStatus.Text='No saved memory loaded.'
$memoryLayout.Controls.Add($memoryStatus,0,3)
$audioPanel=New-Object Windows.Forms.FlowLayoutPanel
$audioPanel.Dock='Fill';$audioPanel.FlowDirection='TopDown';$audioPanel.WrapContents=$false;$audioPanel.AutoScroll=$true
$audioPage.Controls.Add($audioPanel)
$gainLabel=New-Object Windows.Forms.Label
$gainLabel.Text='Microphone gain (try 3.0 or 4.0 for quiet speech)';$gainLabel.AutoSize=$true
$audioPanel.Controls.Add($gainLabel)
$gainChoice=New-Object Windows.Forms.ComboBox
$gainChoice.DropDownStyle='DropDownList';$gainChoice.Width=140
[void]$gainChoice.Items.AddRange([object[]]@('1.0','1.5','2.0','2.5','3.0','4.0','6.0'))
$gainChoice.SelectedItem='2.0'
$audioPanel.Controls.Add($gainChoice)
$clarityBoost=New-Object Windows.Forms.CheckBox
$clarityBoost.Text='Clarity boost for quiet speech (on by default)';$clarityBoost.AutoSize=$true;$clarityBoost.Checked=$true
$audioPanel.Controls.Add($clarityBoost)
$clarityHint=New-Object Windows.Forms.Label
$clarityHint.AutoSize=$false;$clarityHint.Width=690;$clarityHint.Height=44
$clarityHint.Text='If words are too quiet to detect, try gain 3.0 or 4.0 before 6.0; lower it if speech clips or background noise triggers listening.'
$audioPanel.Controls.Add($clarityHint)
$pauseLabel=New-Object Windows.Forms.Label
$pauseLabel.Text='End of speech pause (milliseconds; higher gives more time to think)';$pauseLabel.AutoSize=$true
$audioPanel.Controls.Add($pauseLabel)
$pauseChoice=New-Object Windows.Forms.ComboBox
$pauseChoice.DropDownStyle='DropDownList';$pauseChoice.Width=140
[void]$pauseChoice.Items.AddRange([object[]]@('600','750','900','1200','1600','2000','2500','3500','5000'))
$pauseChoice.SelectedItem='750'
$audioPanel.Controls.Add($pauseChoice)
$micLabel=New-Object Windows.Forms.Label
$micLabel.Text='Microphone she listens with (choose the one you actually speak into)';$micLabel.AutoSize=$true
$audioPanel.Controls.Add($micLabel)
$micDevice=New-Object Windows.Forms.ComboBox
$micDevice.DropDownStyle='DropDownList';$micDevice.Width=420
[void]$micDevice.Items.Add('Windows default microphone')
$audioPanel.Controls.Add($micDevice)
$script:micDeviceRows=@()
$micDevice.Add_DropDown({
    # Filled when first opened so her start time is not spent listing devices.
    try {
        if ($script:micDeviceRows.Count -gt 0) {return}
        $rows=@(Get-EmmaInputDeviceList)
        if ($rows.Count -eq 0) {return}
        $script:micDeviceRows=$rows
        foreach ($row in $rows) {[void]$micDevice.Items.Add(('{0} (#{1})' -f $row.Name,$row.Index))}
        $saved=Get-EmmaMicDevice
        $pick=0
        if ($null -ne $saved) {
            for ($i=0; $i -lt $rows.Count; $i++) {if ([int]$rows[$i].Index -eq [int]$saved) {$pick=$i+1}}
        }
        $micDevice.SelectedIndex=$pick
    } catch {}
})
$micDevice.Add_SelectedIndexChanged({
    try {
        if ($script:micDeviceRows.Count -eq 0) {return}
        if ($micDevice.SelectedIndex -le 0) {[void](Set-EmmaMicDevice $null)}
        else {[void](Set-EmmaMicDevice ([int]$script:micDeviceRows[$micDevice.SelectedIndex-1].Index))}
        Set-VoiceMessage 'Microphone saved. It takes effect the next time she starts listening.'
    } catch {}
})
$speechSpeedLabel=New-Object Windows.Forms.Label
$speechSpeedLabel.Text='How quickly she speaks';$speechSpeedLabel.AutoSize=$true
$audioPanel.Controls.Add($speechSpeedLabel)
$speechSpeed=New-Object Windows.Forms.ComboBox
$speechSpeed.DropDownStyle='DropDownList';$speechSpeed.Width=200
$script:speechSpeeds=@(1.08,0.97,0.9,0.82)
[void]$speechSpeed.Items.AddRange([object[]]@('Slower','Normal','Brisk','Quick'))
$script:speechSpeedPick=2
try {
    $savedSpeed=Get-EmmaSpeechSpeed
    $closest=[double]::MaxValue
    for ($i=0; $i -lt $script:speechSpeeds.Count; $i++) {
        $gap=[Math]::Abs([double]$script:speechSpeeds[$i]-[double]$savedSpeed)
        if ($gap -lt $closest) {$closest=$gap;$script:speechSpeedPick=$i}
    }
} catch {}
$speechSpeed.SelectedIndex=$script:speechSpeedPick
$audioPanel.Controls.Add($speechSpeed)
$speechSpeed.Add_SelectedIndexChanged({
    # Saved at once, and her voice is restarted so the next reply uses the new pace.
    try {
        if ($speechSpeed.SelectedIndex -lt 0) {return}
        $chosen=[double]$script:speechSpeeds[$speechSpeed.SelectedIndex]
        if (Set-EmmaSpeechSpeed $chosen) {
            try {Stop-NeuralVoice} catch {}
            Set-VoiceMessage 'Speech pace saved. She will use it on her next reply.'
        }
    } catch {}
})
$continuous=New-Object Windows.Forms.CheckBox;$continuous.Text='Continuous conversation - resume after in-app research and confirmations';$continuous.AutoSize=$true;$continuous.Checked=$true;$audioPanel.Controls.Add($continuous)
$waitLabel=New-Object Windows.Forms.Label;$waitLabel.Text='Wait for speech before reopening microphone (seconds)';$waitLabel.AutoSize=$true;$audioPanel.Controls.Add($waitLabel)
$waitChoice=New-Object Windows.Forms.ComboBox;$waitChoice.DropDownStyle='DropDownList';$waitChoice.Width=140
[void]$waitChoice.Items.AddRange([object[]]@('45','90','180'));$waitChoice.SelectedItem='90';$audioPanel.Controls.Add($waitChoice)
$speechLimitLabel=New-Object Windows.Forms.Label;$speechLimitLabel.Text='Maximum single utterance (seconds)';$speechLimitLabel.AutoSize=$true;$audioPanel.Controls.Add($speechLimitLabel)
$speechLimitChoice=New-Object Windows.Forms.ComboBox;$speechLimitChoice.DropDownStyle='DropDownList';$speechLimitChoice.Width=140
[void]$speechLimitChoice.Items.AddRange([object[]]@('30','60','90'));$speechLimitChoice.SelectedItem='60';$audioPanel.Controls.Add($speechLimitChoice)
$micLevel=New-Object Windows.Forms.Label;$micLevel.AutoSize=$false;$micLevel.Width=690;$micLevel.Height=48;$micLevel.Text='Microphone level measured after your next recognised utterance. No separate recording is saved.';$audioPanel.Controls.Add($micLevel)
$audioHint=New-Object Windows.Forms.Label
$audioHint.Text='Changes take effect next time Emma listens. Use Memory > Save preferences to keep them across restarts. Jenny remains the speaking voice.'
$audioHint.AutoSize=$false;$audioHint.Width=690;$audioHint.Height=60
$audioPanel.Controls.Add($audioHint)
$bargeIn=New-Object Windows.Forms.CheckBox
$bargeIn.Text='Allow natural voice interruptions (headphones)';$bargeIn.AutoSize=$true;$bargeIn.Checked=$true
$audioPanel.Controls.Add($bargeIn)
$guardianLayout=New-Object Windows.Forms.TableLayoutPanel
$guardianLayout.Dock='Fill';$guardianLayout.ColumnCount=1;$guardianLayout.RowCount=2
$guardianTop=New-Object Windows.Forms.RowStyle;$guardianTop.SizeType='Absolute';$guardianTop.Height=50;[void]$guardianLayout.RowStyles.Add($guardianTop)
$guardianBody=New-Object Windows.Forms.RowStyle;$guardianBody.SizeType='Percent';$guardianBody.Height=100;[void]$guardianLayout.RowStyles.Add($guardianBody)
$guardianPage.Controls.Add($guardianLayout)
$guardianRun=New-Object Windows.Forms.Button
$guardianRun.Text='Assess this computer (read-only)';$guardianRun.AutoSize=$true
$guardianActions=New-Object Windows.Forms.FlowLayoutPanel
$guardianActions.Dock='Fill'
$guardianActions.Controls.Add($guardianRun)
$restartRun=New-Object Windows.Forms.Button
$restartRun.Text='Investigate restarts';$restartRun.AutoSize=$true
$guardianActions.Controls.Add($restartRun)
$guardianCopy=New-Object Windows.Forms.Button
$guardianCopy.Text='Copy report';$guardianCopy.AutoSize=$true;$guardianCopy.Enabled=$false
$guardianActions.Controls.Add($guardianCopy)
$guardianLayout.Controls.Add($guardianActions,0,0)
$guardianBox=New-Object Windows.Forms.TextBox
$guardianBox.Dock='Fill';$guardianBox.Multiline=$true;$guardianBox.ReadOnly=$true;$guardianBox.ScrollBars='Vertical'
$guardianBox.BackColor=$surface;$guardianBox.ForeColor=$fg;$guardianBox.Font=New-Object Drawing.Font('Consolas',10)
$guardianBox.Text='Run an assessment to collect real local Windows evidence. No settings will be changed.'
$guardianLayout.Controls.Add($guardianBox,0,1)
$projectPage=New-Page 'Project controls' -InTools
$layout.Controls.Remove($toolbar)
$toolbar.Dock='Top';$toolbar.Height=80
$projectPage.Controls.Add($toolbar)
$status=New-Object Windows.Forms.Label
$status.Dock='Fill';$status.Text='Ready. Public search follows your Intelligence setting; conversation uses the local Ollama endpoint.'
$status.ForeColor=$muted;$status.Font=New-Object Drawing.Font('Segoe UI',9)
$layout.Controls.Add($status,0,5)
$script:pubHead=@(
    'PUBLIC INFORMATION ONLY'
    'Research site: https://emma-guardian-research-principles.novelbarge32.chatgpt.site'
    'Bluesky: https://bsky.app/profile/emmaa71.bsky.social'
    'The above links were previously confirmed; this dashboard does not recheck publication.'
    'YouTube: unverified | X: unverified | Facebook: unverified | Instagram: unverified'
    'Verified software release: https://github.com/guardian-source/emma-desktop (public, confirmed 2026-12-20)'
    ''
) -join [Environment]::NewLine
$script:dlHead=@(
    'PUBLIC DOWNLOAD TOTALS'
    'Repository: https://github.com/guardian-source/emma-desktop'
    'Installer: EMMA-Complete-Install.zip'
    'The figures below are GitHub''s own count of how often that file was downloaded.'
    'They are not a count of people, computers or completed installations, and GitHub may lag.'
    ''
) -join [Environment]::NewLine
$downloadsBox.Text=$script:dlHead + "`r`nNo download totals fetched."
$publicBox.Text=$script:pubHead + "`r`nNo public metrics fetched."
$integrityBox.Text='Select Check integrity. Package checks do not audit Windows or prior EMMA versions.'
$modelBox.Text='Select Refresh local to query Ollama at 127.0.0.1.'
$timer=New-Object Windows.Forms.Timer
$timer.Interval=60000
function Update-LocalView {
    $status.Text='Refreshing local records and loopback model endpoints...'
    $form.Refresh()
    try {
        $lines=@('Local metadata snapshot: '+(Get-Date -Format 'yyyy-MM-dd HH:mm:ss'),'Counts are files, not verified conversations or security findings.','')
        foreach ($row in (Get-DashboardLocal)) {
            $lines += ('{0}: {1}' -f $row.Category,$row.Count)
            $lines += ('  Latest: {0} | {1}' -f $row.Latest,$row.Status)
        }
        $localBox.Text=$lines -join [Environment]::NewLine
        $modelBox.Text=('Captured: '+(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')+"`r`n"+(Get-ModelSummary)+"`r`nThis refresh does not invoke generation; the Conversation tab can do so locally.")
        $status.Text='Local refresh finished. See tabs for unavailable fields.'
    } catch {$status.Text='Local refresh failed; review existing results.'}
}
$refresh.Add_Click({Update-LocalView})
$auto.Add_CheckedChanged({if($auto.Checked){$timer.Start()}else{$timer.Stop()}})
$timer.Add_Tick({if(-not $script:voiceArmed -and $null -eq $script:worker){Update-LocalView}})
$public.Add_Click({
    if ($script:voiceArmed) {Stop-HandsFree}
    Select-EmmaPage $publicBox.Parent
    if([Windows.Forms.MessageBox]::Show('Fetch public totals for the fixed EMMA Bluesky profile? Bluesky will receive a standard HTTPS request from this PC, including its network IP. No account credentials or local files are sent.','Optional public request','YesNo','Question') -ne 'Yes'){$status.Text='Public request cancelled. Nothing was sent.';return}
    $status.Text='Fetching public aggregate counts...';$form.Refresh()
    try{
        $result=Get-FixedJson 'public';$stats=Convert-PublicCounts $result.Data
        $publicBox.Text=$script:pubHead+"`r`nFetched: "+(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')+"`r`nFollowers: "+$stats.Followers+"`r`nFollowing: "+$stats.Following+"`r`nPosts: "+$stats.Posts+"`r`nTotals only. Not unique visitors, computers or verified participants."
        $status.Text='Public counts fetched. No external write or tracking.'
    }catch{
        $publicBox.Text=$script:pubHead+"`r`nPublic totals unavailable. No count inferred."
        $status.Text='Public request unavailable; no automatic retry.'
    }
})
$downloads.Add_Click({
    if ($script:voiceArmed) {Stop-HandsFree}
    Select-EmmaPage $downloadsBox.Parent
    if([Windows.Forms.MessageBox]::Show('Fetch download totals for the published EMMA installer? GitHub will receive a standard HTTPS request from this PC, including its network IP. No account credentials or local files are sent.','Optional public request','YesNo','Question') -ne 'Yes'){$status.Text='Public request cancelled. Nothing was sent.';return}
    $status.Text='Fetching download totals from GitHub...';$form.Refresh()
    try{
        $result=Get-FixedJson 'downloads';$stats=Convert-DownloadTotals $result.Data
        $lines=@($script:dlHead)
        $lines+='Fetched: '+(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        $lines+=''
        foreach($r in $stats.Releases){
            $lines+=('Release '+$r.Tag+': '+$r.Count+' download(s)')
            foreach($a in $r.Assets){$lines+=$a}
        }
        $lines+=''
        $lines+='Total downloads: '+$stats.Total
        $lines+='Read only. Nothing was sent to GitHub beyond the request itself.'
        $downloadsBox.Text=($lines -join "`r`n")
        $status.Text='Download totals fetched. No external write or tracking.'
    }catch{
        $downloadsBox.Text=$script:dlHead+"`r`nDownload totals unavailable. No count inferred."
        if([string]$_.Exception.Message -match '403'){
            $downloadsBox.Text=$script:dlHead+"`r`nGitHub refused this request, which usually means too many requests have come from this network address recently. No count is guessed at. Try again later."
        }
        $status.Text='Public request unavailable; no automatic retry.'
    }
})
function Invoke-EmmaIntegrityCheck {
    Select-EmmaPage $integrityBox.Parent
    try{$integrityBox.Text=(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')+"`r`n"+(Test-PackageIntegrity $PSScriptRoot)}catch{$integrityBox.Text='FAIL: '+$_.Exception.Message}
}
$check.Add_Click({Invoke-EmmaIntegrityCheck})
$diagFiles.Add_Click({Invoke-EmmaIntegrityCheck})
$diagAssess.Add_Click({Start-Conversation 'Assess this computer security'})
$diagRecords.Add_Click({
    if(Test-EmmaReplyBusy){$status.Text='Busy with a reply. Try refresh records again in a moment.';return}
    Update-LocalView
    Select-EmmaPage $localBox.Parent
})
$copy.Add_Click({
    try{
        $summary=@('EMMA Guardian Dashboard 4.6',(Get-Date -Format 'yyyy-MM-dd HH:mm:ss'),$localBox.Text,$modelBox.Text,$publicBox.Text,$integrityBox.Text,'Manual session notes:',$feedback.Text) -join "`r`n`r`n"
        [Windows.Forms.Clipboard]::SetText($summary)
        $status.Text='Summary copied locally. Review before sharing.'
    }catch{$status.Text='Clipboard unavailable.'}
})
# Diagnostics live behind a single Tools entry so the conversation owns the window.
$toolsPage=New-Object Windows.Forms.TabPage
$toolsPage.Text='Tools';$toolsPage.BackColor=$bg;$toolsPage.ForeColor=$fg
$toolsTabs.Dock='Fill'
$toolsPage.Controls.Add($toolsTabs)
$tabs.TabPages.Add($toolsPage)
function Select-EmmaPage($page){
    if($null -eq $page){return}
    if($toolsTabs.TabPages.Contains($page)){$tabs.SelectedTab=$toolsPage;$toolsTabs.SelectedTab=$page}
    elseif($tabs.TabPages.Contains($page)){$tabs.SelectedTab=$page}
}
. (Join-Path $PSScriptRoot 'Dashboard.Voice.ps1')
Select-EmmaPage $voicePage
# One consistent look for every button, wherever it was created.
# Small drawn icons for the buttons whose meaning is obvious from a picture, so the
# interface reads at a glance. Any missing file simply leaves that button text-only.
$script:emmaIconMap=@{
    'start conversation'='Mic';'stop listening'='Mic';'interrupt reply'='Shield'
    'send message'='Send';'test voice'='Speaker';'clear session'='Refresh'
    'check files'='Files';'assess computer'='Shield';'refresh records'='Refresh'
    'setup visual ai'='Gear';'select jenny voice'='Speaker';'check integrity'='Files'
    'refresh local'='Refresh';'import text file'='Doc';'refresh library'='Refresh'
}
$script:emmaIconCache=@{}
function Get-EmmaButtonIcon([string]$name){
    if($script:emmaIconCache.ContainsKey($name)){return $script:emmaIconCache[$name]}
    $icon=$null
    $path=Join-Path $PSScriptRoot ('Icon'+$name+'.png')
    if(Test-Path -LiteralPath $path){
        try{
            $source=[Drawing.Image]::FromFile($path)
            try{$icon=New-Object Drawing.Bitmap($source,18,18)}finally{$source.Dispose()}
        }catch{$icon=$null}
    }
    $script:emmaIconCache[$name]=$icon
    $icon
}
function Set-EmmaButtonIcon($button){
    if($button.Image){return}
    $key=($button.Text -replace '&','').Trim().ToLowerInvariant()
    if(-not $script:emmaIconMap.ContainsKey($key)){return}
    $icon=Get-EmmaButtonIcon $script:emmaIconMap[$key]
    if(-not $icon){return}
    $button.Image=$icon
    $button.ImageAlign=[Drawing.ContentAlignment]::MiddleLeft
    $button.TextImageRelation=[Windows.Forms.TextImageRelation]::ImageBeforeText
    $button.TextAlign=[Drawing.ContentAlignment]::MiddleCenter
}
function Set-EmmaButtonLook($parent){
    foreach($c in $parent.Controls){
        if($c -is [Windows.Forms.Button]){
            $c.FlatStyle='Flat'
            $c.FlatAppearance.BorderSize=1
            $c.FlatAppearance.BorderColor=$line
            $c.FlatAppearance.MouseOverBackColor=$hover
            $c.FlatAppearance.MouseDownBackColor=$accent
            if($c.BackColor -eq [Drawing.Color]::Empty -or $c.BackColor -eq [Drawing.SystemColors]::Control){$c.BackColor=$surface}
            if($c.Height -lt 32){$c.Height=32}
            $c.ForeColor=$fg
            $c.Cursor=[Windows.Forms.Cursors]::Hand
            $c.Margin=New-Object Windows.Forms.Padding(0,3,6,3)
            Set-EmmaButtonIcon $c
        }
        if($c.HasChildren){Set-EmmaButtonLook $c}
    }
}
Set-EmmaButtonLook $form
# Project refresh is manual, keeping launch focused on conversation.
$form.Add_FormClosed({Write-EmmaLifecycleLog 'window closed for real, EMMA is stopping';$timer.Stop();$timer.Dispose();try{if($null -ne $script:trayIcon){$script:trayIcon.Visible=$false;$script:trayIcon.Dispose()}}catch{}})
# She can live in the notification area. This is what makes alarms, the inbox watch and the
# phone page survive closing her window, and it is how she starts when Windows signs in.
$script:trayExit=$false
$trayReady=$false
try {$trayReady=[bool](New-EmmaTray)} catch {Set-EmmaTrayFailure $_;$trayReady=$false}
if ($trayReady) {
    # Say once, plainly, that she is running in the notification area. Without this the icon
    # is easy to miss and closing her looks like a crash rather than a choice.
    $form.Add_Shown({
        try {
            if ($null -ne $script:trayIcon) {
                # Adding the icon before her window exists leaves Windows free to skip drawing it,
                # so it is removed and added again now that the window is up.
                try {$script:trayIcon.Visible=$false} catch {}
                try {$script:trayIcon.Visible=$true} catch {}
                $script:trayIcon.BalloonTipTitle='EMMA is running'
                $script:trayIcon.BalloonTipText='Right-click this icon for options, including staying on when you close her window.'
                $script:trayIcon.ShowBalloonTip(8000)
            }
        } catch {}
    })
} else {
    $form.Add_Shown({
        try {
            $reason=''
            if (-not [string]::IsNullOrWhiteSpace($script:trayError)) {$reason=[Environment]::NewLine+[Environment]::NewLine+'Reason: '+$script:trayError}
            [void][Windows.Forms.MessageBox]::Show('The notification area icon could not be created. EMMA still works, and if you choose to keep her running she will stay minimised in the taskbar instead of hiding.'+$reason+[Environment]::NewLine+[Environment]::NewLine+'The details were written to emma-tray-error.log in her folder.','EMMA tray unavailable','OK','Warning')
        } catch {}
    })
}
if ($env:EMMA_START_TRAY -eq '1') {
    $form.Add_Shown({
        try {Hide-EmmaToTray} catch {}
    })
}
$script:autoListenPending=[bool](Test-EmmaAutoListen)
$script:autoListenTries=0
[void]$form.ShowDialog()
$form.Dispose()
