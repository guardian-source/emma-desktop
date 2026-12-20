EMMA GUARDIAN 2.0 - HANDS-FREE LOCAL CONVERSATION
Private local conversational interface and dashboard for the existing EMMA research workspace.

INSTALL
1. Extract every file to a permanent local folder on your PC, for example
   C:\EMMA\Dashboard-2.0. No existing files need to be overwritten.
2. Double-click Install-Dashboard.cmd as your regular Windows user.
   It runs PowerShell syntax checks and 35 synthetic offline checks,
   checks the manifest, creates the Emma 2.0 shortcut
   and opens the dashboard. Keep the extracted folder in place.
3. Open the new Emma 2.0 shortcut whenever needed, or Start-Dashboard.cmd.
   If Windows blocks downloaded scripts, inspect the source and file
   properties first. Do not disable system security or execution policy.
   If approved and trusted, use the normal Windows file Unblock option
   on the downloaded ZIP before extracting. Your organisation's policy
   may still prevent execution; do not circumvent it.

HOW TO TALK
1. Start the Ollama service on your PC, and ensure the existing
   qwen3:4b-instruct-2507-q4_K_M model is installed. The app prefers this
   non-thinking model for everyday dialogue and may use the older
   emma-local model when it is the only supported installed model. It will not download a model.
2. Start the new dashboard. The Conversation tab opens by default.
3. Select Test voice to verify spoken audio (Spoken replies must be on).
   This tests local audio output (Jenny if installed, Windows fallback otherwise), not a model request.
4. Type Hello Emma, how are you? and select Send message to test Ollama.
5. Select Start conversation once; wait until Listening is displayed.
   Talk normally. Pause naturally at the end of a sentence. There is
   no command list, wake word, or push-to-talk requirement.
6. The app sends recognised text to the configured local Ollama service
   at 127.0.0.1:11434. The model replies in its own words, and Piper Jenny
   reads the reply aloud using local, in-memory speech synthesis. The microphone pauses while it is thinking
   and speaking, then resumes automatically.
7. Select Stop listening to release the microphone, or close the app.
   If a model request was already started, its result is discarded
   and the app waits for the bounded request to finish before closing.
   Start conversation again whenever you choose.
8. Clear chat clears the session transcript and short model context.
   The existing dashboard's Copy summary does not include the chat.

VOICE AND PRIVACY
- Requires Windows PowerShell 5.1 and the separate local Whisper listening environment. Jenny neural speech uses the exact existing installation
  C:\EMMA\Voice312\Scripts\python.exe with piper-tts 1.9.2 and the model
  C:\EMMA\Voice312\voices\en_GB-jenny_dioco-medium.onnx plus its .json config.
  The installer does not download, replace or change that environment.
  The helper synthesizes and plays the answer in memory; it writes no
  temporary voice files. If Jenny is missing or playback fails, the app
  announces fallback in its status area and uses an installed Windows
  English voice. If speech recognition is unavailable, use typed chat.
- Install the separate listening environment once in Command Prompt:
  py -3.12 -m venv C:\EMMA\Listen312
  C:\EMMA\Listen312\Scripts\python.exe -m pip install faster-whisper sounddevice webrtcvad-wheels
  C:\EMMA\Listen312\Scripts\python.exe -c "from faster_whisper.utils import download_model; download_model('base.en', output_dir=r'C:\EMMA\Listen312\model')"
  These commands download dependencies and the base.en model. During
  conversation the app runs Whisper in CPU INT8 mode, with offline model
  loading and local microphone capture. No speech recordings are saved.
  It detects speech, waits an adjustable 600 to 1600 milliseconds (750 ms default) of quiet to end a turn, then
  closes the microphone before transcribing. The recognizer can make
  mistakes, and long pauses or background speech may affect turn-taking.
  A turn is limited to 28 seconds of speech; after 45 seconds of silence,
  listening restarts automatically. CPU transcription may take time.
- Hands-free uses the default microphone; permit desktop microphone access
  in Windows Settings if necessary. It is off at startup and never runs
  after closing. While enabled, nearby speech/TV can be picked up by
  dictation; use Stop listening when not conversing.
- Conversation is turn-taking, not simultaneous speech. Whisper speech
  recognition can mishear you. The model retains up to five recent
  user/assistant exchanges for context. No audio is written by this app; profile and recent transcript files
  are written only when you explicitly save them in Memory; the local Ollama service and
  Windows have their own settings and logs. The app itself does not
  contact a cloud conversation service. Confirm your installed model
  is actually local and no proxy/cloud configuration is in use.
- No ChatGPT account connection, cross-chat memory, human consciousness
  or impersonation of anyone in the user's life. This is a local AI
  model that can talk naturally but may make mistakes.
- No model output is run as a command, and the model receives no
  dashboard records, files, credentials or execution tools.
- Typed chat works when hands-free is off; spoken replies can be muted.
- Auto-refresh is temporarily paused during hands-free conversation
  or local model generation to avoid interrupting it.

