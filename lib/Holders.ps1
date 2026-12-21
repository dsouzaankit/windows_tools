# Shared by Set-RgbWebcam.ps1, Set-PcAwake.ps1 and Set-HotspotHold.ps1 (dot-sourced): holder processes,
# locks, state files, logs and hidden helpers.

# A hold made by hand (-Toggle) has no process. Set-PcAwake.ps1 keeps it until it is dropped;
# Set-HotspotHold.ps1 gives it an end time (untilTicks) and checks that instead of Test-HolderAlive.
$ManualPid = -1
# PowerShell 7 if installed, else Windows PowerShell 5.1. Only the Program Files copy, not whatever is on
# PATH: the elevated RGB webcam tasks run it, so it must not be in a folder that needs no admin to change.
$PowerShellExe = Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'
if (-not (Test-Path -LiteralPath $PowerShellExe)) { $PowerShellExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe' }
$ConhostExe = Join-Path $env:WINDIR 'System32\conhost.exe'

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

# Run a script of this folder in a hidden PowerShell ($PowerShellExe) that outlives the caller's console.
function Start-HiddenScript {
    param([string] $Path, [string] $Arguments)
    $argLine = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Path`" $Arguments"
    if (Test-Path -LiteralPath $ConhostExe) {
        # conhost --headless: no window, and not tied to the caller's console.
        Start-Process -FilePath $ConhostExe -ArgumentList "--headless `"$PowerShellExe`" $argLine" -WindowStyle Hidden | Out-Null
    } else {
        Start-Process -FilePath $PowerShellExe -ArgumentList $argLine -WindowStyle Hidden | Out-Null
    }
}

# One line in the calling script's $LogFile. Never throws.
function Write-ToolLog {
    param([string] $Message)
    try { Add-Content -LiteralPath $LogFile -Value ('{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}' -f (Get-Date), $PID, $Message) -Encoding UTF8 } catch {}
}

# Write a state object as JSON through a temp file, so a reader never sees half of it.
function Save-StateFile {
    param([string] $Path, $State)
    $tmp = "$Path.tmp"
    $State | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $tmp -Encoding UTF8
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

# Wait for a named mutex; Held is $false on a timeout. One left by a crashed process counts as held.
# Pass the result to Exit-Mutex either way, on the same thread.
function Enter-Mutex {
    param([string] $Name, [int] $TimeoutMs)
    $m = [System.Threading.Mutex]::new($false, $Name)
    $held = $false
    try { $held = $m.WaitOne($TimeoutMs) } catch [System.Threading.AbandonedMutexException] { $held = $true }
    [pscustomobject]@{ Mutex = $m; Held = $held }
}

function Exit-Mutex {
    param($Lock)
    if (-not $Lock) { return }
    if ($Lock.Held) { try { $Lock.Mutex.ReleaseMutex() } catch {} }
    $Lock.Mutex.Dispose()
}

# Run -Body with the calling script's state lock ($LockName) held.
function Invoke-Locked {
    param([scriptblock] $Body)
    $bodyLock = Enter-Mutex -Name $LockName -TimeoutMs 30000
    try {
        if (-not $bodyLock.Held) { throw "another $ToolName is busy" }
        & $Body
    } finally { Exit-Mutex $bodyLock }
}
