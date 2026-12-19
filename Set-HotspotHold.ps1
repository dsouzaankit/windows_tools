#Requires -Version 5.1
<#
.SYNOPSIS
  Tell the iPhone to leave Personal Hotspot on when it is unplugged, while a holder process runs and
  this PC's Wi-Fi is on that hotspot.

.DESCRIPTION
  Shared by the playlist workflows and the Loop Segments PC companion (Invoke-SessionHolds.ps1). The
  signal is one small text file in the iCloud Drive folder of the Shortcuts app, hotspot_hold.txt:
    0              no hold: the phone's unplug automation turns Hotspot off as usual
    yyyyMMddHHmm   leave Hotspot on until then (local time, e.g. 202612192340)
  The automation compares that number with the current time in the same format (README.md).

    -Hold    -HolderPid <pid>  records that process as a holder and starts a hidden watcher (-Watch).
    -Release -HolderPid <pid>  drops that holder; when none is left the file goes back to 0 at once.
  The watcher checks every few seconds. While a holder runs and the Wi-Fi has a 172.20.10.x address it
  keeps the time 40 to 60 minutes ahead, so a hotspot joined long after the hold counts too. It writes 0
  when the last holder ends (also a crash or closed window), or after 60 s off the hotspot. If the PC
  dies or iCloud stops syncing, the time simply passes.

  By hand (-Toggle) the time is kept ahead whether or not the Wi-Fi is on the hotspot.

  For the other holders only the Wi-Fi counts, not the USB tether: the tether ends with the cable anyway.

  The phone reads its own iCloud copy, which lags behind this file. So a session that is ending releases
  its hold as the first step of its cleanup, not the last (Invoke-SessionHolds.ps1 -Release later is a no-op here).

  Hold / Release never throw and never call exit (safe in-process, 5.1 or 7).
  File: %USERPROFILE%\iCloudDrive\iCloud~is~workflow~my~workflows\hotspot_hold.txt, or
  $env:WINDOWS_TOOLS_HOTSPOT_HOLD_FILE. State: %TEMP%\windows-tools-hotspot-hold.json;
  log: %TEMP%\windows-tools-hotspot-hold.log.

.PARAMETER AllSessions
  With -Release: drop the hold of every workflow and companion, for a "stop everything" that is about to
  end them all. A hold made with -Toggle stays.

.PARAMETER Toggle
  By hand, with nothing else running: hold until toggled again (or sign-out / restart). It is a hold of
  its own, so a workflow or companion ending does not end it, and toggling it off leaves theirs in
  place. Toggle-HotspotHold.cmd / .ps1 next to this script run it and wait for Enter.

.PARAMETER Status
  Show the file, the holders and whether the Wi-Fi is on the hotspot (the default).

.EXAMPLE
  & .\Set-HotspotHold.ps1 -Hold -HolderPid $PID -HolderName my-tool -PassThru -Quiet
  & .\Set-HotspotHold.ps1 -Release -HolderPid $PID -PassThru -Quiet
#>
[CmdletBinding(DefaultParameterSetName = 'Status')]
param(
    [Parameter(ParameterSetName = 'Status')][switch]$Status,
    [Parameter(ParameterSetName = 'Hold', Mandatory)][switch]$Hold,
    [Parameter(ParameterSetName = 'Release', Mandatory)][switch]$Release,
    [Parameter(ParameterSetName = 'Toggle', Mandatory)][switch]$Toggle,
    [Parameter(ParameterSetName = 'Watch', Mandatory)][switch]$Watch,
    # Hold: default this process. Release: 0 = only ended holders.
    [Parameter(ParameterSetName = 'Hold')]
    [Parameter(ParameterSetName = 'Release')][int]$HolderPid = 0,
    [Parameter(ParameterSetName = 'Hold')][string]$HolderName = '',
    [Parameter(ParameterSetName = 'Release')][switch]$AllSessions,
    [switch]$PassThru,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\Holders.ps1')
$StateFile = Join-Path $env:TEMP 'windows-tools-hotspot-hold.json'
$LogFile = Join-Path $env:TEMP 'windows-tools-hotspot-hold.log'
$SignalFile = if ($env:WINDOWS_TOOLS_HOTSPOT_HOLD_FILE) { $env:WINDOWS_TOOLS_HOTSPOT_HOLD_FILE }
else { Join-Path $env:USERPROFILE 'iCloudDrive\iCloud~is~workflow~my~workflows\hotspot_hold.txt' }
$LeaseMinutes = 60      # how far ahead the time is set
$RenewMinutes = 40      # set again once less than this is left (few iCloud uploads)
$OffGraceSeconds = 60   # a short Wi-Fi drop does not end the hold
$Stamp = 'yyyyMMddHHmm'
$ManualName = 'toggled by hand'
$Invariant = [Globalization.CultureInfo]::InvariantCulture
if ($Hold -and -not $HolderPid) { $HolderPid = $PID }

function Write-HotspotLog {
    param([string] $Message)
    try { Add-Content -LiteralPath $LogFile -Value ('{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}' -f (Get-Date), $PID, $Message) -Encoding UTF8 } catch {}
}

# This PC's Wi-Fi address on an iPhone Personal Hotspot (172.20.10.0/28), else ''.
function Get-HotspotWifiAddress {
    foreach ($n in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ([string]$n.NetworkInterfaceType -ne 'Wireless80211' -or [string]$n.OperationalStatus -ne 'Up') { continue }
        foreach ($a in $n.GetIPProperties().UnicastAddresses) {
            if ([string]$a.Address -match '^172\.20\.10\.(\d+)$' -and [int]$Matches[1] -le 15) { return [string]$a.Address }
        }
    }
    ''
}

# The -Toggle hold is tied to sihost.exe, which runs from sign-in to sign-out: after a restart it counts
# as ended, like any other holder.
function New-ManualHolder {
    $me = (Get-Process -Id $PID).SessionId
    $p = Get-Process -Name sihost -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $me } | Select-Object -First 1
    if ($p) { New-Holder -HolderPid $p.Id -Name $ManualName }
}

