# Встроенный мониторинг USB ИБП (через Windows HID UPS Battery / Win32_Battery).
# Запускается раз в минуту задачей Планировщика «UPS USB Monitor» (через Start-UPSMonitor.vbs).
#   - Автоматически определяет подключённый USB ИБП.
#   - При пропадании 220В шлёт уведомление в Telegram и фиксирует время перехода на батарею.
#   - При достижении порога заряда (%) или времени работы от батареи (мин) запускает UPS-PreShutdown.ps1
#     для штатного выключения ВМ и Docker, а затем (если включено) выключает Windows.
#   - При возврате питания 220В шлёт уведомление и сбрасывает таймер отключения.

param([switch]$CheckOnly)

$ErrorActionPreference = 'Stop'
$dir = $PSScriptRoot
. (Join-Path $dir 'Telegram.ps1')
. (Join-Path $dir 'UPS-Common.ps1')

$mutex = New-Object Threading.Mutex($false, 'Local\BackupManager-UPSMonitor')
$acquired = $false
try { $acquired = $mutex.WaitOne(0) }
catch [Threading.AbandonedMutexException] { $acquired = $true }
if (-not $acquired) { $mutex.Dispose(); exit 0 }

$log        = Join-Path $dir 'UPS-Monitor.log'
$statePath  = Join-Path $dir 'ups-state.json'
$statusPath = Join-Path $dir 'ups-status.json'

function Write-Log($m) {
    if ((Test-Path -LiteralPath $log) -and (Get-Item -LiteralPath $log).Length -gt 2MB) {
        Move-Item -LiteralPath $log -Destination "$log.old" -Force
    }
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $m" | Out-File -LiteralPath $log -Append -Encoding utf8
}