HOW TO USE THE DASHBOARD
- Refresh local: bounded metadata counts of existing EMMA records and
  read-only Ollama model-list requests at 127.0.0.1:11434.
- Auto-refresh local: optional every 60 seconds while this window is open.
  OFF by default, not a background service. Public polling is never automatic.
- Models: installed/running model status and API response time, not tokens/s
  or proof that the model can generate correct replies. No generation invoked by Refresh local; Conversation invokes generation explicitly.
- Public presence: recorded links and verification status; no site is
  rechecked automatically. Fetch Bluesky totals requires confirmation
  every time. It makes a credential-free HTTPS GET for only
  emmaa71.bsky.social, using the public Bluesky API.
  It retains three aggregate counts in session memory only. No visitor
  identities, followers' names, addresses, location, passwords, or tracking.
  The API provider sees a normal request including your network IP.
  The browser and platforms may have their own data policies.
- Integrity: checks this package against its bundled SHA-256 manifest.
  Unsigned manifest is not proof of trusted authorship or system security.
- Feedback notes: optional manual notes, memory only until closing.
  Copy summary includes the notes; review before sharing.
- Close the window to stop all refresh activity.

LIMITS
Counts are file metadata only, not verified conversations, unique people,
or evidence of attacks. Missing/unavailable is not zero. No automated
publication, remote access, remediation, collection of other users' data,
public agent deployment, file content reading of EMMA records, or execution
of AI output. Existing EMMA files and shortcuts remain untouched.
The dashboard has no background persistence or automatic network upload.
Windows PowerShell 5.1 and .NET Windows Forms are required. Conversation
requires local Ollama and an installed model; voice requires compatible
local Whisper and Piper or Windows speech synthesis.
Requests can briefly pause the UI if a service is unavailable.

VALIDATION
ZIP structure and SHA-256 manifest are checked in the development environment.
Native PowerShell parser, synthetic checks, Windows Forms UI, dictation,
synthesis, Ollama generation and shortcut creation require the target PC.
The installer performs parser and offline synthetic checks before creating
the shortcut. The development environment has no Windows runtime or local
Ollama, so live end-to-end recognition, generation and Piper playback are
not verified. Python helper syntax and mocked resident-worker turn-taking were checked before delivery.

RESPONSIVENESS IN 2.0
- Uses your installed Qwen3-4B-Instruct-2507 model first; the previous
  emma-local model remains unchanged. Replies are brief, no extended
  reasoning requested of the fallback. Recent context is limited to
  ten completed exchanges, subject to a character budget. A failed/incomplete output is not spoken.
- Whisper and Piper load once per conversation session, remain idle
  between turns, and are stopped when the user stops listening or
  closes the app. Only the fixed listen requests open the microphone.
- Piper plays sentence chunks in memory at a modestly faster rate
  (length scale 0.90). First-turn loading and CPU transcription may
  still take time. The actual latency on your PC has not been measured.

CONVERSATION UPDATE
- The installed non-thinking Qwen model now streams complete sentences
  to the local audio queue while it generates the remaining reply. The
  older fallback model still uses buffered replies. The microphone
  remains paused until all reply audio has finished. Stop listening
  discards queued audio and releases the microphone.
- Whisper detects the end of a turn after an adjustable 600 to 1600 milliseconds (750 ms default) of silence.
  This may occasionally cut off a long pause; actual timing varies.
- The conversation prompt includes the name Emma, Higgs's role in
  building the local project, and his requested conversational style:
  warmth, honesty, scepticism, and directness without formulaic replies.
  No earlier ChatGPT transcript or sensitive backstory is copied into the model. You may explicitly save your own local profile and recent chat.
  This is not a connection to ChatGPT or a copy of the ChatGPT model.

EMMA 2.0
- The app opens directly on Conversation; project metrics and public
  requests remain under the separate Project controls tab. Startup no
  longer refreshes monitoring records automatically. The new shortcut
  uses the existing RemoteSigned execution policy and hides the console.
- Audio settings allow 1.0x to 3.0x gain (2.0x default based on the
  microphone measurements) and a 600 to 1600ms end-of-speech pause.
  Amplification is clipped safely; it may also increase background noise.
  Timing displays recognition, final generation, and first-audio
  synthesis estimates. They exclude playback duration and turn silence.
- Memory tab: Save preferences persists user-entered profile notes and
  audio preferences, without saving the current chat. Save preferences
  + recent chat explicitly saves recent complete conversation turns.
  Saved context is loaded at startup. The file is plaintext JSON in
  %LOCALAPPDATA%\EMMACompanion\memory.json (not encrypted). The app
  never autosaves conversation, and Forget saved memory deletes this
  file and clears the current context. Clear session does not delete a
  previously saved snapshot. Do not put passwords or secrets in memory.
- There is no connection to ChatGPT account history. Conversation style
  has a local prompt about honesty and warmth; it is not an exact replica
  of ChatGPT, the person the user once knew, or a human relationship.
