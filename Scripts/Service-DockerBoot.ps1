# Запуск Docker при старте службы BackupManagerService (от указанного пользователя, до входа в систему).
# Поддерживает два режима (service-config.json -> dockerMode):
#   1. docker-desktop — запускает службу com.docker.service и Docker Desktop.exe в профиле пользователя службы;
#   2. wsl-docker     — запускает нативный Docker CE (systemd / service docker start) внутри дистрибутива WSL2.
# После готовности Docker Engine восстанавливает контейнеры из docker-restart-after-boot.txt и autoStartContainers.

$ErrorActionPreference = 'Stop'
$dir = $PSScriptRoot
if (Test-Path -LiteralPath (Join-Path $dir 'Telegram.ps1'))       { . (Join-Path $dir 'Telegram.ps1') }
if (Test-Path -LiteralPath (Join-Path $dir 'VM-Common.ps1'))      { . (Join-Path $dir 'VM-Common.ps1') }
if (Test-Path -LiteralPath (Join-Path $dir 'Service-Common.ps1')) { . (Join-Path $dir 'Service-Common.ps1') }

$log       = Join-Path $dir 'BackupManagerService.log'
$statePath = Join-Path $dir 'service-docker-state.json'

function Write-BootLog([string]$m) {
    if (Get-Command Write-RotatedLog -ErrorAction SilentlyContinue) { Write-RotatedLog $log "[DockerBoot] $m" }
    else { "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  [DockerBoot] $m" | Out-File -LiteralPath $log -Append -Encoding utf8 }
}

function Save-DockerBootState([string]$state, [string]$msg) {
    $obj = [ordered]@{ state = $state; message = $msg; updatedAt = (Get-Date).ToString('o'); user = [Security.Principal.WindowsIdentity]::GetCurrent().Name }
    $tmp = "$statePath.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp, ($obj | ConvertTo-Json -Depth 3), (New-Object Text.UTF8Encoding $false))
        if (Test-Path -LiteralPath $statePath) {
            try { [IO.File]::Replace($tmp, $statePath, [NullString]::Value) }
            catch { [IO.File]::Copy($tmp, $statePath, $true) }
        } else { [IO.File]::Move($tmp, $statePath) }
    } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } }
}

$cfg = Get-ServiceConfig $dir
if ($cfg.dockerMode -eq 'off') {
    Save-DockerBootState 'disabled' 'Запуск Docker из службы отключён'
    exit 0
}

$docker = if (Get-Command Resolve-DockerExe -ErrorAction SilentlyContinue) { Resolve-DockerExe } else { 'C:\Program Files\Docker\Docker\resources\bin\docker.exe' }
$timeoutSec = [Math]::Max(30, [int]$cfg.dockerStartTimeoutSec)
Write-BootLog "Старт Docker (режим=$($cfg.dockerMode), пользователь=$([Security.Principal.WindowsIdentity]::GetCurrent().Name), таймаут=${timeoutSec}с)"
Save-DockerBootState 'starting' "Запуск Docker ($($cfg.dockerMode))..."

