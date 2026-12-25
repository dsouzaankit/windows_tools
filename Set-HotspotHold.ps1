#Requires -Version 5.1
<#
.SYNOPSIS
  Tell the iPhone to leave Personal Hotspot on when it is unplugged, while a holder process runs and
  this PC's Wi-Fi is on that hotspot.

.DESCRIPTION
  Shared by the playlist workflows and the Loop Segments PC companion (Invoke-SessionHolds.ps1). The
  signal is one small text file in the phone's Shortcuts folder (iCloud Drive), hotspot_hold.txt:
    0              no hold: the phone's unplug automation turns Hotspot off as usual
    yyyyMMddHHmm   leave Hotspot on until then (local time, e.g. 202612192340)
  The automation compares that number with the current time in the same format (README.md).

    -Hold    -HolderPid <pid>  records that process as a holder and starts a hidden watcher (-Watch).
    -Release -HolderPid <pid>  drops that holder; when none is left the file goes back to 0 at once.
  The watcher checks every few seconds. While a holder runs and the Wi-Fi has a 172.20.10.x address it
  keeps the time 30 to 90 minutes ahead, so a hotspot joined long after the hold counts too. It writes 0
  when the last holder ends (also a crash or closed window), or after 60 s off the hotspot. If the PC
  dies or iCloud stops syncing, the time simply passes.

  By hand (-Toggle) the time is set once, 90 minutes ahead, whether or not the Wi-Fi is on the hotspot.

  For the other holders only the Wi-Fi counts, not the USB tether: the tether ends with the cable anyway.

  Every change goes to the phone by Bluetooth (-RefreshPhone, hidden; lib\Send-HoldByBluetooth.ps1): the
  phone fetches the value from this PC and saves the file itself, also while it is locked. Only when that
  does not work this PC writes the file in its own iCloud Drive, and the phone gets it whenever iOS syncs.
  A session that is ending releases its hold as the first step of its cleanup, not the last
  (Invoke-SessionHolds.ps1 -Release later is a no-op here), and runs -RefreshPhone at the end: a second try.
  Hold / Release never throw and never call exit (safe in-process, 5.1 or 7).
  File: %USERPROFILE%\iCloudDrive\iCloud~is~workflow~my~workflows\hotspot_hold.txt, or
  $env:WINDOWS_TOOLS_HOTSPOT_HOLD_FILE. Current value: %TEMP%\windows-tools-hotspot-hold.txt; state: .json;
  log: .log.

.PARAMETER AllSessions
  With -Release: drop the hold of every workflow and companion, for a "stop everything" that is about to
  end them all. A hold made with -Toggle stays.

.PARAMETER Toggle
  By hand, with nothing else running: hold for 90 minutes, not renewed; toggle again to end it sooner.
  It is a hold of its own, so a workflow or companion ending does not end it, and toggling it off leaves theirs in
  place. Toggle-HotspotHold.cmd / .ps1 next to this script run it and wait for Enter.

.PARAMETER RefreshPhone
  When the value changed in the last 12 hours and the phone has not saved it yet, send it by Bluetooth, else
  leave it to iCloud. Runs by itself after a change; a session calls it again at the end of its cleanup.
  This PC's other Bluetooth devices drop out for about 6 s. Needs the iPhone connected to this PC by
  Bluetooth and PowerShell 7 (its firewall rule lets the phone in).
  -Background: return at once and do it in a hidden process (result in the log).

.PARAMETER Status
  Show the file, the holders and whether the Wi-Fi is on the hotspot (the default).

.EXAMPLE
  & .\Set-HotspotHold.ps1 -Hold -HolderPid $PID -HolderName my-tool -PassThru -Quiet
  & .\Set-HotspotHold.ps1 -Release -HolderPid $PID -PassThru -Quiet
  & .\Set-HotspotHold.ps1 -RefreshPhone
