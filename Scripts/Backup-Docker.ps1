# Бэкап Docker Desktop (контейнеры на самом ПК) на NAS:
#   1. сверяет список томов (backup-vms.json -> docker.volumes): новые добавляет, исчезнувшие убирает;
#   2. останавливает работающие контейнеры;
#   3. копирует включённые тома обычными папками (через контейнер alpine) и файлы проектов — всё на ЛОКАЛЬНЫЙ диск (stage);
#   4. сразу запускает контейнеры обратно (простой — только локальное копирование, обычно 1–3 минуты);
#   5. зеркалирует stage на NAS и шлёт отчёт в Telegram.
# Копии исчезнувших томов остаются на NAS ещё 30 дней (тома из keepArchives — всегда). Вызывается из Backup-VMs.ps1 (задача Планировщика).
#   -DryRun   ничего не останавливает и не копирует, показывает, что было бы сделано

param([switch]$DryRun)

. (Join-Path $PSScriptRoot 'Telegram.ps1')
. (Join-Path $PSScriptRoot 'VM-Common.ps1')
if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'Verify-Backups.ps1'))  { . (Join-Path $PSScriptRoot 'Verify-Backups.ps1') -LibraryOnly }
if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'Config-Portable.ps1')) { . (Join-Path $PSScriptRoot 'Config-Portable.ps1') -LibraryOnly }

$docker = $script:DockerExe
$log    = Join-Path $PSScriptRoot 'Backup-Docker.log'
$tag    = if ($DryRun) { ' (ТЕСТ, без копирования)' } else { '' }
$helper = 'alpine:3.20'

function Write-Log($msg) { Write-RotatedLog $log $msg }
function Fmt([TimeSpan]$t) { '{0} ч {1:D2} мин' -f [int][Math]::Floor($t.TotalHours), $t.Minutes }
function GB([double]$b) { if ($b -lt 1GB) { '{0:N0} МБ' -f ($b / 1MB) } else { '{0:N1} ГБ' -f ($b / 1GB) } }
function Speed([double]$b, [double]$sec) { if ($sec -lt 1 -or $b -le 0) { '—' } else { '{0:N1} МБ/с' -f ($b / 1MB / $sec) } }
function D { & $docker @args 2>&1 }
function Restore-BackupContainers([string[]]$Names, [int]$Attempts = 6, [int]$DelaySeconds = 10) {
    # Only containers running before this backup are eligible for restart.
    $pending = @($Names)
    for ($attempt = 1; $attempt -le $Attempts -and $pending.Count; $attempt++) {
        Write-Log "запуск контейнеров: попытка $attempt из $Attempts; осталось: $($pending -join ', ')"
        foreach ($name in $pending) {
            $raw = @(D inspect --format '{{json .State}}' $name)
            $code = $LASTEXITCODE
            if ($code -ne 0) { Write-Log "inspect $name (код $code): $($raw -join ' ')"; continue }
            try { $state = ($raw -join "`n") | ConvertFrom-Json -ErrorAction Stop }
            catch { Write-Log "inspect ${name}: неверный ответ: $_"; continue }
            if ($state.Running -and -not $state.Restarting) { continue }
            $network = @(D inspect --format '{{.HostConfig.NetworkMode}}' $name)
            $code = $LASTEXITCODE
            if ($code -ne 0) { Write-Log "network inspect $name (код $code): $($network -join ' ')"; continue }
            $mode = ($network -join '').Trim()
            if ($mode -like 'container:*') {
                $provider = $mode.Substring(10)
                $ready = @(D inspect --format '{{.State.Running}}' $provider)
                $code = $LASTEXITCODE
                if ($code -ne 0 -or ($ready -join '').Trim() -ne 'true') {
                    Write-Log "$name ждёт сетевой контейнер $provider"; continue
                }
            }
            $out = @(D start $name)
            $code = $LASTEXITCODE
            Write-Log "docker start $name (код $code): $($out -join ' ')"
        }
        Start-Sleep -Seconds $DelaySeconds
        $runningNow = @(D ps --format '{{.Names}}')
        $code = $LASTEXITCODE
        if ($code -ne 0) { Write-Log "проверка Docker (код $code): $($runningNow -join ' ')"; continue }
        $pending = @($Names | Where-Object { $runningNow -notcontains $_ })
        # A restarting container appears in docker ps too; require a stable running state.
        $pending = @($Names | Where-Object {
            if ($pending -contains $_) { $true } else {
                $stable = @(D inspect --format '{{.State.Running}} {{.State.Restarting}}' $_)
                $LASTEXITCODE -ne 0 -or ($stable -join '').Trim() -ne 'true false'
            }
        })
    }
    return $pending
}
function RC([string[]]$a, [string]$rlog, [string]$label = 'копирование') {   # robocopy с прогрессом в окне: код, + счётчики байт/времени
    # /XJ — пропускать ссылки (симлинки Linux, напр. letsencrypt\live\*.pem, Windows не читает — иначе ошибки и ожидания);
    # /R:1 /W:2 — не ждать подолгу на недоступных файлах (контейнеры в это время стоят)
    $a += @('/COPY:DAT', '/XJ', '/R:1', '/W:2', '/NP', '/NDL', '/BYTES', "/UNILOG:$rlog"); if ($DryRun) { $a += '/L' }
    Write-Log "robocopy $($a -join ' ')"
    Update-BackupStatus @{ phase = $label; percent = 0; detail = 'считаю, что нужно скопировать...' }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $code = Invoke-RobocopyWatched $a { param($pct, $detail, $speed, $left) Update-BackupStatus @{ phase = $label; percent = $pct; detail = $detail; speed = [math]::Round($speed); leftBytes = [math]::Round($left) } }
    if ($code -eq 99) { throw $(if ($script:RobocopyInterrupted -eq 'pause') { 'пауза — копирование прервано' } else { 'остановлено пользователем' }) }
    $b = Get-Content $rlog -Encoding Unicode -ErrorAction SilentlyContinue | Where-Object { $_ -match '^\s*(Bytes|Байт)\s*:' } | Select-Object -Last 1
    $n = if ($b) { [regex]::Matches(($b -split ':', 2)[1], '\d+') } else { @() }
    [pscustomobject]@{ code = $code; sec = $sw.Elapsed.TotalSeconds; total = $(if ($n.Count -ge 2) { [double]$n[0].Value } else { 0 }); copied = $(if ($n.Count -ge 2) { [double]$n[1].Value } else { 0 }) }
}

