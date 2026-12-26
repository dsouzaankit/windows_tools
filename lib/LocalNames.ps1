# Answer to extra .local names (mDNS) for a short while, so an iPhone shortcut can use one fixed name for
# whichever PC is asking something of it. Dot-sourced by Send-HoldByBluetooth.ps1, PhoneWifiReset.ps1 and
# PhoneTorch.ps1; PowerShell 7.
#
#   $n = Open-LocalNames -Names 'hotspotholder-pc.local'
#   while (...) { Invoke-LocalNameReplies $n }
#   Close-LocalNames $n
#
# Also here: reading and answering the small HTTP requests those shortcuts then send.
#
# Windows answers for the PC's own name on the same port (5353, shared). Each answer goes out twice:
# straight to the asker (all that reaches a phone during the EDNA fault, where broadcasts to it are lost), and to
# the mDNS group (what an asker that did not ask for a direct answer accepts).

# What the shortcut 'Save Hotspot Hold' asks (port 18770).
$script:HoldHostName = 'hotspotholder-pc.local'

# What the shortcut 'Toggle Wifi, Flash' asks (port 18769). The second is its name until 2026-12-25: still
# answered, so a phone whose shortcut has the old address keeps working.
$script:ToggleHostNames = 'togglehost-pc.local', 'wifiresetter-pc.local'

# Did a phone look up one of the names -Responder answers to (-Names: only these)?
function Test-LocalNameAnswered {
    param($Responder, [string[]] $Names)
    return [bool]($Responder -and @($Names | Where-Object { $Responder.Answered[$_] }).Count)
}

function ConvertTo-AddressNumber {
    param([System.Net.IPAddress] $Address)
    $b = $Address.GetAddressBytes()
    [Array]::Reverse($b)
    [BitConverter]::ToUInt32($b, 0)
}

function Test-SameSubnet {
    param([System.Net.IPAddress] $A, [System.Net.IPAddress] $B, [int] $PrefixLength)
    $mask = [uint32](([uint64][uint32]::MaxValue -shl (32 - $PrefixLength)) -band [uint64][uint32]::MaxValue)
    ((ConvertTo-AddressNumber $A) -band $mask) -eq ((ConvertTo-AddressNumber $B) -band $mask)
}

function ConvertTo-DnsName {
    param([string] $Name)
    $out = [System.Collections.Generic.List[byte]]::new()
    foreach ($l in $Name.Split('.')) {
        $b = [Text.Encoding]::ASCII.GetBytes($l)
        $out.Add([byte]$b.Length)
        $out.AddRange($b)
    }
    $out.Add([byte]0)
    return , $out.ToArray()
}

# Which of -Names the packet asks the address of, or ''.
function Get-DnsQueryName {
    param([byte[]] $Packet, [int] $Length, [string[]] $Names)
    if ($Length -lt 17 -or ($Packet[2] -band 0x80)) { return '' }
    $count = $Packet[4] * 256 + $Packet[5]
    $i = 12
    for ($q = 0; $q -lt $count; $q++) {
        $labels = @()
        while ($true) {
            if ($i -ge $Length) { return '' }
            $n = [int]$Packet[$i]
            if ($n -eq 0) { $i++; break }
            if ($n -ge 0xC0) {
                # Compressed: the rest of the name is at an earlier offset (one jump is enough here).
                if ($i + 1 -ge $Length) { return '' }
                $j = ($n -band 0x3F) * 256 + $Packet[$i + 1]
                while ($j -lt $Length -and $Packet[$j] -gt 0 -and $Packet[$j] -lt 0xC0 -and $j + $Packet[$j] -lt $Length) {
                    $labels += [Text.Encoding]::ASCII.GetString($Packet, $j + 1, $Packet[$j])
                    $j += 1 + $Packet[$j]
                }
                $i += 2
                break
            }
            if ($i + $n -ge $Length) { return '' }
            $labels += [Text.Encoding]::ASCII.GetString($Packet, $i + 1, $n)
            $i += 1 + $n
        }
        if ($i + 4 -gt $Length) { return '' }
        $type = $Packet[$i] * 256 + $Packet[$i + 1]
        $i += 4
        $asked = ($labels -join '.').ToLowerInvariant()
        if ($asked -in $Names -and $type -in 1, 28, 255) { return $asked }
    }
    return ''
}

# An A record, plus an NSEC record saying there is no other (so nobody waits for IPv6).
# -Legacy: for a plain DNS client (not from port 5353), which wants its id and question back.
function New-LocalNameAnswer {
    param([string] $Name, [System.Net.IPAddress] $Address, [byte[]] $Query, [switch] $Legacy)
    $dn = ConvertTo-DnsName $Name
    $p = [System.Collections.Generic.List[byte]]::new()
    $class = if ($Legacy) { [byte]0 } else { [byte]0x80 }   # 0x80: replaces what the asker has cached
    if ($Legacy) { $p.AddRange([byte[]]@($Query[0], $Query[1], 0x84, 0, 0, 1, 0, 1, 0, 0, 0, 0)); $p.AddRange($dn); $p.AddRange([byte[]]@(0, 1, 0, 1)) }
    else { $p.AddRange([byte[]]@(0, 0, 0x84, 0, 0, 0, 0, 1, 0, 0, 0, 1)) }
    $p.AddRange($dn)
    $p.AddRange([byte[]]@(0, 1, $class, 1, 0, 0, 0, 10, 0, 4))   # A, 10 s
    $p.AddRange($Address.GetAddressBytes())
    if (-not $Legacy) {
        $p.AddRange($dn)
        $p.AddRange([byte[]]@(0, 47, $class, 1, 0, 0, 0, 10, 0, ($dn.Length + 3)))
        $p.AddRange($dn)
        $p.AddRange([byte[]]@(0, 1, 0x40))
    }
    return , $p.ToArray()
}

