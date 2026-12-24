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

  The same disconnect also starts the shortcut 'Reset WiFi' of ios_3d_loop_segments, which asks
  wifiresetter-pc.local:18769 first: it gets 'no' here, so it resets nothing and shows no error.

  The phone is found by its name in this PC's Bluetooth list: $env:WINDOWS_TOOLS_PHONE_NAME, else any device
  with 'iPhone' in its name. Windows has no device type for a paired iPhone.

  Exit codes: 0 saved on the phone, 1 error, 2 no iPhone connected by Bluetooth, 3 the phone did not ask,
  4 it asked, but reported no saved value or another one. The reason is on stderr.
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
$HoldName = 'hotspotholder-pc.local'
$ResetName = 'wifiresetter-pc.local'

function Stop-With {
    param([int] $Code, [string] $Why)
    [Console]::Error.WriteLine($Why)
    exit $Code
}

# Straight and curly apostrophes count as the same.
function Test-PhoneName {
    param([string] $Name)
    $want = ([string]$env:WINDOWS_TOOLS_PHONE_NAME).Trim() -replace "[\u2018\u2019]", "'"
    if (-not $want) { return $Name -match 'iPhone' }
    return ($Name.Trim() -replace "[\u2018\u2019]", "'") -eq $want
}

function Test-IphoneOnBluetooth {
    $key = '{83DA6326-97A6-4088-9453-A1923F573B29} 15'   # DEVPKEY_Device_IsConnected
    foreach ($d in @(Get-PnpDevice -Class Bluetooth -PresentOnly -ErrorAction SilentlyContinue)) {
        if ($d.InstanceId -notmatch '^BTH(ENUM|LE)\\DEV_' -or -not (Test-PhoneName $d.FriendlyName)) { continue }
        $p = Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName $key -ErrorAction SilentlyContinue
        if ($p -and $p.Data -eq $true) { return $true }
    }
    return $false
}

# In its own process, so Bluetooth comes back on even if this one is stopped.
function Start-BluetoothRestart {
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    foreach ($a in @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot 'Restart-PcBluetooth.ps1'))) { [void]$psi.ArgumentList.Add($a) }
    # PowerShell 7's module path breaks Windows PowerShell's own modules.
    [void]$psi.Environment.Remove('PSModulePath')
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    [System.Diagnostics.Process]::Start($psi)
}

# The request lines waiting on -Listener, each answered with what -Answer returns for it.
function Invoke-Requests {
    param([System.Net.Sockets.TcpListener] $Listener, [scriptblock] $Answer)
    while ($Listener -and $Listener.Pending()) {
        $c = $Listener.AcceptTcpClient()
        try {
            $c.ReceiveTimeout = 1500
            $c.SendTimeout = 1500
            $s = $c.GetStream()
            $buf = [byte[]]::new(2048)
            $n = $s.Read($buf, 0, $buf.Length)
            $line = ([Text.Encoding]::ASCII.GetString($buf, 0, $n) -split "`r?`n")[0]
            $body = [string](& $Answer $line)
            $status = if ($body) { '200 OK' } else { '404 Not Found' }
            $b = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $status`r`nContent-Type: text/plain`r`nContent-Length: $($body.Length)`r`nCache-Control: no-store`r`nConnection: close`r`n`r`n$body")
            $s.Write($b, 0, $b.Length)
            $s.Flush()
        } catch {} finally { $c.Dispose() }
    }
}

if (-not $NoBluetooth -and -not (Test-IphoneOnBluetooth)) { Stop-With 2 "$(if ($env:WINDOWS_TOOLS_PHONE_NAME) { "'$($env:WINDOWS_TOOLS_PHONE_NAME)' is not" } else { 'no iPhone' }) connected by Bluetooth" }

$x = @{ Asked = $null; Saved = $null; ResetAsked = $false }
$hold = $null; $reset = $null; $names = $null; $bt = $null
try {
    $hold = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Any, $Port)
    $hold.Start()
    # In use = a Wi-Fi reset is running; that script then answers for itself.
    $reset = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Any, $ResetPort)
    try { $reset.Start() } catch { $reset = $null; $x.ResetAsked = $true }
    $names = Open-LocalNames -Names $(if ($reset) { $HoldName, $ResetName } else { , $HoldName })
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
    Stop-With 3 "the phone did not ask within $AskSeconds s$(if ($names.Answered[$HoldName]) { ' (it did look the name up)' })"
} catch {
    Stop-With 1 $_.Exception.Message
} finally {
    if ($hold) { $hold.Stop() }
    if ($reset) { $reset.Stop() }
    Close-LocalNames $names
}
