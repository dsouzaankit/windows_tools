@echo off
rem Double-click: tell the iPhone to leave Personal Hotspot on when unplugged if it is off, back to normal if it is on.
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Toggle-HotspotHold.ps1" %*