$ready = $false
try {
    if ($cfg.dockerMode -eq 'wsl-docker') {
        $wslExe = Join-Path $env:SystemRoot 'System32\wsl.exe'
        if (-not (Test-Path -LiteralPath $wslExe)) { throw 'wsl.exe не найден в системе.' }
        $wArgs = @()
        if ($cfg.wslDistro) { $wArgs += @('-d', $cfg.wslDistro) }
        $startArgs = $wArgs + @('-u', 'root', 'sh', '-c', 'if command -v systemctl >/dev/null 2>&1 && pidof systemd >/dev/null 2>&1; then systemctl start docker >/dev/null 2>&1 || true; else service docker start >/dev/null 2>&1 || true; fi')
        & $wslExe @startArgs 2>&1 | Out-Null

        $deadline = (Get-Date).AddSeconds($timeoutSec)
        while ((Get-Date) -lt $deadline) {
            $checkArgs = $wArgs + @('-u', 'root', 'docker', 'info', '--format', '{{.ServerVersion}}')
            $ver = & $wslExe @checkArgs 2>$null
            if ($LASTEXITCODE -eq 0 -and $ver) { $ready = $true; Write-BootLog "WSL2 Docker Engine готов (v$ver)"; break }
            Start-Sleep -Seconds 5
        }
        if (-not $ready) { throw "Docker Engine в WSL2 не ответил за $timeoutSec с" }

        # Запускаем контейнеры из autoStartContainers / docker-restart-after-boot.txt внутри WSL2
        $toStart = @($cfg.autoStartContainers | Where-Object { $_ })
        $rstFile = Join-Path $dir 'docker-restart-after-boot.txt'
        if (Test-Path -LiteralPath $rstFile) {
            $toStart += @(Get-Content -LiteralPath $rstFile -Encoding utf8 | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        }
        $toStart = @($toStart | Select-Object -Unique)
        if ($toStart.Count -gt 0) {
            $sArgs = $wArgs + @('-u', 'root', 'docker', 'start') + $toStart
            & $wslExe @sArgs 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $rstFile)) { Remove-Item -LiteralPath $rstFile -Force -ErrorAction SilentlyContinue }
        }
        Save-DockerBootState 'running' "WSL2 Docker запущен ($($cfg.wslDistro))"
        if ($cfg.sendDockerBootReport -and (Get-Command Send-Telegram -ErrorAction SilentlyContinue)) {
            $psArgs = $wArgs + @('-u', 'root', 'docker', 'ps', '--format', '{{.Names}}')
            $upNames = @(& $wslExe @psArgs 2>$null | Where-Object { $_ })
            Send-Telegram ("🐳 <b>$(Escape-TelegramHtml $env:COMPUTERNAME)</b>: служба запустила Docker (WSL2), контейнеров работает: $($upNames.Count)") -Retries 2 -RetryDelaySeconds 5 | Out-Null
        }
        exit 0
    }

    # --- Режим docker-desktop ---
    & $docker info --format '{{.ServerVersion}}' 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) {
        $ready = $true
        Write-BootLog 'Docker Desktop уже запущен и отвечает.'
    } else {
        # 1. Пробуем запустить системную службу com.docker.service (если остановлена)
        try {
            $dSvc = Get-Service -Name 'com.docker.service' -ErrorAction SilentlyContinue
            if ($dSvc -and $dSvc.Status -ne 'Running') {
                Write-BootLog 'Запускаю службу com.docker.service...'
                Start-Service -Name 'com.docker.service' -ErrorAction SilentlyContinue
            }
        } catch {}

        # 2. Находим и запускаем Docker Desktop.exe в профиле пользователя службы
        $ddExe = $cfg.dockerDesktopPath
        if (-not $ddExe -or -not (Test-Path -LiteralPath $ddExe)) {
            $ddExe = @(
                'C:\Program Files\Docker\Docker\Docker Desktop.exe',
                'C:\Program Files\Docker\Docker\resources\com.docker.backend.exe'
            ) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        }
        if (-not $ddExe) { throw 'Docker Desktop.exe не найден (проверьте путь в настройках службы).' }

        $already = Get-Process -Name 'Docker Desktop' -ErrorAction SilentlyContinue
        if (-not $already) {
            Write-BootLog "Запускаю $ddExe от имени $([Security.Principal.WindowsIdentity]::GetCurrent().Name)..."
            Start-Process -FilePath $ddExe -WindowStyle Hidden
        }

        $deadline = (Get-Date).AddSeconds($timeoutSec)
        while ((Get-Date) -lt $deadline) {
            & $docker info --format '{{.ServerVersion}}' 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0) { $ready = $true; break }
            Start-Sleep -Seconds 5
        }
    }

    if (-not $ready) {
        $hint = 'Docker Desktop не успел подняться в Session 0. Если Windows блокирует запуск Docker Desktop без входа, выберите в разделе «Служба Windows» режим «WSL2 Docker CE» либо используйте Sysinternals Autologon + «Автоблокировка экрана».'
        Write-BootLog "ТАЙМАУТ ($timeoutSec с): $hint"
        Save-DockerBootState 'timeout' $hint
        if ($cfg.sendDockerBootReport -and (Get-Command Send-Telegram -ErrorAction SilentlyContinue)) {
            Send-Telegram "⚠️ <b>$(Escape-TelegramHtml $env:COMPUTERNAME)</b>: служба не дождалась запуска Docker Desktop за $timeoutSec с.`n$(Escape-TelegramHtml $hint)" -Retries 1 -RetryDelaySeconds 0 -TimeoutSec 10 | Out-Null
        }
        exit 1
    }

    Write-BootLog 'Docker Desktop Engine готов.'
    # Восстанавливаем контейнеры после ИБП + обязательные контейнеры из autoStartContainers
    $rstFile = Join-Path $dir 'docker-restart-after-boot.txt'
    $toStart = @($cfg.autoStartContainers | Where-Object { $_ })
    if (Test-Path -LiteralPath $rstFile) {
        $toStart += @(Get-Content -LiteralPath $rstFile -Encoding utf8 | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }
    $toStart = @($toStart | Select-Object -Unique)
    $failed = @()
    if ($toStart.Count -gt 0 -and (Get-Command Start-DockerContainersOrdered -ErrorAction SilentlyContinue)) {
        Write-BootLog "Запускаю контейнеры с учётом зависимостей: $($toStart -join ', ')"
        $failed = @(Start-DockerContainersOrdered -Names $toStart -Attempts 6 -DelaySeconds 10 -DockerExe $docker)
        if ($failed.Count -eq 0 -and (Test-Path -LiteralPath $rstFile)) {
            Remove-Item -LiteralPath $rstFile -Force -ErrorAction SilentlyContinue
        } elseif ($failed.Count -gt 0 -and (Test-Path -LiteralPath $rstFile)) {
            [IO.File]::WriteAllLines($rstFile, [string[]]$failed, (New-Object Text.UTF8Encoding $false))
        }
    }

    $upCount = @(& $docker ps --format '{{.Names}}' 2>$null | Where-Object { $_ }).Count
    $statusMsg = "Docker Desktop запущен (контейнеров работает: $upCount)"
    Save-DockerBootState 'running' $statusMsg
    Write-BootLog $statusMsg

    if ($cfg.sendDockerBootReport) {
        $repScript = Join-Path $dir 'Docker-Report.ps1'
        if (Test-Path -LiteralPath $repScript) {
            & $repScript '-Force'
        }
    }
} catch {
    $errMsg = $_.Exception.Message
    Write-BootLog "ОШИБКА: $errMsg"
    Save-DockerBootState 'error' $errMsg
    exit 1
}
