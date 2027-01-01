# Перед выключением ПК от ИБП (Winpower -> «Запуск командного файла перед завершением работы» -> UPS-PreShutdown.cmd,
# либо вызывается встроенным монитором USB ИБП UPS-Monitor.ps1).
# Winpower запускает это от имени службы, а ВМ работают в сеансе пользователя, поэтому команду «выключить всё»
# выполняет VM-Helper в сеансе пользователя: ВМ штатно (параллельно) и контейнеры Docker.
# Параметры берутся из ups-config.json (вкладка «ИБП (UPS)» в Backup-Settings.ps1).
#   -Test            только проверка связи с помощником, USB ИБП и Telegram, ничего не выключает
#   -Reason "..."    причина остановки для журнала и уведомления Telegram

param([switch]$Test, [string]$Reason = '')

$dir = $PSScriptRoot
. (Join-Path $dir 'Telegram.ps1')
if (Test-Path -LiteralPath (Join-Path $dir 'UPS-Common.ps1')) { . (Join-Path $dir 'UPS-Common.ps1') }
$log = Join-Path $dir 'UPS-PreShutdown.log'
$req = Join-Path $dir 'vm-requests'
function Write-Log($m) {
    if ((Test-Path -LiteralPath $log) -and (Get-Item -LiteralPath $log).Length -gt 2MB) { Move-Item -LiteralPath $log -Destination "$log.old" -Force -ErrorAction SilentlyContinue }
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $m" | Out-File $log -Append -Encoding utf8
}

$upsCfg = if (Get-Command Get-UpsConfig -ErrorAction SilentlyContinue) { Get-UpsConfig $dir } else {
    [pscustomobject]@{ enabled = $true; stopVMs = $true; stopDocker = $true; holdWatchdogMinutes = 30; maxWaitSeconds = 285 }
}
$helper = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*VM-Helper.ps1*' })
Write-Log "--- старт$(if ($Test) {' (ТЕСТ)'}); пользователь: $env:USERNAME; помощник запущен: $($helper.Count -gt 0); причина: $Reason"

if ($Test) {
    $hwTxt = ''
    if (Get-Command Get-UpsHardwareStatus -ErrorAction SilentlyContinue) {
        try { $hw = Get-UpsHardwareStatus; $hwTxt = "`nИБП: $(Escape-TelegramHtml $hw.summary)" } catch {}
    }
    $ok = Send-Telegram ("🧪 <b>$(Escape-TelegramHtml $env:COMPUTERNAME)</b>: тест сценария отключения питания — связь с Telegram есть, помощник ВМ $(if ($helper) {'работает'} else {'НЕ запущен'}).$hwTxt`nНичего не выключалось.") -Retries 1 -RetryDelaySeconds 0 -TimeoutSec 10
    Write-Log "тест: Telegram $ok"; exit
}

if (-not $upsCfg.enabled) {
    Write-Log 'обработка ИБП выключена в ups-config.json — выход'
    exit 0
}

# 1. СНАЧАЛА ставим паузу сторожа и отдаём команду выключения ВМ/Docker — сеть при отключении света может не работать!
$holdMin = [Math]::Max(5, [int]$upsCfg.holdWatchdogMinutes)
[IO.File]::WriteAllText((Join-Path $dir 'watchdog-ups-until.txt'), [datetime]::UtcNow.AddMinutes($holdMin).ToString('o'))

if (-not $upsCfg.stopVMs -and -not $upsCfg.stopDocker) {
    Write-Log 'в ups-config.json отключена остановка и ВМ, и Docker — завершение без ожидания'
    exit 0
}

