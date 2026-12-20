#Requires -Version 5.1
<#
.SYNOPSIS
  Let Windows keep Wi-Fi connected while a wired connection (the iPhone's USB tether) is up: on if it is
  off, off if it is on.

.DESCRIPTION
  By default Windows drops an automatically joined Wi-Fi, once its traffic is low, when a wired connection
  is up. On = the policy value fMinimizeConnections = 0; off = the value removed (Windows' default).
  Permanent and machine-wide until toggled back. Each change asks for admin rights (UAC).
  It does not turn Wi-Fi on or join a network.

  By hand: right-click > Run with PowerShell.

.PARAMETER Status
  Only show the current setting and connections; changes nothing.

.PARAMETER NoWait
  No "Press Enter to close".
#>
param([switch] $Status, [switch] $NoWait)

$ErrorActionPreference = 'Stop'
$Key = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WcmSvc\GroupPolicy'
$Name = 'fMinimizeConnections'

# The policy value, or $null when it is not set.
function Get-PolicyValue {
    $p = Get-ItemProperty -LiteralPath $Key -Name $Name -ErrorAction SilentlyContinue
    if ($p) { $p.$Name }
}

function Show-Setting {
    $v = Get-PolicyValue
    $text = if ($null -eq $v) { 'OFF (not set: Windows may drop Wi-Fi)' }
    elseif ($v -eq 0) { 'ON (Wi-Fi may stay connected)' }
    else { "OFF (value $v)" }
    Write-Host "Keep Wi-Fi with a wired connection: $text"
    Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object Status -ne 'Not Present' |
        Format-Table Name, Status, InterfaceDescription -AutoSize | Out-String | Write-Host
}

$failed = $false
try {
    if (-not $Status) {
        $turnOn = (Get-PolicyValue) -ne 0
        $change = if ($turnOn) {
            "if (-not (Test-Path '$Key')) { [void](New-Item '$Key' -Force) }; " +
            "[void](New-ItemProperty '$Key' -Name $Name -Value 0 -PropertyType DWord -Force)"
        }
        else { "Remove-ItemProperty '$Key' -Name $Name" }

        # A fixed command, not this file: an elevated process may not see a mapped or cloud drive.
        $command = "`$ErrorActionPreference = 'Stop'; try { $change; exit 0 } catch { exit 1 }"
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
        Write-Host 'Asking for admin rights (UAC)...'
        $p = Start-Process -FilePath (Get-Process -Id $PID).Path -Verb RunAs -Wait -PassThru -WindowStyle Hidden `
            -ArgumentList '-NoProfile', '-EncodedCommand', $encoded
        if ($p.ExitCode -ne 0 -or ((Get-PolicyValue) -eq 0) -ne $turnOn) { throw 'The setting did not change.' }
        Write-Host 'Changed. If Windows does not follow it yet, restart the PC.'
    }
}
catch {
    $failed = $true
    Write-Warning $_.Exception.Message
}
Show-Setting
if (-not $NoWait) { [void](Read-Host 'Press Enter to close') }
if ($failed) { exit 1 }
