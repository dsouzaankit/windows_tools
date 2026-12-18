#Requires -Version 5.1
<#
.SYNOPSIS
  Disable (or re-enable) the laptop's RGB webcam so Windows Hello uses the IR
  webcam on its own and face unlock keeps working in low light.

.DESCRIPTION
  This laptop's camera module shows up as two Camera-class devices on one USB
  composite device (VID_3277&PID_0060):
    MI_00  "USB2.0 FHD UVC WebCam"  - RGB
    MI_02  "USB2.0 IR UVC WebCam"   - IR (Windows Hello)
  With the RGB side enabled, Hello can stall or fail in the dark. Disabling it
  through PnP leaves the IR camera alone.

  RGB cameras are found as Camera/Image devices whose name does not match
  -IrPattern. The script refuses to disable if it can't also see an IR camera,
  so it never leaves the PC with no Hello camera at all.

  Changing device state needs admin. Two ways to get it:
    * -Register once (one UAC prompt): adds two Task Scheduler tasks,
      \WindowsTools\RgbWebcamOff and \WindowsTools\RgbWebcamOn, that run a
      fixed command (no script file) with highest privileges. After that a
      non-admin run starts the task instead - no UAC. The Loop Segments PC companion
      (ios_3d_loop_segments _run_chromium.ps1) relies on this.
    * Otherwise a non-admin run asks for elevation (UAC), unless -NoPrompt.

  Several tools can want the RGB webcam off at once (the Loop Segments PC companion and the
  playlist workflows, through Invoke-SessionHolds.ps1). They use -Hold / -Release instead of a plain disable / enable:
    -Hold    -HolderPid <pid>  records that process as a holder, then turns the RGB webcam off.
    -Release -HolderPid <pid>  drops that holder (and any holder whose process has ended); when
                               none is left and a hold turned the webcam off, turns it back on
                               -DelayMinutes later (default 30), so face unlock still works in the
                               dark right after a session ends.
  So it stays off until the last holder lets go, and a webcam you turned off yourself stays off.
  The delayed turn-on is done by a hidden waiter process (this script with -EnableWhenDue). A new
  -Hold before then cancels it; a later -Release keeps the earlier time. If the waiter is gone
  (reboot, sign-out) the next -Release starts a new one; -Enable turns it on at once.
  A holder that crashed is dropped at the next hold or release by anyone (a -Release without
  -HolderPid only drops ended holders). State: %TEMP%\windows-tools-rgb-webcam-holds.json.

  The script never calls exit, so it can be run in-process (& .\Set-RgbWebcam.ps1), from Windows
  PowerShell 5.1 or pwsh 7. Disable / Enable / Hold / Release never throw: no webcam (or no RGB
  one) ends with "nothing to do" (Ok, not Changed); no IR webcam, UAC declined or a failed task
  ends with a warning (-PassThru: Ok = $false).

.PARAMETER Enable
  Re-enable the RGB webcam (for video calls, Camera app, etc.). Also cancels a pending turn-on
  after a release (it is on now); a later -Hold turns it off again.

.PARAMETER Toggle
  Off if it is on, on if it is off (on works like -Enable). Toggle-RgbWebcam.cmd next to this
  script runs it on a double-click and waits for Enter.

.PARAMETER Status
  Only show the camera devices and their state.

.PARAMETER Register
  Add the two elevated scheduled tasks (asks for UAC once).

.PARAMETER Unregister
  Remove the two scheduled tasks.

.PARAMETER Hold
  Add -HolderPid (default: this process) as a holder and turn the RGB webcam off.

.PARAMETER Release
  Drop -HolderPid (0: only ended holders); turn the RGB webcam back on once no holder is left,
  if a hold turned it off.

.PARAMETER DelayMinutes
  With -Release: minutes until the RGB webcam comes back on after the last hold ends (default 30;
  0 = at once).

.PARAMETER EnableWhenDue
  Internal (started by -Release): wait in the background, then turn the RGB webcam back on once the
  release time has passed and no hold is left. Log: %TEMP%\windows-tools-rgb-webcam.log.

