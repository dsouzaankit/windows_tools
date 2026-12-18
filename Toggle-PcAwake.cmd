@echo off
rem Double-click: keep the laptop awake (lid closed or idle) if it is off, back to normal sleep if it is on.
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Toggle-PcAwake.ps1" %*
