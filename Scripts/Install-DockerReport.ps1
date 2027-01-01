# Регистрирует задачу Планировщика «Docker Startup Report»: отчёт в Telegram о контейнерах Docker после загрузки ПК
# и восстановление контейнеров, остановленных перед отключением ИБП.

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit
}

$dir        = $PSScriptRoot
$scriptPath = Join-Path $dir 'Docker-Report.ps1'
$name       = 'Docker Startup Report'
$user       = [Security.Principal.WindowsIdentity]::GetCurrent().Name

Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue

$action    = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$scriptPath`""
$trigger   = New-ScheduledTaskTrigger -AtLogOn -User $user
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 30) -MultipleInstances IgnoreNew

Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger -Principal $principal -Settings $settings `
    -Description 'Отчёт о контейнерах Docker в Telegram после загрузки ПК и восстановление после ИБП.' -Force | Format-Table TaskName, State

Write-Host 'Задача «Docker Startup Report» установлена. Нажмите Enter для выхода.' -ForegroundColor Green
Read-Host | Out-Null
