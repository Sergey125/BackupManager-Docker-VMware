param([switch]$CheckOnly)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Watchdog-Common.ps1')
if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'VM-Common.ps1')) { . (Join-Path $PSScriptRoot 'VM-Common.ps1') }
$mutex = New-Object Threading.Mutex($false, 'Local\BackupManager-VMWatchdog')
$acquired = $false
try { $acquired = $mutex.WaitOne(0) }
catch [Threading.AbandonedMutexException] { $acquired = $true }
if (-not $acquired) { $mutex.Dispose(); exit 0 }
function Write-JsonAtomic([string]$path, [string]$content) {
    $tmp = "$path.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp, $content, (New-Object Text.UTF8Encoding $false))
        if (Test-Path -LiteralPath $path) {
            try { [IO.File]::Replace($tmp, $path, [NullString]::Value) }
            catch { [IO.File]::Copy($tmp, $path, $true) }
        } else {
            [IO.File]::Move($tmp, $path)
        }
    } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } }
}
$log = Join-Path $PSScriptRoot 'Watchdog-VMs.log'
$statePath = Join-Path $PSScriptRoot 'watchdog-state.json'
$healthPath = Join-Path $PSScriptRoot 'watchdog-health.json'
$vmrun = if (Get-Command Resolve-VMRunExe -ErrorAction SilentlyContinue) { Resolve-VMRunExe } else { 'C:\Program Files\VMware\VMware Workstation\vmrun.exe' }
function Write-Log($msg) {
    if ((Test-Path -LiteralPath $log) -and (Get-Item -LiteralPath $log).Length -gt 2MB) { Move-Item -LiteralPath $log -Destination "$log.old" -Force }
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg" | Out-File -LiteralPath $log -Append -Encoding UTF8
}
function Invoke-VMRun([string]$arguments) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $vmrun; $psi.Arguments = $arguments
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $proc = New-Object Diagnostics.Process; $proc.StartInfo = $psi
    try {
        [void]$proc.Start()
        $stdout = $proc.StandardOutput.ReadToEndAsync(); $stderr = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit(45000)) { $proc.Kill(); throw 'vmrun timeout (45 seconds)' }
        $out = $stdout.GetAwaiter().GetResult(); $err = $stderr.GetAwaiter().GetResult()
        if ($proc.ExitCode -ne 0) { throw "vmrun failed ($($proc.ExitCode)): $out $err" }
        return $out
    } finally { $proc.Dispose() }
}
function Get-Running {
    $lines = (Invoke-VMRun 'list') -split '\r?\n'
    if ($lines[0] -notmatch '^Total running VMs:\s*\d+') { throw 'Unexpected vmrun list output; no starts attempted' }
    @($lines | Where-Object { $_ -match '(?i)\.vmx$' })
}
$health = @{ checked = [datetime]::Now.ToString('o'); user = [Security.Principal.WindowsIdentity]::GetCurrent().Name; state = 'ok'; detail = ''; vms = @() }
try {
    $cfg = Get-WatchdogConfig $PSScriptRoot
    $state = @{}
    if (Test-Path -LiteralPath $statePath) {
        $saved = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $saved.PSObject.Properties) { $state[$p.Name] = @{ since = $p.Value.since; retryAfter = $p.Value.retryAfter } }
    }
    $hold = Get-WatchdogHold $PSScriptRoot
    if (-not $cfg.enabled -or $hold) {
        $state = @{}; $health.state = 'paused'; $health.detail = $(if ($hold) { $hold } else { 'Сторож выключен' })
    } else {
        $running = @(Get-Running)
        $now = Get-Date
        $selected = @($cfg.vms | Where-Object { $_.enabled })
        foreach ($key in @($state.Keys)) { if (@($selected.vmx) -notcontains $key) { $state.Remove($key) } }
        $startedOne = $false
        foreach ($vm in $selected) {
            $decision = Get-WatchdogDecision $vm $running $state $now ([int]$cfg.delayMinutes)
            $health.vms += [pscustomobject]@{ name = $vm.name; state = $decision }
            if ($decision -ne 'start' -or $CheckOnly -or $startedOne) { continue }
            if (-not (Test-Path -LiteralPath $vm.vmx) -or $vm.vmx -match '["\r\n]' -or $vm.vmx -notmatch '(?i)\.vmx$') { Write-Log "Invalid/missing VMX: $($vm.name)"; continue }
            # Check again immediately before starting; at most one VM per tick.
            $latest = Get-WatchdogConfig $PSScriptRoot
            if (-not $latest.enabled -or -not ($latest.vms | Where-Object { $_.enabled -and $_.vmx -eq $vm.vmx }) -or (Get-WatchdogHold $PSScriptRoot)) { $state = @{}; break }
            if (@(Get-Running) -contains $vm.vmx) { $state.Remove($vm.vmx.ToLowerInvariant()); continue }
            $startedOne = $true
            $state[$vm.vmx.ToLowerInvariant()].retryAfter = $now.AddMinutes(5).ToString('o')
            try {
                Write-Log "Restart after $($cfg.delayMinutes) min: $($vm.name)"
                $null = Invoke-VMRun ('-T ws start "' + $vm.vmx + '" nogui')
                if (@(Get-Running) -notcontains $vm.vmx) { throw 'VM not present in running list after start' }
                $state.Remove($vm.vmx.ToLowerInvariant()); Write-Log "Running: $($vm.name)"
            } catch { Write-Log "Start failed: $($vm.name): $_"; $health.state = 'error'; $health.detail = "Не запустилась $($vm.name): $_" }
        }
    }
    if (-not $CheckOnly) { Write-JsonAtomic $statePath (ConvertTo-Json -InputObject $state -Depth 5) }
} catch {
    $health.state = 'error'; $health.detail = "$_"; Write-Log "Check failed (no further starts): $_"
} finally {
    try { Write-JsonAtomic $healthPath (ConvertTo-Json -InputObject $health -Depth 5) } catch {}
    try { $mutex.ReleaseMutex() } catch {}
    $mutex.Dispose()
}
if ($CheckOnly) { [pscustomobject]$health | ConvertTo-Json -Depth 5 }
if ($health.state -eq 'error') { exit 1 }
