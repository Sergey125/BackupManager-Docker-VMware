# Универсальное восстановление из бэкапа (ВМ VMware, том Docker или файлы проектов Docker).
# Поддерживает восстановление как из последней копии, так и из исторических версий (_versions\yyyy-MM-dd_HH-mm).
# Вызывается из GUI (вкладка «Восстановление» в Backup-Settings.ps1) или вручную из консоли.
#
# Примеры:
#   .\Restore-Backup.ps1 -Kind VM -Name "AppServer" -VersionPath "\\192.168.1.10\Backups\VMs\AppServer" -AutoStart
#   .\Restore-Backup.ps1 -Kind DockerVolume -Name "app_db" -VersionPath "\\192.168.1.10\Backups\Docker"
#   .\Restore-Backup.ps1 -Kind DockerFiles -VersionPath "\\192.168.1.10\Backups\Docker"

param(
    [ValidateSet('VM', 'DockerVolume', 'DockerFiles')][string]$Kind = 'VM',
    [string]$Name = '',
    [string]$VersionPath = '',
    [string]$TargetDir = '',
    [switch]$AutoStart,
    [switch]$MirrorFiles,
    [string]$ResultFile = '',
    [switch]$LibraryOnly
)

$script:RestoreRoot = $PSScriptRoot
. (Join-Path $script:RestoreRoot 'Telegram.ps1')
. (Join-Path $script:RestoreRoot 'VM-Common.ps1')
$cfgPort = Join-Path $script:RestoreRoot 'Config-Portable.ps1'
if (Test-Path -LiteralPath $cfgPort) { . $cfgPort -LibraryOnly }

$script:RestoreLog = Join-Path $script:RestoreRoot 'Restore-Backup.log'
function Write-RestoreLog([string]$m) { Write-RotatedLog $script:RestoreLog $m }