#>
[CmdletBinding(DefaultParameterSetName = 'Status')]
param(
    [Parameter(ParameterSetName = 'Status')][switch]$Status,
    [Parameter(ParameterSetName = 'Hold', Mandatory)][switch]$Hold,
    [Parameter(ParameterSetName = 'Release', Mandatory)][switch]$Release,
    [Parameter(ParameterSetName = 'Toggle', Mandatory)][switch]$Toggle,
    [Parameter(ParameterSetName = 'Watch', Mandatory)][switch]$Watch,
    [Parameter(ParameterSetName = 'Refresh', Mandatory)][switch]$RefreshPhone,
    # Internal: the second try, after iOS' 120 s pause for an automation that did not finish.
    [Parameter(ParameterSetName = 'Refresh')][switch]$Later,
    [Parameter(ParameterSetName = 'Refresh')][switch]$Background,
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
. (Join-Path $PSScriptRoot 'lib\PhoneBluetooth.ps1')
$ToolName = Split-Path -Leaf $PSCommandPath
$LockName = 'Local\WindowsToolsHotspotHold'
$StateFile = Join-Path $env:TEMP 'windows-tools-hotspot-hold.json'
$LogFile = Join-Path $env:TEMP 'windows-tools-hotspot-hold.log'
$ValueFile = Join-Path $env:TEMP 'windows-tools-hotspot-hold.txt'   # what the phone should have
$SignalFile = if ($env:WINDOWS_TOOLS_HOTSPOT_HOLD_FILE) { $env:WINDOWS_TOOLS_HOTSPOT_HOLD_FILE }
else { Join-Path $env:USERPROFILE 'iCloudDrive\iCloud~is~workflow~my~workflows\hotspot_hold.txt' }
$LeaseMinutes = 90      # how far ahead the time is set
$RenewMinutes = 30      # set again once less than this is left (each time Bluetooth drops for a moment)
$OffGraceSeconds = 60   # a short Wi-Fi drop does not end the hold
$RefreshedFile = Join-Path $env:TEMP 'windows-tools-hotspot-refreshed.txt'   # its time = that of the value the phone last saved
$CloudFile = Join-Path $env:TEMP 'windows-tools-hotspot-cloud.txt'   # there = this PC wrote the iCloud copy last, not the phone
$SendScript = Join-Path $PSScriptRoot 'lib\Send-HoldByBluetooth.ps1'
$Stamp = 'yyyyMMddHHmm'
$Invariant = [Globalization.CultureInfo]::InvariantCulture
if ($Hold -and -not $HolderPid) { $HolderPid = $PID }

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

# The -Toggle hold has no process, only an end time, on the minute like the file.
function New-ManualHolder {
    $end = (Get-Date).AddMinutes($LeaseMinutes)
    $end = $end.AddTicks(-($end.Ticks % [TimeSpan]::TicksPerMinute))
    [pscustomobject]@{ pid = $ManualPid; name = "toggled by hand until $($end.ToString('HH:mm', $Invariant))"; untilTicks = $end.ToUniversalTime().Ticks }
}

# Holders still in force: the process runs, or the -Toggle hold's time has not passed.
function Select-LiveHolder {
    param($Holders)
    $Holders | Where-Object {
        if ([int]$_.pid -eq $ManualPid) { [long]$_.untilTicks -gt [datetime]::UtcNow.Ticks } else { Test-HolderAlive $_ }
    }
}

# When the value last changed (UTC). Throws when there is none.
function Get-SignalWritten {
    (Get-Item -LiteralPath $ValueFile).LastWriteTimeUtc
}

# The current value. %TEMP% emptied: what the phone's file says.
function Read-Signal {
    foreach ($f in $ValueFile, $SignalFile) {
        try { return ([IO.File]::ReadAllText($f)).Trim() } catch {}
    }
    ''
}

# Only when it changes. The phone gets it from a hidden -RefreshPhone.
function Write-Signal {
    param([string] $Value, [string] $Why)
    if ((Read-Signal) -eq $Value) { return }
    [IO.File]::WriteAllText($ValueFile, $Value, [Text.Encoding]::ASCII)
    Write-ToolLog "$Value ($Why)"
    try { Start-HiddenScript -Path $PSCommandPath -Arguments '-RefreshPhone -Quiet' }
    catch {
        Write-ToolLog "refresh not started: $($_.Exception.Message)"
        Write-CloudSignal $Value
    }
}

# This PC's iCloud copy, only when the phone did not save the value itself. In place (no temp file +
# rename), so iCloud keeps seeing the same file. Also when it already says so here: the phone's own save may
# not have arrived yet.
function Write-CloudSignal {
    param([string] $Value)
    [IO.File]::WriteAllText($SignalFile, $Value, [Text.Encoding]::ASCII)
    [IO.File]::WriteAllText($CloudFile, $Value)
}

# A warning when a new hold is about to be sent and no iPhone is paired by Bluetooth, else ''. Not whether it is
# connected: the sending connects by itself. A hold already in force was sent (and checked) earlier.
function Get-PhoneWarning {
    $now = [long](Get-Date).ToString($Stamp, $Invariant)
    $has = 0L
    if ([long]::TryParse((Read-Signal), [ref]$has) -and $has -gt $now) { return '' }
    if (-not $Toggle -and -not (Get-HotspotWifiAddress)) { return '' }
    try { if (Get-IphoneAddress) { return '' } } catch { return '' }
    $who = if ($env:WINDOWS_TOOLS_PHONE_NAME) { "'$($env:WINDOWS_TOOLS_PHONE_NAME)' is not" } else { 'no iPhone is' }
    " But $who paired with this PC by Bluetooth, so the phone only gets this when iCloud syncs. Pair it: Phone Link > iPhone."
}

function Read-State {
    $st = [pscustomobject]@{ holders = @(); lastOnTicks = 0L }
    try {
        if (Test-Path -LiteralPath $StateFile) {
            $j = Get-Content -LiteralPath $StateFile -Raw | ConvertFrom-Json
            $st.holders = @($j.holders | Where-Object { $_ -and $_.pid })
            $st.lastOnTicks = [long]$j.lastOnTicks
        }
    } catch { Write-ToolLog "state unreadable: $($_.Exception.Message)" }
    $st
}

function Write-State {
    param($State)
    Save-StateFile -Path $StateFile -State ([pscustomobject]@{ holders = @($State.holders); lastOnTicks = $State.lastOnTicks })
}

# Drop ended holders and bring the file in line. Returns the Wi-Fi's hotspot address, or ''.
function Update-Signal {
    param($State)
    $State.holders = @(Select-LiveHolder $State.holders)
    if (-not $State.holders.Count) {
        Write-Signal '0' 'no session left'
        Remove-Item -LiteralPath $StateFile -Force -ErrorAction SilentlyContinue
        return ''
    }
    $ip = Get-HotspotWifiAddress
    $now = Get-Date
    if ($ip) { $State.lastOnTicks = $now.ToUniversalTime().Ticks }
    $manual = $State.holders | Where-Object { [int]$_.pid -eq $ManualPid } | Select-Object -First 1
    $sessions = @($State.holders | Where-Object { [int]$_.pid -ne $ManualPid })
    $offTooLong = ($now.ToUniversalTime().Ticks - $State.lastOnTicks) -gt $OffGraceSeconds * [TimeSpan]::TicksPerSecond
    if ($sessions.Count -and $ip) {
        $until = [datetime]::MinValue
        $ok = [datetime]::TryParseExact((Read-Signal), $Stamp, $Invariant, [Globalization.DateTimeStyles]::None, [ref]$until)
        # Also set again when it is too far ahead (the PC's clock or time zone changed).
        if (-not $ok -or $until -lt $now.AddMinutes($RenewMinutes) -or $until -gt $now.AddMinutes($LeaseMinutes + 1)) {
            Write-Signal $now.AddMinutes($LeaseMinutes).ToString($Stamp, $Invariant) "Wi-Fi on the hotspot ($ip), held by $(Format-Holders $State.holders)"
        }
    } elseif ($manual -and (-not $sessions.Count -or $offTooLong)) {
        # Only the -Toggle hold counts now: its own end time, never renewed.
        $end = [datetime]::new([long]$manual.untilTicks, [DateTimeKind]::Utc).ToLocalTime()
        Write-Signal $end.ToString($Stamp, $Invariant) "held by $(Format-Holders $State.holders)"
    } elseif ($offTooLong) {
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

# Why -RefreshPhone has nothing to do, or ''.
function Get-RefreshSkipReason {
    if (-not (Test-Path -LiteralPath $ValueFile)) { return 'no change yet' }
    $written = Get-SignalWritten
    if ((Test-Path -LiteralPath $RefreshedFile) -and (Get-Item -LiteralPath $RefreshedFile).LastWriteTimeUtc -ge $written) { return 'already done' }
    if ($written -lt [datetime]::UtcNow.AddHours(-12)) { return 'no recent change' }
    ''
}

# Run an exe hidden. Returns its exit code and stderr; 124 = stopped after the time limit.
function Invoke-TimedExe {
    param([string] $Exe, [string] $Arguments, [int] $TimeoutSec)
    $psi = [Diagnostics.ProcessStartInfo]::new($Exe, $Arguments)
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $p = [Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        & "$env:WINDIR\System32\taskkill.exe" /PID $p.Id /T /F 2>&1 | Out-Null
        return [pscustomobject]@{ Code = 124; Error = "no answer in $TimeoutSec s" }
    }
    [void]$out.Result
    [pscustomobject]@{ Code = $p.ExitCode; Error = $err.Result.Trim() }
}

if ($RefreshPhone) {
    $lock = $null
    try {
        if ($Later) { Start-Sleep -Seconds 125 }
        $why = Get-RefreshSkipReason
        if ($why) { return (Complete $true "nothing to send to the phone ($why).") }
        if ($Background) {
            Start-HiddenScript -Path $PSCommandPath -Arguments '-RefreshPhone -Quiet'
            return (Complete $true 'sending the current hold to the phone by Bluetooth.')
        }
        # One at a time: a second one waits, then finds it done.
        $lock = Enter-Mutex -Name 'Local\WindowsToolsHotspotRefresh' -TimeoutMs 180000
        if (-not $lock.Held) { throw 'another refresh is still running' }
        $why = Get-RefreshSkipReason
        if ($why) { return (Complete $true "nothing to send to the phone ($why).") }
        $version = Get-SignalWritten   # a change from here on needs its own refresh
        $value = Read-Signal
        $r = Invoke-TimedExe $PowerShellExe "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$SendScript`" -Value $value" 170
        if ($r.Code -eq 0) {
            [IO.File]::WriteAllText($RefreshedFile, (Get-Date -Format o))
            [IO.File]::SetLastWriteTimeUtc($RefreshedFile, $version)
            # An older value this PC gave iCloud may still be on its way: do not let it replace the phone's.
            if (Test-Path -LiteralPath $CloudFile) {
                Write-CloudSignal $value
                Remove-Item -LiteralPath $CloudFile -Force
            }
            $msg = "the phone saved $value."
        } else {
            Write-CloudSignal $value
            $msg = "not sent by Bluetooth ($(($r.Error -split '\r?\n')[-1])); the phone gets $value when iCloud syncs."
            if (-not $Later -and $r.Code -in 3, 4) {
                $msg += ' Second try by Bluetooth in 2 minutes.'
                Start-HiddenScript -Path $PSCommandPath -Arguments '-RefreshPhone -Later -Quiet'
            }
        }
        Write-ToolLog "refresh: $msg"
        Complete $true $msg
    } catch {
        Write-ToolLog "refresh failed: $($_.Exception.Message)"
        Complete $false "phone refresh failed ($($_.Exception.Message))."
    } finally { Exit-Mutex $lock }
    return
}

if ($Watch) {
    $watcher = Enter-Mutex -Name 'Local\WindowsToolsHotspotHoldWatcher' -TimeoutMs 0
    if (-not $watcher.Held) { Exit-Mutex $watcher; return }
    $script:watching = $true
    $lastError = ''
    while ($script:watching) {
        try {
            Invoke-Locked {
                $st = Read-State
                [void](Update-Signal $st)
                if (-not $st.holders.Count) {
                    $script:watching = $false
                    Exit-Mutex $watcher   # inside the lock, so the next hold's watcher can take over
                }
            }
            $lastError = ''
        } catch {
            # Same error every few seconds: log it once.
            if ($_.Exception.Message -ne $lastError) { $lastError = $_.Exception.Message; Write-ToolLog "watcher: $lastError" }
        }
        if ($script:watching) { Start-Sleep -Seconds 5 }
    }
    return
}

if ($Hold -or $Release -or $Toggle) {
    try {
        if (-not (Test-Path -LiteralPath (Split-Path -Parent $SignalFile) -PathType Container)) {
            return (Complete $true "no iCloud Shortcuts folder ($(Split-Path -Parent $SignalFile)) - nothing to signal.")
        }
        Invoke-Locked {
            $st = Read-State
            $turnOn = $Hold -or ($Toggle -and -not @(Select-LiveHolder $st.holders | Where-Object { [int]$_.pid -eq $ManualPid }).Count)
            $st.holders = @($st.holders | Where-Object {
                    -not ($HolderPid -and [int]$_.pid -eq $HolderPid) -and -not ($Toggle -and [int]$_.pid -eq $ManualPid) -and
                    -not ($AllSessions -and [int]$_.pid -ne $ManualPid)
                })
            if (-not $turnOn) {
                [void](Update-Signal $st)
                if ($st.holders.Count) { return (Complete $true "still held for $(Format-Holders $st.holders).") }
                return (Complete $true 'no hold: the phone turns Hotspot off when unplugged.')
            }
            $holder = if ($Toggle) { New-ManualHolder } else { New-Holder -HolderPid $HolderPid -Name $HolderName }
            if (-not $holder) { return (Complete $false "holder pid $HolderPid is not running; no hold.") }
            $st.holders = @($st.holders) + $holder
            # Saved before the first write, so the watcher has the holder even if iCloud's folder is busy now.
            Write-State $st
            $warning = Get-PhoneWarning
            # A second watcher sees the first one's mutex and ends.
            Start-HiddenScript -Path $PSCommandPath -Arguments '-Watch -Quiet'
            $ip = Update-Signal $st
            Complete (-not $warning) (($(if ($Toggle) { "stays on when the phone is unplugged, for $LeaseMinutes minutes (toggle again to end it sooner)." }
                elseif ($ip) { "PC Wi-Fi is on it ($ip): stays on when the phone is unplugged, while this runs." }
                else { 'PC Wi-Fi is not on it; once it joins, the hotspot stays on when the phone is unplugged, while this runs.' })) + $warning)
        }
    } catch {
        Write-ToolLog "failed: $($_.Exception.Message)"
        Complete $false "failed ($($_.Exception.Message))."
    }
    return
}

# Status
$sig = Read-Signal
$ip = Get-HotspotWifiAddress
$live = @(Select-LiveHolder (Read-State).holders)
$sent = -not (Test-Path -LiteralPath $ValueFile) -or (Get-RefreshSkipReason) -eq 'already done'
Write-Host "File:    $SignalFile"
Write-Host "Says:    $(if (-not $sig) { 'missing or empty (no hold)' } elseif ($sig -eq '0') { '0 (no hold)' } else { "$sig (leave Hotspot on until then)" })"
Write-Host "Phone:   $(if ($sent) { 'has it' } else { 'has not confirmed it (iCloud brings it)' })"
Write-Host "Wi-Fi:   $(if ($ip) { "on the iPhone hotspot ($ip)" } else { 'not on an iPhone hotspot' })"
Write-Host "Holders: $(if ($live) { Format-Holders $live } else { 'none' })"
