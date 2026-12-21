# EMMA

A local-first AI companion for Windows. She runs as a desktop application, thinks with models
running on your own machine through [Ollama](https://ollama.com), speaks and listens, remembers
what you tell her, and looks things up on the public web only when you have allowed it and
approved the search.

Nothing is sent to a cloud service to hold a conversation. There is no account, no telemetry and
no remote server holding your conversation history.

## What she does

- **Conversation on your own hardware.** Replies come from a local model served by Ollama, so the
  conversation never leaves the machine.
- **Speech and hearing.** Spoken replies and microphone input, using local models for both.
- **Memory you control.** She keeps notes and a profile in local text files. Saying "Emma, remember
  that ..." proposes a note and asks for your approval before storing it.
- **Public research with a gate.** When a question needs current facts she can search public
  sources, including Wikipedia, GOV.UK, Crossref and GDELT. A search happens only when automatic
  research is switched on in your settings, and you approve each one.
- **Claims tied to their sources.** Answers drawn from research cite the records they came from,
  and sentences that are not supported by the record they cite are removed rather than shown.
- **Expressions and a drawn interface.** Her expression follows what she is saying, and the
  buttons carry small icons so the interface reads at a glance.
- **Posting to your own accounts.** She publishes to a Bluesky account and to a Facebook Page,
  using logins you supply once and that are encrypted for your Windows account. Ask her to draft a
  post and she writes one into the same box you can edit; nothing leaves until you have read it in
  full and approved it, and the tab says plainly that a post is public and cannot be recalled.
- **Phone access, optionally.** A small local server lets you reach her from a phone over
  [Tailscale](https://tailscale.com), if you want that. It is entirely optional.

## Requirements

- Windows 10 or 11, 64-bit.
- Windows PowerShell 5.1, which is built into Windows; nothing to install.
- [Ollama](https://ollama.com/download) with a model such as `qwen3:4b-instruct-2507-q4_K_M`.
  The setup below installs this for you.
- Python 3, only if you want her to speak and listen. The setup installs this for you as well.
- Roughly 6 GB of disk for the programs and models, and a machine that can run a 4B model at a
  usable speed. She is comfortable on a modest GPU or on CPU alone.

## Installing

Download the latest `EMMA-Complete-Install.zip` from the releases page, extract it to a normal
folder, and double-click `Setup-EMMA.cmd`.

The setup checks what is already installed and tells you before changing anything, then asks once
before downloading. It installs Ollama and her model, Python with her speech and microphone
packages, Tailscale if you want phone access, and finally her program files, verified against
`SHA256SUMS.txt`.

Every installer it fetches comes from its maker's own download address and is checked for a valid
digital signature from that maker before it is allowed to run. If a signature is missing or wrong,
the setup refuses to run it and tells you where to get that piece yourself.

If you already have Ollama and Python, run `Install-EMMA-Full.cmd` instead. It installs only her
program files, backs up anything it replaces, and undoes everything if any check fails. Running it
again with `-Rollback` restores the previous files.

To see what would happen without changing anything:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Setup-EMMA.ps1 -CheckOnly
```

Do not run the setup as administrator. Everything installs for the account you are signed in as,
and Ollama would otherwise land in the administrator's profile. The one step that needs
permission, Tailscale, asks for it by itself.

## Updating

Her program files are updated by patches, each of which verifies the file it replaces, keeps a
backup, and rolls back automatically if anything fails. The complete installation package also
works as a repair or update: it compares what is installed against what it carries and writes only
the files that differ.

## Privacy and safety

- Conversations, notes and settings are stored locally. Notes are held as unencrypted local text,
  and she says so when asking for approval to store one.
- Public research is off unless you switch it on, and each search is approved before it happens.
- There is no analytics, no crash reporting and no remote logging.
- Network access is limited to what a feature needs: the local Ollama endpoint, the research
  providers you have enabled, and the optional Tailscale connection for phone access.

## Project status

A personal project, developed iteratively and tested on real use rather than at scale. The code is
published as it is. There is no licence file yet, so all rights are reserved by default; if you
want to reuse any of it, please ask.

## Repository layout

| Path | What it is |
| --- | --- |
| `Setup-EMMA.ps1`, `Setup-EMMA.cmd` | Guided setup that installs everything a new machine needs |
| `Install-EMMA-Full.ps1`, `Install-EMMA-Full.cmd` | Installs or repairs her program files only |
| `files/` | Her 28 program files |
| `SHA256SUMS.txt` | Checksums the installers verify every file against |
| `INSTALL-README.txt` | The full installation notes, including offline installs |
