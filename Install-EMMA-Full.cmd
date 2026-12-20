@echo off
setlocal
echo EMMA full installation
echo.
echo Close EMMA completely before continuing.
echo.
pause
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install-EMMA-Full.ps1"
set "RC=%ERRORLEVEL%"
echo.
if not "%RC%"=="0" (echo Installation not completed. Read the message above.) else (echo Finished.)
pause
endlocal & exit /b %RC%
