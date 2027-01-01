# Shared by the watchdog and the backup settings window. No network notifications.
function Get-WatchdogConfig([string]$dir) {
    $path = Join-Path $dir 'watchdog-vms.json'
    if (Test-Path -LiteralPath $path) {
        $cfg = Get-Content -LiteralPath $path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $cfg.enabled -or [int]$cfg.delayMinutes -lt 1 -or [int]$cfg.delayMinutes -gt 60) { throw 'Invalid watchdog configuration' }
        return $cfg
    }
    [pscustomobject]@{ enabled = $false; delayMinutes = 3; vms = @() }
}
function Save-WatchdogConfig($cfg, [string]$dir) {
    $path = Join-Path $dir 'watchdog-vms.json'
    $tmp = "$path.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp, ($cfg | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding $false))
        if (Test-Path -LiteralPath $path) {
            try { [IO.File]::Replace($tmp, $path, "$path.previous") }
            catch { [IO.File]::Copy($tmp, $path, $true) }
        } else { [IO.File]::Move($tmp, $path) }
    } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force } }
}
function Get-WatchdogHold([string]$dir) {
    if (Test-Path -LiteralPath (Join-Path $dir 'watchdog-paused.txt')) { return 'Пауза для обслуживания' }
    $ups = Join-Path $dir 'watchdog-ups-until.txt'
    if (Test-Path -LiteralPath $ups) {
        $until = [datetime]::Parse((Get-Content -LiteralPath $ups -Raw -ErrorAction Stop)).ToUniversalTime()
        if ([datetime]::UtcNow -lt $until) { return 'Остановка от ИБП (до ' + $until.ToLocalTime().ToString('HH:mm') + ')' }
    }
    if (Test-Path -LiteralPath (Join-Path $dir 'vm-requests\stopall.cmd')) { return 'Остановка всех ВМ' }
    # Не мешаем активным запросам запуска ВМ (например, при загрузке ПК из Start-VMs.ps1)
    $reqDir = Join-Path $dir 'vm-requests'
    if (Test-Path -LiteralPath $reqDir) {
        $freshReq = Get-ChildItem -LiteralPath $reqDir -Filter '*.req' -File -ErrorAction SilentlyContinue |
            Where-Object { ((Get-Date) - $_.LastWriteTime).TotalMinutes -lt 15 } | Select-Object -First 1
        if ($freshReq) { return 'Идёт запуск ВМ через помощника' }
    }
    # Надёжная межпроцессная проверка Mutex бэкапа (работает даже когда бэкап запущен от имени администратора)
    try {
        $bm = [Threading.Mutex]::OpenExisting('Global\BackupManager-VMBackup')
        $bm.Dispose()
        return 'Бэкап выполняется'
    } catch [System.UnauthorizedAccessException] {
        return 'Бэкап выполняется (задача планировщика)'
    } catch [Threading.WaitHandleCannotBeOpenedException] {
    } catch {}
    $statusPath = Join-Path $dir 'backup-status.json'
    if (Test-Path -LiteralPath $statusPath) {
        try {
            $status = Get-Content -LiteralPath $statusPath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            if ($status.state -in 'running', 'paused') {
                $proc = Get-Process -Id ([int]$status.pid) -ErrorAction SilentlyContinue
                if ($proc) {
                    try {
                        if ($proc.StartTime -le ([datetime]$status.started).AddSeconds(30)) { return 'Бэкап выполняется или на паузе' }
                    } catch {
                        # Access Denied означает, что процесс бэкапа запущен с повышенными правами
                        return 'Бэкап выполняется или на паузе'
                    }
                }
            }
        } catch {}
    }
    # Резервная проверка на старте до записи backup-status.json
    try {
        $backup = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -match '(?i)-File\s+"?[^"\r\n]*\\Backup-VMs\.ps1(?:"|\s|$)' }
        if ($backup) { return 'Бэкап выполняется' }
    } catch {}
    return ''
}
function Get-WatchdogDecision($vm, [string[]]$running, [hashtable]$state, [datetime]$now, [int]$delayMinutes) {
    $key = $vm.vmx.ToLowerInvariant()
    if ($running -contains $vm.vmx) { $state.Remove($key); return 'running' }
    if (-not $state.ContainsKey($key)) { $state[$key] = @{ since = $now.ToString('o'); retryAfter = $now.ToString('o') }; return 'waiting' }
    if (($now - [datetime]$state[$key].since).TotalMinutes -lt $delayMinutes -or $now -lt [datetime]$state[$key].retryAfter) { return 'waiting' }
    return 'start'
}