function Read-Signal {
    try { ([IO.File]::ReadAllText($SignalFile)).Trim() } catch { '' }
}

# In place (no temp file + rename), so iCloud keeps seeing the same file. Only when it changes.
function Write-Signal {
    param([string] $Value, [string] $Why)
    if ((Read-Signal) -eq $Value) { return }
    [IO.File]::WriteAllText($SignalFile, $Value, [Text.Encoding]::ASCII)
    Write-HotspotLog "$Value ($Why)"
}

function Read-State {
    $st = [pscustomobject]@{ holders = @(); lastOnTicks = 0L }
    try {
        if (Test-Path -LiteralPath $StateFile) {
            $j = Get-Content -LiteralPath $StateFile -Raw | ConvertFrom-Json
            $st.holders = @($j.holders | Where-Object { $_ -and $_.pid })
            $st.lastOnTicks = [long]$j.lastOnTicks
        }
    } catch { Write-HotspotLog "state unreadable: $($_.Exception.Message)" }
    $st
}

function Write-State {
    param($State)
    $tmp = "$StateFile.tmp"
    [pscustomobject]@{ holders = @($State.holders); lastOnTicks = $State.lastOnTicks } |
        ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $tmp -Encoding UTF8
    Move-Item -LiteralPath $tmp -Destination $StateFile -Force
}

# Drop ended holders and bring the file in line. Returns the Wi-Fi's hotspot address, or ''.
function Update-Signal {
    param($State)
    $State.holders = @($State.holders | Where-Object { Test-HolderAlive $_ })
    if (-not $State.holders.Count) {
        Write-Signal '0' 'no session left'
        Remove-Item -LiteralPath $StateFile -Force -ErrorAction SilentlyContinue
        return ''
    }
    $ip = Get-HotspotWifiAddress
    $now = Get-Date
    if ($ip) { $State.lastOnTicks = $now.ToUniversalTime().Ticks }
    if ($ip -or @($State.holders | Where-Object { $_.name -eq $ManualName }).Count) {
        $until = [datetime]::MinValue
        $ok = [datetime]::TryParseExact((Read-Signal), $Stamp, $Invariant, [Globalization.DateTimeStyles]::None, [ref]$until)
        # Also set again when it is too far ahead (the PC's clock or time zone changed).
        if (-not $ok -or $until -lt $now.AddMinutes($RenewMinutes) -or $until -gt $now.AddMinutes($LeaseMinutes + 1)) {
            Write-Signal $now.AddMinutes($LeaseMinutes).ToString($Stamp, $Invariant) "Wi-Fi $(if ($ip) { "on the hotspot ($ip)" } else { 'not on the hotspot' }), held by $(Format-Holders $State.holders)"
        }
    } elseif (($now.ToUniversalTime().Ticks - $State.lastOnTicks) -gt $OffGraceSeconds * [TimeSpan]::TicksPerSecond) {
        Write-Signal '0' 'Wi-Fi not on the hotspot'
    }
    Write-State $State
    $ip
}

