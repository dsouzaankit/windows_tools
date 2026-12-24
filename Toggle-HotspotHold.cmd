@echo off
rem Double-click: tell the iPhone to leave Personal Hotspot on for 90 minutes when unplugged; again = back to normal.
setlocal
rem PowerShell 7 if installed, else Windows PowerShell 5.1.
set "PS_EXE=%ProgramFiles%\PowerShell\7\pwsh.exe"
if not exist "%PS_EXE%" set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Toggle-HotspotHold.ps1" %*
