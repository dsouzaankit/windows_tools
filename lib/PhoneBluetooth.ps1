# Is the iPhone connected to this PC by Bluetooth? Shared by Set-HotspotHold.ps1 and Send-HoldByBluetooth.ps1
# (dot-sourced). Takes 2 to 3 s. The phone is found by name: $env:WINDOWS_TOOLS_PHONE_NAME, else any device
# with 'iPhone' in its name.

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
