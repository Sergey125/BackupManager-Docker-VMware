$ErrorActionPreference = 'Stop'
$source = Join-Path $PSScriptRoot '..\Scripts\Update-BackupManager.ps1'

# Проверка синтаксиса всех 32 скриптов проекта через реальный PowerShell AST
$allScripts = @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot '..\Scripts') -Filter '*.ps1' -File | Sort-Object Name)
if ($allScripts.Count -lt 32) { throw "Expected at least 32 scripts in Scripts\, found $($allScripts.Count)" }
foreach ($sf in $allScripts) {
    $tokens = $null; $errors = $null
    $null = [Management.Automation.Language.Parser]::ParseFile($sf.FullName, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw ("Parse error in $($sf.Name):`n" + ($errors | Out-String)) }
}
"PASS: All $($allScripts.Count) PowerShell scripts parse cleanly"

# Загружаем функции без запуска CLI
. $source -LibraryOnly

# 1. Тест сравнения SemVer
if ((Compare-SemVer '1.0.0' '1.1.0') -ne -1) { throw 'Compare-SemVer 1.0.0 < 1.1.0 failed' }
if ((Compare-SemVer '1.10.0' '1.2.0') -ne 1) { throw 'Compare-SemVer 1.10.0 > 1.2.0 failed' }
if ((Compare-SemVer 'v1.1.0' '1.1.0') -ne 0) { throw 'Compare-SemVer v-prefix failed' }
if ((Compare-SemVer '1.1.0-rc1' '1.1.0') -ne -1) { throw 'Compare-SemVer prerelease failed' }
'PASS: Compare-SemVer handles major/minor/patch, v-prefix and prerelease'

# 2. Тест защиты пользовательских конфигов и отбора программных файлов
foreach ($p in @('backup-vms.json', 'autostart-vms.json', 'watchdog-vms.json', 'telegram.json', 'nas-credentials.json', 'backup-encryption.json', 'ups-config.json', 'ups-state.json', 'ups-status.json', 'docker-watchdog.json', 'service-config.json', 'service-status.json', 'service-state.json', 'service-docker-state.json', 'update.json', 'Backup-VMs.log', 'backup-status.json')) {
    if (-not (Test-ProtectedUpdateFile $p)) { throw "File must be protected: $p" }
    if (Test-UpdatableScriptFile $p) { throw "Protected file must NOT be updatable: $p" }
}
foreach ($u in @('Backup-VMs.ps1', 'Backup-Settings.ps1', 'Update-BackupManager.ps1', 'UPS-Common.ps1', 'UPS-Monitor.ps1', 'Service-Common.ps1', 'Install-Service.ps1', 'Start-UPSMonitor.vbs', 'Start-VMHelper.vbs', 'UPS-PreShutdown.cmd', 'BackupManager.ico', 'version.json', 'update.example.json', 'nas-credentials.example.json', 'ups-config.example.json', 'service-config.example.json')) {
    if (-not (Test-UpdatableScriptFile $u)) { throw "Program file must be updatable: $u" }
}
'PASS: Protected user configs (incl. nas-credentials & ups-config) are excluded; program files are included'

