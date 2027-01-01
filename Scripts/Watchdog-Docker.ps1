# Сторож контейнеров Docker (Docker Watchdog).
# Проверяет выбранные контейнеры раз в минуту:
#   - Автоматически ставится на паузу во время бэкапа, остановки от ИБП и обслуживания.
#   - Если отмеченный контейнер остановлен дольше delayMinutes — запускает его (с учётом container:vpn) и шлёт алерт в Telegram.
#   - Если контейнер застрял в Restarting или стал unhealthy — шлёт алерт в Telegram (не чаще раза в 30 мин на контейнер).

param([switch]$CheckOnly, [switch]$LibraryOnly)

$script:DwDir = $PSScriptRoot
if (Test-Path -LiteralPath (Join-Path $script:DwDir 'Telegram.ps1'))        { . (Join-Path $script:DwDir 'Telegram.ps1') }
if (Test-Path -LiteralPath (Join-Path $script:DwDir 'VM-Common.ps1'))       { . (Join-Path $script:DwDir 'VM-Common.ps1') }
if (Test-Path -LiteralPath (Join-Path $script:DwDir 'Watchdog-Common.ps1')) { . (Join-Path $script:DwDir 'Watchdog-Common.ps1') }

function Get-DockerWatchdogConfig([string]$dir = $PSScriptRoot) {
    $cfg = [pscustomobject]@{
        enabled               = $false
        delayMinutes          = 3
        autoRestart           = $true
        alertOnRestartingLoop = $true
        containers            = @()
    }
    foreach ($fn in @('docker-watchdog.example.json', 'docker-watchdog.json')) {
        $p = Join-Path $dir $fn
        if (-not (Test-Path -LiteralPath $p)) { continue }
        try {
            $raw = Get-Content -LiteralPath $p -Raw -Encoding utf8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            if ($null -ne $raw.PSObject.Properties['enabled'])               { $cfg.enabled = [bool]$raw.enabled }
            if ($null -ne $raw.PSObject.Properties['delayMinutes'])          { $cfg.delayMinutes = [Math]::Max(1, [Math]::Min(60, [int]$raw.delayMinutes)) }
            if ($null -ne $raw.PSObject.Properties['autoRestart'])           { $cfg.autoRestart = [bool]$raw.autoRestart }
            if ($null -ne $raw.PSObject.Properties['alertOnRestartingLoop']) { $cfg.alertOnRestartingLoop = [bool]$raw.alertOnRestartingLoop }
            if ($null -ne $raw.PSObject.Properties['containers'])            { $cfg.containers = @($raw.containers | Where-Object { $_ }) }
        } catch {}
    }
    return $cfg
}

function Save-DockerWatchdogConfig($cfg, [string]$dir = $PSScriptRoot) {
    $path = Join-Path $dir 'docker-watchdog.json'
    $obj = [ordered]@{
        enabled               = [bool]$cfg.enabled
        delayMinutes          = [Math]::Max(1, [Math]::Min(60, [int]$cfg.delayMinutes))
        autoRestart           = [bool]$cfg.autoRestart
        alertOnRestartingLoop = [bool]$cfg.alertOnRestartingLoop
        containers            = @($cfg.containers | Where-Object { $_ } | ForEach-Object { [ordered]@{ name = [string]$_.name; enabled = [bool]$_.enabled } })
    }
    $tmp = "$path.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp, ($obj | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding $false))
        if (Test-Path -LiteralPath $path) {
            try { [IO.File]::Replace($tmp, $path, "$path.previous") }
            catch { [IO.File]::Copy($tmp, $path, $true) }
        } else { [IO.File]::Move($tmp, $path) }
    } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } }
}

