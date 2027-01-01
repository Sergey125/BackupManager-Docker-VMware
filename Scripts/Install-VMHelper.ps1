# Добавляет помощник ВМ (Start-VMHelper.vbs) в автозагрузку текущего пользователя (HKCU\...\Run)
# и сразу запускает его, если он ещё не работает. Права администратора не требуются.

param([switch]$Silent)

$vbs = Join-Path $PSScriptRoot 'Start-VMHelper.vbs'
if (-not (Test-Path -LiteralPath $vbs)) {
    if (-not $Silent) { Write-Host "Не найден файл: $vbs" -ForegroundColor Red }
    exit 1
}

$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$cmd = "wscript.exe //B //NoLogo `"$vbs`""
New-ItemProperty -Path $runKey -Name 'VM Helper' -Value $cmd -PropertyType String -Force | Out-Null

# Запускаем помощник сразу, если он ещё не запущен
$running = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like '*VM-Helper.ps1*' }
if (-not $running) {
    Start-Process 'wscript.exe' -ArgumentList "//B //NoLogo `"$vbs`"" -WorkingDirectory $PSScriptRoot
}

if (-not $Silent) {
    Write-Host "Автозапуск VM-Helper включён: $cmd" -ForegroundColor Green
}
