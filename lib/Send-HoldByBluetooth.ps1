#Requires -Version 7
<#
.SYNOPSIS
  Give the iPhone the current hotspot hold: it fetches the value from this PC and saves it, also while locked.

.DESCRIPTION
  Used by Set-HotspotHold.ps1 -RefreshPhone. This PC's Bluetooth goes off and on (Restart-PcBluetooth.ps1),
  which an iPhone connected to it sees as a disconnect. Its automation for that runs the shortcut
  'Save Hotspot Hold' (README.md), which asks http://hotspotholder-pc.local:18770/hold, saves the answer as
  hotspot_hold.txt, reads the file back and reports it to /saved/<text>. This PC answers to that name and
  port only while this script runs.

  The same disconnect also starts the shortcut 'Toggle Wifi, Flash' (PhoneWifiReset.ps1), which asks
  togglehost-pc.local:18769 first: it gets 'no' here, so it resets nothing and shows no error.

  This PC first connects to the iPhone, which often is paired but not connected (Connect-PhoneBluetooth.ps1).

  The phone is found by its name in this PC's Bluetooth list: $env:WINDOWS_TOOLS_PHONE_NAME, else any device
  with 'iPhone' in its name. Windows has no device type for a paired iPhone.

  Exit codes: 0 saved on the phone, 1 error, 2 no iPhone connected by Bluetooth and none could be, 3 the phone
  did not ask (or a Wi-Fi reset or the torch is using it), 4 it asked, but reported no saved value or
  another one. The reason is on stderr.
#>
param(
    [Parameter(Mandatory)][ValidatePattern('^(0|\d{12})$')][string] $Value,
    [ValidateRange(1, 120)][int] $AskSeconds = 45,
    [ValidateRange(1, 60)][int] $SaveSeconds = 15,
    # For tests: other ports, and no Bluetooth (something else plays the phone).
    [int] $Port = 18770,
    [int] $ResetPort = 18769,
    [switch] $NoBluetooth
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'LocalNames.ps1')
. (Join-Path $PSScriptRoot 'PhoneBluetooth.ps1')

function Stop-With {
    param([int] $Code, [string] $Why)
    [Console]::Error.WriteLine($Why)
    exit $Code
}

# The request lines waiting on -Listener, each answered with what -Answer returns for it.
function Invoke-Requests {
    param([System.Net.Sockets.TcpListener] $Listener, [scriptblock] $Answer)
    while ($Listener -and $Listener.Pending()) {
        $c = $Listener.AcceptTcpClient()
        try {
            $line = Read-HttpRequestLine $c
            $body = [string](& $Answer $line)
            Send-HttpText $c $body $(if ($body) { '200 OK' } else { '404 Not Found' })
        } catch {} finally { $c.Dispose() }
    }
}

if (-not $NoBluetooth) {
    # Kept until this process ends. 3 = Set-HotspotHold.ps1 tries again in 2 minutes.
    $btLock = Enter-PhoneBluetooth -WaitSec 60
    if (-not $btLock) { Stop-With 3 "a Wi-Fi reset or the torch is using the iPhone's Bluetooth connection" }
    # Also when Windows lists it as connected: that connection may be one of these short ones, about to end.
    $why = Connect-Iphone
    if ($why -and -not (Test-IphoneOnBluetooth)) {
        $who = if ($env:WINDOWS_TOOLS_PHONE_NAME) { "'$($env:WINDOWS_TOOLS_PHONE_NAME)' is not" } else { 'no iPhone' }
        Stop-With 2 "$who connected by Bluetooth, and this PC could not connect: $why"
    }
    Start-Sleep -Seconds 1   # let the phone register the connection; it lasts about 6 s
}

$x = @{ Asked = $null; Saved = $null; ResetAsked = $false }
$hold = $null; $reset = $null; $names = $null; $bt = $null
try {
    $hold = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Any, $Port)
    $hold.Start()
    # In use = a Wi-Fi reset or the torch is running; that script then answers for itself.
    $reset = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Any, $ResetPort)
    try { $reset.Start() } catch { $reset = $null; $x.ResetAsked = $true }
    $names = Open-LocalNames -Names $(if ($reset) { @($script:HoldHostName) + $script:ToggleHostNames } else { $script:HoldHostName })
    if (-not $NoBluetooth) { $bt = Start-BluetoothRestart }
    $btChecked = $false
    $start = [datetime]::UtcNow
    $done = $null
    while ($true) {
        Invoke-LocalNameReplies $names
        Invoke-Requests $hold {
            param($line)
            if ($line -match '^GET /hold HTTP/') { if (-not $x.Asked) { $x.Asked = [datetime]::UtcNow }; return $Value }
            if ($line -match '^GET /saved/?(\S*) HTTP/') { $x.Saved = [uri]::UnescapeDataString($Matches[1]).Trim(); return 'ok' }
        }
        Invoke-Requests $reset { param($line) if ($line -match '^GET /wifi-reset') { $x.ResetAsked = $true; return 'no' } }
        $now = [datetime]::UtcNow
        if ($null -ne $x.Saved) {
            # Stay a little for the other shortcut, so it gets its 'no'.
            if (-not $done) { $done = $now }
            if ($x.ResetAsked -or $NoBluetooth -or ($now - $done).TotalSeconds -ge 5) { break }
        } elseif ($x.Asked) {
            if (($now - $x.Asked).TotalSeconds -ge $SaveSeconds) { break }
        } else {
            if ($bt -and -not $btChecked -and $bt.HasExited) {
                $btChecked = $true
                if ($bt.ExitCode -ne 0) { Stop-With 1 $bt.StandardOutput.ReadToEnd().Trim() }
            }
            if (($now - $start).TotalSeconds -ge $AskSeconds) { break }
        }
        Start-Sleep -Milliseconds 200
    }
    if ($x.Saved -eq $Value) { exit 0 }
    if ($null -ne $x.Saved) { Stop-With 4 "the phone saved '$($x.Saved)', not $Value" }
    if ($x.Asked) { Stop-With 4 'the phone asked, but did not report a saved hold' }
    # iOS does not start the automation again for 120 s after a run that did not finish.
    Stop-With 3 "the phone did not ask within $AskSeconds s$(if (Test-LocalNameAnswered $names $script:HoldHostName) { ' (it did look the name up)' })"
} catch {
    Stop-With 1 $_.Exception.Message
} finally {
    if ($hold) { $hold.Stop() }
    if ($reset) { $reset.Stop() }
    Close-LocalNames $names
}