# Start answering on every Wi-Fi and Ethernet address of this PC. Throws when there is none.
# -Peer: answer only this address.
function Open-LocalNames {
    param([string[]] $Names, [string] $Peer = '')
    $group = [System.Net.IPAddress]'224.0.0.251'
    $links = @()
    $any = $null
    try {
        $any = [System.Net.Sockets.Socket]::new('InterNetwork', 'Dgram', 'Udp')
        $any.ExclusiveAddressUse = $false
        $any.SetSocketOption('Socket', 'ReuseAddress', $true)
        $any.Bind([System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 5353))
        foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            if ([string]$nic.OperationalStatus -ne 'Up' -or [string]$nic.NetworkInterfaceType -notin 'Wireless80211', 'Ethernet') { continue }
            foreach ($a in $nic.GetIPProperties().UnicastAddresses) {
                if ([string]$a.Address.AddressFamily -ne 'InterNetwork' -or [string]$a.Address -like '169.254.*') { continue }
                $s = $null
                try {
                    $s = [System.Net.Sockets.Socket]::new('InterNetwork', 'Dgram', 'Udp')
                    $s.ExclusiveAddressUse = $false
                    $s.SetSocketOption('Socket', 'ReuseAddress', $true)
                    $s.Bind([System.Net.IPEndPoint]::new($a.Address, 5353))
                    foreach ($x in $any, $s) { $x.SetSocketOption('IP', 'AddMembership', [System.Net.Sockets.MulticastOption]::new($group, $a.Address)) }
                    # Send from this adapter: a VPN's route cannot take the answer then.
                    $s.SetSocketOption('IP', 'MulticastInterface', $a.Address.GetAddressBytes())
                    $s.SetSocketOption('IP', 'MulticastTimeToLive', 255)
                    $s.SetSocketOption('IP', 'IpTimeToLive', 255)
                    $links += [pscustomobject]@{ Address = $a.Address; Prefix = [int]$a.PrefixLength; Socket = $s }
                } catch { if ($s) { $s.Dispose() } }
            }
        }
        if (-not $links.Count) { throw 'this PC has no Wi-Fi or Ethernet address' }
    } catch {
        if ($any) { $any.Dispose() }
        foreach ($l in $links) { $l.Socket.Dispose() }
        throw
    }
    [pscustomobject]@{ Names = @($Names | ForEach-Object { $_.ToLowerInvariant() }); Peer = $Peer; Any = $any; Links = $links; Group = [System.Net.IPEndPoint]::new($group, 5353); Answered = @{} }
}

# Answer the queries waiting now, with this PC's address on the asker's network. Never throws.
function Invoke-LocalNameReplies {
    param($Responder)
    if (-not $Responder) { return }
    $buf = [byte[]]::new(9000)
    foreach ($s in @($Responder.Any) + @($Responder.Links.Socket)) {
        try {
            for ($k = 0; $k -lt 200 -and $s.Available -gt 0; $k++) {
                $from = [System.Net.EndPoint][System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 0)
                $n = $s.ReceiveFrom($buf, [ref]$from)
                if ($Responder.Peer -and $from.Address.ToString() -ne $Responder.Peer) { continue }
                $name = Get-DnsQueryName -Packet $buf -Length $n -Names $Responder.Names
                if (-not $name) { continue }
                $link = $Responder.Links | Where-Object { Test-SameSubnet $_.Address $from.Address $_.Prefix } | Select-Object -First 1
                if (-not $link) { continue }
                $legacy = ($from.Port -ne 5353)
                $a = New-LocalNameAnswer -Name $name -Address $link.Address -Query $buf -Legacy:$legacy
                [void]$link.Socket.SendTo($a, $from)
                if (-not $legacy) { [void]$link.Socket.SendTo($a, $Responder.Group) }
                $Responder.Answered[$name] = 1 + [int]$Responder.Answered[$name]
            }
        } catch {}
    }
}

function Close-LocalNames {
    param($Responder)
    if (-not $Responder) { return }
    $Responder.Any.Dispose()
    foreach ($l in $Responder.Links) { $l.Socket.Dispose() }
}

# The first line of the HTTP request on -Client, e.g. 'GET /hold HTTP/1.1'. Throws when none comes in time.
function Read-HttpRequestLine {
    param([System.Net.Sockets.TcpClient] $Client)
    $Client.ReceiveTimeout = 1500
    $Client.SendTimeout = 1500
    $buf = [byte[]]::new(2048)
    $n = $Client.GetStream().Read($buf, 0, $buf.Length)
    ([Text.Encoding]::ASCII.GetString($buf, 0, $n) -split "`r?`n")[0]
}

function Send-HttpText {
    param([System.Net.Sockets.TcpClient] $Client, [string] $Body, [string] $Status = '200 OK')
    $b = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $Status`r`nContent-Type: text/plain`r`nContent-Length: $($Body.Length)`r`nCache-Control: no-store`r`nConnection: close`r`n`r`n$Body")
    $stream = $Client.GetStream()
    $stream.Write($b, 0, $b.Length)
    $stream.Flush()
}
