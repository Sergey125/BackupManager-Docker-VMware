# Установка, обновление, запуск, остановка и удаление службы Windows «BackupManagerService».
# Безопасность:
#   - Пароль указанной учётной записи запрашивается в нативном окне Windows (Get-Credential) и передаётся
#     напрямую в Win32 CreateServiceW / ChangeServiceConfigW (Windows SCM / LSA Secrets).
#   - Пароль НИКОГДА не сохраняется в JSON/текстовых файлах и не передаётся в аргументах командной строки.
#   - Скрипт автоматически выдаёт выбранному пользователю право SeServiceLogonRight (Log on as a service)
#     и настраивает автоматический перезапуск службы при сбое.

param(
    [ValidateSet('Install', 'Uninstall', 'Start', 'Stop', 'Restart')][string]$Action = 'Install',
    [string]$RunAsUser = '',
    [ValidateSet('delayed', 'auto', 'manual')][string]$StartType = 'delayed',
    [string]$ExePath = ''
)

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $extra = "-Action $Action -StartType $StartType"
    if ($RunAsUser) { $extra += " -RunAsUser `"$RunAsUser`"" }
    if ($ExePath)   { $extra += " -ExePath `"$ExePath`"" }
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" $extra"
    exit
}

$ErrorActionPreference = 'Stop'
$dir = $PSScriptRoot
. (Join-Path $dir 'Service-Common.ps1')
$svcName = $script:ServiceName

try {
    if ($Action -eq 'Start') {
        Start-Service -Name $svcName -ErrorAction Stop
        Write-Host "Служба $svcName запущена." -ForegroundColor Green
        Read-Host 'Нажмите Enter для выхода' | Out-Null; exit 0
    }
    if ($Action -eq 'Stop') {
        Stop-Service -Name $svcName -Force -ErrorAction Stop
        Write-Host "Служба $svcName остановлена." -ForegroundColor Yellow
        Read-Host 'Нажмите Enter для выхода' | Out-Null; exit 0
    }
    if ($Action -eq 'Restart') {
        Restart-Service -Name $svcName -Force -ErrorAction Stop
        Write-Host "Служба $svcName перезапущена." -ForegroundColor Green
        Read-Host 'Нажмите Enter для выхода' | Out-Null; exit 0
    }
    if ($Action -eq 'Uninstall') {
        $ex = Get-Service -Name $svcName -ErrorAction SilentlyContinue
        if ($ex) {
            if ($ex.Status -ne 'Stopped') { Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue }
            & sc.exe delete $svcName | Out-Null
            Write-Host "Служба $svcName удалена." -ForegroundColor Yellow
        } else {
            Write-Host "Служба $svcName не установлена." -ForegroundColor Yellow
        }
        Read-Host 'Нажмите Enter для выхода' | Out-Null; exit 0
    }

    # --- Установка / обновление службы ---
    if (-not $ExePath) { $ExePath = Resolve-ServiceExePath $dir }
    if (-not $ExePath -or -not (Test-Path -LiteralPath $ExePath)) {
        Write-Host 'Файл BackupManagerService.exe не найден — собираю автоматически через Build-Exe.ps1...' -ForegroundColor Cyan
        $parent = Split-Path -Path $dir -Parent
        $targetExe = Join-Path $parent 'BackupManagerService.exe'
        & (Join-Path $dir 'Build-Exe.ps1') -ServiceOnly -ServiceOutFile $targetExe
        $ExePath = $targetExe
    }
    $ExePath = [IO.Path]::GetFullPath($ExePath)
    $binPath = "`"$ExePath`" --scripts-dir `"$dir`""

    $isLocalSystem = (-not $RunAsUser) -or ($RunAsUser -match '^(?i)(LocalSystem|NT AUTHORITY\\SYSTEM|SYSTEM)$')
    $acctName = $null
    $plainPwd = $null

    if ($isLocalSystem) {
        $acctName = 'LocalSystem'
        Write-Host 'Учётная запись службы: LocalSystem (без пароля).' -ForegroundColor Cyan
    } else {
        # Нормализуем имя пользователя: локальное имя -> .\User или DOMAIN\User
        $acctName = if ($RunAsUser -match '\\|@') { $RunAsUser } else { ".\$RunAsUser" }
        Write-Host "Введите пароль учётной записи $acctName (хранится Windows SCM в зашифрованном LSA Secrets, не сохраняется в файлах):"
        $cred = Get-Credential -UserName $acctName -Message "Пароль $acctName для службы $svcName"
        if (-not $cred) { Write-Host 'Установка отменена.' -ForegroundColor Yellow; Read-Host | Out-Null; exit 0 }
        $acctName = $cred.UserName
        if ($acctName -notmatch '\\|@') { $acctName = ".\$acctName" }
        $plainPwd = $cred.GetNetworkCredential().Password

        Write-Host "Выдаю право «Вход в качестве службы» (SeServiceLogonRight) для $acctName..." -ForegroundColor Cyan
        Grant-ServiceLogonRight $acctName
    }

    # Если служба уже работает — остановим перед обновлением конфигурации
    $existing = Get-Service -Name $svcName -ErrorAction SilentlyContinue
    if ($existing -and $existing.Status -ne 'Stopped') {
        Write-Host "Останавливаю текущую службу $svcName..."
        Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
    }

    # 2 = SERVICE_AUTO_START, 3 = SERVICE_DEMAND_START
    [uint32]$winStart = if ($StartType -eq 'manual') { 3 } else { 2 }
    Ensure-ServiceWin32Helper
    $rc = [BMWinSvc.Native]::CreateOrUpdateService(
        $svcName,
        'Backup Manager Service (Docker & VMware)',
        $binPath,
        $winStart,
        $(if ($isLocalSystem) { [NullString]::Value } else { $acctName }),
        $(if ($isLocalSystem) { [NullString]::Value } else { $plainPwd })
    )
    $plainPwd = $null
    if ($rc -ne 0) { throw "CreateOrUpdateService вернул ошибку Win32 #$rc (проверьте имя пользователя и пароль)." }

    & sc.exe description $svcName "Фоновая служба Backup Manager: автозапуск Docker и ВМ при старте ПК, мониторинг USB ИБП, сторож ВМ/Docker и плановые бэкапы." | Out-Null
    if ($StartType -eq 'delayed') {
        & sc.exe config $svcName start= delayed-auto | Out-Null
    }
    # Автоперезапуск службы при аварийном сбое (через 60 с, 60 с, 120 с; сброс счётчика через 24 ч)
    & sc.exe failure $svcName reset= 86400 actions= restart/60000/restart/60000/restart/120000 | Out-Null
    & sc.exe failureflag $svcName 1 | Out-Null

    Write-Host "Запускаю службу $svcName..." -ForegroundColor Cyan
    Start-Service -Name $svcName -ErrorAction Stop
    Start-Sleep -Seconds 2
    $st = Get-BackupManagerServiceStatus $dir
    Write-Host "`nГотово! Служба $svcName установлена и запущена." -ForegroundColor Green
    Write-Host "  Статус:         $($st.status)"
    Write-Host "  Учётная запись: $($st.account)"
    Write-Host "  Тип запуска:    $StartType ($($st.startMode))"
    Write-Host "  Исполняемый:    $ExePath"
} catch {
    Write-Host "`nОШИБКА: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host 'Если код 1069 — проверьте правильность пароля учётной записи Windows.'
}
Write-Host "`nНажмите Enter для выхода."
Read-Host | Out-Null
