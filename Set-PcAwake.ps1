#Requires -Version 5.1
<#
.SYNOPSIS
  Keep this laptop awake (lid closed or idle, on battery or plugged in) while a holder process runs.

.DESCRIPTION
  Shared by the playlist workflows and the Loop Segments PC companion (Invoke-SessionHolds.ps1):
    -Hold    -HolderPid <pid>  records that process as a holder and, in the active power plan, sets
                               "lid close action" to Do nothing and "sleep after" to Never, for both
                               battery and plugged in. The previous values are saved first.
    -Release -HolderPid <pid>  drops that holder; when none is left the saved values go back at once.
  A hidden watcher process (-Watch, started by the hold) checks the holders every few seconds, so a
  holder that crashed or had its window closed is dropped too. If the PC restarts during a hold, a
  RunOnce entry puts the values back at the next sign-in (from %TEMP%, so it needs no P: drive).

  The plan settings are changed, rather than only asking Windows to stay awake, because such a request
  does not block lid close, and on battery Modern Standby PCs drop it soon after the sleep timeout.
  The watcher makes the request as well.

  Values already 0 (Do nothing / Never) are left alone, and a value you change yourself during a hold
  is not overwritten at the end. The display may still turn off. Start menu > Sleep, the power button
  and the critical battery action work as usual. No admin rights needed.

  Hold / Release / Restore never throw and never call exit (safe in-process, 5.1 or 7).
  State: %TEMP%\windows-tools-pc-awake.json; log: %TEMP%\windows-tools-pc-awake.log.

.PARAMETER Status
  Show the current values, the holders and the saved values (the default).

.PARAMETER Toggle
  By hand, with nothing else running: stay awake until toggled again (or the PC restarts). It is a
  hold of its own, so a workflow or companion ending does not end it, and toggling it off leaves
  theirs in place. Toggle-PcAwake.cmd / .ps1 next to this script run it and wait for Enter.

.PARAMETER Restore
  Drop every holder and put the saved values back now.

.EXAMPLE
  & .\Set-PcAwake.ps1 -Hold -HolderPid $PID -HolderName my-tool -PassThru -Quiet
  & .\Set-PcAwake.ps1 -Release -HolderPid $PID -PassThru -Quiet
  .\Set-PcAwake.ps1 -Restore
