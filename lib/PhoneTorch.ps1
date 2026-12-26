# Switch the iPhone's torch on for a short while, also while it is locked. Dot-sourced; PowerShell 7.
# README.md, "iPhone torch".
#
#   . <windows_tools>\lib\PhoneTorch.ps1
#   $ok = Invoke-PhoneTorch -Log { param($m) Write-Host $m }
#
# Same way in as PhoneWifiReset.ps1: this PC's Bluetooth goes off and on, the iPhone's automation for that
# disconnect runs the shortcut 'Toggle Wifi, Flash', which asks http://togglehost-pc.local:18769/wifi-reset. The
# answer 'torch' (once) makes it light the torch; it switches it off again by itself.
#
# The same disconnect runs 'Save Hotspot Hold', which saves whatever it gets from hotspotholder-pc.local:18770
# as the phone's hotspot hold. So it gets the current value here (Set-HotspotHold.ps1's value file); with none
# known, nobody answers and the phone keeps what it has.

. (Join-Path $PSScriptRoot 'PhoneBluetooth.ps1')
. (Join-Path $PSScriptRoot 'LocalNames.ps1')

# Returns $true when the phone was told to light its torch; -Log gets each line, the last one says why not.
# Waits only -LockWaitSec for the phone's Bluetooth: a Wi-Fi reset or hold delivery matters more.
function Invoke-PhoneTorch {
    param(
        [scriptblock] $Log = { param($Message) Write-Host "Phone torch: $Message" },
        [string] $PhoneName = $env:WINDOWS_TOOLS_PHONE_NAME,
        [int] $AskTimeoutSec = 25,
        [int] $LockWaitSec = 5,
        [string] $HoldFile = (Join-Path $env:TEMP 'windows-tools-hotspot-hold.txt'),
        # For tests: other ports, and no Bluetooth (something else plays the phone).
        [int] $Port = 18769,
        [int] $HoldPort = 18770,
        [switch] $NoBluetooth
    )
    $getHold = {
        try { $v = [IO.File]::ReadAllText($HoldFile).Trim() } catch { $v = '' }
        if ($v -match '^(0|\d{12})$') { $v } else { '' }
    }
    $lock = $null; $ask = $null; $hold = $null; $names = $null; $bt = $null
    try {
        if (-not $NoBluetooth) {
            $lock = Enter-PhoneBluetooth -WaitSec $LockWaitSec
            if (-not $lock) { & $Log "a Wi-Fi reset or hold delivery is using the iPhone's Bluetooth connection - skipped."; return $false }
            $why = Connect-Iphone -PhoneName $PhoneName
            if ($why) { & $Log "no Bluetooth connection to the iPhone: $why."; return $false }
            Start-Sleep -Seconds 1   # let the phone register the connection; it lasts about 6 s
        }
        $ask = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Any, $Port)
        try { $ask.Start() } catch { $ask = $null; & $Log "port $Port is in use on this PC - not started."; return $false }
        if (& $getHold) {
            $hold = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Any, $HoldPort)
            try { $hold.Start() } catch { $hold = $null }
        }
        $names = Open-LocalNames -Names (@($script:ToggleHostNames) + @(if ($hold) { $script:HoldHostName }))
        if (-not $NoBluetooth) { $bt = Start-BluetoothRestart }
        $start = [DateTime]::UtcNow
        $told = $null; $saved = $false; $btChecked = $false
        while ($true) {
            Invoke-LocalNameReplies $names
            while ($ask.Pending()) {
                $c = $ask.AcceptTcpClient()
                try {
                    $yes = ((Read-HttpRequestLine $c) -match '^GET /wifi-reset(\?\S*)? HTTP/' -and -not $told)
                    Send-HttpText $c $(if ($yes) { 'torch' } else { 'no' })
                    if ($yes) {
                        $told = [DateTime]::UtcNow
                        & $Log ("the phone asked after {0:0} s - its torch goes on now." -f ($told - $start).TotalSeconds)
                    }
                } catch {} finally { $c.Dispose() }
            }
            while ($hold -and $hold.Pending()) {
                $c = $hold.AcceptTcpClient()
                try {
                    $line = Read-HttpRequestLine $c
                    $v = & $getHold   # read again: it can change meanwhile
                    if ($line -match '^GET /hold HTTP/' -and $v) { Send-HttpText $c $v }
                    elseif ($line -match '^GET /saved/') { Send-HttpText $c 'ok'; $saved = $true }
                    # Anything else: no answer. The shortcut would save an error text.
                } catch {} finally { $c.Dispose() }
            }
            $now = [DateTime]::UtcNow
            if ($bt -and -not $btChecked -and $bt.HasExited) {
                $btChecked = $true
                if ($bt.ExitCode -ne 0) { & $Log "$($bt.StandardOutput.ReadToEnd().Trim())."; if (-not $told) { return $false } }
            }
            # After the torch: until Bluetooth is back on, and a little for the other shortcut.
            if ($told -and (-not $bt -or $btChecked) -and (-not $hold -or $saved -or ($now - $told).TotalSeconds -ge 8)) { return $true }
            if (-not $told -and ($now - $start).TotalSeconds -ge $AskTimeoutSec) {
                & $Log "the phone did not ask within $AskTimeoutSec s$(if (Test-LocalNameAnswered $names $script:ToggleHostNames) { ' (it did look the name up)' }). iOS skips the automation for 2 minutes after a run that did not finish."
                return $false
            }
            Start-Sleep -Milliseconds 100
        }
    } catch {
        & $Log "$($_.Exception.Message)"
        return $false
    } finally {
        if ($ask) { $ask.Stop() }
        if ($hold) { $hold.Stop() }
        Close-LocalNames $names
        # Bluetooth back on before the next script gets its turn.
        if ($bt -and -not $bt.HasExited) { [void]$bt.WaitForExit(20000) }
        Exit-PhoneBluetooth $lock
    }
}
