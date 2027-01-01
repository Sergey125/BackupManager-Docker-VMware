# Применяет расписание бэкапа (дни недели и время) к задаче Планировщика Windows без сброса учётной записи.
# Запускается из GUI (раздел «Расписание») с запросом UAC при необходимости.

param(
    [string]$TaskName = 'BackupManager',
    [string]$Days = 'Friday',
    [string]$Time = '01:00',
    [switch]$DisableTask
)

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $dis = if ($DisableTask) { ' -DisableTask' } else { '' }
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -TaskName `"$TaskName`" -Days `"$Days`" -Time `"$Time`"$dis"
    exit
}

$dayList = @($Days -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if (-not $dayList.Count) { $dayList = @('Friday') }
if ($Time -notmatch '^\d{2}:\d{2}$') { $Time = '01:00' }

try {
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if (-not $task) {
        Write-Host "Задача «$TaskName» ещё не создана — сначала выполните Install-VMBackup.ps1 (чтобы задать пароль учётной записи)." -ForegroundColor Yellow
        Read-Host 'Нажмите Enter' | Out-Null
        exit 1
    }
    $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $dayList -At $Time
    $task.Settings.StopIfGoingOnBatteries = $false
    Set-ScheduledTask -TaskName $TaskName -Trigger $trigger -Settings $task.Settings -ErrorAction Stop | Out-Null
    if ($DisableTask) { Disable-ScheduledTask -TaskName $TaskName | Out-Null }
    else { Enable-ScheduledTask -TaskName $TaskName | Out-Null }
    $info = Get-ScheduledTaskInfo -TaskName $TaskName
    Write-Host "Расписание «$TaskName» обновлено: $($dayList -join ', ') в $Time." -ForegroundColor Green
    Write-Host "Следующий запуск: $($info.NextRunTime)"
} catch {
    Write-Host "ОШИБКА: $($_.Exception.Message)" -ForegroundColor Red
}
Read-Host 'Нажмите Enter для выхода' | Out-Null
