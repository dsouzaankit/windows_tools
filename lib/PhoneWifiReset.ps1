# Have the iPhone switch its Wi-Fi off and on, for a phone that others on the same Wi-Fi cannot reach any more
# (seen on the EDNA router). Dot-sourced; PowerShell 7. README.md, "iPhone Wi-Fi reset".
#
#   . <windows_tools>\lib\PhoneWifiReset.ps1
#   $ok = Invoke-PhoneWifiReset -PhoneHost 192.168.10.39 -TestBack { <$true when the phone is reachable again> }
#
# The PC cannot switch an iPhone's Wi-Fi. It switches its own Bluetooth off and on (Restart-PcBluetooth.ps1);
# the iPhone's automation for that disconnect runs the shortcut 'Reset WiFi', which first asks this PC
# (http://wifiresetter-pc.local:18769/wifi-reset, LocalNames.ps1; this PC's own .local name works too) and
# goes on only when the answer is 'yes'. The PC listens there only during a reset, says 'yes' once, and only
# to the phone's address. So any other Bluetooth disconnect (out of range, PC asleep) resets nothing.

. (Join-Path $PSScriptRoot 'PhoneBluetooth.ps1')
. (Join-Path $PSScriptRoot 'LocalNames.ps1')

# Is the iPhone paired and connected? Paired but not connected: connect to it from
# here. If that fails: -OnRestart, then restart this PC's Bluetooth once and try again until -ReconnectSec.
# Pairing itself has to be confirmed on the phone. -PairedOnly (companion start): no connecting. Its end could
# start the iPhone's automations with nobody answering, and iOS can then skip them for 2 minutes.
# Nothing here may log. Message: one line of text.
function Confirm-PhoneBluetooth {
    param([string] $PhoneName = $env:WINDOWS_TOOLS_PHONE_NAME, [int] $ReconnectSec = 20, [scriptblock] $OnRestart = $null, [switch] $PairedOnly)
    $PhoneName = $PhoneName.Trim()
    $result = [pscustomobject]@{ Ok = $false; Name = ''; New = $false; Message = '' }
    $phones = @(Get-BluetoothIphone -PhoneName $PhoneName)
    if ($phones.Count) {
        $result.Ok = $true; $result.Name = $phones[0]; $result.Message = "$($phones[0]) is connected."
        return $result
    }
    $paired = @(Get-BluetoothIphone -Paired -PhoneName $PhoneName)
    foreach ($try in 1..2) {   # Windows' list can lack the phone for a moment
        if ($paired.Count) { break }
        Start-Sleep -Seconds 1
        $paired = @(Get-BluetoothIphone -Paired -PhoneName $PhoneName)
    }
    if (-not $paired.Count) {
        $what = 'no iPhone is paired with this PC'
        if ($PhoneName) {
            $what = "'$PhoneName' is not paired with this PC"
            $others = @(Get-BluetoothIphone -Paired -PhoneName '')
            if ($others.Count) {
                $result.Message = "$what, but '$($others -join "', '")' is. Renamed? Then change the phone name in the settings."
                return $result
            }
        }
        $result.Message = "$what. Pair it: Phone Link > iPhone, and confirm on the phone."
        return $result
    }
    if ($PairedOnly) {
        $result.Ok = $true; $result.Name = $paired[0]
        $result.Message = "$($paired[0]) is paired; this PC connects to it when needed."
        return $result
    }
    $result.New = $true
    if (-not (Connect-Iphone -PhoneName $PhoneName)) {
        $result.Ok = $true; $result.Name = $paired[0]
        $result.Message = "$($paired[0]) is connected (this PC started the connection)."
        return $result
    }
    if ($OnRestart) { & $OnRestart }
    $bt = Start-BluetoothRestart
    if ($bt.WaitForExit(40000) -and $bt.ExitCode -ne 0) {
        $result.Message = "$($paired[0]) is paired but not connected: $($bt.StandardOutput.ReadToEnd().Trim())."
        return $result
    }
    $until = [DateTime]::UtcNow.AddSeconds($ReconnectSec)
    while ([DateTime]::UtcNow -lt $until) {
        $phones = @(Get-BluetoothIphone -PhoneName $PhoneName)
        if ($phones.Count) {
            $result.Ok = $true; $result.Name = $phones[0]
            $result.Message = "$($phones[0]) is connected, after restarting this PC's Bluetooth."
            return $result
        }
        $left = [int][Math]::Ceiling(($until - [DateTime]::UtcNow).TotalSeconds)
        if ($left -gt 0 -and -not (Connect-Iphone -TimeoutSec $left -PhoneName $PhoneName)) {
            $result.Ok = $true; $result.Name = $paired[0]
            $result.Message = "$($paired[0]) is connected, after restarting this PC's Bluetooth."
            return $result
        }
        Start-Sleep -Seconds 1
    }
    $result.Message = "$($paired[0]) is paired but did not connect. Is it near, with Bluetooth on? On the phone: Settings > Bluetooth > tap this PC."
    return $result
}

