# The iPhone's Bluetooth connection to this PC: is it paired / connected, connect it, switch this PC's Bluetooth
# off and on. Dot-sourced by Set-HotspotHold.ps1, Send-HoldByBluetooth.ps1, PhoneWifiReset.ps1 and PhoneTorch.ps1.
# Looking takes 2 to 3 s. The phone is found by name: -PhoneName, default $env:WINDOWS_TOOLS_PHONE_NAME; empty = any
# device with 'iPhone' in its name.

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

# Start a script of this folder hidden in Windows PowerShell 5.1 (PowerShell 7 cannot load the Windows Bluetooth
# API) and return the process, its output redirected.
function Start-WindowsPowerShellScript {
    param([string] $Script, [string[]] $Arguments = @(), [switch] $Mta)
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $all = @(if ($Mta) { '-MTA' }) + @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot $Script)) + $Arguments
    foreach ($a in $all) { [void]$psi.ArgumentList.Add($a) }
    # PowerShell 7's module path breaks Windows PowerShell's own modules.
    [void]$psi.Environment.Remove('PSModulePath')
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    [System.Diagnostics.Process]::Start($psi)
}

# Connect to the paired iPhone from this PC (Connect-PhoneBluetooth.ps1). Returns '' when connected, else why
# not. The iPhone ends the connection after about 6 s, which can start its Bluetooth automation: connect only
# right before a delivery, a Wi-Fi reset or the torch. The result is left in %TEMP%\windows-tools-phone-bluetooth.json
# { ok, why }, its time = when (quest_tools' control page shows it).
function Connect-Iphone {
    param([int] $TimeoutSec = 20, [string] $PhoneName = $env:WINDOWS_TOOLS_PHONE_NAME)
    $why = [string](Connect-IphoneOnce -TimeoutSec $TimeoutSec -PhoneName $PhoneName)
    try {
        @{ ok = -not $why; why = $why } | ConvertTo-Json -Compress |
            Set-Content -LiteralPath (Join-Path $env:TEMP 'windows-tools-phone-bluetooth.json') -Encoding utf8 -ErrorAction Stop
    } catch {}
    return $why
}

function Connect-IphoneOnce {
    param([int] $TimeoutSec, [string] $PhoneName)
    $address = Get-IphoneAddress -PhoneName $PhoneName
    if (-not $address) { return 'not paired with this PC' }
    $p = Start-WindowsPowerShellScript 'Connect-PhoneBluetooth.ps1' -Arguments '-Address', $address -Mta
    $line = $p.StandardOutput.ReadLineAsync()
    if (-not $line.Wait($TimeoutSec * 1000)) { try { $p.Kill() } catch {}; return "no connection within $TimeoutSec s" }
    if ($line.Result -eq 'connected') { return '' }
    if ($line.Result) { return $line.Result }
    return 'the connection could not be started'
}

# One user of the iPhone's Bluetooth at a time (hotspot hold delivery, Wi-Fi reset, torch): a second one switching
# Bluetooth off cuts the first one's connection. Wait up to -WaitSec for the turn; -OnWait runs once if it is not
# free. Returns the lock for Exit-PhoneBluetooth, $null = still in use.
function Enter-PhoneBluetooth {
    param([int] $WaitSec, [scriptblock] $OnWait = $null, [string] $LockName = 'Local\WindowsToolsPhoneBluetooth')
    $m = [System.Threading.Mutex]::new($false, $LockName)
    foreach ($ms in 0, ($WaitSec * 1000)) {
        try { if ($m.WaitOne($ms)) { return $m } } catch [System.Threading.AbandonedMutexException] { return $m }
        if ($ms -eq 0 -and $OnWait) { [void](& $OnWait) }
    }
    $m.Dispose()
    return $null
}

function Exit-PhoneBluetooth {
    param($Lock)
    if ($Lock) { try { $Lock.ReleaseMutex() } catch {}; $Lock.Dispose() }
}

# This PC's Bluetooth off and on (Restart-PcBluetooth.ps1). In its own process, so Bluetooth comes back on even
# if this one is stopped.
function Start-BluetoothRestart {
    Start-WindowsPowerShellScript 'Restart-PcBluetooth.ps1'
}