function Invoke-RestoreVM([string]$VmName, [string]$SrcVersionPath, [string]$AltTargetDir, [switch]$StartAfter) {
    $cfg = Get-Content -LiteralPath (Join-Path $script:RestoreRoot 'backup-vms.json') -Raw -Encoding utf8 | ConvertFrom-Json
    $vm = $cfg.vms | Where-Object { $_.name -eq $VmName } | Select-Object -First 1
    if (-not $vm -and -not $AltTargetDir) { throw "ВМ «$VmName» не найдена в backup-vms.json (укажите -TargetDir для восстановления в другую папку)." }

    $nc = Connect-NasShare $SrcVersionPath $script:RestoreRoot
    if (-not $nc.ok) { throw $nc.message }
    if (-not (Test-Path -LiteralPath $SrcVersionPath)) { throw "Папка копии не найдена: $SrcVersionPath" }

    $dstDir = if ($AltTargetDir) { $AltTargetDir } else { [IO.Path]::GetDirectoryName($vm.vmx) }
    if (-not $dstDir) { throw 'Не определена целевая папка для восстановления ВМ.' }

    # 1. Проверка свободного места на диске назначения до остановки ВМ
    $srcBytes = [double](Get-ChildItem -LiteralPath $SrcVersionPath -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notlike '*\_versions\*' } | Measure-Object Length -Sum).Sum
    $existingBytes = if (Test-Path -LiteralPath $dstDir) { [double](Get-ChildItem -LiteralPath $dstDir -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } else { 0.0 }
    $deltaNeed = [math]::Max([double]0, $srcBytes - $existingBytes)
    $sp = Test-DiskSpaceSufficient $dstDir $deltaNeed 2
    if (-not $sp.ok) { throw $sp.message }

    # 2. Остановка ВМ, если восстанавливаем поверх оригинальной и она запущена
    $vmrun = Resolve-VMRunExe
    if ($vm -and -not $AltTargetDir -and (Test-VMRunning $vm.vmx)) {
        Write-RestoreLog "Останавливаю работающую ВМ «$VmName» перед восстановлением..."
        & $vmrun -T ws stop $vm.vmx soft 2>&1 | Out-Null
        for ($k = 0; $k -lt 36 -and (Test-VMRunning $vm.vmx); $k++) { Start-Sleep -Seconds 5 }
        if (Test-VMRunning $vm.vmx) {
            & $vmrun -T ws stop $vm.vmx hard 2>&1 | Out-Null
            Start-Sleep -Seconds 5
        }
        if (Test-VMRunning $vm.vmx) { throw "Не удалось остановить ВМ «$VmName» — восстановление отменено." }
    }

    # 3. Копирование папки ВМ (без _versions, _external, *.lck, манифеста)
    New-Item -ItemType Directory -Force $dstDir | Out-Null
    Write-RestoreLog "Восстановление ВМ «$VmName»: $SrcVersionPath -> $dstDir"
    & robocopy.exe $SrcVersionPath $dstDir /MIR /COPY:DAT /R:2 /W:5 /NP /NFL /NDL /NJH /NJS /XD '_versions' '_external' '*.lck' /XF '*.lck' 'КАК ВОССТАНОВИТЬ.txt' '.backup-manifest.json' '.pinned' | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "Ошибка копирования ВМ (robocopy код $LASTEXITCODE)" }

    # 4. Внешние диски из _external
    $extDir = Join-Path $SrcVersionPath '_external'
    if ((Test-Path -LiteralPath $extDir) -and $vm -and $vm.extraFiles -and -not $AltTargetDir) {
        foreach ($ef in @($vm.extraFiles)) {
            $leaf = [IO.Path]::GetFileName($ef)
            $srcExt = Join-Path $extDir $leaf
            if (Test-Path -LiteralPath $srcExt) {
                $targetExtDir = [IO.Path]::GetDirectoryName($ef)
                New-Item -ItemType Directory -Force $targetExtDir | Out-Null
                & robocopy.exe $extDir $targetExtDir $leaf /COPY:DAT /R:2 /W:5 /NP /NFL /NDL /NJH /NJS | Out-Null
                if ($LASTEXITCODE -ge 8) { throw "Ошибка восстановления внешнего диска $leaf (robocopy код $LASTEXITCODE)" }
            }
        }
    }

    # 5. Удаляем остаточные блокировки *.lck
    Get-ChildItem -LiteralPath $dstDir -Filter '*.lck' -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

    $started = $false
    if ($StartAfter -and $vm -and -not $AltTargetDir) {
        $started = Start-VMRobust $vm.vmx 180
    }
    $msg = "ВМ «$VmName» восстановлена в $dstDir" + $(if ($StartAfter) { if ($started) { ' и запущена.' } else { ' (не удалось автоматически запустить — проверьте в VMware).' } } else { '.' })
    Write-RestoreLog $msg
    Send-Telegram "♻️ <b>$(Escape-TelegramHtml $env:COMPUTERNAME)</b>: $(Escape-TelegramHtml $msg)" -Retries 1 -RetryDelaySeconds 0 -TimeoutSec 10 | Out-Null
    return [pscustomobject]@{ ok = $true; kind = 'VM'; name = $VmName; target = $dstDir; started = $started; message = $msg }
}

