# Сквозные автотесты установщика BackupManager-Setup.exe на Windows:
#   1. Проверка режима «Установить» на пустой папке (--ui-smoke -> реальное WinForms-окно и текст кнопки).
#   2. Полная чистая установка (--silent) и проверка всех файлов.
#   3. Проверка режима «Обновить» поверх установленной старой версии v2.0.0 (--ui-smoke -> кнопка «Обновить»).
#   4. Полное обновление (--silent): снимок Scripts\_backups\, сохранение конфигов byte-for-byte, обновление version.json.
#   5. Обновление плоской legacy-папки Scripts (без подпапки Scripts).
#   6. Запуск установленного BackupManager.exe -SmokeTest.

param([string]$SetupExe = '')

$ErrorActionPreference = 'Stop'
if (-not $SetupExe -or -not (Test-Path -LiteralPath $SetupExe)) {
    throw "Не найден файл установщика: $SetupExe"
}
$SetupExe = [IO.Path]::GetFullPath($SetupExe)
$repoRoot = Split-Path -Path $PSScriptRoot -Parent
$expectedVer = ((Get-Content -LiteralPath (Join-Path $repoRoot 'VERSION') -Raw -Encoding utf8) + '').Trim()

function Invoke-Setup([string[]]$SetupArgs) {
    $p = Start-Process -FilePath $SetupExe -ArgumentList $SetupArgs -PassThru
    if (-not $p.WaitForExit(45000)) {
        try { $p.Kill() } catch {}
        throw "BackupManager-Setup.exe timed out: $($SetupArgs -join ' ')"
    }
    return $p.ExitCode
}

