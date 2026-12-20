@echo off
setlocal
title EMMA guided setup
echo.
echo EMMA guided setup
echo =================
echo.
echo This installs everything EMMA needs: her program files, Ollama with her
echo language model, Python for her voice, and Tailscale for phone access.
echo.
echo It downloads about 2 to 5 GB, so it can take a while on a slow connection.
echo You can stop at any question it asks.
echo.
echo Close EMMA completely before continuing.
echo.
pause
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Setup-EMMA.ps1" %*
set "RC=%ERRORLEVEL%"
echo.
if not "%RC%"=="0" (echo Setup did not finish. Read the message above.) else (echo Finished.)
pause
endlocal & exit /b %RC%