function Invoke-RestoreDockerVolume([string]$VolName, [string]$DockerBackupRoot) {
    if ($VolName -notmatch '^[a-zA-Z0-9][a-zA-Z0-9_.-]*$') { throw "Недопустимое имя тома Docker: $VolName" }
    $cfg = (Get-Content -LiteralPath (Join-Path $script:RestoreRoot 'backup-vms.json') -Raw -Encoding utf8 | ConvertFrom-Json).docker
    $docker = Resolve-DockerExe
    $helper = 'alpine:3.20'

    $nc = Connect-NasShare $DockerBackupRoot $script:RestoreRoot
    if (-not $nc.ok) { throw $nc.message }

    $volRoot = Join-Path $DockerBackupRoot 'volumes'
    $from = if (Test-Path -LiteralPath (Join-Path $volRoot $VolName)) { Join-Path $volRoot $VolName }
            elseif (Test-Path -LiteralPath (Join-Path $volRoot "$VolName.tar.gz")) { Join-Path $volRoot "$VolName.tar.gz" }
            else { throw "Копия тома «$VolName» не найдена в $volRoot" }
    $isDir = (Get-Item -LiteralPath $from).PSIsContainer

    $srcBytes = if ($isDir) { [double](Get-ChildItem -LiteralPath $from -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } else { [double](Get-Item -LiteralPath $from).Length }
    $sp = Test-DiskSpaceSufficient $cfg.stage $srcBytes 2
    if (-not $sp.ok) { throw $sp.message }

    $running = @(& $docker ps --filter "volume=$VolName" --format '{{.Names}}' 2>$null)
    $tmp = Join-Path (Join-Path $cfg.stage 'restore') $VolName
    $stoppedNow = $false
    $sh = if ($isDir) {
        'find /v -mindepth 1 -delete && cp -a /r/. /v/ && rm -f /v/.docker-perms /v/.docker-symlinks && cd /v && ' +
        'if [ -f /r/.docker-symlinks ]; then while IFS="$(printf "\t")" read -r p tgt; do [ -n "$p" ] && mkdir -p "$(dirname "$p")" && rm -f "$p" && ln -snf "$tgt" "$p" 2>/dev/null; done < /r/.docker-symlinks; fi; ' +
        'if [ -f /r/.docker-perms ]; then while IFS=" " read -r u g m p; do [ -n "$p" ] && chown -h "$u:$g" "$p" 2>/dev/null; [ -L "$p" ] || chmod "$m" "$p" 2>/dev/null; done < /r/.docker-perms; fi'
    } else {
        'tar tzf /r/volume.tar.gz >/dev/null && find /v -mindepth 1 -delete && tar xzf /r/volume.tar.gz -C /v'
    }

    try {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
        New-Item -ItemType Directory -Force $tmp | Out-Null
        if ($isDir) {
            & robocopy.exe $from $tmp /E /COPY:DAT /XJ /R:2 /W:5 /NP /NFL /NDL /NJH /NJS | Out-Null
            if ($LASTEXITCODE -ge 8) { throw "Ошибка копирования тома с NAS (robocopy код $LASTEXITCODE)" }
        } else {
            Copy-Item -LiteralPath $from -Destination (Join-Path $tmp 'volume.tar.gz') -ErrorAction Stop
        }
        if ($running.Count -gt 0) {
            & $docker stop --time 60 @running 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) { throw 'Не удалось остановить связанные контейнеры — том не изменён.' }
            $stoppedNow = $true
        }
        & $docker volume create $VolName 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Не удалось создать том $VolName" }
        & $docker run --rm -v "${VolName}:/v" -v "${tmp}:/r:ro" $helper sh -c $sh 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Ошибка записи данных в том $VolName" }
    } finally {
        if ($stoppedNow -and $running.Count -gt 0) {
            $null = Start-DockerContainersOrdered -Names $running -Attempts 4 -DelaySeconds 5 -DockerExe $docker
        }
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
    $msg = "Том Docker «$VolName» восстановлен из $from"
    Write-RestoreLog $msg
    Send-Telegram "♻️ <b>$(Escape-TelegramHtml $env:COMPUTERNAME)</b>: $(Escape-TelegramHtml $msg)" -Retries 1 -RetryDelaySeconds 0 -TimeoutSec 10 | Out-Null
    return [pscustomobject]@{ ok = $true; kind = 'DockerVolume'; name = $VolName; target = $VolName; message = $msg }
}

function Invoke-RestoreDockerFiles([string]$DockerBackupRoot, [string]$AltTargetDir, [switch]$UseMirror) {
    $cfg = (Get-Content -LiteralPath (Join-Path $script:RestoreRoot 'backup-vms.json') -Raw -Encoding utf8 | ConvertFrom-Json).docker
    $nc = Connect-NasShare $DockerBackupRoot $script:RestoreRoot
    if (-not $nc.ok) { throw $nc.message }

    $srcFiles = Join-Path $DockerBackupRoot 'files'
    $encFile  = Join-Path $DockerBackupRoot 'files.zip.enc'
    $dstDir   = if ($AltTargetDir) { $AltTargetDir } else { [string]$cfg.files }
    if (-not $dstDir) { throw 'Не указана папка проектов Docker.' }

    $tmpDec = ''
    try {
        if (-not (Test-Path -LiteralPath $srcFiles) -and (Test-Path -LiteralPath $encFile)) {
            if (-not (Get-Command Unprotect-FileAes256 -ErrorAction SilentlyContinue)) { throw 'Для расшифровки files.zip.enc требуется Config-Portable.ps1' }
            $key = Get-BackupEncryptionKey $script:RestoreRoot
            if (-not $key) { throw 'Не найден ключ шифрования (настройте в разделе «Профиль и защита»).' }
            $tmpDec = Join-Path ([IO.Path]::GetTempPath()) ("bm-dec-" + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Force $tmpDec | Out-Null
            $zipOut = Join-Path $tmpDec 'files.zip'
            Unprotect-FileAes256 $encFile $zipOut $key
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            [IO.Compression.ZipFile]::ExtractToDirectory($zipOut, (Join-Path $tmpDec 'files'))
            $srcFiles = Join-Path $tmpDec 'files'
        }
        if (-not (Test-Path -LiteralPath $srcFiles)) { throw "Папка files не найдена в $DockerBackupRoot" }

        New-Item -ItemType Directory -Force $dstDir | Out-Null
        $modeFlag = if ($UseMirror) { '/MIR' } else { '/E' }
        & robocopy.exe $srcFiles $dstDir $modeFlag /COPY:DAT /XJ /R:2 /W:5 /NP /NFL /NDL /NJH /NJS /XD 'DockerDesktopWSL' | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "Ошибка восстановления файлов проектов Docker (robocopy код $LASTEXITCODE)" }
    } finally {
        if ($tmpDec -and (Test-Path -LiteralPath $tmpDec)) { Remove-Item -LiteralPath $tmpDec -Recurse -Force -ErrorAction SilentlyContinue }
    }
    $msg = "Файлы проектов Docker восстановлены в $dstDir"
    Write-RestoreLog $msg
    Send-Telegram "♻️ <b>$(Escape-TelegramHtml $env:COMPUTERNAME)</b>: $(Escape-TelegramHtml $msg)" -Retries 1 -RetryDelaySeconds 0 -TimeoutSec 10 | Out-Null
    return [pscustomobject]@{ ok = $true; kind = 'DockerFiles'; name = 'Docker files'; target = $dstDir; message = $msg }
}

if ($MyInvocation.InvocationName -ne '.' -and -not $LibraryOnly) {
    $res = $null
    try {
        if (-not $VersionPath) { throw 'Не указан путь копии (-VersionPath).' }
        switch ($Kind) {
            'VM'           { $res = Invoke-RestoreVM $Name $VersionPath $TargetDir -StartAfter:$AutoStart }
            'DockerVolume' { $res = Invoke-RestoreDockerVolume $Name $VersionPath }
            'DockerFiles'  { $res = Invoke-RestoreDockerFiles $VersionPath $TargetDir -UseMirror:$MirrorFiles }
        }
    } catch {
        $errMsg = $_.Exception.Message
        Write-RestoreLog "ОШИБКА восстановления ($Kind/$Name): $errMsg"
        $res = [pscustomobject]@{ ok = $false; kind = $Kind; name = $Name; message = $errMsg }
    }
    if ($ResultFile) {
        [IO.File]::WriteAllText($ResultFile, ($res | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding $false))
    } else {
        Write-Host $res.message -ForegroundColor $(if ($res.ok) { 'Green' } else { 'Red' })
    }
    if (-not $res.ok) { exit 1 }
}
