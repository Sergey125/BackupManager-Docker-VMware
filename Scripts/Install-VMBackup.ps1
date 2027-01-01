# Создаёт или обновляет задачу Планировщика (по умолчанию «BackupManager») для бэкапа Docker и ВМ на Backup-VMs.ps1
# в режиме "Выполнять для всех пользователей" (пароль вводится в окне Windows и хранится Планировщиком).
# Запускать от администратора (скрипт сам запросит UAC). Если задача уже есть — её триггер обновляется при передаче -Days/-Time, а StopIfGoingOnBatteries отключается.

param(
    [string]$UserId = '',
    [string]$TaskName = 'BackupManager',
    [string]$Days = 'Friday',
    [string]$Time = '01:00'
)

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $extra = ''
    if ($UserId) { $extra += " -UserId `"$UserId`"" }
    if ($TaskName) { $extra += " -TaskName `"$TaskName`"" }
    if ($Days) { $extra += " -Days `"$Days`"" }
    if ($Time) { $extra += " -Time `"$Time`"" }
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"$extra"
    exit
}

if (-not $UserId) { $UserId = [Security.Principal.WindowsIdentity]::GetCurrent().Name }
if (-not $TaskName) { $TaskName = 'BackupManager' }
$dayList = @($Days -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if (-not $dayList.Count) { $dayList = @('Friday') }
if ($Time -notmatch '^\d{2}:\d{2}$') { $Time = '01:00' }

$scriptPath = Join-Path $PSScriptRoot 'Backup-VMs.ps1'
$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$scriptPath`""

Write-Host "Введите пароль учётной записи $UserId (нужен, чтобы бэкап шёл и без входа в систему)."
$cred = Get-Credential -UserName $UserId -Message "Пароль $UserId для задачи бэкапа «$TaskName»"
if (-not $cred) { Write-Host 'Отменено.'; Read-Host | Out-Null; exit }

try {
    $trigger  = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $dayList -At $Time
    $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($existing) {
        $existing.Settings.StopIfGoingOnBatteries = $false
        Set-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $existing.Settings -User $cred.UserName `
            -Password $cred.GetNetworkCredential().Password -ErrorAction Stop | Out-Null
    } else {
        $settings = New-ScheduledTaskSettingsSet -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -StartWhenAvailable
        $settings.DisallowStartIfOnBatteries = $true
        Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings `
            -User $cred.UserName -Password $cred.GetNetworkCredential().Password -RunLevel Highest `
            -Description 'Еженедельный бэкап Docker и ВМ VMware (Backup Manager)' -Force -ErrorAction Stop | Out-Null
    }
    $t = Get-ScheduledTask -TaskName $TaskName
    Write-Host "`nГотово: $TaskName" -ForegroundColor Green
    Write-Host "  Действие:  $($t.Actions[0].Execute) $($t.Actions[0].Arguments)"
    Write-Host "  Режим:     $($t.Principal.LogonType) (выполнять для всех пользователей)"
    Write-Host "  Расписание: $($dayList -join ', ') в $Time"
    Write-Host "  Следующий запуск: $(($t | Get-ScheduledTaskInfo).NextRunTime)"
} catch {
    Write-Host "`nОШИБКА: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host 'Чаще всего это неверный пароль — запустите установщик ещё раз.'
}
Write-Host "`nНажмите Enter для выхода."
Read-Host | Out-Null