function Assert-Eq($actual, $expected, [string]$label) {
    if ($actual -ne $expected) { throw "ASSERT FAILED [$label]: expected '$expected', got '$actual'" }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("BM-SetupTest-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force $tmp | Out-Null

try {
    $freshDir = Join-Path $tmp 'FreshApp'
    $out1 = Join-Path $tmp 'ui_install.json'
    $rc = Invoke-Setup @('--ui-smoke', '--dir', $freshDir, '--out', $out1)
    Assert-Eq $rc 0 'ui-smoke fresh exit code'
    $r1 = Get-Content -LiteralPath $out1 -Raw -Encoding utf8 | ConvertFrom-Json
    Assert-Eq $r1.ok $true 'ui-smoke fresh ok'
    Assert-Eq $r1.mode 'install' 'ui-smoke fresh mode'
    Assert-Eq $r1.buttonText 'Установить' 'ui-smoke fresh button text'
    'PASS: BackupManager-Setup.exe shows "Установить" when no prior version exists'

    $out2 = Join-Path $tmp 'silent_install.json'
    $rc = Invoke-Setup @('--silent', '--dir', $freshDir, '--no-shortcuts', '--no-launch', '--out', $out2)
    Assert-Eq $rc 0 'silent install exit code'
    $r2 = Get-Content -LiteralPath $out2 -Raw -Encoding utf8 | ConvertFrom-Json
    Assert-Eq $r2.ok $true 'silent install ok'
    Assert-Eq $r2.mode 'install' 'silent install mode'
    foreach ($req in @('BackupManager.exe', 'Scripts\Backup-Settings.ps1', 'Scripts\version.json', 'Scripts\backup-vms.json', 'Launcher\BackupManagerLauncher.cs', 'Launcher\BackupManagerService.cs')) {
        if (-not (Test-Path -LiteralPath (Join-Path $freshDir $req))) {
            throw "Missing installed file: $req"
        }
    }
    if (Test-Path -LiteralPath (Join-Path $freshDir 'BackupManagerService.exe')) {
        throw 'Unexpected separate BackupManagerService.exe found (should be unified into BackupManager.exe)'
    }
    'PASS: Silent fresh install unpacked all binaries, scripts, templates, and launcher sources'

    # Имитируем старую установленную версию v2.0.0 с пользовательскими конфигами
    $oldVerJson = '{"version":"2.0.0","date":"2026-12-01"}'
    $customBackupJson = '{"nas":"\\\\10.99.0.5\\MySecretShare","vms":[{"name":"MyCustomVM","enabled":true,"vmx":"D:\\VMs\\Custom.vmx","dest":"\\\\10.99.0.5\\MySecretShare\\Custom"}]}'
    $customTgJson = '{"token":"999999:USER_SECRET_TOKEN","apiBase":"https://api.telegram.org","recipients":[{"id":"123456","name":"Me","enabled":true}]}'
    $utf8NoBom = New-Object Text.UTF8Encoding $false
    [IO.File]::WriteAllText((Join-Path $freshDir 'Scripts\version.json'), $oldVerJson, $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $freshDir 'Scripts\backup-vms.json'), $customBackupJson, $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $freshDir 'Scripts\telegram.json'), $customTgJson, $utf8NoBom)

    $out3 = Join-Path $tmp 'ui_update.json'
    $rc = Invoke-Setup @('--ui-smoke', '--dir', $freshDir, '--out', $out3)
    Assert-Eq $rc 0 'ui-smoke update exit code'
    $r3 = Get-Content -LiteralPath $out3 -Raw -Encoding utf8 | ConvertFrom-Json
    Assert-Eq $r3.ok $true 'ui-smoke update ok'
    Assert-Eq $r3.mode 'update' 'ui-smoke update mode'
    Assert-Eq $r3.buttonText 'Обновить' 'ui-smoke update button text'
    Assert-Eq $r3.existingVersion '2.0.0' 'ui-smoke detected old version'
    'PASS: BackupManager-Setup.exe detects existing v2.0.0 and switches button to "Обновить"'

    $out4 = Join-Path $tmp 'silent_update.json'
    $rc = Invoke-Setup @('--silent', '--dir', $freshDir, '--no-shortcuts', '--no-launch', '--out', $out4)
    Assert-Eq $rc 0 'silent update exit code'
    $r4 = Get-Content -LiteralPath $out4 -Raw -Encoding utf8 | ConvertFrom-Json
    Assert-Eq $r4.ok $true 'silent update ok'
    Assert-Eq $r4.mode 'update' 'silent update mode'
    if ([int]$r4.filesSkippedProtected -lt 2) { throw "Expected >=2 protected config files skipped, got $($r4.filesSkippedProtected)" }
    if (-not $r4.snapshotDir -or -not (Test-Path -LiteralPath $r4.snapshotDir)) { throw "Expected pre-update snapshot directory to exist" }
    $curVerObj = Get-Content -LiteralPath (Join-Path $freshDir 'Scripts\version.json') -Raw -Encoding utf8 | ConvertFrom-Json
    Assert-Eq $curVerObj.version $expectedVer 'updated version.json'
    Assert-Eq ([IO.File]::ReadAllText((Join-Path $freshDir 'Scripts\backup-vms.json'), $utf8NoBom)) $customBackupJson 'backup-vms.json preserved byte-for-byte'
    Assert-Eq ([IO.File]::ReadAllText((Join-Path $freshDir 'Scripts\telegram.json'), $utf8NoBom)) $customTgJson 'telegram.json preserved byte-for-byte'
    'PASS: Silent update created snapshot, updated EXE+scripts, and preserved user configs byte-for-byte'

    # Тест 5: плоская legacy-папка Scripts (без подпапки Scripts)
    $flatDir = Join-Path $tmp 'LegacyFlatScripts'
    New-Item -ItemType Directory -Force $flatDir | Out-Null
    [IO.File]::WriteAllText((Join-Path $flatDir 'Backup-Settings.ps1'), '# old v1.5 script', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $flatDir 'version.json'), '{"version":"1.5.0"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $flatDir 'backup-vms.json'), $customBackupJson, $utf8NoBom)

    $out5 = Join-Path $tmp 'flat_update.json'
    $rc = Invoke-Setup @('--silent', '--dir', $flatDir, '--no-shortcuts', '--no-launch', '--out', $out5)
    Assert-Eq $rc 0 'flat update exit code'
    $r5 = Get-Content -LiteralPath $out5 -Raw -Encoding utf8 | ConvertFrom-Json
    Assert-Eq $r5.ok $true 'flat update ok'
    Assert-Eq $r5.mode 'update' 'flat update mode'
    Assert-Eq $r5.buttonText 'Обновить' 'flat update button'
    if (-not (Test-Path -LiteralPath (Join-Path $flatDir 'BackupManager.exe'))) { throw 'Flat update did not place BackupManager.exe' }
    Assert-Eq ([IO.File]::ReadAllText((Join-Path $flatDir 'backup-vms.json'), $utf8NoBom)) $customBackupJson 'flat update preserved backup-vms.json'
    'PASS: Legacy flat Scripts folder updates in-place with BackupManager.exe and preserves configs'

    # Тест 6: запуск установленного BackupManager.exe -SmokeTest поверх обновлённой папки с пользовательскими конфигами
    $pGui = Start-Process -FilePath (Join-Path $freshDir 'BackupManager.exe') -ArgumentList '-SmokeTest' -WorkingDirectory $freshDir -PassThru
    if (-not $pGui.WaitForExit(35000)) {
        try { $pGui.Kill() } catch {}
        throw 'Installed BackupManager.exe -SmokeTest timed out'
    }
    Assert-Eq $pGui.ExitCode 0 'installed BackupManager.exe -SmokeTest exit code'
    'PASS: Installed BackupManager.exe -SmokeTest launched cleanly after Setup update'
} finally {
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    # Чистим временные ключи реестра от CI-теста
    try { Remove-Item -Path 'HKCU:\Software\BackupManager' -Recurse -Force -ErrorAction SilentlyContinue } catch {}
    try { Remove-Item -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\BackupManager' -Recurse -Force -ErrorAction SilentlyContinue } catch {}
}
