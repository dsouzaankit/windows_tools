#Requires -Version 5.1
# This PC's screen as a lamp, on / off: what double-tap Ctrl does while a Quest session runs, but also without a
# session. quest_tools' Set-QuestScreenLight.ps1 does the work, so this, the double tap and the Quest control page
# switch the same light. One click: DoubleCtrl-ScreenLight.cmd.
# -State On / Off: that one instead of the other one. -NoWait: no Enter prompt after a failure.
param([ValidateSet('On', 'Off', 'Toggle')] [string] $State = 'Toggle', [switch] $NoWait)

. (Join-Path $PSScriptRoot 'lib\QuestToolsPath.ps1')

$tool = Find-QuestTool 'Set-QuestScreenLight.ps1'
if (-not $tool) {
    Write-Host 'Screen light: not changed - quest_tools was not found. Clone it next to windows_tools, or set QUEST_TOOLS_REPO.'
    if (-not $NoWait) { Write-Host ''; [void](Read-Host 'Press Enter to close') }
    exit 1
}
& $tool -State $State -NoWait:$NoWait
exit $LASTEXITCODE
