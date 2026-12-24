# The iPhone's Bluetooth connection to this PC: is it paired / connected, connect it, switch this PC's Bluetooth
# off and on. Dot-sourced by Set-HotspotHold.ps1, Send-HoldByBluetooth.ps1 and PhoneWifiReset.ps1. Looking takes
# 2 to 3 s. The phone is found by name: -PhoneName, default $env:WINDOWS_TOOLS_PHONE_NAME; empty = any device
# with 'iPhone' in its name.

# Straight and curly apostrophes count as the same.
function Test-PhoneName {
    param([string] $Name, [string] $PhoneName = $env:WINDOWS_TOOLS_PHONE_NAME)
    $want = $PhoneName.Trim() -replace "[\u2018\u2019]", "'"
    if (-not $want) { return $Name -match 'iPhone' }
    return ($Name.Trim() -replace "[\u2018\u2019]", "'") -eq $want
}

# Names of the iPhones connected to this PC by Bluetooth now (-Paired: also those not connected).
function Get-BluetoothIphone {
    param([switch] $Paired, [string] $PhoneName = $env:WINDOWS_TOOLS_PHONE_NAME)
    $key = '{83DA6326-97A6-4088-9453-A1923F573B29} 15'   # DEVPKEY_Device_IsConnected
    $names = foreach ($d in @(Get-PnpDevice -Class Bluetooth -PresentOnly -ErrorAction SilentlyContinue)) {
        if ($d.InstanceId -notmatch '^BTH(ENUM|LE)\\DEV_' -or -not (Test-PhoneName $d.FriendlyName $PhoneName)) { continue }
        if ($Paired) { [string]$d.FriendlyName; continue }
        $p = Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName $key -ErrorAction SilentlyContinue
        if ($p -and $p.Data -eq $true) { [string]$d.FriendlyName }
    }
    return @($names | Select-Object -Unique)
}

function Test-IphoneOnBluetooth {
    return @(Get-BluetoothIphone).Count -gt 0
}

# The paired iPhone's Bluetooth address, connected or not. '' = not paired.
function Get-IphoneAddress {
    param([string] $PhoneName = $env:WINDOWS_TOOLS_PHONE_NAME)
    foreach ($try in 1..3) {   # Windows' list can lack the phone for a moment
        foreach ($d in @(Get-PnpDevice -Class Bluetooth -PresentOnly -ErrorAction SilentlyContinue)) {
            if (-not (Test-PhoneName $d.FriendlyName $PhoneName)) { continue }
            $m = [regex]::Match($d.InstanceId, '^BTHENUM\\DEV_([0-9A-F]{12})')
            if ($m.Success) { return $m.Groups[1].Value }
        }
        Start-Sleep -Seconds 1
    }
    return ''
}

# Connect to the paired iPhone from this PC (Connect-PhoneBluetooth.ps1). Returns '' when connected, else why
# not. The iPhone ends the connection after about 6 s, which can start its Bluetooth
# automation: connect only right before a delivery or a Wi-Fi reset.
function Connect-Iphone {
    param([int] $TimeoutSec = 20, [string] $PhoneName = $env:WINDOWS_TOOLS_PHONE_NAME)
    $address = Get-IphoneAddress -PhoneName $PhoneName
    if (-not $address) { return 'not paired with this PC' }
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    foreach ($a in @('-MTA', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot 'Connect-PhoneBluetooth.ps1'), '-Address', $address)) { [void]$psi.ArgumentList.Add($a) }
    # PowerShell 7's module path breaks Windows PowerShell's own modules.
    [void]$psi.Environment.Remove('PSModulePath')
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $line = $p.StandardOutput.ReadLineAsync()
    if (-not $line.Wait($TimeoutSec * 1000)) { try { $p.Kill() } catch {}; return "no connection within $TimeoutSec s" }
    if ($line.Result -eq 'connected') { return '' }
    if ($line.Result) { return $line.Result }
    return 'the connection could not be started'
}

# This PC's Bluetooth off and on (Restart-PcBluetooth.ps1). In its own process, so Bluetooth comes back on even if this one is stopped.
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