.PARAMETER HolderPid
  The process the hold belongs to (the workflow / companion window). It is dropped once it ends.

.PARAMETER HolderName
  Label for -Status and messages (default: the process name).

.PARAMETER NoPrompt
  Never show UAC: if not admin and the task is not registered, warn and stop.

.PARAMETER PassThru
  Return a result object: Action, Ok, Changed (RGB state was changed by this run), Message.

.PARAMETER Quiet
  Do not print the camera table.

.PARAMETER IrPattern
  Regex that marks a camera as IR. Default: '\bIR\b|Infrared'.

.EXAMPLE
  .\Set-RgbWebcam.ps1 -Register  # once: lets the companion toggle without UAC
  .\Set-RgbWebcam.ps1            # disable RGB webcam
  .\Set-RgbWebcam.ps1 -Enable    # turn it back on
  .\Set-RgbWebcam.ps1 -Toggle    # off if on, on if off (or double-click Toggle-RgbWebcam.cmd)
  .\Set-RgbWebcam.ps1 -Status
  & .\Set-RgbWebcam.ps1 -Hold -HolderPid $PID -HolderName my-tool -NoPrompt -PassThru -Quiet
  & .\Set-RgbWebcam.ps1 -Release -HolderPid $PID -NoPrompt -PassThru -Quiet
