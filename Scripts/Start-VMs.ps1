# Автозапуск виртуальных машин VMware Workstation (в фоне, без окна)
# Запускается задачей планировщика "VMware Autostart VMs" при старте ПК от имени пользователя. Список ВМ — autostart-vms.json.
# После запуска шлёт отчёт в Telegram (настройки в telegram.json).

. (Join-Path $PSScriptRoot 'Telegram.ps1')
. (Join-Path $PSScriptRoot 'VM-Common.ps1')

$vmrun = $script:vmrun
$log   = Join-Path $PSScriptRoot 'Start-VMs.log'
function Write-Log($msg) { Write-RotatedLog $log $msg }

# Не запускаем ВМ, если активна остановка от ИБП
$upsFile = Join-Path $PSScriptRoot 'watchdog-ups-until.txt'
if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'vm-requests\stopall.cmd')) {
    Write-Log 'обнаружен stopall.cmd — автозапуск отменён'
    exit 0
}
if (Test-Path -LiteralPath $upsFile) {
    try {
        $until = [datetime]::Parse((Get-Content -LiteralPath $upsFile -Raw -ErrorAction Stop)).ToUniversalTime()
        if ([datetime]::UtcNow -lt $until) {
            Write-Log "действует блокировка ИБП до $($until.ToLocalTime().ToString('HH:mm')) — автозапуск пропущен"
            exit 0
        }
    } catch {}
}

# Новые ВМ из библиотеки VMware — в списки автоматически (в автозапуск добавляются выключенными)
try {
    $sm = @(Sync-VMLists $PSScriptRoot)
    foreach ($m in $sm) { Write-Log "синхронизация: $m" }
    if ($sm) {
        $esc = @($sm | ForEach-Object { Escape-TelegramHtml $_ })
        Send-Telegram ("🆕 <b>$(Escape-TelegramHtml $env:COMPUTERNAME): списки ВМ обновлены</b>`n" + ($esc -join "`n")) | Out-Null
    }
} catch { Write-Log "синхронизация списков не удалась: $_" }

# Список ВМ — в autostart-vms.json ("enabled": false — не запускать при старте ПК)
$vms = @((Get-Content (Join-Path $PSScriptRoot 'autostart-vms.json') -Raw -Encoding utf8 | ConvertFrom-Json).vms |
         Where-Object { $_.enabled } | ForEach-Object { $_.vmx })

Write-Log '--- старт ---'
if (-not $vms.Count) { Write-Log 'нет включённых ВМ в autostart-vms.json — выход'; exit 0 }
$running = & $vmrun list 2>$null
$sessMode = Get-VmSessionMode $PSScriptRoot
$helperUp = Test-VMHelperRunning
$useHelperOnly = (Test-Session0) -and (($sessMode -eq 'interactive-only') -or ($sessMode -eq 'auto' -and $helperUp))
Write-Log "режим сеанса ВМ: $sessMode; Session0=$(Test-Session0); VM-Helper=$helperUp; делегировать помощнику=$useHelperOnly"

$pending = @()
foreach ($vmx in $vms) {
    if (-not (Test-Path -LiteralPath $vmx)) { Write-Log "НЕ НАЙДЕН: $vmx"; continue }
    if ($running -contains $vmx) { Write-Log "уже запущена: $vmx"; continue }
    if ($useHelperOnly) { $pending += $vmx; continue }
    $out = & $vmrun -T ws start $vmx nogui 2>&1
    Write-Log "start (прямой) $vmx -> код $LASTEXITCODE $out"
    if ($LASTEXITCODE -ne 0 -or -not (Test-VMRunning $vmx)) { $pending += $vmx }
    Start-Sleep -Seconds 10
}

# Что не запущено напрямую — передаём VM-Helper (если режим interactive-only или помощник работает)
$pending = @($pending | Where-Object { -not (Test-VMRunning $_) })
if ($pending -and ($useHelperOnly -or $helperUp)) {
    New-Item -ItemType Directory -Force $script:vmReqDir | Out-Null
    foreach ($vmx in $pending) {
        $reqPath = Join-Path $script:vmReqDir ("{0}.req" -f [guid]::NewGuid())
        $tmpPath = "$reqPath.tmp"
        [IO.File]::WriteAllText($tmpPath, $vmx, (New-Object Text.UTF8Encoding $false))
        [IO.File]::Move($tmpPath, $reqPath)
        Write-Log "запрос помощнику: $vmx"
    }
    $deadline = (Get-Date).AddMinutes(10)
    while ((Get-Date) -lt $deadline -and ($pending | Where-Object { -not (Test-VMRunning $_) })) { Start-Sleep -Seconds 10 }
}

# Итоговая проверка и отчёт
Start-Sleep -Seconds 30
$running = & $vmrun list 2>$null
$lines = foreach ($vmx in $vms) {
    $name = Escape-TelegramHtml ([IO.Path]::GetFileNameWithoutExtension($vmx))
    if ($running -contains $vmx) { "✅ $name" } else { "❌ $name — не запущена" }
}
$ok = @($lines | Where-Object { $_ -like '✅*' }).Count
$msg = "🖥 <b>$(Escape-TelegramHtml $env:COMPUTERNAME)</b> включён`nВиртуальные машины: $ok из $($vms.Count)`n`n" + ($lines -join "`n")
if (Send-Telegram $msg) { Write-Log 'отчёт отправлен в Telegram' } else { Write-Log 'отчёт в Telegram НЕ отправлен' }
