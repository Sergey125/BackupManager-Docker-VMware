# Регистрирует задачу Планировщика «UPS USB Monitor»: проверка состояния USB ИБП раз в минуту.
# Запускать от администратора (скрипт сам запросит UAC при необходимости).

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit
}

$dir  = $PSScriptRoot
$vbs  = Join-Path $dir 'Start-UPSMonitor.vbs'
$name = 'UPS USB Monitor'
$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name

Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue

$action    = New-ScheduledTaskAction -Execute 'C:\Windows\System32\wscript.exe' -Argument "//B //NoLogo `"$vbs`"" -WorkingDirectory $dir
$tTime     = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1)
$tLogon    = New-ScheduledTaskTrigger -AtLogOn -User $user
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 8) -MultipleInstances IgnoreNew -StartWhenAvailable

Register-ScheduledTask -TaskName $name -Action $action -Trigger @($tTime, $tLogon) -Principal $principal -Settings $settings `
    -Description 'Автоматический мониторинг USB ИБП (UPS): уведомления в Telegram и штатное выключение ВМ/Docker/Windows при разряде.' -Force | Format-Table TaskName, State

Write-Host 'Задача «UPS USB Monitor» установлена. Нажмите Enter для выхода.' -ForegroundColor Green
Read-Host | Out-Null