#>
[CmdletBinding(DefaultParameterSetName = 'Disable')]
param(
    [Parameter(ParameterSetName = 'Enable')][switch]$Enable,
    [Parameter(ParameterSetName = 'Toggle', Mandatory)][switch]$Toggle,
    [Parameter(ParameterSetName = 'Status')][switch]$Status,
    [Parameter(ParameterSetName = 'Register')][switch]$Register,
    [Parameter(ParameterSetName = 'Unregister')][switch]$Unregister,
    [Parameter(ParameterSetName = 'Hold', Mandatory)][switch]$Hold,
    [Parameter(ParameterSetName = 'Release', Mandatory)][switch]$Release,
    [Parameter(ParameterSetName = 'Release')][ValidateRange(0, 1440)][int]$DelayMinutes = 30,
    [Parameter(ParameterSetName = 'EnableWhenDue', Mandatory)][switch]$EnableWhenDue,
    [Parameter(ParameterSetName = 'Hold')]
    [Parameter(ParameterSetName = 'Release')][int]$HolderPid = 0,
    [Parameter(ParameterSetName = 'Hold')][string]$HolderName = '',
    [Parameter(ParameterSetName = 'Disable')]
    [Parameter(ParameterSetName = 'Enable')]
    [Parameter(ParameterSetName = 'Toggle')]
    [Parameter(ParameterSetName = 'Hold')]
    [Parameter(ParameterSetName = 'Release')][switch]$NoPrompt,
    [Parameter(ParameterSetName = 'Disable')]
    [Parameter(ParameterSetName = 'Enable')]
    [Parameter(ParameterSetName = 'Toggle')]
    [Parameter(ParameterSetName = 'Hold')]
    [Parameter(ParameterSetName = 'Release')][switch]$PassThru,
    [switch]$Quiet,
    [string]$IrPattern = '\bIR\b|Infrared'
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\Holders.ps1')
$TaskPath = '\WindowsTools\'
$TaskOff = 'RgbWebcamOff'
$TaskOn = 'RgbWebcamOn'
$HoldFile = Join-Path $env:TEMP 'windows-tools-rgb-webcam-holds.json'
$LogFile = Join-Path $env:TEMP 'windows-tools-rgb-webcam.log'
$HoldMutexName = 'Local\WindowsToolsRgbWebcamHolds'
# Added to messages that leave the RGB webcam off, so whoever reads the line knows how to get it back.
$OnHint = "Turn it on now: double-click $(Join-Path $PSScriptRoot 'Toggle-RgbWebcam.cmd')"
if ($Hold -and -not $HolderPid) { $HolderPid = $PID }

# ---- Hold state: who wants the RGB webcam off, and whether a hold turned it off ----
function Read-HoldState {
    # enableAt: UTC ticks when the RGB webcam goes back on after the last release (0 = not pending).
    $st = [pscustomobject]@{ offByHolds = $false; enableAt = 0L; holders = @() }
    try {
        if (Test-Path -LiteralPath $HoldFile) {
            $j = Get-Content -LiteralPath $HoldFile -Raw | ConvertFrom-Json
            $st.offByHolds = [bool]$j.offByHolds
            if ($j.enableAt) { $st.enableAt = [long]$j.enableAt }
            $st.holders = @($j.holders | Where-Object { $_ -and $_.pid })
        }
    } catch {}
    $st
}

function Write-HoldState {
    param($State)
    try {
        $tmp = "$HoldFile.tmp"
        [pscustomobject]@{ offByHolds = [bool]$State.offByHolds; enableAt = [long]$State.enableAt; holders = @($State.holders) } |
            ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $tmp -Encoding UTF8
        Move-Item -LiteralPath $tmp -Destination $HoldFile -Force
    } catch { Write-Warning "Could not save $HoldFile`: $($_.Exception.Message)" }
}

function Format-EnableAt {
    param([long] $Ticks)
    $t = ([datetime]::new($Ticks, [DateTimeKind]::Utc)).ToLocalTime()
    $min = [math]::Max(0, [math]::Ceiling(($t - (Get-Date)).TotalMinutes))
    '{0:HH:mm} (in {1} min)' -f $t, $min
}

function Write-RgbLog {
    param([string] $Message)
    try { Add-Content -LiteralPath $LogFile -Value ('{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}' -f (Get-Date), $PID, $Message) -Encoding UTF8 } catch {}
}

# Hidden background process that turns the RGB webcam on when enableAt passes (one at a time).
function Start-EnableWaiter {
    $a = '-EnableWhenDue -Quiet'
    if ($IrPattern -ne '\bIR\b|Infrared') { $a += " -IrPattern `"$IrPattern`"" }
    try { Start-HiddenScript -Path $PSCommandPath -Arguments $a; return $true } catch {
        Write-RgbLog "could not start the waiter: $($_.Exception.Message)"
        return $false
    }
}

function Get-Cameras {
    # No camera, no PnP module, or a PnP error: just no cameras (callers end cleanly).
    $devs = $null
    try { $devs = Get-PnpDevice -Class Camera, Image -ErrorAction SilentlyContinue } catch {}
    $devs |
        Where-Object { $_.Present } |
        ForEach-Object {
            [pscustomobject]@{
                Kind         = if ($_.FriendlyName -match $IrPattern) { 'IR' } else { 'RGB' }
                Status       = $_.Status
                Disabled     = ($_.ConfigManagerErrorCode -eq 'CM_PROB_DISABLED')
                FriendlyName = $_.FriendlyName
                InstanceId   = $_.InstanceId
            }
        }
}

function Show-Cameras {
    if ($Quiet) { return }
    $all = @(Get-Cameras)
    if (-not $all) { Write-Host 'No camera devices found.'; return }
    $all | Format-Table Kind, Status, Disabled, FriendlyName, InstanceId -AutoSize |
        Out-String -Width 300 | Write-Host
}

function Test-IsAdmin {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).
        IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-SelfElevated {
    param([string[]] $ExtraArgs)
    $exe = (Get-Process -Id $PID).Path
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"") + $ExtraArgs
    if ($IrPattern -ne '\bIR\b|Infrared') {
        $argList += @('-IrPattern', "`"$IrPattern`"")
    }
    Write-Host 'Asking for admin rights (UAC)...'
    $p = Start-Process -FilePath $exe -ArgumentList $argList -Verb RunAs -Wait -PassThru
    if ($p.ExitCode -ne 0) { throw "Elevated run failed (exit $($p.ExitCode))." }
}

# Fixed command for both the elevated in-process path and the scheduled tasks.
# Throws (never exits) so it is safe to run in-process.
function Get-CoreCommand {
    param([bool] $On)
    $pat = $IrPattern.Replace("'", "''")
    $core = @"
`$ErrorActionPreference = 'Stop'
`$ir = '$pat'
`$c = @(Get-PnpDevice -Class Camera, Image -ErrorAction SilentlyContinue | Where-Object { `$_.Present })
`$rgb = @(`$c | Where-Object { `$_.FriendlyName -notmatch `$ir })
if (-not `$rgb) { return }
"@
    if ($On) {
        $core += @"

`$rgb | Where-Object { `$_.ConfigManagerErrorCode -eq 'CM_PROB_DISABLED' } |
    ForEach-Object { Enable-PnpDevice -InstanceId `$_.InstanceId -Confirm:`$false }
"@
    } else {
        $core += @"

if (-not @(`$c | Where-Object { `$_.FriendlyName -match `$ir })) { throw 'No IR camera found; not disabling the only camera(s).' }
`$rgb | Where-Object { `$_.ConfigManagerErrorCode -ne 'CM_PROB_DISABLED' } |
    ForEach-Object { Disable-PnpDevice -InstanceId `$_.InstanceId -Confirm:`$false }
