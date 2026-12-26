@echo off
rem Double-click: this PC's screen as a lamp, on / off - the same as double-tap Ctrl during a Quest session.
setlocal
rem PowerShell 7 if installed, else Windows PowerShell 5.1.
set "PS_EXE=%ProgramFiles%\PowerShell\7\pwsh.exe"
if not exist "%PS_EXE%" set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0DoubleCtrl-ScreenLight.ps1" %*
