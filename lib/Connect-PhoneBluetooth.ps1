<#
.SYNOPSIS
  Connect this PC to a paired iPhone by Bluetooth for about 6 seconds.

.DESCRIPTION
  An iPhone does not always reconnect to a paired PC by itself. This opens a connection to its message
  service (MAP, the one Phone Link uses) and leaves it open; nothing is read or sent. The iPhone closes it
  after about 6 s. That is enough to switch this PC's Bluetooth off meanwhile, which the iPhone sees as a
  disconnect.
  Used through PhoneBluetooth.ps1 (Connect-Iphone).

  Needs Windows PowerShell 5.1 (powershell.exe -MTA): PowerShell 7 cannot load the Windows Bluetooth API,
  and without -MTA the calls sometimes hang.
  Writes one line: 'connected', or why not (exit code 1). After 'connected' it runs until the connection
  is lost, 30 s at most.
#>
[CmdletBinding()]
param(
    # The phone's Bluetooth address, 12 hex digits.
    [Parameter(Mandatory)][ValidatePattern('^[0-9A-Fa-f]{12}$')][string] $Address
)

$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSVersion.Major -gt 5) { Write-Output 'Run this with powershell.exe (Windows PowerShell 5.1).'; exit 1 }

$socket = $null
try {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $null = [Windows.Devices.Bluetooth.BluetoothDevice, Windows.Devices.Bluetooth, ContentType = WindowsRuntime]
    $null = [Windows.Devices.Bluetooth.Rfcomm.RfcommDeviceServicesResult, Windows.Devices.Bluetooth, ContentType = WindowsRuntime]
    $null = [Windows.Networking.Sockets.StreamSocket, Windows.Networking.Sockets, ContentType = WindowsRuntime]
    $asTasks = @([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 })
    $asTask = $asTasks | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
    $asAction = $asTasks | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncAction' } | Select-Object -First 1

    function Wait-WinRt {
        param($Operation, [type] $Type, [int] $Ms = 12000)
        $task = if ($Type) { $asTask.MakeGenericMethod($Type).Invoke($null, @($Operation)) } else { $asAction.Invoke($null, @($Operation)) }
        if (-not $task.Wait($Ms)) { throw 'the phone did not answer' }
        if ($Type) { return $task.Result }
    }

    $device = Wait-WinRt ([Windows.Devices.Bluetooth.BluetoothDevice]::FromBluetoothAddressAsync([Convert]::ToUInt64($Address, 16))) ([Windows.Devices.Bluetooth.BluetoothDevice])
    if (-not $device) { throw 'not paired with this PC' }
    $map = [guid]'00001132-0000-1000-8000-00805f9b34fb'
    $service = $null
    foreach ($mode in 'Cached', 'Uncached') {
        $found = Wait-WinRt ($device.GetRfcommServicesAsync([Windows.Devices.Bluetooth.BluetoothCacheMode]::$mode)) ([Windows.Devices.Bluetooth.Rfcomm.RfcommDeviceServicesResult])
        $service = $found.Services | Where-Object { $_.ServiceId.Uuid -eq $map } | Select-Object -First 1
        if ($service) { break }
    }
    if (-not $service) { throw "the phone did not answer ($($found.Error))" }
    $socket = [Windows.Networking.Sockets.StreamSocket]::new()
    Wait-WinRt ($socket.ConnectAsync($service.ConnectionHostName, $service.ConnectionServiceName, [Windows.Networking.Sockets.SocketProtectionLevel]::BluetoothEncryptionAllowNullAuthentication))
} catch {
    if ($socket) { $socket.Dispose() }
    Write-Output (([string]$_.Exception.GetBaseException().Message) -replace '\s+', ' ').Trim().TrimEnd('.')
    exit 1
}

Write-Output 'connected'
$clock = [System.Diagnostics.Stopwatch]::StartNew()
try {
    while ([string]$device.ConnectionStatus -eq 'Connected' -and $clock.Elapsed.TotalSeconds -lt 30) { Start-Sleep -Milliseconds 500 }
} finally { $socket.Dispose() }
exit 0