"@
    }
    $core
}

function Get-RgbTask {
    param([bool] $On)
    $name = if ($On) { $TaskOn } else { $TaskOff }
    Get-ScheduledTask -TaskPath $TaskPath -TaskName $name -ErrorAction SilentlyContinue
}

function Invoke-RgbTask {
    param([bool] $On)
    $task = Get-RgbTask -On $On
    $name = $task.TaskName
    $before = (Get-ScheduledTaskInfo -InputObject $task).LastRunTime
    Start-ScheduledTask -InputObject $task
    $deadline = (Get-Date).AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 300
        $t = Get-ScheduledTask -TaskPath $TaskPath -TaskName $name
        $info = Get-ScheduledTaskInfo -InputObject $t
        $done = ($t.State -ne 'Running') -and ($info.LastRunTime -ne $before)
    } until ($done -or (Get-Date) -gt $deadline)
    if (-not $done) { throw "Task $TaskPath$name did not finish within 30 s." }
    if ($info.LastTaskResult -ne 0) {
        throw ("Task $TaskPath$name failed (result 0x{0:X})." -f $info.LastTaskResult)
    }
}

# ---- Status / Register / Unregister ----
if ($Status) {
    Show-Cameras
    foreach ($on in $false, $true) {
        $t = Get-RgbTask -On $on
        Write-Host ("Task {0}{1}: {2}" -f $TaskPath, $(if ($on) { $TaskOn } else { $TaskOff }), $(if ($t) { 'registered' } else { 'not registered' }))
    }
    $st = Read-HoldState
    $live = @($st.holders | Where-Object { Test-HolderAlive $_ })
    $dead = @($st.holders).Count - $live.Count
    Write-Host ("Holds: {0}{1}; turned off by a hold: {2}{3}" -f $(if ($live) { Format-Holders $live } else { 'none' }),
        $(if ($dead) { " (+$dead ended, dropped at next hold / release)" } else { '' }), $(if ($st.offByHolds) { 'yes' } else { 'no' }),
        $(if ($st.offByHolds -and $st.enableAt) { "; back on at $(Format-EnableAt $st.enableAt)" } else { '' }))
    return
}