# Answer the requests waiting on -Listener. 'yes' only for GET /wifi-reset from -PhoneHost, and only while
# -Allow. Returns $true when a 'yes' went out.
function Invoke-PhoneWifiResetReplies {
    param([System.Net.Sockets.TcpListener] $Listener, [string] $PhoneHost, [bool] $Allow, [scriptblock] $Log)
    $said = $false
    while ($Listener.Pending()) {
        $client = $Listener.AcceptTcpClient()
        try {
            $client.ReceiveTimeout = 1500
            $client.SendTimeout = 1500
            $from = $client.Client.RemoteEndPoint.Address.ToString()
            $stream = $client.GetStream()
            $buf = [byte[]]::new(2048)
            $n = $stream.Read($buf, 0, $buf.Length)
            $line = ([Text.Encoding]::ASCII.GetString($buf, 0, $n) -split "`r?`n")[0]
            $yes = ($Allow -and -not $said -and $from -eq $PhoneHost -and $line -match '^GET /wifi-reset(\?\S*)? HTTP/')
            $body = if ($yes) { 'yes' } else { 'no' }
            $bytes = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: text/plain`r`nContent-Length: $($body.Length)`r`nCache-Control: no-store`r`nConnection: close`r`n`r`n$body")
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush()
            if ($yes) { $said = $true }
            elseif ($line -match '/wifi-reset') { & $Log "$from asked, answered no." }
        } catch {} finally { $client.Dispose() }
    }
    return $said
}

# Have the phone at -PhoneHost reset its Wi-Fi, then wait until -TestBack returns $true (asked from 8 s after
# the phone starts, up to -BackTimeoutSec). Returns $true then, else $false; -Log gets each line, the last one
# says why not. -Name / -Port: what the shortcut asks. -PhoneName: PhoneBluetooth.ps1.
# Not on the iPhone's own hotspot: there it could drop the hotspot.
function Invoke-PhoneWifiReset {
    param(
        [Parameter(Mandatory)][string] $PhoneHost,
        [Parameter(Mandatory)][scriptblock] $TestBack,
        [scriptblock] $Log = { param($Message) Write-Host "Phone Wi-Fi reset: $Message" },
        [string] $PhoneName = $env:WINDOWS_TOOLS_PHONE_NAME,
        [string] $Name = 'wifiresetter-pc.local',
        [int] $Port = 18769,
        [int] $AskTimeoutSec = 45,
        [int] $BackTimeoutSec = 60
    )
    $wait = @{ Waited = $false }
    $lock = Enter-PhoneBluetooth -WaitSec 180 -OnWait {
        $wait.Waited = $true
        & $Log "another script is using the iPhone's Bluetooth connection (hotspot hold or Wi-Fi reset) - waiting for it."
    }
    if (-not $lock) {
        & $Log "another script still uses the iPhone's Bluetooth connection after 3 minutes - not started. Try again, or turn the phone's Wi-Fi off and on by hand."
        return $false
    }
    try {
        # The other script may have been a reset too.
        if ($wait.Waited -and (& $TestBack)) { & $Log 'the phone is reachable again.'; return $true }
        return (Invoke-PhoneWifiResetTurn @PSBoundParameters)
    } finally { Exit-PhoneBluetooth $lock }
}