function Write-DockerReadme([string]$dest, [string]$volStage, [TimeSpan]$dur) {
    $L = @()
    $L += "КАК ВОССТАНОВИТЬ DOCKER (контейнеры Docker Desktop на ПК $env:COMPUTERNAME)"
    $L += "Бэкап от: $(Get-Date -Format 'dd.MM.yyyy HH:mm')   ПК: $env:COMPUTERNAME   Длительность: {0:hh\:mm\:ss}" -f $dur
    $L += ''
    $L += 'Что здесь:'
    $L += "  files\    — копия $($cfg.files) (compose-файлы, stacks, data, letsencrypt...), без диска WSL"
    $L += '  volumes\  — тома Docker обычными папками volumes\<том>\ . Владельцы и права Linux — в файле .docker-perms внутри папки.'
    $L += '              Файлы <том>.tar.gz — архивы удалённых старых томов (хранятся всегда).'
    $L += 'Контейнеры на время копирования данных останавливались, поэтому базы данных в бэкапе целостные.'
    $L += 'Копии томов, которых больше нет в Docker, хранятся здесь ещё 30 дней, потом удаляются (кроме списка keepArchives).'
    $L += 'Нужен один файл — просто возьмите его из папки тома.'
    $L += ''
    $L += "ВОССТАНОВИТЬ ОДИН ТОМ — на ПК $env:COMPUTERNAME (сам остановит и запустит контейнеры):"
    $L += "  powershell -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot 'Restore-DockerVolume.ps1')`" -Volume <имя_тома>"
    $L += '  список томов в бэкапе: ... Restore-DockerVolume.ps1 -List'
    $L += ''
    $L += 'ВОССТАНОВИТЬ ТОМ ВРУЧНУЮ — на любом ПК с Docker:'
    $L += '  1. Скопируйте папку volumes\<том> в локальную папку, например D:\restore\<том>'
    $L += '  2. Остановите контейнеры, которые используют том:   docker stop <контейнер>'
    $L += '  3. docker volume create <том>'
    $L += '  4. docker run --rm -v <том>:/v -v D:\restore\<том>:/r alpine sh -c "find /v -mindepth 1 -delete && cp -a /r/. /v/ && rm -f /v/.docker-perms && cd /v && while read u g m p; do chown -h $u:$g "$p"; [ -L "$p" ] || chmod $m "$p"; done < /r/.docker-perms"'
    $L += '  5. Запустите контейнеры:   docker start <контейнер>'
    $L += ''
    $L += 'ВОССТАНОВИТЬ ПРОЕКТЫ (compose, настройки, bind-папки):'
    $L += "  1. Скопируйте содержимое files\ в $($cfg.files)"
    $L += '  2. Восстановите нужные тома (см. выше)'
    $L += '  3. Поднимите стек: в Dockge (http://<ПК>:5001) кнопкой Deploy, или в папке стека:  docker compose up -d'
    $L += ''
    $L += 'Тома в этом бэкапе:'
    foreach ($a in (Get-ChildItem -LiteralPath $volStage -ErrorAction SilentlyContinue | Sort-Object Name)) {
        $sz = if ($a.PSIsContainer) { [double](Get-ChildItem -LiteralPath $a.FullName -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } else { [double]$a.Length }
        $L += ('  {0,-45} {1,8:N1} МБ   {2:dd.MM.yyyy}  {3}' -f ($a.Name -replace '\.tar\.gz$',''), ($sz / 1MB), $a.LastWriteTime, $(if ($a.PSIsContainer) {'папка'} else {'архив'}))
    }
    $L += ''
    $L += "Бэкап делает скрипт $(Join-Path $PSScriptRoot 'Backup-Docker.ps1') (задача Планировщика Windows). Файл обновляется при каждом бэкапе."
    [IO.File]::WriteAllLines((Join-Path $dest 'КАК ВОССТАНОВИТЬ.txt'), [string[]]$L, (New-Object Text.UTF8Encoding $true))
}

$start = Get-Date; $err = $null; $stopped = @(); $notStarted = @(); $downSec = 0
$copied = 0.0; $total = 0.0; $copySec = 0.0; $volumes = @(); $syncMsgs = @(); $volWarn = @()
Write-Log "--- старт бэкапа Docker$tag ---"

$cfgAll = Get-Content (Join-Path $PSScriptRoot 'backup-vms.json') -Raw -Encoding utf8 | ConvertFrom-Json
$cfg = $cfgAll.docker
$pfCfg = Get-PreflightConfig $cfgAll
$keepCopies = if ($cfg -and $null -ne $cfg.PSObject.Properties['keepCopies'] -and [int]$cfg.keepCopies -ge 1) { [int]$cfg.keepCopies } else { 1 }
$encCfg = $cfgAll.encryption
$verifyNote = ''
if (-not $cfg -or -not $cfg.enabled) { Write-Log 'выключен в настройках'; return }

try {
    & $docker info --format '{{.ServerVersion}}' 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Docker не запущен (требуется вход пользователя в Windows и запущенный Docker Desktop)' }
    $nasConn = Connect-NasShare $cfg.dest $PSScriptRoot
    if (-not $nasConn.ok) { throw $nasConn.message }
    $shareRoot = Get-ShareRootFromPath $cfg.dest
    if (-not (Test-Path -LiteralPath $shareRoot)) { throw "Назначение бэкапа недоступно: $shareRoot" }
    if (-not (Test-IsUncPath $cfg.dest) -and -not (Test-Path -LiteralPath $cfg.dest) -and -not $DryRun) {
        New-Item -ItemType Directory -Force $cfg.dest | Out-Null
    }
    # Проверка свободного места ДО остановки контейнеров
    if ($pfCfg.checkFreeSpace) {
        $spStage = Test-DiskSpaceSufficient $cfg.stage 0 $pfCfg.minFreeGB
        Write-Log "место (буфер Docker): $($spStage.message)"
        if (-not $spStage.ok) { throw ($spStage.message + ' — контейнеры не останавливались') }
        $needDst = if ($keepCopies -gt 1 -and (Test-Path -LiteralPath $cfg.stage)) { [double](Get-ChildItem -LiteralPath $cfg.stage -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } else { 0.0 }
        $spDest = Test-DiskSpaceSufficient $cfg.dest $needDst $pfCfg.minFreeGB
        Write-Log "место (назначение Docker): $($spDest.message)"
        if (-not $spDest.ok) { throw ($spDest.message + ' — контейнеры не останавливались') }
    }

    # 1. Сверка списка томов
    if (-not $DryRun) { $syncMsgs = @(Sync-DockerVolumes $PSScriptRoot); foreach ($m in $syncMsgs) { Write-Log "синхронизация: $m" } }
    $cfg = (Get-Content (Join-Path $PSScriptRoot 'backup-vms.json') -Raw -Encoding utf8 | ConvertFrom-Json).docker
    $exist = @(Get-DockerVolumesNow)
    $volumes = @(@($cfg.volumes | Where-Object { $_ }) | Where-Object { $_.enabled -and $exist -contains $_.name } | ForEach-Object { $_.name })
    if (-not @($cfg.volumes | Where-Object { $_ }).Count) { $volumes = $exist }   # список ещё не создан (тест) — все
    $skipped = @(@($cfg.volumes | Where-Object { $_ }) | Where-Object { -not $_.enabled } | ForEach-Object { $_.name })
    Write-Log "томов к бэкапу: $($volumes.Count); выключены в настройках: $($skipped -join ', ')"

    & $docker image inspect $helper 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0 -and -not $DryRun) { Write-Log "скачиваю $helper"; D pull $helper | Out-Null; if ($LASTEXITCODE -ne 0) { throw "не удалось скачать $helper" } }

    # Этапы для окна «Бэкап сейчас»: номер текущего — step, down = сервис (контейнеры) сейчас не работает
    Update-BackupStatus @{ vm = 'Docker'; vmStarted = (Get-Date).ToString('o'); step = 0; down = $false; downSince = $null
        steps = @('Остановка контейнеров', 'Тома → локальный диск', 'Файлы проектов → локальный диск', 'Запуск контейнеров', 'На NAS: файлы проектов', 'На NAS: тома') }
    $volStage   = Join-Path $cfg.stage 'volumes'
    $filesStage = Join-Path $cfg.stage 'files'

    if ((Get-BackupCommand) -in 'stop', 'pause') { throw 'остановлено пользователем' }
    # 2. Остановка контейнеров
    $running = @(& $docker ps --format '{{.Names}}')
    Write-Log "работают контейнеры: $($running -join ', ')"
    $downStart = Get-Date
    try {
    if (-not $DryRun -and $running) {
        Update-BackupStatus @{ vm = 'Docker'; vmStarted = (Get-Date).ToString('o'); phase = "остановка контейнеров ($($running.Count))"; percent = 0; detail = ($running -join ', ') }
        # ждём штатной остановки до 20 с (PostgreSQL успевает за секунды); кто не реагирует на сигнал — Docker остановит принудительно
        $tStop = [Diagnostics.Stopwatch]::StartNew()
        Update-BackupStatus @{ step = 0; down = $true; downSince = (Get-Date).ToString('o') }
        $stopped = $running  # Record before stopping, so finally also covers a partial stop failure.
        $stopOut = @(D stop --time 20 @running)
        if ($LASTEXITCODE -ne 0) { throw "не удалось остановить все контейнеры: $($stopOut -join ' ')" }
        Write-Log ("контейнеры остановлены за {0:N0} с" -f $tStop.Elapsed.TotalSeconds)
    }

        # 3а. Тома -> обычные папки stage\volumes\<том>\ (локально). Владельцы/права Linux на NTFS не хранятся,
        #     поэтому в каждой папке файл .docker-perms (uid gid права путь) — его применяет Restore-DockerVolume.ps1.
        if (-not $DryRun) {
            New-Item -ItemType Directory -Force $volStage | Out-Null
            $vi = 0
            foreach ($v in $volumes) {
                if ((Get-BackupCommand) -in 'stop', 'pause') { throw 'остановлено пользователем' }   # контейнеры поднимет finally
                $vi++
                Update-BackupStatus @{ step = 1; phase = 'тома → локальный диск (контейнеры стоят)'; percent = [math]::Round(100 * ($vi - 1) / [Math]::Max(1, $volumes.Count)); detail = "том $vi из $($volumes.Count): $v" }
                # Безопасная передача имени тома как $1 (без подстановки в строку sh), сохранение кода cp и симлинков (.docker-symlinks)
                $sh = @'
vol="$1"
rm -rf "/backup/$vol.new" "/backup/$vol.new.errors" && mkdir -p "/backup/$vol.new" || exit 10
src_cnt=$(find /v -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)
cp_rc=0; cp -a /v/. "/backup/$vol.new/" 2>"/backup/$vol.new.errors" || cp_rc=$?
cd /v && find . -mindepth 1 -exec stat -c "%u %g %a %n" {} + > "/backup/$vol.new/.docker-perms" || exit 11
find . -mindepth 1 -type l -exec sh -c 'for l; do printf "%s\t%s\n" "$l" "$(readlink "$l")"; done' _ {} + > "/backup/$vol.new/.docker-symlinks" || exit 12
dst_cnt=$(find "/backup/$vol.new" -mindepth 1 -maxdepth 1 ! -name ".docker-perms" ! -name ".docker-symlinks" 2>/dev/null | wc -l)
if [ "$src_cnt" -gt 0 ] && [ "$dst_cnt" -eq 0 ]; then echo "FATAL: empty copy of non-empty volume" >&2; exit 20; fi
if [ -s "/backup/$vol.new.errors" ] && grep -qiE "No space left on device|Input/output error|Read-only file system" "/backup/$vol.new.errors"; then echo "FATAL: disk/IO error during copy" >&2; exit 21; fi
exit 0
'@ -replace "`r`n", "`n"
                $out = D run --rm -v "${v}:/v:ro" -v "${volStage}:/backup" $helper sh -c $sh _ $v
                if ($LASTEXITCODE -ne 0) {
                    Remove-Item -LiteralPath (Join-Path $volStage "$v.new") -Recurse -Force -ErrorAction SilentlyContinue
                    throw "ошибка копирования тома $v (предыдущая копия сохранена): $out"
                }
                $ef = Join-Path $volStage "$v.new.errors"
                if ((Test-Path $ef) -and (Get-Item $ef).Length -gt 0) {
                    $volWarn += $v; Write-Log "том $v — не все файлы скопированы: $((Get-Content $ef -TotalCount 3) -join ' | ')"
                    Move-Item -Force $ef (Join-Path $PSScriptRoot "Backup-Docker-$v-errors.txt")
                } elseif (Test-Path $ef) { Remove-Item $ef -Force }
                $final = Join-Path $volStage $v
                $prevSwap = Join-Path $volStage "$v.old"
                if (Test-Path -LiteralPath $prevSwap) { Remove-Item -LiteralPath $prevSwap -Recurse -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $final) { Rename-Item -LiteralPath $final -NewName "$v.old" }
                try {
                    Rename-Item -LiteralPath (Join-Path $volStage "$v.new") -NewName $v
                    if (Test-Path -LiteralPath $prevSwap) { Remove-Item -LiteralPath $prevSwap -Recurse -Force -ErrorAction SilentlyContinue }
                } catch {
                    if ((Test-Path -LiteralPath $prevSwap) -and -not (Test-Path -LiteralPath $final)) {
                        Rename-Item -LiteralPath $prevSwap -NewName $v -ErrorAction SilentlyContinue
                    }
                    throw
                }
                Remove-Item -LiteralPath (Join-Path $volStage "$v.tar.gz") -Force -ErrorAction SilentlyContinue   # старый формат
            }
            # папки/архивы томов, которых больше нет (или выключенных): держим 30 дней, потом удаляем; keepArchives — всегда
            foreach ($x in (Get-ChildItem $volStage)) {
                $n = $x.Name -replace '\.tar\.gz$',''
                if ($volumes -contains $n -or @($cfg.keepArchives) -contains $n) { continue }
                $age = if ($x.PSIsContainer -and (Test-Path (Join-Path $x.FullName '.docker-perms'))) { (Get-Item (Join-Path $x.FullName '.docker-perms')).LastWriteTime } else { $x.LastWriteTime }
                if ($age -lt (Get-Date).AddDays(-$script:RetireDays)) {
                    Remove-Item -LiteralPath $x.FullName -Recurse -Force; Write-Log "удалена старая копия тома $n (старше $script:RetireDays дней)"
                    $syncMsgs += "🗑 Docker: удалена копия тома «$n» — тома нет больше $script:RetireDays дней"
                }
            }
            Write-Log "тома скопированы папками: $($volumes.Count)"
        }
        # 3б. Файлы проектов -> локальная копия
        $fa = @($cfg.files, $filesStage, '/MIR'); if ($cfg.excludeDirs) { $fa += '/XD'; $fa += @($cfg.excludeDirs) }
        Update-BackupStatus @{ step = 2 }
        $r = RC $fa (Join-Path $PSScriptRoot 'Backup-robocopy-docker-local.log') 'файлы проектов → локальный диск (контейнеры стоят)'
    } finally {
        # 4. Контейнеры обратно — сразу после локального копирования
        if ($stopped) {
            Update-BackupStatus @{ step = 3; phase = 'запуск контейнеров'; percent = 0; detail = ($stopped -join ', ') }
            $notStarted = @($stopped)
            $notStarted = @(Restore-BackupContainers -Names $stopped)
            Write-Log "контейнеры запущены; не поднялись: $($notStarted -join ', ')"
            Update-BackupStatus @{ down = [bool]$notStarted; downSince = $null }
        }
        $downSec = ((Get-Date) - $downStart).TotalSeconds
    }
    if ($r.code -ge 8) { throw "локальное копирование файлов проектов: ошибка robocopy (код $($r.code))" }

    if ((Get-BackupCommand) -in 'stop', 'pause') { throw 'остановлено пользователем' }
    # Ротация: архивируем предыдущую копию Docker в _versions\<дата>, если keepCopies > 1
    if ($keepCopies -gt 1) {
        $snapRes = Save-PreviousVersionSnapshot $cfg.dest $keepCopies -DryRun:$DryRun
        if ($snapRes.archived) { Write-Log "предыдущая копия Docker сохранена в _versions\$($snapRes.archived)$(if ($snapRes.pruned.Count) { "; удалены старые: $($snapRes.pruned -join ', ')" })" }
    }
    # 5. Зеркало на NAS (или AES-256 шифрование файлов проектов при включённой защите)
    $jstep = 4
    $useEncryptFiles = (-not $DryRun) -and $encCfg -and $encCfg.enabled -and $encCfg.encryptDockerFiles -and (Get-Command Protect-FileAes256 -ErrorAction SilentlyContinue)
    if ($useEncryptFiles) {
        $encKey = Get-BackupEncryptionKey $PSScriptRoot
        if (-not $encKey) { throw 'Включено шифрование файлов Docker, но ключ не задан (раздел «Профиль и защита»).' }
        Update-BackupStatus @{ step = $jstep; phase = 'шифрование файлов проектов (AES-256) → NAS'; percent = 50; detail = 'упаковка и шифрование files.zip.enc...' }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $tmpZip = Join-Path $cfg.stage 'files.zip.tmp'
        $tmpEnc = Join-Path $cfg.stage 'files.zip.enc.tmp'
        try {
            if (Test-Path -LiteralPath $tmpZip) { Remove-Item -LiteralPath $tmpZip -Force }
            [IO.Compression.ZipFile]::CreateFromDirectory($filesStage, $tmpZip)
            Protect-FileAes256 $tmpZip $tmpEnc $encKey
            $dstEnc = Join-Path $cfg.dest 'files.zip.enc'
            Copy-Item -LiteralPath $tmpEnc -Destination $dstEnc -Force
            $szEnc = (Get-Item -LiteralPath $dstEnc).Length
            $copied += [double]$szEnc; $total += [double]$szEnc
            Write-Log "зашифрованные файлы проектов сохранены: $dstEnc ($(GB $szEnc))"
        } finally {
            Remove-Item -LiteralPath $tmpZip, $tmpEnc -Force -ErrorAction SilentlyContinue
        }
        $jstep++
        $jobs = @(@{ src = $volStage; dst = (Join-Path $cfg.dest 'volumes') })
    } else {
        $jobs = @(@{ src = $filesStage; dst = (Join-Path $cfg.dest 'files') }, @{ src = $volStage; dst = (Join-Path $cfg.dest 'volumes') })
    }
    foreach ($j in $jobs) {
        Update-BackupStatus @{ step = $jstep }; $jstep++
        if (-not (Test-Path -LiteralPath $j.src)) { if ($DryRun) { Write-Log "(тест) нет $($j.src) — пропуск"; continue } else { throw "нет $($j.src)" } }
        $res = RC @($j.src, $j.dst, '/MIR') (Join-Path $PSScriptRoot ("Backup-robocopy-docker-{0}.log" -f (Split-Path $j.dst -Leaf))) "на NAS: $(Split-Path $j.dst -Leaf) (контейнеры уже работают)"
        $copySec += $res.sec; $total += $res.total; $copied += $res.copied
        if ($res.code -ge 8) { throw "robocopy на NAS завершился с ошибкой (код $($res.code))" }
    }
    if (-not $DryRun) {
        try { Write-DockerReadme $cfg.dest $volStage ((Get-Date) - $start) } catch { Write-Log "инструкцию записать не удалось: $_" }
        if ($pfCfg.writeManifest -and (Get-Command New-BackupManifest -ErrorAction SilentlyContinue)) {
            try { $null = New-BackupManifest $cfg.dest 'docker' 'Docker'; Write-Log 'манифест целостности .backup-manifest.json записан' } catch { Write-Log "манифест не записан: $_" }
        }
        if ($pfCfg.verifyAfterBackup -and (Get-Command Invoke-VerifyBackup -ErrorAction SilentlyContinue)) {
            $vr = Invoke-VerifyBackup $cfg.dest; $verifyNote = $vr.message; Write-Log "verify: $($vr.message)"
            if (-not $vr.ok) { throw "проверка целостности Docker не пройдена: $($vr.message)" }
        }
    }
}
catch { $err = $_.Exception.Message; Write-Log "ОШИБКА: $err" }

$dur = (Get-Date) - $start
$ok  = (-not $err) -and -not $notStarted
$lines = @("🐳 <b>Бэкап Docker</b> — $(Escape-TelegramHtml $env:COMPUTERNAME) → NAS — $(if ($ok) {'✅ OK'} elseif ($err -match '^(остановлено|пауза)') {'⏹ ОСТАНОВЛЕН'} else {'❌ ОШИБКА'})$tag")
if ($err) { $lines += "Ошибка: $(Escape-TelegramHtml $err)" }
$lines += "скопировано: $(GB $copied)"
$lines += "скорость: $(Speed $copied $copySec)"
$lines += "всего размер: $(GB $total) (томов: $($volumes.Count) + файлы проектов)"
$lines += "время: $(Fmt $dur)"
if ($stopped) {
    $lines += "контейнеры простояли: {0:N0} с" -f $downSec
    $lines += if ($notStarted) { "🔴 Не запустились: $(Escape-TelegramHtml ($notStarted -join ', '))" } else { "▶️ Все $($stopped.Count) контейнеров снова работают" }
}
if ($volWarn) { $lines += "⚠️ в томах скопированы не все файлы: $(Escape-TelegramHtml ($volWarn -join ', ')) (см. журналы)" }
if ($verifyNote) { $lines += "🛡 $(Escape-TelegramHtml $verifyNote)" }
if ($keepCopies -gt 1) { $lines += "📚 Ротация: хранится до $keepCopies копий" }
if ($syncMsgs) { $lines += ''; $lines += @($syncMsgs | ForEach-Object { Escape-TelegramHtml $_ }) }
if (-not (Send-Telegram ($lines -join "`n"))) { Write-Log 'отчёт в Telegram НЕ отправлен' }
Write-Log '--- конец ---'
[pscustomobject]@{ name = 'Docker'; ok = $ok; copied = $copied; total = $total; sec = $copySec; dur = $dur; err = $err }