if ($Register -or $Unregister) {
    if (-not (Test-IsAdmin)) {
        Invoke-SelfElevated -ExtraArgs @($(if ($Register) { '-Register' } else { '-Unregister' }))
    } elseif ($Unregister) {
        foreach ($n in $TaskOff, $TaskOn) {
            Unregister-ScheduledTask -TaskPath $TaskPath -TaskName $n -Confirm:$false -ErrorAction SilentlyContinue
        }
    } else {
        $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
            -ExecutionTimeLimit (New-TimeSpan -Minutes 2) -MultipleInstances IgnoreNew
        $conhost = Join-Path $env:WINDIR 'System32\conhost.exe'
        $ps = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
        foreach ($on in $false, $true) {
            $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes((Get-CoreCommand -On $on)))
            # conhost --headless: no console window flash.
            $action = New-ScheduledTaskAction -Execute $conhost `
                -Argument "--headless `"$ps`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $enc"
            $name = if ($on) { $TaskOn } else { $TaskOff }
            $desc = "Turn the RGB webcam $(if ($on) { 'on' } else { 'off' }) (IR webcam stays on for Windows Hello). From P:\all_scripts\windows_tools\Set-RgbWebcam.ps1."
            Register-ScheduledTask -TaskPath $TaskPath -TaskName $name -Action $action -Principal $principal `
                -Settings $settings -Description $desc -Force | Out-Null
        }
    }
    foreach ($on in $false, $true) {
        $t = Get-RgbTask -On $on
        Write-Host ("Task {0}{1}: {2}" -f $TaskPath, $(if ($on) { $TaskOn } else { $TaskOff }), $(if ($t) { 'registered' } else { 'not registered' }))
    }
    return
}

# ---- Disable / Enable ----
# One RGB change; never throws. Returns Ok / Changed / Message.
function Invoke-RgbChange {
    param([bool] $On)
    $act = if ($On) { 'enable' } else { 'disable' }
    $verb = if ($On) { 'enabled' } else { 'disabled' }
    $r = { param($ok, $ch, $msg) [pscustomobject]@{ Ok = $ok; Changed = $ch; Message = $msg } }
    $cams = @(Get-Cameras)
    $rgb = @($cams | Where-Object Kind -eq 'RGB')
    # No webcam at all (unplugged dock camera, disabled in BIOS / privacy switch, another PC): nothing to do.
    if (-not $rgb) {
        $msg = if ($cams) { "No RGB webcam found (every camera matched -IrPattern '$IrPattern') - nothing to $act." }
               else { "No webcam found - nothing to $act." }
        return (& $r $true $false $msg)
    }
    if (-not $On -and -not @($cams | Where-Object Kind -eq 'IR')) {
        return (& $r $false $false "No IR webcam found (nothing matched -IrPattern '$IrPattern'); RGB webcam left on so the PC keeps a camera.")
    }
    $todo = if ($On) { @($rgb | Where-Object Disabled) } else { @($rgb | Where-Object { -not $_.Disabled }) }
    if (-not $todo) { return (& $r $true $false "RGB webcam already $verb.") }
    try {
        if (Test-IsAdmin) {
            & ([scriptblock]::Create((Get-CoreCommand -On $On)))
        } elseif (Get-RgbTask -On $On) {
            Invoke-RgbTask -On $On
        } elseif ($NoPrompt) {
            return (& $r $false $false "Not admin and task not registered; RGB webcam not $verb. Run once (one UAC prompt): $PSCommandPath -Register")
        } else {
            Invoke-SelfElevated -ExtraArgs @($(if ($On) { '-Enable' } else { '-Quiet' }))
        }
    } catch {
        # UAC declined, task failed / timed out, device vanished mid-change: report, don't throw.
        return (& $r $false $false "RGB webcam not $verb`: $($_.Exception.Message)")
    }
    # Still in the old state: disabled after an enable, or enabled after a disable.
    $left = @(Get-Cameras | Where-Object { $_.Kind -eq 'RGB' -and ($_.Disabled -eq $On) })
    if ($left) { return (& $r $false $false "RGB webcam still not $verb`: $($left.FriendlyName -join ', ')") }
    & $r $true $true "RGB webcam $verb."
}

