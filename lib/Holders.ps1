# Shared by Set-RgbWebcam.ps1 and Set-PcAwake.ps1 (dot-sourced): holder processes and hidden helpers.

$ManualPid = -1   # a hold made by hand (Set-PcAwake.ps1 -Toggle): no process, stays until dropped

# Holder record for a running process, or $null when it is not running.
function New-Holder {
    param([int] $HolderPid, [string] $Name)
    $p = Get-Process -Id $HolderPid -ErrorAction SilentlyContinue
    if (-not $p) { return $null }
    $ticks = 0L
    try { $ticks = $p.StartTime.ToUniversalTime().Ticks } catch {}
    [pscustomobject]@{ pid = $HolderPid; name = $(if ($Name) { $Name } else { $p.ProcessName }); startTicks = $ticks }
}

# Alive = that pid runs and (when recorded) started at the same time, so a reused pid doesn't count.
function Test-HolderAlive {
    param($Holder)
    if ([int]$Holder.pid -eq $ManualPid) { return $true }
    $p = Get-Process -Id ([int]$Holder.pid) -ErrorAction SilentlyContinue
    if (-not $p) { return $false }
    if (-not $Holder.startTicks) { return $true }
    try { return ($p.StartTime.ToUniversalTime().Ticks -eq [long]$Holder.startTicks) } catch { return $true }
}

function Format-Holders {
    param($Holders)
    (@($Holders) | ForEach-Object { if ([int]$_.pid -eq $ManualPid) { $_.name } else { "$($_.name) (pid $($_.pid))" } }) -join ', '
}

# Run a script of this folder in a hidden Windows PowerShell that outlives the caller's console.
function Start-HiddenScript {
    param([string] $Path, [string] $Arguments)
    $ps = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $conhost = Join-Path $env:WINDIR 'System32\conhost.exe'
    $argLine = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Path`" $Arguments"
    if (Test-Path -LiteralPath $conhost) {
        # conhost --headless: no window, and not tied to the caller's console.
        Start-Process -FilePath $conhost -ArgumentList "--headless `"$ps`" $argLine" -WindowStyle Hidden | Out-Null
    } else {
        Start-Process -FilePath $ps -ArgumentList $argLine -WindowStyle Hidden | Out-Null
    }
}