function Write-JsonAtomic([string]$path, $obj) {
    $tmp = "$path.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp, ($obj | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding $false))
        if (Test-Path -LiteralPath $path) {
            try { [IO.File]::Replace($tmp, $path, [NullString]::Value) }
            catch { [IO.File]::Copy($tmp, $path, $true) }
        } else { [IO.File]::Move($tmp, $path) }
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

try {
    $cfg = Get-UpsConfig $dir
    $hw  = Get-UpsHardwareStatus
    Write-JsonAtomic $statusPath $hw

    if ($CheckOnly) {
        $hw | ConvertTo-Json -Depth 5
        exit 0
    }

    if (-not $cfg.enabled -or $cfg.monitorMode -eq 'external') { exit 0 }
    if (-not $hw.hasBatteryApi) { exit 0 }   # USB ИБП не подключён или работает только через внешнее ПО (Winpower)

    $state = [pscustomobject]@{
        onBattery         = $false
        onBatterySince    = ''
        shutdownTriggered = $false
        lastChargePercent = $hw.chargePercent
    }
    if (Test-Path -LiteralPath $statePath) {
        try {
            $saved = Get-Content -LiteralPath $statePath -Raw -Encoding utf8 | ConvertFrom-Json
            if ($null -ne $saved.onBattery) { $state.onBattery = [bool]$saved.onBattery }
            if ($saved.onBatterySince) { $state.onBatterySince = [string]$saved.onBatterySince }
            if ($null -ne $saved.shutdownTriggered) { $state.shutdownTriggered = [bool]$saved.shutdownTriggered }
        } catch {}
    }

    # Сбрасываем устаревшее состояние разряда, если ПК перезагружался после прошлой аварии
    $bootUtc = $null
    try { $bootUtc = (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime.ToUniversalTime() } catch {}
    if ($state.onBattery -and $state.onBatterySince -and $bootUtc) {
        try {
            $sinceUtc = [datetime]::Parse($state.onBatterySince).ToUniversalTime()
            if ($sinceUtc -lt $bootUtc) {
                $state.onBattery = $false
                $state.onBatterySince = ''
                $state.shutdownTriggered = $false
            }
        } catch {}
    }

    $nowUtc = [datetime]::UtcNow
    $modelEsc = Escape-TelegramHtml $(if ($hw.model) { $hw.model } else { 'USB ИБП' })
    $hostEsc  = Escape-TelegramHtml $env:COMPUTERNAME

    if (-not $hw.onBattery) {
        if ($state.onBattery) {
            Write-Log "Питание 220В восстановлено ($($hw.model), заряд $($hw.chargePercent)%)"
            if ($cfg.notifyOnPowerLoss) {
                Send-Telegram "✅ <b>$hostEsc</b>: питание 220В восстановлено ($modelEsc, заряд $($hw.chargePercent)%)" -Retries 1 -RetryDelaySeconds 0 -TimeoutSec 10 | Out-Null
            }
            if (-not $state.shutdownTriggered) {
                Remove-Item -LiteralPath (Join-Path $dir 'watchdog-ups-until.txt') -Force -ErrorAction SilentlyContinue
            }
        }
        $state.onBattery = $false
        $state.onBatterySince = ''
        $state.shutdownTriggered = $false
        $state.lastChargePercent = $hw.chargePercent
        Write-JsonAtomic $statePath $state
        exit 0
    }

    # --- Работа от батареи ИБП ---
    if (-not $state.onBattery -or -not $state.onBatterySince) {
        # Повторная проверка через 5 с — защита от ложных срабатываний на кратковременной просадке напряжения
        Start-Sleep -Seconds 5
        $hw2 = Get-UpsHardwareStatus
        Write-JsonAtomic $statusPath $hw2
        if (-not $hw2.onBattery) {
            Write-Log "Кратковременная просадка напряжения (<5 с) — питание 220В в норме, ложное срабатывание отсечено"
            exit 0
        }
        $hw = $hw2
        $state.onBattery = $true
        $state.onBatterySince = $nowUtc.ToString('o')
        $state.shutdownTriggered = $false
        $state.lastChargePercent = $hw.chargePercent
        Write-JsonAtomic $statePath $state
        $rtTxt = if ($hw.runtimeMinutes -gt 0) { ", осталось ~$($hw.runtimeMinutes) мин" } else { '' }
        Write-Log "Пропало питание 220В! Работа от ИБП ($($hw.model)), заряд $($hw.chargePercent)%$rtTxt"
        if ($cfg.notifyOnPowerLoss) {
            Send-Telegram "⚡ <b>$hostEsc</b>: пропало питание 220В! Работа от ИБП ($modelEsc), заряд $($hw.chargePercent)%$rtTxt" -Retries 1 -RetryDelaySeconds 0 -TimeoutSec 5 | Out-Null
        }
    }

    $elapsedMin = ($nowUtc - [datetime]::Parse($state.onBatterySince).ToUniversalTime()).TotalMinutes
    $lowBattery   = ($hw.chargePercent -ge 0 -and $hw.chargePercent -le $cfg.minBatteryPercent)
    $timeExceeded = ($cfg.maxOnBatteryMinutes -gt 0 -and $elapsedMin -ge $cfg.maxOnBatteryMinutes)

    $state.lastChargePercent = $hw.chargePercent
    if (($lowBattery -or $timeExceeded) -and -not $state.shutdownTriggered) {
        $reason = if ($lowBattery) { "заряд ИБП $($hw.chargePercent)% <= порога $($cfg.minBatteryPercent)%" } else { "работа от батареи $([math]::Round($elapsedMin,1)) мин >= лимита $($cfg.maxOnBatteryMinutes) мин" }
        Write-Log "Порог срабатывания ИБП ($reason) — запускаю UPS-PreShutdown.ps1"
        $state.shutdownTriggered = $true
        Write-JsonAtomic $statePath $state

        & (Join-Path $dir 'UPS-PreShutdown.ps1') -Reason $reason
        if ($cfg.shutdownWindows) {
            Write-Log "Запускаю выключение Windows (shutdown.exe /s /t $($cfg.shutdownDelaySec))"
            & shutdown.exe /s /t ([int]$cfg.shutdownDelaySec) /c "BackupManager UPS: $reason"
        }
    } else {
        Write-JsonAtomic $statePath $state
    }
} catch {
    Write-Log "ОШИБКА мониторинга ИБП: $_"
    exit 1
} finally {
    try { $mutex.ReleaseMutex() } catch {}
    $mutex.Dispose()
}
