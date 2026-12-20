EMMA COMPLETE INSTALLATION
==========================

One package that sets up a whole machine: her 28 program files with every fix applied,
plus the three things a program file cannot contain - Ollama with her language model,
Python for her voice, and Tailscale for phone access.

This build is the first to include her expressions. Her eyes now warm when she is pleased,
show concern when something has gone wrong for you, and brighten when she is interested.
The expression follows the words she is speaking. Those three frames are new image files,
so they arrive with this installer and not through the patch tool.

Her buttons now carry small drawn icons as well: a microphone on Start conversation, a
paper plane on Send message, a shield on Interrupt reply, a speaker on Test voice and so
on, so the interface reads at a glance. Those eight image files are new too, so they also
arrive with this installer rather than through the patch tool. If any icon file is
missing the button simply shows its words, exactly as before.

WHICH ONE TO RUN
----------------
Setup-EMMA.cmd        Use this on a machine that has never had EMMA. It installs
                      everything, including Ollama, her model, Python and Tailscale.

Install-EMMA-Full.cmd Use this if Ollama and Python are already set up, or if you only
                      want her program files repaired or updated. It touches nothing
                      else on the machine.

Both are safe to run just to see what would happen; neither changes anything until it has
told you what it found.

WHAT THE SETUP DOES
-------------------
1. Checks what is already installed and tells you before doing anything.
2. Asks once, listing the size of the downloads, and stops if you say no.
3. Installs Ollama silently if it is missing, then downloads her language model.
4. Installs Python for the current user and her speech and microphone packages, then
   checks that they actually import rather than assuming they do.
5. Installs Tailscale if it is missing, asking Windows for permission for that one step.
6. Installs her 28 program files, verified against SHA256SUMS.txt.
7. Prints a summary of what was installed and what, if anything, needs your attention.

Do not run this as administrator. Everything installs for the account you are signed in as,
which is what you want, and Ollama would otherwise be installed into the administrator's
profile instead of yours. The one step that needs permission, Tailscale, asks for it by
itself when it gets there.

Expect between 2 and 5 GB of downloads. Ollama's own installer is about 2 GB, her model is
a few gigabytes, and Tailscale is about 170 MB. All of it happens once.

WHERE THE DOWNLOADS COME FROM
-----------------------------
Nothing is bundled inside this ZIP, because the Ollama installer alone is 2 GB and her
model is several gigabytes, which would make a package nobody wants to download and which
would be stale within weeks. Instead the setup fetches each piece from its maker's own
address at the moment you run it:

  Ollama      https://ollama.com/download/OllamaSetup.exe
  Python      https://www.python.org/ftp/python/3.13.17/python-3.13.17-amd64.exe
  Tailscale   https://pkgs.tailscale.com/stable/tailscale-setup-latest-amd64.msi
  Her model   pulled by Ollama itself from its own registry

Each downloaded installer is checked for a valid digital signature from its maker before it
is allowed to run: Ollama from Ollama, Python from the Python Software Foundation,
Tailscale from Tailscale. If a signature is missing or wrong, the setup refuses to run that
installer and tells you where to get it yourself. It never runs something it could not
verify.

IF THE MACHINE HAS NO INTERNET
------------------------------
Downloads can be supplied by hand. Make a folder called "bundled" next to Setup-EMMA.ps1
and put any of these in it, using exactly these names:

  OllamaSetup.exe
  python-3.13.17-amd64.exe
  tailscale-setup-latest-amd64.msi

The setup uses a supplied file instead of downloading it, and still checks its signature.
Her model is the exception: it has to come through Ollama, so run
"ollama pull qwen3:4b-instruct-2507-q4_K_M" once the machine is online.

Her model is qwen3:4b-instruct-2507-q4_K_M. If a newer model she knows about is also
present she prefers that one automatically; this is only what gets installed for you.

PYTHON AND HER VOICE
--------------------
Python is only needed so she can speak and listen; without it she still works, she is just
silent. The setup installs the voice and microphone packages and then tests them by
importing them, and reports honestly if either did not work. One detail worth knowing: the
microphone package that needs a C compiler on Windows is replaced by its prebuilt
equivalent, so no compiler is required.

TAILSCALE
---------
Tailscale is only for reaching her from a phone or from outside your home. Nothing about
EMMA depends on it, and you can decline it. It installs for every user on the machine,
which is why Windows asks for permission at that step, and you sign in once from the Start
menu afterwards. It stays signed in after that.

OPTIONS
-------
Check without changing anything:
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Setup-EMMA.ps1 -CheckOnly

Install somewhere else:
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Setup-EMMA.ps1 -Target "D:\path\Dashboard-2.0"

Skip a part you do not want:
    -SkipOllama   -SkipPython   -SkipTailscale

Unattended, taking the default answer to every question:
    -Quiet

Undo the program files:
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-EMMA-Full.ps1 -Rollback

AFTER INSTALLING
----------------
Start EMMA with Start-Dashboard.cmd in the installation folder.
If you also want the desktop shortcut created, run Install-Dashboard.cmd once. It runs
EMMA's own checks, confirms the files match the manifest, makes the shortcut and opens her.

WHAT THIS PACKAGE STILL CANNOT CONTAIN
--------------------------------------
Her language model. It is several gigabytes and it is owned by Ollama's registry, so it is
always pulled rather than shipped. Everything else is handled for you.
