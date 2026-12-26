#Requires -Version 5.1
# The lock screen's wallpaper by hand: white with black shapes (a lamp for a dark room) if it is yours, back to
# yours if it is white. quest_tools' Set-QuestLockPicture.ps1 does the work and keeps yours meanwhile, so this and a Quest
# session never save the white one as yours. One click: Toggle-LockScreenWallpaper.cmd, or right-click this
# file > Run with PowerShell (a plain double-click on a .ps1 usually opens an editor).
# -Status: show which one is set, change nothing. -NoWait: no Enter prompt.
param([switch] $Status, [switch] $NoWait)

. (Join-Path $PSScriptRoot 'lib\QuestToolsPath.ps1')

# Set-QuestLockPicture.ps1 keeps this file exactly while the white one is set.
$saved = Join-Path $env:TEMP 'quest-room-light\lock-before.json'
function Get-WallpaperName { if (Test-Path -LiteralPath $saved) { 'WHITE' } else { 'YOURS' } }

$code = 0
Write-Host 'Lock screen wallpaper: ' -NoNewline
if ($Status) {
    Write-Host (Get-WallpaperName)
} else {
    $tool = Find-QuestTool 'Set-QuestLockPicture.ps1'
    if (-not $tool) {
        Write-Host 'not changed - quest_tools was not found. Clone it next to windows_tools, or set QUEST_TOOLS_REPO.'
        $code = 1
    } else {
        $state = if ((Get-WallpaperName) -eq 'WHITE') { 'Off' } else { 'On' }
        # Its log lines are not needed here, except to explain a failure.
        $log = & $tool -State $state *>&1 | Out-String
        $code = $LASTEXITCODE
        if ($code -eq 0) { Write-Host (Get-WallpaperName) }
        else { Write-Host "change failed.`n$($log.Trim())" }
    }
}
if (-not $NoWait) { Write-Host ''; [void](Read-Host 'Press Enter to close') }
exit $code
