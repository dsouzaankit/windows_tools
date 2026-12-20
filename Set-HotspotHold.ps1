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

  By hand (-Toggle) the time is set once, 60 minutes ahead, whether or not the Wi-Fi is on the hotspot.

  For the other holders only the Wi-Fi counts, not the USB tether: the tether ends with the cable anyway.

  The phone reads its own iCloud copy, which lags behind this file. So a session that is ending releases
  its hold as the first step of its cleanup, not the last (Invoke-SessionHolds.ps1 -Release later is a no-op here).
  Every change of the file also opens Files on the USB iPhone for a moment (-RefreshPhone, hidden), which
  makes iOS fetch it. Only -Release leaves that to the session, which runs it at the end of its cleanup.

  Hold / Release never throw and never call exit (safe in-process, 5.1 or 7).
  File: %USERPROFILE%\iCloudDrive\iCloud~is~workflow~my~workflows\hotspot_hold.txt, or
  $env:WINDOWS_TOOLS_HOTSPOT_HOLD_FILE. State: %TEMP%\windows-tools-hotspot-hold.json;
  log: %TEMP%\windows-tools-hotspot-hold.log.

.PARAMETER AllSessions
  With -Release: drop the hold of every workflow and companion, for a "stop everything" that is about to
  end them all. A hold made with -Toggle stays.

.PARAMETER Toggle
  By hand, with nothing else running: hold for 60 minutes, not renewed; toggle again to end it sooner.
  It is a hold of its own, so a workflow or companion ending does not end it, and toggling it off leaves theirs in
  place. Toggle-HotspotHold.cmd / .ps1 next to this script run it and wait for Enter.

.PARAMETER RefreshPhone
  When the file changed in the last 12 hours, open the Files app on the USB iPhone for -FilesSeconds, then
  go back to the app that was in front (or the Home Screen). Opening Files makes iOS fetch the file from
  iCloud before the cable comes out. Once per change. Runs by itself after a change; a session calls it at
  the end of its cleanup. Needs the cable, an unlocked phone and a Python with pymobiledevice3
  (lib\Open-PhoneFiles.py); without one of them it is skipped until the next change or session end.
  Locked: a hidden process (-AfterUnlock) waits for the unlock and then does it. It ends when the cable
  comes out, or 60 minutes after the file last changed: the phone's old hold has then passed anyway.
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
    [Parameter(ParameterSetName = 'Refresh')][switch]$Background,
    [Parameter(ParameterSetName = 'Refresh')][switch]$AfterUnlock,
    [Parameter(ParameterSetName = 'Refresh')][switch]$NoUnlockWait,   # for the -AfterUnlock process itself
    [Parameter(ParameterSetName = 'Refresh')][ValidateRange(1, 60)][int]$FilesSeconds = 6,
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
$ToolName = Split-Path -Leaf $PSCommandPath
$LockName = 'Local\WindowsToolsHotspotHold'
$StateFile = Join-Path $env:TEMP 'windows-tools-hotspot-hold.json'
$LogFile = Join-Path $env:TEMP 'windows-tools-hotspot-hold.log'
$SignalFile = if ($env:WINDOWS_TOOLS_HOTSPOT_HOLD_FILE) { $env:WINDOWS_TOOLS_HOTSPOT_HOLD_FILE }
else { Join-Path $env:USERPROFILE 'iCloudDrive\iCloud~is~workflow~my~workflows\hotspot_hold.txt' }
$LeaseMinutes = 60      # how far ahead the time is set
$RenewMinutes = 40      # set again once less than this is left (few iCloud uploads)
$OffGraceSeconds = 60   # a short Wi-Fi drop does not end the hold
$RefreshedFile = Join-Path $env:TEMP 'windows-tools-hotspot-refreshed.txt'   # its time = that of the file version the phone last got
$UploadSeconds = 15     # -RefreshPhone gives iCloud this long to upload the file first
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

function Read-Signal {
    try { ([IO.File]::ReadAllText($SignalFile)).Trim() } catch { '' }
}