if ($MyInvocation.InvocationName -ne '.' -and -not $LibraryOnly) {
    $ErrorActionPreference = 'Stop'
    $mutex = New-Object Threading.Mutex($false, 'Local\BackupManager-DockerWatchdog')
    $acquired = $false
    try { $acquired = $mutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $acquired = $true }
    if (-not $acquired) { $mutex.Dispose(); exit 0 }

    $log        = Join-Path $script:DwDir 'Watchdog-Docker.log'
    $statePath  = Join-Path $script:DwDir 'docker-watchdog-state.json'
    $healthPath = Join-Path $script:DwDir 'docker-watchdog-health.json'
    $docker     = if (Get-Command Resolve-DockerExe -ErrorAction SilentlyContinue) { Resolve-DockerExe } else { 'C:\Program Files\Docker\Docker\resources\bin\docker.exe' }

    function Write-DwLog([string]$m) { Write-RotatedLog $log $m }
    function Write-DwJson([string]$p, $o) {
        $tmp = "$p.$([guid]::NewGuid()).tmp"
        try {
            [IO.File]::WriteAllText($tmp, ($o | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding $false))
            if (Test-Path -LiteralPath $p) {
                try { [IO.File]::Replace($tmp, $p, [NullString]::Value) }
                catch { [IO.File]::Copy($tmp, $p, $true) }
            } else { [IO.File]::Move($tmp, $p) }
        } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } }
    }

    $health = @{ checked = (Get-Date).ToString('o'); state = 'ok'; detail = ''; containers = @() }
    try {
        $cfg = Get-DockerWatchdogConfig $script:DwDir
        $state = @{}
        if (Test-Path -LiteralPath $statePath) {
            try {
                $saved = Get-Content -LiteralPath $statePath -Raw -Encoding utf8 | ConvertFrom-Json
                foreach ($p in $saved.PSObject.Properties) {
                    $state[$p.Name] = @{ downSince = [string]$p.Value.downSince; lastAlert = [string]$p.Value.lastAlert }
                }
            } catch {}
        }

        $hold = if (Test-Path -LiteralPath (Join-Path $script:DwDir 'docker-watchdog-paused.txt')) { 'Пауза сторожа Docker' }
                elseif (Get-Command Get-WatchdogHold -ErrorAction SilentlyContinue) { Get-WatchdogHold $script:DwDir }
                else { '' }

        if (-not $cfg.enabled -or $hold) {
            $state = @{}; $health.state = 'paused'; $health.detail = $(if ($hold) { $hold } else { 'Сторож Docker выключен' })
        } else {
            & $docker info --format '{{.ServerVersion}}' 2>$null | Out-Null
            if ($LASTEXITCODE -ne 0) { throw 'Docker Engine недоступен' }

            $selected = @($cfg.containers | Where-Object { $_.enabled } | ForEach-Object { [string]$_.name })
            $now = Get-Date
            $toRestart = @()
            $alerts = @()

            foreach ($cname in $selected) {
                $raw = @(& $docker inspect --format '{{.State.Status}}|{{.State.Restarting}}|{{if .State.Health}}{{.State.Health.Status}}{{end}}' $cname 2>$null)
                if ($LASTEXITCODE -ne 0 -or -not $raw) {
                    $health.containers += [pscustomobject]@{ name = $cname; state = 'missing' }
                    continue
                }
                $parts = (($raw -join '').Trim()) -split '\|', 3
                $status = $parts[0]
                $restarting = ($parts.Count -gt 1 -and $parts[1] -eq 'true')
                $hlth = if ($parts.Count -gt 2) { $parts[2] } else { '' }

                if ($status -eq 'running' -and -not $restarting -and $hlth -ne 'unhealthy') {
                    $state.Remove($cname)
                    $health.containers += [pscustomobject]@{ name = $cname; state = 'running' }
                    continue
                }

                if (-not $state.ContainsKey($cname)) { $state[$cname] = @{ downSince = $now.ToString('o'); lastAlert = '' } }
                $curSt = $state[$cname]
                $canAlert = (-not $curSt.lastAlert) -or (($now - [datetime]$curSt.lastAlert).TotalMinutes -ge 30)

                if ($restarting -or $hlth -eq 'unhealthy') {
                    $tag = if ($restarting) { 'restarting' } else { 'unhealthy' }
                    $health.containers += [pscustomobject]@{ name = $cname; state = $tag }
                    if ($cfg.alertOnRestartingLoop -and $canAlert) {
                        $alerts += "⚠️ Контейнер <b>$(Escape-TelegramHtml $cname)</b>: состояние $tag"
                        $curSt.lastAlert = $now.ToString('o')
                    }
                    continue
                }

                # Контейнер остановлен
                $health.containers += [pscustomobject]@{ name = $cname; state = 'stopped' }
                $downMin = ($now - [datetime]$curSt.downSince).TotalMinutes
                if ($downMin -ge $cfg.delayMinutes) {
                    if ($cfg.autoRestart -and -not $CheckOnly) {
                        $toRestart += $cname
                    } elseif ($canAlert) {
                        $alerts += "🔴 Контейнер <b>$(Escape-TelegramHtml $cname)</b> остановлен более $($cfg.delayMinutes) мин"
                        $curSt.lastAlert = $now.ToString('o')
                    }
                }
            }

            if ($toRestart.Count -gt 0) {
                Write-DwLog "Перезапуск упавших контейнеров: $($toRestart -join ', ')"
                $failed = @(Start-DockerContainersOrdered -Names $toRestart -Attempts 3 -DelaySeconds 5 -DockerExe $docker)
                $okList = @($toRestart | Where-Object { $failed -notcontains $_ })
                foreach ($okName in $okList) { $state.Remove($okName) }
                if ($okList.Count) { $alerts += "🔄 Сторож Docker перезапустил: $(Escape-TelegramHtml ($okList -join ', '))" }
                if ($failed.Count) {
                    $alerts += "🔴 Сторож Docker НЕ смог поднять: $(Escape-TelegramHtml ($failed -join ', '))"
                    foreach ($fn in $failed) { if ($state.ContainsKey($fn)) { $state[$fn].lastAlert = $now.ToString('o') } }
                    $health.state = 'error'; $health.detail = "Не поднялись: $($failed -join ', ')"
                }
            }

            if ($alerts.Count -gt 0 -and -not $CheckOnly) {
                Send-Telegram ("🐳 <b>Сторож Docker ($env:COMPUTERNAME)</b>`n" + ($alerts -join "`n")) -Retries 1 -RetryDelaySeconds 0 -TimeoutSec 10 | Out-Null
            }
        }
        if (-not $CheckOnly) { Write-DwJson $statePath $state }
    } catch {
        $health.state = 'error'; $health.detail = "$_"; Write-DwLog "ОШИБКА сторожа Docker: $_"
    } finally {
        try { Write-DwJson $healthPath $health } catch {}
        try { $mutex.ReleaseMutex() } catch {}
        $mutex.Dispose()
    }
    if ($CheckOnly) { [pscustomobject]$health | ConvertTo-Json -Depth 5 }
    if ($health.state -eq 'error') { exit 1 }
}
