#Requires -Version 5.1
<#
.SYNOPSIS
  One call for a session (workflow, companion) at its start and end: RGB webcam off, PC awake and
  the iPhone's hotspot left on when unplugged, while it runs.

.DESCRIPTION
  Holds or releases Set-PcAwake.ps1, Set-HotspotHold.ps1 and Set-RgbWebcam.ps1 for one process and
  prints one line for each. Callers: 3d_playlist_local, global_rand_3d_playlist and the Loop Segments PC companion.
  Never throws and never calls exit; any problem is one yellow line. Run it in-process (5.1 or 7).

.PARAMETER HolderPid
  The session's process. Release with 0 drops only holders whose process has ended.

.PARAMETER SkipRgbWebcam
  Leave the webcam alone; the text is the reason shown, e.g. 'rgbWebcamOff=false'.

.PARAMETER SkipPcAwake
  Leave the sleep settings alone; the text is the reason shown.

.PARAMETER SkipHotspot
  Take no hotspot hold; the text is the reason shown, e.g. a session that does not use the hotspot.

.PARAMETER Prefix
  Put before each line, e.g. '[run] '.

.EXAMPLE
  & .\Invoke-SessionHolds.ps1 -Hold -HolderPid $PID -HolderName my-tool
  & .\Invoke-SessionHolds.ps1 -Release -HolderPid $PID
#>
[CmdletBinding()]
param(
    [Parameter(ParameterSetName = 'Hold', Mandatory)][switch]$Hold,
    [Parameter(ParameterSetName = 'Release', Mandatory)][switch]$Release,
    [Parameter(Mandatory)][int]$HolderPid,
    [Parameter(ParameterSetName = 'Hold')][string]$HolderName = '',
    [string]$SkipRgbWebcam = '',
    [string]$SkipPcAwake = '',
    [string]$SkipHotspot = '',
    [string]$Prefix = ''
)

$common = @{ HolderPid = $HolderPid; PassThru = $true; Quiet = $true }
if ($Hold) { $common.Hold = $true; $common.HolderName = $HolderName } else { $common.Release = $true }

# Hotspot first: its value still has to reach the phone (Bluetooth, else iCloud). Webcam last: switching it takes a
# few seconds, the others are quick.
foreach ($t in @(
        @{ label = 'iPhone hotspot'; script = 'Set-HotspotHold.ps1'; skip = $SkipHotspot; extra = @{} }
        @{ label = 'PC sleep'; script = 'Set-PcAwake.ps1'; skip = $SkipPcAwake; extra = @{} }
        @{ label = 'RGB webcam'; script = 'Set-RgbWebcam.ps1'; skip = $SkipRgbWebcam; extra = @{ NoPrompt = $true } }
    )) {
    $line = "$Prefix$($t.label):"
    if ($t.skip) {
        if ($Hold) { Write-Host "$line left as it is ($($t.skip))." }
        continue
    }
    try {
        $extra = $t.extra
        $r = & (Join-Path $PSScriptRoot $t.script) @common @extra 3>$null 6>$null |
            Where-Object { $_ -and $_.PSObject.Properties['Ok'] } | Select-Object -Last 1
        if (-not $r) { throw "no result from $($t.script)" }
        if ($r.Ok) { Write-Host "$line $($r.Message)" } else { Write-Host "$line $($r.Message)" -ForegroundColor Yellow }
    } catch {
        Write-Host "$line skipped ($($_.Exception.Message))." -ForegroundColor Yellow
    }
}
