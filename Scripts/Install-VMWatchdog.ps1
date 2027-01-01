# Регистрирует задачу Планировщика «VMware VM Watchdog»: проверка выбранных ВМ раз в минуту в сеансе пользователя.
# Автоматически подставляет текущего пользователя и текущий каталог скриптов.

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit
}

$dir  = $PSScriptRoot
$vbs  = Join-Path $dir 'Start-VMWatchdog.vbs'
$name = 'VMware VM Watchdog'
$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name

Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue

$action    = New-ScheduledTaskAction -Execute 'C:\Windows\System32\wscript.exe' -Argument "//B //NoLogo `"$vbs`"" -WorkingDirectory $dir
$tTime     = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1)
$tLogon    = New-ScheduledTaskTrigger -AtLogOn -User $user
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 4) -MultipleInstances IgnoreNew -StartWhenAvailable

Register-ScheduledTask -TaskName $name -Action $action -Trigger @($tTime, $tLogon) -Principal $principal -Settings $settings `
    -Description 'Сторож ВМ VMware: перезапуск упавших ВМ с задержкой; автопауза во время бэкапа, ИБП и обслуживания.' -Force | Format-Table TaskName, State

Write-Host 'Задача «VMware VM Watchdog» установлена. Нажмите Enter для выхода.' -ForegroundColor Green
Read-Host | Out-Null
