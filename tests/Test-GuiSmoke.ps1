# Реальный сквозной GUI Smoke-тест на Windows PowerShell 5.1:
#   1. Запускает Backup-Settings.ps1 -SmokeTest (проверяет построение всех 14 разделов, загрузку PNG/DIB ICO, переключение вкладок и чистое закрытие).
#   2. Запускает Backup-Settings.ps1 -SmokeTest поверх минимального legacy v1.0 конфига (без storage/preflight/schedule/encryption).
#   3. Запускает собранный BackupManager.exe -SmokeTest (проверяет C# SplashForm, BM_SPLASH_EVENT и чистый выход с кодом 0).

param([string]$LauncherExe = '')

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Path $PSScriptRoot -Parent
$scriptsDir = Join-Path $repoRoot 'Scripts'
$guiScript = Join-Path $scriptsDir 'Backup-Settings.ps1'

# 1. Прямой запуск Backup-Settings.ps1 -SmokeTest
$errLog = Join-Path $scriptsDir 'Backup-Settings-error.log'
if (Test-Path -LiteralPath $errLog) { Remove-Item -LiteralPath $errLog -Force }

$p1 = Start-Process powershell.exe -ArgumentList @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', $guiScript, '-SmokeTest') -PassThru -WindowStyle Hidden
if (-not $p1.WaitForExit(30000)) {
    try { $p1.Kill() } catch {}
    throw 'Backup-Settings.ps1 -SmokeTest timed out after 30s'
}
if ($p1.ExitCode -ne 0 -or (Test-Path -LiteralPath $errLog)) {
    $detail = if (Test-Path -LiteralPath $errLog) { Get-Content -LiteralPath $errLog -Raw } else { "ExitCode=$($p1.ExitCode)" }
    throw "Backup-Settings.ps1 -SmokeTest failed:`n$detail"
}
'PASS: Backup-Settings.ps1 -SmokeTest built all 14 pages, loaded PNG/DIB icon, switched tabs, and exited cleanly'

# 2. Запуск GUI поверх минимального устаревшего v1.0 backup-vms.json (без новых секций)
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("BM-GuiLegacy-" + [guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Force $tmp | Out-Null
    foreach ($f in (Get-ChildItem -LiteralPath $scriptsDir -File)) {
        Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $tmp $f.Name) -Force
    }
    [IO.File]::WriteAllText((Join-Path $tmp 'backup-vms.json'), '{"nas":"\\\\10.0.0.1\\Share","vms":[]}', (New-Object Text.UTF8Encoding $false))
    [IO.File]::WriteAllText((Join-Path $tmp 'autostart-vms.json'), '{"vms":[]}', (New-Object Text.UTF8Encoding $false))
    Remove-Item -LiteralPath (Join-Path $tmp 'watchdog-vms.json') -Force -ErrorAction SilentlyContinue

    $p2 = Start-Process powershell.exe -ArgumentList @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $tmp 'Backup-Settings.ps1'), '-SmokeTest') -PassThru -WindowStyle Hidden
    if (-not $p2.WaitForExit(30000)) {
        try { $p2.Kill() } catch {}
        throw 'Legacy config GUI -SmokeTest timed out'
    }
    $legacyErr = Join-Path $tmp 'Backup-Settings-error.log'
    if ($p2.ExitCode -ne 0 -or (Test-Path -LiteralPath $legacyErr)) {
        $detail = if (Test-Path -LiteralPath $legacyErr) { Get-Content -LiteralPath $legacyErr -Raw } else { "ExitCode=$($p2.ExitCode)" }
        throw "Legacy config GUI -SmokeTest failed:`n$detail"
    }
    'PASS: Backup-Settings.ps1 handles minimal legacy v1.0 configs without crashing'

    # 3. Тест нативного BackupManager.exe (C# SplashForm + BM_SPLASH_EVENT + zero stderr)
    if ($LauncherExe -and (Test-Path -LiteralPath $LauncherExe)) {
        $exeDir = Join-Path $tmp 'exe_test'
        New-Item -ItemType Directory -Force (Join-Path $exeDir 'Scripts') | Out-Null
        Copy-Item -LiteralPath $LauncherExe -Destination (Join-Path $exeDir 'BackupManager.exe') -Force
        foreach ($f in (Get-ChildItem -LiteralPath $scriptsDir -File)) {
            Copy-Item -LiteralPath $f.FullName -Destination (Join-Path (Join-Path $exeDir 'Scripts') $f.Name) -Force
        }
        $p3 = Start-Process -FilePath (Join-Path $exeDir 'BackupManager.exe') -ArgumentList '-SmokeTest' -WorkingDirectory $exeDir -PassThru
        if (-not $p3.WaitForExit(35000)) {
            try { $p3.Kill() } catch {}
            throw 'BackupManager.exe -SmokeTest timed out'
        }
        if ($p3.ExitCode -ne 0) {
            throw "BackupManager.exe -SmokeTest failed with ExitCode=$($p3.ExitCode)"
        }
        'PASS: BackupManager.exe -SmokeTest (C# SplashForm + BM_SPLASH_EVENT) launched GUI and exited 0'
    }
} finally {
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}
