# Регистрирует задачу Планировщика «Docker Container Watchdog»: проверка выбранных контейнеров раз в минуту.

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit
}

$dir  = $PSScriptRoot
$vbs  = Join-Path $dir 'Start-DockerWatchdog.vbs'
$name = 'Docker Container Watchdog'
$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name

Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue

$action    = New-ScheduledTaskAction -Execute 'C:\Windows\System32\wscript.exe' -Argument "//B //NoLogo `"$vbs`"" -WorkingDirectory $dir
$tTime     = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1)
$tLogon    = New-ScheduledTaskTrigger -AtLogOn -User $user
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 4) -MultipleInstances IgnoreNew -StartWhenAvailable

Register-ScheduledTask -TaskName $name -Action $action -Trigger @($tTime, $tLogon) -Principal $principal -Settings $settings `
    -Description 'Сторож контейнеров Docker Desktop: перезапуск упавших и алерты при Restarting/Unhealthy.' -Force | Format-Table TaskName, State

Write-Host 'Задача «Docker Container Watchdog» установлена. Нажмите Enter для выхода.' -ForegroundColor Green
Read-Host | Out-Null