$action = if ($Hold) { 'hold' } elseif ($Release) { 'release' } elseif ($EnableWhenDue) { 'enable-when-due' } elseif ($Toggle) { 'toggle' } elseif ($Enable) { 'enable' } else { 'disable' }
function Complete {
    param([bool] $Ok, [bool] $Changed, [string] $Message)
    if ($Message) { if ($Ok) { Write-Host $Message } else { Write-Warning $Message } }
    Show-Cameras
    if ($PassThru) {
        [pscustomobject]@{ Action = $action; Ok = $Ok; Changed = $Changed; Message = $Message }
    }
}

# ---- EnableWhenDue: the waiter started by -Release ----
if ($EnableWhenDue) {
    $one = $null
    try {
        $one = [System.Threading.Mutex]::new($false, 'Local\WindowsToolsRgbWebcamWaiter')
        $mine = $false
        try { $mine = $one.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $mine = $true }
        if (-not $mine) { $one.Dispose(); $one = $null; return }   # another waiter is already on it
        $NoPrompt = $true   # never a UAC prompt from a hidden process; needs the registered task
        Write-RgbLog 'waiter started'
        while ($true) {
            $st = Read-HoldState
            if (-not $st.offByHolds -or -not $st.enableAt) { Write-RgbLog 'nothing pending (held again or already on) - waiter done'; return }
            $wait = [datetime]::new([long]$st.enableAt, [DateTimeKind]::Utc) - [datetime]::UtcNow
            if ($wait.TotalSeconds -gt 0) {
                Start-Sleep -Seconds ([int][math]::Min(60, [math]::Ceiling($wait.TotalSeconds)))
                continue
            }
            $lock = [System.Threading.Mutex]::new($false, $HoldMutexName)
            $locked = $false
            try {
                try { $locked = $lock.WaitOne(60000) } catch [System.Threading.AbandonedMutexException] { $locked = $true }
                $st = Read-HoldState
                $st.holders = @($st.holders | Where-Object { Test-HolderAlive $_ })
                if ($st.holders.Count) {
                    $st.enableAt = 0L   # held again: the next release schedules a new turn-on
                    Write-HoldState $st
                    Write-RgbLog "held by $(Format-Holders $st.holders) - waiter done"
                    return
                }
                if (-not $st.offByHolds -or -not $st.enableAt -or [datetime]::UtcNow.Ticks -lt $st.enableAt) {
                    Write-HoldState $st
                    continue   # cancelled (loop exits) or pushed later (loop sleeps)
                }
                $res = Invoke-RgbChange -On $true
                # Done either way: a failed enable is logged; the next -Release (or -Enable) tries again.
                if ($res.Ok) { $st.offByHolds = $false }
                $st.enableAt = 0L
                Write-HoldState $st
                Write-RgbLog "$(if ($res.Ok) { 'ok' } else { 'FAILED' }): $($res.Message)"
                return
            } finally {
                if ($locked) { try { $lock.ReleaseMutex() } catch {} }
                $lock.Dispose()
            }
        }
    } catch {
        Write-RgbLog "waiter error: $($_.Exception.Message)"
    } finally {
        if ($one) { try { $one.ReleaseMutex() } catch {}; $one.Dispose() }
    }
    return
}

# Turned on by hand: no hold turned it off any more, and no turn-on is pending (its waiter stops).
# Holders stay recorded; the next -Hold turns it off again.
function Clear-HoldOff {
    $m = $null; $got = $false
    try {
        $m = [System.Threading.Mutex]::new($false, $HoldMutexName)
        try { $got = $m.WaitOne(60000) } catch [System.Threading.AbandonedMutexException] { $got = $true }
        $st = Read-HoldState
        if ($st.offByHolds -or $st.enableAt) {
            $st.offByHolds = $false
            $st.enableAt = 0L
            Write-HoldState $st
        }
    } catch {} finally {
        if ($got) { try { $m.ReleaseMutex() } catch {} }
        if ($m) { $m.Dispose() }
    }
}