if (-not $helper) {
    Write-Log 'помощник VM-Helper не запущен (headless / служба без входа) — выполняю прямую остановку ВМ и Docker'
    if (Test-Path -LiteralPath (Join-Path $dir 'VM-Common.ps1')) { . (Join-Path $dir 'VM-Common.ps1') }
    $reasonTxt = if ($Reason) { " ($(Escape-TelegramHtml $Reason))" } else { '' }
    Send-Telegram "⚡ <b>$(Escape-TelegramHtml $env:COMPUTERNAME)</b>: ИБП начал выключение$reasonTxt — штатно выключаю сервисы (режим службы)" -Retries 1 -RetryDelaySeconds 0 -TimeoutSec 5 | Out-Null

    $vmrun  = if (Get-Command Resolve-VMRunExe -ErrorAction SilentlyContinue) { Resolve-VMRunExe } else { 'C:\Program Files\VMware\VMware Workstation\vmrun.exe' }
    $docker = if (Get-Command Resolve-DockerExe -ErrorAction SilentlyContinue) { Resolve-DockerExe } else { 'C:\Program Files\Docker\Docker\resources\bin\docker.exe' }
    $stoppedVms = @(); $leftVms = @(); $contCount = 0

    if ($upsCfg.stopVMs -and (Test-Path -LiteralPath $vmrun)) {
        $runningVms = @(& $vmrun list 2>$null | Select-Object -Skip 1 | Where-Object { $_ -like '*.vmx' })
        Write-Log "прямая остановка ВМ: $($runningVms -join ', ')"
        foreach ($vmx in $runningVms) {
            if ($vmx -match '["\r\n]') { continue }
            $tools = (& $vmrun -T ws checkToolsState $vmx 2>$null) -eq 'running'
            $a = if ($tools) { "-T ws stop `"$vmx`" soft" } else { "-T ws suspend `"$vmx`"" }
            Start-Process $vmrun -ArgumentList $a -WindowStyle Hidden
        }
        $vmDead = (Get-Date).AddSeconds([Math]::Min(220, [Math]::Max(60, [int]$upsCfg.maxWaitSeconds - 45)))
        while ((Get-Date) -lt $vmDead -and (@(& $vmrun list 2>$null | Where-Object { $runningVms -contains $_ }).Count)) { Start-Sleep -Seconds 3 }
        $leftVms = @(& $vmrun list 2>$null | Where-Object { $runningVms -contains $_ })
        foreach ($vmx in $leftVms) { & $vmrun -T ws suspend $vmx 2>&1 | Out-Null }
        $leftVms = @(& $vmrun list 2>$null | Where-Object { $runningVms -contains $_ })
        $stoppedVms = @($runningVms | ForEach-Object { '{0} ({1})' -f [IO.Path]::GetFileNameWithoutExtension($_), $(if ($leftVms -contains $_) { 'НЕ остановлена' } else { 'остановлена' }) })
    }
    if ($upsCfg.stopDocker -and (Test-Path -LiteralPath $docker)) {
        $cont = @(& $docker ps --format '{{.Names}}' 2>$null | Where-Object { $_ })
        if ($cont.Count -gt 0) {
            [IO.File]::WriteAllLines((Join-Path $dir 'docker-restart-after-boot.txt'), [string[]]$cont, (New-Object Text.UTF8Encoding $false))
            & $docker stop --time 20 @cont 2>&1 | Out-Null
            $contCount = $cont.Count
        }
    }
    Write-Log "прямая остановка завершена: ВМ=$($stoppedVms -join '; '); контейнеров=$contCount"
    $vmLines = ($stoppedVms | ForEach-Object { "• $(Escape-TelegramHtml ([string]$_))" }) -join "`n"
    Send-Telegram ("🔌 <b>$(Escape-TelegramHtml $env:COMPUTERNAME)</b>: сервисы остановлены (служба), Windows выключается`n" + $(if ($vmLines) { $vmLines + "`n" } else { '' }) + "контейнеров остановлено: $contCount") -Retries 1 -RetryDelaySeconds 0 -TimeoutSec 5 | Out-Null
    exit 0
}

New-Item -ItemType Directory -Force $req | Out-Null
Remove-Item (Join-Path $req 'stopall.done') -Force -ErrorAction SilentlyContinue
$payload = [ordered]@{
    time       = (Get-Date).ToString('o')
    stopVMs    = [bool]$upsCfg.stopVMs
    stopDocker = [bool]$upsCfg.stopDocker
} | ConvertTo-Json -Compress
$stopTmp = Join-Path $req 'stopall.cmd.tmp'
[IO.File]::WriteAllText($stopTmp, $payload, (New-Object Text.UTF8Encoding $false))
[IO.File]::Move($stopTmp, (Join-Path $req 'stopall.cmd'))

# 2. Только после запуска штатной остановки шлём быстрое уведомление (1 попытка, таймаут 5 с — не тормозит ИБП)
$reasonTxt = if ($Reason) { " ($(Escape-TelegramHtml $Reason))" } else { '' }
Send-Telegram "⚡ <b>$(Escape-TelegramHtml $env:COMPUTERNAME)</b>: ИБП начал выключение$reasonTxt — штатно выключаю сервисы" -Retries 1 -RetryDelaySeconds 0 -TimeoutSec 5 | Out-Null

$maxWait = [Math]::Max(60, [int]$upsCfg.maxWaitSeconds)
$deadline = (Get-Date).AddSeconds($maxWait)
while ((Get-Date) -lt $deadline -and -not (Test-Path (Join-Path $req 'stopall.done'))) { Start-Sleep -Seconds 3 }

if (Test-Path (Join-Path $req 'stopall.done')) {
    $r = Get-Content (Join-Path $req 'stopall.done') -Raw -Encoding utf8 | ConvertFrom-Json
    Write-Log "готово: $($r.vms -join '; '); контейнеров: $($r.containers)"
    $vmLines = ($r.vms | ForEach-Object { "• $(Escape-TelegramHtml ([string]$_))" }) -join "`n"
    Send-Telegram ("🔌 <b>$(Escape-TelegramHtml $env:COMPUTERNAME)</b>: сервисы остановлены, Windows выключается`n" + $(if ($vmLines) { $vmLines + "`n" } else { '' }) + "контейнеров остановлено: $($r.containers)") -Retries 1 -RetryDelaySeconds 0 -TimeoutSec 5 | Out-Null
} else {
    Write-Log "помощник не успел за $maxWait с"
    Send-Telegram "⚠️ <b>$(Escape-TelegramHtml $env:COMPUTERNAME)</b>: ВМ не успели штатно выключиться за $maxWait с, Windows выключается" -Retries 1 -RetryDelaySeconds 0 -TimeoutSec 5 | Out-Null
}
