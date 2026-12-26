@echo off
rem Double-click: lock screen wallpaper white with black shapes if it is yours, back to yours if it is white.
setlocal
rem PowerShell 7 if installed, else Windows PowerShell 5.1.
set "PS_EXE=%ProgramFiles%\PowerShell\7\pwsh.exe"
if not exist "%PS_EXE%" set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Toggle-LockScreenWallpaper.ps1" %*
