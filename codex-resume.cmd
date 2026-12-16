@echo off
"%SystemRoot%\System32\where.exe" pwsh.exe >nul 2>&1
if errorlevel 1 goto windows_powershell
pwsh.exe -NoLogo -NoProfile -File "%~dp0CodexResume.ps1" %*
exit /b %errorlevel%

:windows_powershell
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -File "%~dp0CodexResume.ps1" %*
exit /b %errorlevel%