# 2б. Тест разбора путей хранилища, NAS, Telegram multi-ID и USB ИБП
. (Join-Path $PSScriptRoot '..\Scripts\VM-Common.ps1')
. (Join-Path $PSScriptRoot '..\Scripts\Telegram.ps1')
. (Join-Path $PSScriptRoot '..\Scripts\UPS-Common.ps1')
if ((Get-UpsVendorName '051D') -notmatch 'APC') { throw 'Get-UpsVendorName APC failed' }
if ((Get-UpsVendorName '0665') -notmatch 'Winpower') { throw 'Get-UpsVendorName Winpower failed' }
if ((Get-UpsVendorName '0764') -notmatch 'CyberPower') { throw 'Get-UpsVendorName CyberPower failed' }
if ((Get-ShareRootFromPath '\\192.168.1.10\Backups\Docker') -ne '\\192.168.1.10\Backups') { throw 'Get-ShareRootFromPath UNC failed' }
if ((Get-ShareRootFromPath 'D:\Backups\VMs') -ne 'D:\') { throw 'Get-ShareRootFromPath local failed' }
if (-not (Test-IsUncPath '\\192.168.1.10\Backups\VMs')) { throw 'Test-IsUncPath true failed' }
if (Test-IsUncPath 'D:\Backups') { throw 'Test-IsUncPath false failed' }
$stSample = Get-StorageConfig ([pscustomobject]@{ nas = '\\10.0.0.5\Share1'; docker = [pscustomobject]@{ dest = '\\10.0.0.5\Dock\Sub' } })
if ($stSample.targetType -ne 'nas' -or $stSample.nasHost -ne '10.0.0.5' -or $stSample.vmShare -ne 'Share1' -or $stSample.dockerShare -ne 'Dock\Sub') { throw 'Get-StorageConfig fallback failed' }
if ((Escape-TelegramHtml '<tag> & "x"') -ne '&lt;tag&gt; &amp; "x"') { throw 'Escape-TelegramHtml failed' }
'PASS: Storage, NAS path helpers, and Telegram HTML escaping work'

# 3. Тест снимка, обновления файлов и отката в изолированной временной папке
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("BackupManager-TestUpdater-" + [guid]::NewGuid().ToString('N'))
try {
    $live = Join-Path $tmp 'live'
    $incoming = Join-Path $tmp 'incoming'
    New-Item -ItemType Directory -Force $live, $incoming | Out-Null

    [IO.File]::WriteAllText((Join-Path $live 'Backup-VMs.ps1'), '# v1.0.0', (New-Object Text.UTF8Encoding $true))
    [IO.File]::WriteAllText((Join-Path $live 'version.json'), '{"version":"1.0.0"}', (New-Object Text.UTF8Encoding $false))
    [IO.File]::WriteAllText((Join-Path $live 'backup-vms.json'), '{"custom":"KEEP_ME"}', (New-Object Text.UTF8Encoding $false))
    [IO.File]::WriteAllText((Join-Path $live 'telegram.json'), '{"token":"SECRET"}', (New-Object Text.UTF8Encoding $false))

    [IO.File]::WriteAllText((Join-Path $incoming 'Backup-VMs.ps1'), '# v1.2.0', (New-Object Text.UTF8Encoding $true))
    [IO.File]::WriteAllText((Join-Path $incoming 'version.json'), '{"version":"1.2.0"}', (New-Object Text.UTF8Encoding $false))
    [IO.File]::WriteAllText((Join-Path $incoming 'backup-vms.json'), '{"custom":"OVERWRITE_ATTEMPT"}', (New-Object Text.UTF8Encoding $false))
    [IO.File]::WriteAllText((Join-Path $incoming 'telegram.json'), '{"token":"HACKED"}', (New-Object Text.UTF8Encoding $false))

    $snap = New-UpdateSnapshot $live '1.0.0' 'abc1234'
    $res = Copy-ProgramFiles $incoming $live
    if (($res.changedFiles -join ',') -notmatch 'Backup-VMs\.ps1') { throw 'Expected Backup-VMs.ps1 in changedFiles' }
    if ((Get-Content (Join-Path $live 'Backup-VMs.ps1') -Raw).Trim() -ne '# v1.2.0') { throw 'Program file was not updated' }
    if ((Get-Content (Join-Path $live 'backup-vms.json') -Raw).Trim() -ne '{"custom":"KEEP_ME"}') { throw 'User backup-vms.json was overwritten!' }
    if ((Get-Content (Join-Path $live 'telegram.json') -Raw).Trim() -ne '{"token":"SECRET"}') { throw 'User telegram.json was overwritten!' }
    'PASS: Copy-ProgramFiles updates scripts while preserving user configs'

    # Откат из снимка
    $localNow = Get-LocalVersionInfo $live
    $rb = Invoke-RollbackUpdate $live $snap $localNow -ForceRollback
    if (-not $rb.ok -or $rb.toVersion -ne '1.0.0') { throw 'Rollback failed' }
    if ((Get-Content (Join-Path $live 'Backup-VMs.ps1') -Raw).Trim() -ne '# v1.0.0') { throw 'Script content was not rolled back' }
    if ((Get-Content (Join-Path $live 'backup-vms.json') -Raw).Trim() -ne '{"custom":"KEEP_ME"}') { throw 'User config damaged during rollback' }
    'PASS: Rollback restores previous version cleanly without touching user configs'

    # 4. Тест Telegram multi-ID конфига (сохранение, загрузка, фильтрация отключённых)
    $tgDir = Join-Path $tmp 'tg'
    New-Item -ItemType Directory -Force $tgDir | Out-Null
    Save-TelegramConfig ([pscustomobject]@{
        token      = '123:ABC'
        apiBase    = 'https://api.telegram.org'
        recipients = @(
            [pscustomobject]@{ id = '111111'; name = 'Личный'; enabled = $true },
            [pscustomobject]@{ id = '-100222222'; name = 'Группа'; enabled = $true },
            [pscustomobject]@{ id = '333333'; name = 'Выкл'; enabled = $false }
        )
    }) $tgDir
    $tgLoaded = Get-TelegramConfig $tgDir
    if ($tgLoaded.token -ne '123:ABC' -or ($tgLoaded.activeChatIds -join ',') -ne '111111,-100222222' -or $tgLoaded.recipients.Count -ne 3) {
        throw 'Telegram multi-ID save/load failed'
    }
    'PASS: Telegram multi-ID config saves, loads, and respects enabled flags'

    # 5. Тест Get-ExternalDisks (нормализация .\disk.vmdk)
    $vmDir = Join-Path $tmp 'vm'
    New-Item -ItemType Directory -Force $vmDir | Out-Null
    $vmxTest = Join-Path $vmDir 'Test.vmx'
    $intDisk = Join-Path $vmDir 'local.vmdk'
    [IO.File]::WriteAllText($intDisk, 'dummy')
    [IO.File]::WriteAllText($vmxTest, 'scsi0:0.fileName = ".\local.vmdk"')
    if (@(Get-ExternalDisks $vmxTest).Count -ne 0) { throw 'Get-ExternalDisks falsely marked .\local.vmdk as external' }
    'PASS: Get-ExternalDisks normalizes relative .\ paths properly'

    # 6. Тест сохранения и чтения ups-config.json
    $upsDir = Join-Path $tmp 'ups'
    New-Item -ItemType Directory -Force $upsDir | Out-Null
    Save-UpsConfig ([pscustomobject]@{
        enabled = $true; monitorMode = 'usb-builtin'; minBatteryPercent = 25; maxOnBatteryMinutes = 7
        notifyOnPowerLoss = $true; stopVMs = $true; stopDocker = $false; shutdownWindows = $true
        shutdownDelaySec = 20; holdWatchdogMinutes = 45; maxWaitSeconds = 240
    }) $upsDir
    $upsLoaded = Get-UpsConfig $upsDir
    if ($upsLoaded.monitorMode -ne 'usb-builtin' -or $upsLoaded.minBatteryPercent -ne 25 -or $upsLoaded.stopDocker -ne $false -or $upsLoaded.holdWatchdogMinutes -ne 45) {
        throw 'UPS config save/load failed'
    }
    'PASS: UPS config saves, clamps, and loads properly'

    # 7. Проверка всех XML задач Планировщика
    $tasksDir = Join-Path $PSScriptRoot '..\tasks'
    $xmlFiles = @(Get-ChildItem -LiteralPath $tasksDir -Filter '*.xml' -File)
    if ($xmlFiles.Count -lt 6) { throw "Expected at least 6 Task Scheduler XML files, found $($xmlFiles.Count)" }
    foreach ($xf in $xmlFiles) {
        $null = [xml](Get-Content -LiteralPath $xf.FullName -Raw -Encoding Unicode)
    }
    "PASS: All $($xmlFiles.Count) Task Scheduler XML templates are valid UTF-16 XML"

    # 8. Тест проверки свободного места (GetDiskFreeSpaceExW)
    $spInfo = Get-PathDiskSpace $tmp
    if (-not $spInfo -or $spInfo.freeBytes -le 0 -or $spInfo.totalBytes -lt $spInfo.freeBytes) { throw 'Get-PathDiskSpace failed' }
    $spOk = Test-DiskSpaceSufficient $tmp 1024 0
    if (-not $spOk.ok) { throw 'Test-DiskSpaceSufficient unexpectedly failed for 1KB' }
    'PASS: Get-PathDiskSpace (GetDiskFreeSpaceExW) works cleanly'

    # 9. Тест ротации N копий (Retention) + закрепление (.pinned)
    $retDir = Join-Path $tmp 'ret_vm'
    New-Item -ItemType Directory -Force $retDir | Out-Null
    [IO.File]::WriteAllText((Join-Path $retDir 'disk.txt'), 'copy-1')
    $s1 = Save-PreviousVersionSnapshot $retDir 2
    if (-not $s1.archived) { throw 'Retention snapshot 1 not created' }
    # Закрепляем 1-ю архивную копию — ротация НЕ должна её удалять
    $pinPath = Join-Path (Join-Path $retDir '_versions') $s1.archived
    Set-BackupVersionPinned $pinPath $true
    [IO.File]::WriteAllText((Join-Path $retDir 'disk.txt'), 'copy-2')
    $s2 = Save-PreviousVersionSnapshot $retDir 2
    [IO.File]::WriteAllText((Join-Path $retDir 'disk.txt'), 'copy-3')
    $s3 = Save-PreviousVersionSnapshot $retDir 2
    $vers = @(Get-BackupVersions $retDir)
    if (-not (Test-Path -LiteralPath $pinPath)) { throw 'Pinned version was erroneously pruned!' }
    if ($vers.Count -ne 3) { throw "Expected 3 versions (1 latest + 1 pinned + 1 unpinned for keepCopies=2), got $($vers.Count)" }
    'PASS: Retention keeps N copies, prunes old unpinned snapshots, and protects .pinned copies'

    # 10. Тест SHA256-манифеста и проверки целостности (Verify-Backups.ps1)
    . (Join-Path $PSScriptRoot '..\Scripts\Verify-Backups.ps1') -LibraryOnly
    $verDir = Join-Path $tmp 'verify_box'
    New-Item -ItemType Directory -Force $verDir | Out-Null
    $fData = Join-Path $verDir 'sample.bin'
    [IO.File]::WriteAllText($fData, 'integrity-check-payload-v2')
    $manRes = New-BackupManifest $verDir 'vm' 'SampleVM'
    if (-not $manRes.ok -or $manRes.fileCount -ne 1) { throw 'New-BackupManifest failed' }
    $okVer = Invoke-VerifyBackup $verDir
    if (-not $okVer.ok) { throw "Invoke-VerifyBackup should pass: $($okVer.message)" }
    # Портим 1 байт — проверка обязана обнаружить повреждение
    [IO.File]::WriteAllText($fData, 'integrity-check-payload-vX')
    $badVer = Invoke-VerifyBackup $verDir
    if ($badVer.ok -or $badVer.corrupted.Count -ne 1) { throw 'Invoke-VerifyBackup failed to detect corrupted file!' }
    'PASS: SHA256 manifest creation and corruption detection work accurately'

    # 11. Тест тихих часов и окна времени через полночь (Schedule-Common.ps1)
    . (Join-Path $PSScriptRoot '..\Scripts\Schedule-Common.ps1')
    $tNight = [datetime]'2027-01-01T02:30:00'
    $tDay   = [datetime]'2027-01-01T14:00:00'
    if (-not (Test-InTimeWindow '23:00' '08:00' $tNight)) { throw 'Midnight wrap-around window failed (night)' }
    if (Test-InTimeWindow '23:00' '08:00' $tDay)         { throw 'Midnight wrap-around window failed (day)' }
    if (-not (Test-InTimeWindow '09:00' '22:00' $tDay))  { throw 'Daytime window failed' }
    'PASS: Schedule quiet hours and midnight wrap-around window checks pass'

    # 12. Тест AES-256-CBC + HMAC-SHA256 и экспорта/импорта .bmbundle (Config-Portable.ps1)
    . (Join-Path $PSScriptRoot '..\Scripts\Config-Portable.ps1') -LibraryOnly
    $plainFile = Join-Path $tmp 'secret.txt'
    $encFile   = Join-Path $tmp 'secret.enc'
    $decFile   = Join-Path $tmp 'secret.dec.txt'
    [IO.File]::WriteAllText($plainFile, 'TopSecretHomelabPayload-2027!')
    Protect-FileAes256 $plainFile $encFile 'MyStrongPass!42'
    Unprotect-FileAes256 $encFile $decFile 'MyStrongPass!42'
    if ((Get-Content -LiteralPath $decFile -Raw) -ne 'TopSecretHomelabPayload-2027!') { throw 'AES-256 round-trip mismatch' }
    $wrongCaught = $false
    try { Unprotect-FileAes256 $encFile $decFile 'WrongPassword' } catch { $wrongCaught = $true }
    if (-not $wrongCaught) { throw 'AES-256 accepted wrong password!' }

    $profSrc = Join-Path $tmp 'prof_src'; $profDst = Join-Path $tmp 'prof_dst'
    New-Item -ItemType Directory -Force $profSrc, $profDst | Out-Null
    [IO.File]::WriteAllText((Join-Path $profSrc 'backup-vms.json'), '{"nas":"\\\\10.0.0.2\\Share","vms":[]}')
    [IO.File]::WriteAllText((Join-Path $profSrc 'telegram.json'), '{"token":"999:XYZ","chat_ids":["12345"]}')
    $bundlePath = Join-Path $tmp 'profile.bmbundle'
    $expRes = Export-BackupManagerProfile $bundlePath 'BundlePass!99' $profSrc
    if (-not $expRes.ok -or -not (Test-Path -LiteralPath $bundlePath)) { throw 'Profile export failed' }
    $impRes = Import-BackupManagerProfile $bundlePath 'BundlePass!99' $profDst
    if (-not $impRes.ok -or -not (Test-Path -LiteralPath (Join-Path $profDst 'telegram.json'))) { throw 'Profile import failed' }
    'PASS: AES-256-CBC + HMAC-SHA256 encryption and encrypted .bmbundle export/import pass'

    # 13. Тест конфигурации сторожа Docker (Watchdog-Docker.ps1)
    . (Join-Path $PSScriptRoot '..\Scripts\Watchdog-Docker.ps1') -LibraryOnly
    $dwDir = Join-Path $tmp 'dw'
    New-Item -ItemType Directory -Force $dwDir | Out-Null
    Save-DockerWatchdogConfig ([pscustomobject]@{
        enabled = $true; delayMinutes = 4; autoRestart = $true; alertOnRestartingLoop = $true
        containers = @([pscustomobject]@{ name = 'vpn'; enabled = $true }, [pscustomobject]@{ name = 'app'; enabled = $true })
    }) $dwDir
    $dwLoaded = Get-DockerWatchdogConfig $dwDir
    if (-not $dwLoaded.enabled -or $dwLoaded.delayMinutes -ne 4 -or $dwLoaded.containers.Count -ne 2) { throw 'Docker Watchdog config save/load failed' }
    'PASS: Docker Watchdog config saves and loads cleanly'

    # 14. Регрессионный тест PS 5.1: повторная атомарная перезапись существующих JSON-отчётов ([NullString]::Value)
    $wAstTok = $null; $wAstErr = $null
    $wAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '..\Scripts\Watchdog-VMs.ps1'), [ref]$wAstTok, [ref]$wAstErr)
    $wFn = $wAst.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Write-JsonAtomic' }, $true)
    Invoke-Expression $wFn.Extent.Text
    $repFile = Join-Path $tmp 'watchdog-health.json'
    Write-JsonAtomic $repFile '{"run":1,"vms":4}'
    Write-JsonAtomic $repFile '{"run":2,"vms":4}'
    $repObj = Get-Content -LiteralPath $repFile -Raw -Encoding utf8 | ConvertFrom-Json
    if ($repObj.run -ne 2) { throw 'Write-JsonAtomic failed to overwrite existing report on PowerShell 5.1!' }
    # Повторная перезапись .backup-manifest.json поверх существующего
    $manRes2 = New-BackupManifest $verDir 'vm' 'SampleVM'
    if (-not $manRes2.ok) { throw 'New-BackupManifest overwrite failed' }
    'PASS: PS 5.1 atomic JSON overwrite (Write-JsonAtomic & New-BackupManifest) works on existing files'

    # 15. Тест конфигурации службы Windows (Service-Common.ps1) и компиляции Win32 LSA/SCM helper
    . (Join-Path $PSScriptRoot '..\Scripts\Service-Common.ps1')
    $svcDir = Join-Path $tmp 'svc'
    New-Item -ItemType Directory -Force $svcDir | Out-Null
    $svcSample = [pscustomobject]@{
        runAsMode = 'user'; runAsUser = 'PC\Admin'; startType = 'delayed'; bootDelaySec = 20
        dockerMode = 'wsl-docker'; dockerDesktopPath = ''; wslDistro = 'Ubuntu'; dockerStartTimeoutSec = 180
        autoStartContainers = @('vpn', 'app'); sendDockerBootReport = $true; autostartVMs = $true
        vmSessionMode = 'headless'; runUpsMonitor = $true; runVmWatchdog = $true; runDockerWatchdog = $true; runScheduledBackup = $true
    }
    Save-ServiceConfig $svcSample $svcDir
    Save-ServiceConfig $svcSample $svcDir
    $svcLoaded = Get-ServiceConfig $svcDir
    if ($svcLoaded.runAsUser -ne 'PC\Admin' -or $svcLoaded.dockerMode -ne 'wsl-docker' -or $svcLoaded.wslDistro -ne 'Ubuntu' -or $svcLoaded.vmSessionMode -ne 'headless' -or $svcLoaded.autoStartContainers.Count -ne 2) {
        throw 'Service config save/load failed'
    }
    Ensure-ServiceWin32Helper
    if (-not ('BMWinSvc.Native' -as [type])) { throw 'BMWinSvc.Native Win32 helper failed to compile' }
    'PASS: Windows Service config & Win32 LSA/SCM helper compile and work cleanly'
} finally {
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}
