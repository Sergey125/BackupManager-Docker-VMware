# Создаёт или обновляет ярлык «Настройки бэкапа и автозапуска» на рабочем столе с фирменным значком BackupManager.ico.
# Можно запускать без прав администратора.

param([string]$ShortcutName = 'Настройки бэкапа и автозапуска')

$dir      = $PSScriptRoot
$parent   = Split-Path -Path $dir -Parent
$script   = Join-Path $dir 'Backup-Settings.ps1'
$icon     = Join-Path $dir 'BackupManager.ico'
$exePath  = @(
    (Join-Path $dir 'BackupManager.exe'),
    (Join-Path $parent 'BackupManager.exe')
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
$desktop  = [Environment]::GetFolderPath('Desktop')
$lnkPath  = Join-Path $desktop "$ShortcutName.lnk"

$wsh = New-Object -ComObject WScript.Shell
$sc  = $wsh.CreateShortcut($lnkPath)
if ($exePath) {
    $sc.TargetPath       = $exePath
    $sc.Arguments        = ''
    $sc.WorkingDirectory = [IO.Path]::GetDirectoryName($exePath)
    $sc.IconLocation     = "$exePath,0"
} else {
    $sc.TargetPath       = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'
    $sc.Arguments        = "-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$script`""
    $sc.WorkingDirectory = $dir
    if (Test-Path -LiteralPath $icon) { $sc.IconLocation = "$icon,0" }
}
$sc.Description      = 'Backup Manager — настройки бэкапа Docker и VMware, автозапуск, сторож и обновления'
$sc.Save()

Write-Host "Ярлык создан: $lnkPath$(if ($exePath) { " -> $exePath" })" -ForegroundColor Green
