#Requires -Version 5.1
# Keep the laptop awake by hand (lid closed or idle, battery or plugged in): on if it is off, off if it
# is on. No workflow or companion needed. One click: Toggle-PcAwake.cmd, or right-click this file >
# Run with PowerShell (a plain double-click on a .ps1 usually opens an editor). -NoWait: no Enter prompt.
param([switch] $NoWait)

$tool = Join-Path $PSScriptRoot 'Set-PcAwake.ps1'
Write-Host 'PC awake:    ' -NoNewline
& $tool -Toggle
Write-Host ''
& $tool -Status
if (-not $NoWait) { Write-Host ''; [void](Read-Host 'Press Enter to close') }