# Invoke-PhoneWifiReset once it has the Bluetooth connection to itself.
function Invoke-PhoneWifiResetTurn {
    param(
        [string] $PhoneHost,
        [scriptblock] $TestBack,
        [scriptblock] $Log = { param($Message) Write-Host "Phone Wi-Fi reset: $Message" },
        [string] $PhoneName = $env:WINDOWS_TOOLS_PHONE_NAME,
        [string] $Name = 'wifiresetter-pc.local',
        [int] $Port = 18769,
        [int] $AskTimeoutSec = 45,
        [int] $BackTimeoutSec = 60
    )
    $bt = Confirm-PhoneBluetooth -PhoneName $PhoneName -ReconnectSec 30 -OnRestart {
        & $Log "the iPhone is paired, but this PC could not connect to it by Bluetooth - restarting this PC's Bluetooth so it reconnects."
    }
    if (-not $bt.Ok) {
        & $Log "$($bt.Message) Or turn the phone's Wi-Fi off and on by hand, then try again."
        return $false
    }
    if ($bt.New) { Start-Sleep -Seconds 1 }   # let the phone register the connection; it lasts about 6 s
    $phone = $bt.Name
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Any, $Port)
    try { $listener.Start() } catch {
        & $Log "port $($Port) is in use on this PC - not started."
        return $false
    }
    # Without it the PC's own .local name still works.
    $names = $null
    try { $names = Open-LocalNames -Names $Name -Peer $PhoneHost } catch { & $Log "cannot answer to $Name ($($_.Exception.Message))." }
    try {
        & $Log "switching this PC's Bluetooth off and on, so '$phone' runs its Reset WiFi shortcut."
        $bt = Start-BluetoothRestart
        $start = [DateTime]::UtcNow
        $asked = $null
        $btChecked = $false
        while ($true) {
            $now = [DateTime]::UtcNow
            Invoke-LocalNameReplies $names
            if (Invoke-PhoneWifiResetReplies -Listener $listener -PhoneHost $PhoneHost -Allow ($null -eq $asked) -Log $Log) {
                $asked = [DateTime]::UtcNow
                & $Log ("the phone asked after {0:0} s - its Wi-Fi goes off and on now." -f ($asked - $start).TotalSeconds)
            }
            if (-not $btChecked -and $bt.HasExited) {
                $btChecked = $true
                if ($bt.ExitCode -ne 0) {
                    & $Log "$($bt.StandardOutput.ReadToEnd().Trim())."
                    if ($null -eq $asked) { return $false }
                }
            }
            if ($null -eq $asked) {
                if (($now - $start).TotalSeconds -ge $AskTimeoutSec) {
                    & $Log "the phone did not ask within $AskTimeoutSec s. Check its Bluetooth automation, and that Reset WiFi asks http://$($Name):$($Port)/wifi-reset$(if ($names -and $names.Answered[$Name]) { ' (it did look that name up)' }). iOS also skips the automation for 2 minutes after a run that failed: try again then, or turn the phone's Wi-Fi off and on by hand."
                    return $false
                }
            } elseif (($now - $asked).TotalSeconds -ge 8) {
                # Before that the Wi-Fi may not be off yet.
                if (& $TestBack) {
                    & $Log ("the phone is reachable again ({0:0} s in all)." -f ([DateTime]::UtcNow - $start).TotalSeconds)
                    return $true
                }
                if (($now - $asked).TotalSeconds -ge $BackTimeoutSec) {
                    & $Log "the phone is not back at $PhoneHost after $BackTimeoutSec s."
                    return $false
                }
            }
            Start-Sleep -Milliseconds 200
        }
    } finally { $listener.Stop(); Close-LocalNames $names }
}