function Complete {
    param([bool] $Ok, [string] $Message)
    if (-not $Quiet) { if ($Ok) { Write-Host $Message } else { Write-Warning $Message } }
    if ($PassThru) { [pscustomobject]@{ Ok = $Ok; Message = $Message } }
}

# Run -Body with the state lock held.
function Invoke-Locked {
    param([scriptblock] $Body)
    $m = [System.Threading.Mutex]::new($false, 'Local\WindowsToolsHotspotHold')
    $got = $false
    try {
        try { $got = $m.WaitOne(30000) } catch [System.Threading.AbandonedMutexException] { $got = $true }
        if (-not $got) { throw 'another Set-HotspotHold.ps1 is busy' }
        & $Body
    } finally {
        if ($got) { $m.ReleaseMutex() }
        $m.Dispose()
    }
}

if ($Watch) {
    $w = [System.Threading.Mutex]::new($false, 'Local\WindowsToolsHotspotHoldWatcher')
    $mine = $false
    try { $mine = $w.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $mine = $true }
    if (-not $mine) { $w.Dispose(); return }
    $script:watching = $true
    $lastError = ''
    while ($script:watching) {
        try {
            Invoke-Locked {
                $st = Read-State
                [void](Update-Signal $st)
                if (-not $st.holders.Count) {
                    $script:watching = $false
                    $w.ReleaseMutex()   # inside the lock, so the next hold's watcher can take over
                }
            }
            $lastError = ''
        } catch {
            # Same error every few seconds: log it once.
            if ($_.Exception.Message -ne $lastError) { $lastError = $_.Exception.Message; Write-HotspotLog "watcher: $lastError" }
        }
        if ($script:watching) { Start-Sleep -Seconds 5 }
    }
    $w.Dispose()
    return
}

if ($Hold -or $Release -or $Toggle) {
    try {
        if (-not (Test-Path -LiteralPath (Split-Path -Parent $SignalFile) -PathType Container)) {
            return (Complete $true "no iCloud Shortcuts folder ($(Split-Path -Parent $SignalFile)) - nothing to signal.")
        }
        Invoke-Locked {
            $st = Read-State
            $turnOn = $Hold -or ($Toggle -and -not @($st.holders | Where-Object { $_.name -eq $ManualName -and (Test-HolderAlive $_) }).Count)
            $st.holders = @($st.holders | Where-Object {
                    -not ($HolderPid -and [int]$_.pid -eq $HolderPid) -and -not ($Toggle -and $_.name -eq $ManualName) -and
                    -not ($AllSessions -and $_.name -ne $ManualName)
                })
            if (-not $turnOn) {
                [void](Update-Signal $st)
                if ($st.holders.Count) { return (Complete $true "still held for $(Format-Holders $st.holders).") }
                return (Complete $true 'no hold: the phone turns Hotspot off when unplugged.')
            }
            $holder = if ($Toggle) { New-ManualHolder } else { New-Holder -HolderPid $HolderPid -Name $HolderName }
            if (-not $holder -and $Toggle) { return (Complete $false 'sihost.exe not found; no hold.') }
            if (-not $holder) { return (Complete $false "holder pid $HolderPid is not running; no hold.") }
            $st.holders = @($st.holders) + $holder
            # Saved before the first write, so the watcher has the holder even if iCloud's folder is busy now.
            Write-State $st
            # A second watcher sees the first one's mutex and ends.
            Start-HiddenScript -Path $PSCommandPath -Arguments '-Watch -Quiet'
            $ip = Update-Signal $st
            Complete $true $(if ($Toggle) { 'stays on when the phone is unplugged, until you toggle it off, sign out or restart the PC.' }
                elseif ($ip) { "PC Wi-Fi is on it ($ip): stays on when the phone is unplugged, while this runs." }
                else { 'PC Wi-Fi is not on it; once it joins, the hotspot stays on when the phone is unplugged, while this runs.' })
        }
    } catch {
        Write-HotspotLog "failed: $($_.Exception.Message)"
        Complete $false "failed ($($_.Exception.Message))."
    }
    return
}

# Status
$sig = Read-Signal
$ip = Get-HotspotWifiAddress
$live = @((Read-State).holders | Where-Object { Test-HolderAlive $_ })
Write-Host "File:    $SignalFile"
Write-Host "Says:    $(if (-not $sig) { 'missing or empty (no hold)' } elseif ($sig -eq '0') { '0 (no hold)' } else { "$sig (leave Hotspot on until then)" })"
Write-Host "Wi-Fi:   $(if ($ip) { "on the iPhone hotspot ($ip)" } else { 'not on an iPhone hotspot' })"
Write-Host "Holders: $(if ($live) { Format-Holders $live } else { 'none' })"
