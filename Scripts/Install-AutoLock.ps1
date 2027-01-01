# Опциональный безопасный помощник для сценария «Sysinternals Autologon + Docker Desktop»:
# создаёт задачу Планировщика «BackupManager AutoLock», которая сразу после автоматического входа
# в систему блокирует экран Windows (LockWorkStation), оставляя сеанс и Docker Desktop работающими под паролем.

param([switch]$Remove)

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $rm = if ($Remove) { ' -Remove' } else { '' }
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"$rm"
    exit
}

$name = 'BackupManager AutoLock'
$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name

Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
if ($Remove) {
    Write-Host "Задача «$name» удалена." -ForegroundColor Yellow
    Read-Host 'Нажмите Enter для выхода' | Out-Null
    exit 0
}

$action    = New-ScheduledTaskAction -Execute 'rundll32.exe' -Argument 'user32.dll,LockWorkStation'
$trigger   = New-ScheduledTaskTrigger -AtLogOn -User $user
$trigger.Delay = 'PT5S'
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 2)

Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger -Principal $principal -Settings $settings `
    -Description 'Автоматическая блокировка экрана через 5 с после входа в Windows (для безопасного автовхода с Docker Desktop).' -Force | Format-Table TaskName, State

Write-Host "Готово! При каждом входе $user экран будет автоматически блокироваться через 5 с." -ForegroundColor Green
Write-Host 'Для автовхода используйте официальную утилиту Microsoft Sysinternals Autologon (хранит пароль в LSA).'
Read-Host 'Нажмите Enter для выхода' | Out-Null
