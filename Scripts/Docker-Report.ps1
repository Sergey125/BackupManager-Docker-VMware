# Отчёт в Telegram о запущенных Docker-контейнерах после загрузки ПК.
# Запускается задачей "Docker Startup Report" при входе пользователя (в т.ч. автовходе).
# Контейнеры, остановленные перед отключением от ИБП (docker-restart-after-boot.txt), запускаются
# независимо от времени входа (с учётом сетевых зависимостей container:vpn).
# Обычный отчёт шлётся только в первые 20 минут после включения ПК (или с флагом -Force).

. (Join-Path $PSScriptRoot 'Telegram.ps1')
if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'VM-Common.ps1')) { . (Join-Path $PSScriptRoot 'VM-Common.ps1') }

$docker = if (Get-Command Resolve-DockerExe -ErrorAction SilentlyContinue) { Resolve-DockerExe } else { 'C:\Program Files\Docker\Docker\resources\bin\docker.exe' }
$log    = Join-Path $PSScriptRoot 'Docker-Report.log'
function Write-Log($msg) { if (Get-Command Write-RotatedLog -ErrorAction SilentlyContinue) { Write-RotatedLog $log $msg } else { "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg" | Out-File -FilePath $log -Append -Encoding utf8 } }

$restartList = Join-Path $PSScriptRoot 'docker-restart-after-boot.txt'
$hasRestartPending = Test-Path -LiteralPath $restartList
$uptime = (Get-Date) - (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
$sendReport = ($uptime.TotalMinutes -le 20) -or ($args[0] -eq '-Force') -or $hasRestartPending
if (-not $sendReport) { exit }

# Ждём, пока поднимется Docker (до 10 минут)
$ready = $false
for ($i = 0; $i -lt 60; $i++) {
    & $docker info --format '{{.ServerVersion}}' 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) { $ready = $true; break }
    Start-Sleep -Seconds 10
}

if (-not $ready) {
    Write-Log 'Docker не запустился за 10 минут'
    Send-Telegram "🐳 <b>$(Escape-TelegramHtml $env:COMPUTERNAME)</b>: ❌ Docker не запустился за 10 минут" | Out-Null
    exit
}

# Контейнеры, остановленные перед отключением питания (UPS-PreShutdown -> VM-Helper stopall), — запустить обратно с учётом зависимостей
$failedRestart = @()
if ($hasRestartPending) {
    $names = @(Get-Content -LiteralPath $restartList -Encoding utf8 | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($names.Count -gt 0) {
        if (Get-Command Start-DockerContainersOrdered -ErrorAction SilentlyContinue) {
            $failedRestart = @(Start-DockerContainersOrdered -Names $names -Attempts 6 -DelaySeconds 10 -DockerExe $docker)
        } else {
            & $docker start @names 2>&1 | Out-Null
        }
        Write-Log "восстановление после ИБП: запрошено $($names.Count); не поднялись: $($failedRestart -join ', ')"
    }
    if ($failedRestart.Count -eq 0) {
        Remove-Item -LiteralPath $restartList -Force -ErrorAction SilentlyContinue
    } else {
        # Оставляем в списке только те, что не смогли подняться
        [IO.File]::WriteAllLines($restartList, [string[]]$failedRestart, (New-Object Text.UTF8Encoding $false))
    }
}

Start-Sleep -Seconds 60   # даём контейнерам с автоперезапуском подняться

$rows    = & $docker ps -a --format '{{.Names}}|{{.State}}|{{.Status}}' 2>$null
$up      = @(); $down = @()
foreach ($r in $rows) {
    $n, $state, $status = $r -split '\|', 3
    if ($state -eq 'running') { $up += "✅ $(Escape-TelegramHtml $n) — $(Escape-TelegramHtml $status)" } else { $down += (Escape-TelegramHtml $n) }
}

$msg = "🐳 <b>$(Escape-TelegramHtml $env:COMPUTERNAME)</b>: Docker запущен`nКонтейнеры работают: $($up.Count)`n`n" + (($up | Sort-Object) -join "`n")
if ($down.Count) { $msg += "`n`n⏸ Остановлены: " + (($down | Sort-Object) -join ', ') }
if ($failedRestart.Count) { $msg += "`n`n🔴 Не удалось поднять после ИБП: " + (Escape-TelegramHtml ($failedRestart -join ', ')) }

if (Send-Telegram $msg) { Write-Log "отчёт отправлен: работают $($up.Count), остановлены $($down.Count)" }
else { Write-Log 'отчёт в Telegram НЕ отправлен' }