if (-not ($Hold -or $Release)) {
    $on = [bool]$Enable
    if ($Toggle) {
        $rgb = @(Get-Cameras | Where-Object Kind -eq 'RGB')
        # Any RGB camera on: off. All off: on. None: Invoke-RgbChange says "nothing to do".
        $on = $rgb -and -not @($rgb | Where-Object { -not $_.Disabled })
        if (-not $rgb) { $on = $true }
    }
    $res = Invoke-RgbChange -On $on
    if ($on -and $res.Ok) { Clear-HoldOff }
    return (Complete -Ok $res.Ok -Changed $res.Changed -Message $res.Message)
}

# ---- Hold / Release ----
# Shared by every caller (Loop Segments companion, playlist workflows): the RGB webcam stays
# off while any holder process runs, and comes back on at the last release only if a hold turned it off.
$lock = $null
$locked = $false
try {
    $lock = [System.Threading.Mutex]::new($false, $HoldMutexName)
    try { $locked = $lock.WaitOne(60000) } catch [System.Threading.AbandonedMutexException] { $locked = $true }
    $st = Read-HoldState
    $st.holders = @($st.holders | Where-Object { (Test-HolderAlive $_) -and -not ($Release -and $HolderPid -and [int]$_.pid -eq $HolderPid) })
    if ($Hold) {
        $holder = New-Holder -HolderPid $HolderPid -Name $HolderName
        if (-not $holder) {
            return (Complete -Ok $false -Changed $false -Message "Holder pid $HolderPid is not running; RGB webcam left as it is.")
        }
        $st.holders = @($st.holders | Where-Object { [int]$_.pid -ne $HolderPid }) + $holder
        $res = Invoke-RgbChange -On $false
        if ($res.Changed) { $st.offByHolds = $true }
        $st.enableAt = 0L   # held again: cancel a pending turn-on (its waiter sees this and stops)
        Write-HoldState $st
        $msg = $res.Message
        if ($st.offByHolds -and -not $res.Changed -and $res.Ok) { $msg = "RGB webcam already off (held: $(Format-Holders $st.holders))." }
        elseif ($res.Ok -and -not $st.offByHolds -and -not $res.Changed -and $msg -match '^RGB webcam already') {
            $msg = 'RGB webcam already off (not by a hold) - release will leave it off.'
        }
        if ($res.Ok -and ($res.Changed -or $res.Message -match '^RGB webcam already')) { $msg += " $OnHint" }
        return (Complete -Ok $res.Ok -Changed $res.Changed -Message $msg)
    }
    # Release
    if ($st.holders.Count) {
        Write-HoldState $st
        $m = "Still held by $(Format-Holders $st.holders) - RGB webcam left as it is."
        if ($st.offByHolds) { $m += " $OnHint" }
        return (Complete -Ok $true -Changed $false -Message $m)
    }
    if (-not $st.offByHolds) {
        Write-HoldState $st
        return (Complete -Ok $true -Changed $false -Message 'No holds left; nothing was turned off by a hold - RGB webcam left as it is.')
    }
    if ($DelayMinutes -gt 0) {
        # Last hold gone: back on later. An earlier pending time is kept; the waiter is (re)started
        # in case the last one ended with a reboot or sign-out (a second one just exits).
        if (-not $st.enableAt) { $st.enableAt = [datetime]::UtcNow.AddMinutes($DelayMinutes).Ticks }
        Write-HoldState $st
        if ([datetime]::UtcNow.Ticks -lt $st.enableAt) {
            if (Start-EnableWaiter) {
                return (Complete -Ok $true -Changed $false -Message "No holds left - RGB webcam back on at $(Format-EnableAt $st.enableAt). $OnHint")
            }
            return (Complete -Ok $false -Changed $false -Message "No holds left, but the background turn-on could not start - RGB webcam stays off. $OnHint")
        }
    }
    $res = Invoke-RgbChange -On $true
    if ($res.Ok) { $st.offByHolds = $false }
    $st.enableAt = 0L
    Write-HoldState $st
    return (Complete -Ok $res.Ok -Changed $res.Changed -Message $res.Message)
} finally {
    if ($locked) { try { $lock.ReleaseMutex() } catch {} }
    if ($lock) { $lock.Dispose() }
}