#>
[CmdletBinding(DefaultParameterSetName = 'Status')]
param(
    [Parameter(ParameterSetName = 'Status')][switch]$Status,
    [Parameter(ParameterSetName = 'Hold', Mandatory)][switch]$Hold,
    [Parameter(ParameterSetName = 'Release', Mandatory)][switch]$Release,
    [Parameter(ParameterSetName = 'Toggle', Mandatory)][switch]$Toggle,
    [Parameter(ParameterSetName = 'Restore', Mandatory)][switch]$Restore,
    [Parameter(ParameterSetName = 'Watch', Mandatory)][switch]$Watch,
    # Hold: default this process. Release: 0 = only ended holders.
    [Parameter(ParameterSetName = 'Hold')]
    [Parameter(ParameterSetName = 'Release')][int]$HolderPid = 0,
    [Parameter(ParameterSetName = 'Hold')][string]$HolderName = '',
    [switch]$PassThru,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\Holders.ps1')
$StateFile = Join-Path $env:TEMP 'windows-tools-pc-awake.json'
$RestoreCmd = Join-Path $env:TEMP 'windows-tools-pc-awake-restore.cmd'
$LogFile = Join-Path $env:TEMP 'windows-tools-pc-awake.log'
$RunOnceKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce'
$RunOnceName = 'WindowsToolsPcAwakeRestore'
$PowerCfg = Join-Path $env:WINDIR 'System32\powercfg.exe'
if ($Hold -and -not $HolderPid) { $HolderPid = $PID }
if ($Toggle) { $HolderPid = $ManualPid }

# Subgroup / setting GUIDs: lid close action, sleep after.
$Settings = @(
    @{ key = 'lid'; sub = '4f971e89-eebd-4455-a8de-9e59040e7347'; id = '5ca83367-6e45-459f-a27b-476b1d01c936' }
    @{ key = 'idle'; sub = '238c9fa8-0aad-41ed-83f4-97be242c8f20'; id = '29f6c1db-86da-48c5-9fdb-f2b67b1f44da' }
)

function Write-AwakeLog {
    param([string] $Message)
    try { Add-Content -LiteralPath $LogFile -Value ('{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}' -f (Get-Date), $PID, $Message) -Encoding UTF8 } catch {}
}

function Invoke-PowerCfg {
    $out = & $PowerCfg @args
    if ($LASTEXITCODE -ne 0) { throw "powercfg $($args -join ' ') failed (exit $LASTEXITCODE)" }
    $out
}

function Get-ActiveScheme {
    $t = (Invoke-PowerCfg /getactivescheme) -join ' '
    if ($t -notmatch '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}') { throw 'active power plan not found' }
    $Matches[0].ToLowerInvariant()
}

# lidAC, lidDC, idleAC, idleDC. The last two hex numbers of a query are AC then DC, in any language.
function Get-PlanValues {
    param([string] $Scheme)
    $v = [ordered]@{}
    foreach ($s in $Settings) {
        $hex = [regex]::Matches(((Invoke-PowerCfg /qh $Scheme $s.sub $s.id) -join "`n"), '0x([0-9a-fA-F]{8})')
        if ($hex.Count -lt 2) { throw "could not read the $($s.key) setting" }
        $v["$($s.key)AC"] = [Convert]::ToInt64($hex[$hex.Count - 2].Groups[1].Value, 16)
        $v["$($s.key)DC"] = [Convert]::ToInt64($hex[$hex.Count - 1].Groups[1].Value, 16)
    }
    [pscustomobject]$v
}

function Get-SetArgs {
    param([string] $Scheme, [string] $Name, [long] $Value)
    $s = $Settings | Where-Object { $Name -like "$($_.key)*" }
    $verb = if ($Name -like '*AC') { '/setacvalueindex' } else { '/setdcvalueindex' }
    @($verb, $Scheme, $s.sub, $s.id, [string]$Value)
}

function Update-ActivePlan {
    # Re-activate the plan so changed values apply; never switches to another plan.
    param([string] $Scheme)
    if ((Get-ActiveScheme) -eq $Scheme) { [void](Invoke-PowerCfg /setactive $Scheme) }
}

# ---- State: holders, plus the plan and its values from before the first hold (saved) ----
function Read-State {
    $st = [pscustomobject]@{ scheme = ''; saved = $null; holders = @() }
    try {
        if (Test-Path -LiteralPath $StateFile) {
            $j = Get-Content -LiteralPath $StateFile -Raw | ConvertFrom-Json
            $st.scheme = [string]$j.scheme
            $st.saved = $j.saved
            $st.holders = @($j.holders | Where-Object { $_ -and $_.pid })
        }
    } catch { Write-AwakeLog "state unreadable: $($_.Exception.Message)" }
    $st
}

function Write-State {
    param($State)
    $tmp = "$StateFile.tmp"
    [pscustomobject]@{ scheme = $State.scheme; saved = $State.saved; holders = @($State.holders) } |
        ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $tmp -Encoding UTF8
    Move-Item -LiteralPath $tmp -Destination $StateFile -Force
}

# Put the saved values back, only where the value is still our 0. Throws with the state file kept.
function Restore-Plan {
    param($State)
    if ($State.saved -and $State.scheme) {
        $now = Get-PlanValues $State.scheme
        foreach ($p in $State.saved.PSObject.Properties) {
            if ([long]$p.Value -ne 0 -and $now.($p.Name) -eq 0) {
                $a = Get-SetArgs $State.scheme $p.Name ([long]$p.Value)
                [void](Invoke-PowerCfg @a)
            }
        }
        Update-ActivePlan $State.scheme
        Write-AwakeLog "restored: $($State.saved | ConvertTo-Json -Compress)"
    }
    Remove-ItemProperty -LiteralPath $RunOnceKey -Name $RunOnceName -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $StateFile, $RestoreCmd -Force -ErrorAction SilentlyContinue
}

# Runs at the next sign-in if the PC restarts during a hold.
function Register-RestoreAtSignIn {
    param($State)
    $lines = @('@echo off')
    foreach ($p in $State.saved.PSObject.Properties) {
        if ([long]$p.Value -ne 0) { $lines += "`"$PowerCfg`" " + ((Get-SetArgs $State.scheme $p.Name ([long]$p.Value)) -join ' ') }
    }
    $lines += "`"$PowerCfg`" /setactive SCHEME_CURRENT"
    $lines += "del `"%~dp0$(Split-Path -Leaf $StateFile)`" 2>nul"
    Set-Content -LiteralPath $RestoreCmd -Value $lines -Encoding Default
    if (-not (Test-Path -LiteralPath $RunOnceKey)) { New-Item -Path $RunOnceKey -Force | Out-Null }
    Set-ItemProperty -LiteralPath $RunOnceKey -Name $RunOnceName -Value "cmd.exe /c `"$RestoreCmd`""
}

function Complete {
    param([bool] $Ok, [string] $Message)
    if (-not $Quiet) { if ($Ok) { Write-Host $Message } else { Write-Warning $Message } }
    if ($PassThru) { [pscustomobject]@{ Ok = $Ok; Message = $Message } }
}

# Run -Body with the state lock held.
function Invoke-Locked {
    param([scriptblock] $Body)
    $m = [System.Threading.Mutex]::new($false, 'Local\WindowsToolsPcAwake')
    $got = $false
    try {
        try { $got = $m.WaitOne(30000) } catch [System.Threading.AbandonedMutexException] { $got = $true }
        if (-not $got) { throw 'another Set-PcAwake.ps1 is busy' }
        & $Body
    } finally {
        if ($got) { $m.ReleaseMutex() }
        $m.Dispose()
    }
}

if ($Watch) {
    $w = [System.Threading.Mutex]::new($false, 'Local\WindowsToolsPcAwakeWatcher')
    $mine = $false
    try { $mine = $w.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $mine = $true }
    if (-not $mine) { $w.Dispose(); return }
    try {
        Add-Type -Namespace WindowsTools -Name Power -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint f);'
        # ES_CONTINUOUS | ES_SYSTEM_REQUIRED; ends with this process.
        [void][WindowsTools.Power]::SetThreadExecutionState([uint32]2147483649)
    } catch { Write-AwakeLog "stay-awake request failed: $($_.Exception.Message)" }
    $script:watching = $true
    while ($script:watching) {
        try {
            Invoke-Locked {
                $st = Read-State
                $live = @($st.holders | Where-Object { Test-HolderAlive $_ })
                if ($live.Count) {
                    if ($live.Count -ne @($st.holders).Count) { $st.holders = $live; Write-State $st }
                } else {
                    Restore-Plan $st
                    $script:watching = $false
                    $w.ReleaseMutex()   # inside the lock, so the next hold's watcher can take over
                }
            }
        } catch { Write-AwakeLog "watcher: $($_.Exception.Message)" }
        if ($script:watching) { Start-Sleep -Seconds 5 }
    }
    $w.Dispose()
    return
}

if ($Hold -or $Release -or $Toggle -or $Restore) {
    try {
        Invoke-Locked {
            $st = Read-State
            $turnOn = $Hold -or ($Toggle -and -not @($st.holders | Where-Object { [int]$_.pid -eq $ManualPid }).Count)
            $st.holders = @($st.holders | Where-Object {
                    -not $Restore -and (Test-HolderAlive $_) -and -not ($HolderPid -and [int]$_.pid -eq $HolderPid)
                })
            if (-not $turnOn) {
                if ($st.holders.Count) {
                    Write-State $st
                    return (Complete $true "still kept awake for $(Format-Holders $st.holders).")
                }
                $had = [bool]$st.saved
                Restore-Plan $st
                return (Complete $true $(if ($had) { 'lid close and idle sleep settings are back as they were.' } else { 'nothing to put back.' }))
            }

            $holder = if ($Toggle) { [pscustomobject]@{ pid = $ManualPid; name = 'toggled by hand'; startTicks = 0L } }
            else { New-Holder -HolderPid $HolderPid -Name $HolderName }
            if (-not $holder) { return (Complete $false "holder pid $HolderPid is not running; sleep settings left as they are.") }
            $st.holders = @($st.holders) + $holder

            $scheme = Get-ActiveScheme
            # Plan switched since the last hold: put the old one back first.
            if ($st.saved -and $st.scheme -ne $scheme) {
                $keep = $st.holders
                Restore-Plan $st
                $st = [pscustomobject]@{ scheme = ''; saved = $null; holders = $keep }
            }
            $now = Get-PlanValues $scheme
            $saved = [ordered]@{}
            foreach ($v in $now.PSObject.Properties) {
                # 0 with an older saved value = still ours (a hold that is running, or never restored).
                $saved[$v.Name] = if ($v.Value -eq 0 -and $st.saved) { [long]$st.saved.($v.Name) } else { [long]$v.Value }
            }
            $st.scheme = $scheme
            $st.saved = [pscustomobject]$saved
            # Saved, with the watcher and the sign-in restore in place, before anything changes.
            Write-State $st
            Register-RestoreAtSignIn $st
            # A second watcher sees the first one's mutex and ends.
            Start-HiddenScript -Path $PSCommandPath -Arguments '-Watch -Quiet'
            try {
                foreach ($v in $now.PSObject.Properties) {
                    if ($v.Value -ne 0) {
                        $a = Get-SetArgs $scheme $v.Name 0
                        [void](Invoke-PowerCfg @a)
                    }
                }
                Update-ActivePlan $scheme
            } catch {
                # No half-applied hold, unless another holder relies on it.
                if ($st.holders.Count -eq 1) { try { Restore-Plan $st } catch {} }
                throw
            }
            Write-AwakeLog "held by $(Format-Holders $st.holders); saved $($st.saved | ConvertTo-Json -Compress)"
            Complete $true ('no sleep on lid close or when idle (battery and plugged in) ' + $(if ($Toggle) { 'until you toggle it off or the PC restarts.' } else { 'while this runs.' }))
        }
    } catch {
        Write-AwakeLog "failed: $($_.Exception.Message)"
        Complete $false "failed ($($_.Exception.Message))."
    }
    return
}

# Status
$st = Read-State
$live = @($st.holders | Where-Object { Test-HolderAlive $_ })
$now = Get-PlanValues (Get-ActiveScheme)
$lid = @('Do nothing', 'Sleep', 'Hibernate', 'Shut down')
$idle = { param($s) if ($s) { "$([math]::Round($s / 60, 1)) min" } else { 'Never' } }
Write-Host "Lid close:   plugged in $($lid[$now.lidAC]), battery $($lid[$now.lidDC])"
Write-Host "Sleep after: plugged in $(& $idle $now.idleAC), battery $(& $idle $now.idleDC)"
Write-Host "Holders:     $(if ($live) { Format-Holders $live } else { 'none' })"
if ($st.saved) { Write-Host "To put back: lid $($lid[$st.saved.lidAC]) / $($lid[$st.saved.lidDC]), sleep after $(& $idle $st.saved.idleAC) / $(& $idle $st.saved.idleDC) (plugged in / battery)" }
