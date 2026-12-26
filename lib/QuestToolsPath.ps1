# Finds a script of quest_tools. Dot-sourced by Toggle-LockScreenWallpaper.ps1 and DoubleCtrl-ScreenLight.ps1.
# Same search order as quest_tools' other callers (its README, "Finding this repo"). Nothing found = $null.
function Find-QuestTool {
    param([Parameter(Mandatory)] [string] $Name)
    $dirs = @($env:QUEST_TOOLS_REPO)
    if ($env:ALL_SCRIPTS_ROOT) { $dirs += Join-Path $env:ALL_SCRIPTS_ROOT 'quest_tools' }
    for ($d = Split-Path $PSScriptRoot -Parent; $d; $d = Split-Path $d -Parent) { $dirs += Join-Path $d 'quest_tools' }
    foreach ($dir in $dirs) {
        if (-not $dir) { continue }
        $tool = Join-Path $dir $Name
        if (Test-Path -LiteralPath $tool) { return $tool }
    }
}