# In place (no temp file + rename), so iCloud keeps seeing the same file. Only when it changes.
function Write-Signal {
    param([string] $Value, [string] $Why)
    if ((Read-Signal) -eq $Value) { return }
    [IO.File]::WriteAllText($SignalFile, $Value, [Text.Encoding]::ASCII)
    Write-ToolLog "$Value ($Why)"
    # A session that releases its hold runs -RefreshPhone itself, after the USB steps of its cleanup.
    if (-not $Release) {
        try { Start-HiddenScript -Path $PSCommandPath -Arguments '-RefreshPhone -Quiet' }
        catch { Write-ToolLog "refresh not started: $($_.Exception.Message)" }
    }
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
    $offTicks = $now.ToUniversalTime().Ticks - $State.lastOnTicks
    if ($sessions.Count -and $ip) {
        $until = [datetime]::MinValue
        $ok = [datetime]::TryParseExact((Read-Signal), $Stamp, $Invariant, [Globalization.DateTimeStyles]::None, [ref]$until)
        # Also set again when it is too far ahead (the PC's clock or time zone changed).
        if (-not $ok -or $until -lt $now.AddMinutes($RenewMinutes) -or $until -gt $now.AddMinutes($LeaseMinutes + 1)) {
            Write-Signal $now.AddMinutes($LeaseMinutes).ToString($Stamp, $Invariant) "Wi-Fi on the hotspot ($ip), held by $(Format-Holders $State.holders)"
        }
    } elseif ($manual -and (-not $sessions.Count -or $offTicks -gt $OffGraceSeconds * [TimeSpan]::TicksPerSecond)) {
        # Only the -Toggle hold counts now: its own end time, never renewed.
        $end = [datetime]::new([long]$manual.untilTicks, [DateTimeKind]::Utc).ToLocalTime()
        Write-Signal $end.ToString($Stamp, $Invariant) "held by $(Format-Holders $State.holders)"
    } elseif ($offTicks -gt $OffGraceSeconds * [TimeSpan]::TicksPerSecond) {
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
    if (-not (Read-Signal)) { return 'no hold file' }
    $written = (Get-Item -LiteralPath $SignalFile).LastWriteTimeUtc
    if ($written -lt [datetime]::UtcNow.AddHours(-12)) { return 'no recent change' }
    if ((Test-Path -LiteralPath $RefreshedFile) -and (Get-Item -LiteralPath $RefreshedFile).LastWriteTimeUtc -ge $written) { return 'already done' }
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

# A Python that has pymobiledevice3: Exe and the arguments before the script, or $null.
function Find-PhonePython {
    $c = @()
    $py = Get-Command py.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($py) { foreach ($v in '3.12', '3.11', '3.10', '3.9', '3.13') { $c += [pscustomobject]@{ Exe = $py.Source; Prefix = "-$v " } } }
    $python = Get-Command python.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($python) { $c += [pscustomobject]@{ Exe = $python.Source; Prefix = '' } }
    foreach ($x in $c) {
        $r = Invoke-TimedExe $x.Exe "$($x.Prefix)-c `"import importlib.util as u,sys; sys.exit(0 if u.find_spec('pymobiledevice3') else 9)`"" 20
        if ($r.Code -eq 0) { return $x }
    }
}

# Started by a refresh that a locked phone refused. One at a time; a later change only extends the wait.
if ($AfterUnlock) {
    $waiter = Enter-Mutex -Name 'Local\WindowsToolsHotspotUnlockWait' -TimeoutMs 0
    try {
        if (-not $waiter.Held) { return }
        $python = Find-PhonePython
        if (-not $python) { return }
        Write-ToolLog 'refresh: waiting for the phone to be unlocked'
        $tries = 0
        while (-not (Get-RefreshSkipReason)) {
            $left = [int]($LeaseMinutes * 60 - ([datetime]::UtcNow - (Get-Item -LiteralPath $SignalFile).LastWriteTimeUtc).TotalSeconds)
            if ($left -lt 5) { Write-ToolLog 'refresh: the phone was not unlocked in time'; break }
            $r = Invoke-TimedExe $python.Exe "$($python.Prefix)`"$(Join-Path $PSScriptRoot 'lib\Open-PhoneFiles.py')`" --wait-unlock $left" ($left + 30)
            if ($r.Code -eq 5) { continue }   # the file may have changed meanwhile
            if ($r.Code -ne 0) { Write-ToolLog "refresh: stopped waiting for the unlock (no iPhone on USB). $($r.Error)"; break }
            if (++$tries -gt 5) { Write-ToolLog 'refresh: gave up, the phone keeps refusing Files'; break }
            & $PSCommandPath -RefreshPhone -NoUnlockWait -Quiet -FilesSeconds $FilesSeconds 3>$null
        }
    } catch { Write-ToolLog "unlock wait failed: $($_.Exception.Message)" }
    finally { Exit-Mutex $waiter }
    return
}

if ($RefreshPhone) {
    $lock = $null
    try {
        $why = Get-RefreshSkipReason
        if ($why) { return (Complete $true "phone's copy not refreshed ($why).") }
        if ($Background) {
            Start-HiddenScript -Path $PSCommandPath -Arguments "-RefreshPhone -Quiet -FilesSeconds $FilesSeconds"
            return (Complete $true 'opening Files on the phone shortly, so iCloud brings it the current hold.')
        }
        # One at a time: a second one waits, then finds it done.
        $lock = Enter-Mutex -Name 'Local\WindowsToolsHotspotRefresh' -TimeoutMs 90000
        if (-not $lock.Held) { throw 'another refresh is still running' }
        if (-not (Get-RefreshSkipReason)) {
            $wait = $UploadSeconds - ([datetime]::UtcNow - (Get-Item -LiteralPath $SignalFile).LastWriteTimeUtc).TotalSeconds
            if ($wait -gt 0) { Start-Sleep -Milliseconds ([int](1000 * [Math]::Min($wait, $UploadSeconds))) }
        }
        $why = Get-RefreshSkipReason   # again: another refresh may have done it meanwhile
        if ($why) { return (Complete $true "phone's copy not refreshed ($why).") }
        $python = Find-PhonePython
        if (-not $python) { return (Complete $true "phone's copy not refreshed (no Python with pymobiledevice3).") }
        $version = (Get-Item -LiteralPath $SignalFile).LastWriteTimeUtc   # a change from here on needs its own refresh
        $r = Invoke-TimedExe $python.Exe "$($python.Prefix)`"$(Join-Path $PSScriptRoot 'lib\Open-PhoneFiles.py')`" $FilesSeconds" (30 + $FilesSeconds)
        $ok = $true
        switch ($r.Code) {
            0 {
                [IO.File]::WriteAllText($RefreshedFile, (Get-Date -Format o))
                [IO.File]::SetLastWriteTimeUtc($RefreshedFile, $version)
                $msg = "Files was open on the phone for $FilesSeconds s, so iCloud brings it $(Read-Signal)."
            }
            2 { $msg = "phone's copy not refreshed (no iPhone on USB)." }
            3 {
                $msg = 'the phone did not open Files (locked?)'
                if ($NoUnlockWait) { $msg += '.' }
                else {
                    $msg += '; it opens once the phone is unlocked.'
                    Start-HiddenScript -Path $PSCommandPath -Arguments "-RefreshPhone -AfterUnlock -Quiet -FilesSeconds $FilesSeconds"
                }
            }
            default { $ok = $false; $msg = "Files did not open on the phone ($(($r.Error -split '\r?\n')[-1]))." }
        }
        Write-ToolLog "refresh: $msg"
        Complete $ok $msg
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
            # A second watcher sees the first one's mutex and ends.
            Start-HiddenScript -Path $PSCommandPath -Arguments '-Watch -Quiet'
            $ip = Update-Signal $st
            Complete $true $(if ($Toggle) { "stays on when the phone is unplugged, for $LeaseMinutes minutes (toggle again to end it sooner)." }
                elseif ($ip) { "PC Wi-Fi is on it ($ip): stays on when the phone is unplugged, while this runs." }
                else { 'PC Wi-Fi is not on it; once it joins, the hotspot stays on when the phone is unplugged, while this runs.' })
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
Write-Host "File:    $SignalFile"
Write-Host "Says:    $(if (-not $sig) { 'missing or empty (no hold)' } elseif ($sig -eq '0') { '0 (no hold)' } else { "$sig (leave Hotspot on until then)" })"
Write-Host "Wi-Fi:   $(if ($ip) { "on the iPhone hotspot ($ip)" } else { 'not on an iPhone hotspot' })"
Write-Host "Holders: $(if ($live) { Format-Holders $live } else { 'none' })"
