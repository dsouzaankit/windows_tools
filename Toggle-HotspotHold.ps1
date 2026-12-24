#Requires -Version 5.1
# Tell the iPhone by hand to leave Personal Hotspot on when it is unplugged, for 90 minutes; run again
# within that time to end it sooner. No workflow or companion needed. One click: Toggle-HotspotHold.cmd,
# or right-click this file > Run with PowerShell (a plain double-click on a .ps1 usually opens an editor).
# -NoWait: no Enter prompt.
param([switch] $NoWait)

$tool = Join-Path $PSScriptRoot 'Set-HotspotHold.ps1'
Write-Host 'iPhone hotspot: ' -NoNewline
& $tool -Toggle
Write-Host ''
& $tool -Status
if (-not $NoWait) { Write-Host ''; [void](Read-Host 'Press Enter to close') }
