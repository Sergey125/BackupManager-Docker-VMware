# Бэкап виртуальных машин VMware на NAS. Список ВМ — в backup-vms.json ("enabled": false — пропустить ВМ); новые ВМ из VMware добавляются в него сами.
# ВМ обрабатываются по возрастанию размера (порядок в файле не важен). Для каждой ВМ по очереди: приостановка -> robocopy папки ВМ (и extraFiles в подпапку _external) -> запуск -> отчёт в Telegram.
# Запускается задачей Планировщика Windows (по умолчанию «BackupManager»).
#   -DryRun        ничего не останавливает и не копирует (robocopy /L), шлёт тестовые отчёты
#   -Only "Имя"    бэкап только указанной ВМ (можно несколько через запятую; "Docker" — контейнеры Docker Desktop)
#   -Part VMs      только виртуальные машины;  -Part Docker — только Docker;  -Part All (по умолчанию) — всё
# Запустить вручную удобнее из окна «Настройки бэкапа и автозапуска» -> вкладка «Бэкап сейчас».

param([switch]$DryRun, [string[]]$Only, [ValidateSet('All', 'VMs', 'Docker')][string]$Part = 'All', [switch]$IgnoreBlockWindow)

. (Join-Path $PSScriptRoot 'Telegram.ps1')
. (Join-Path $PSScriptRoot 'VM-Common.ps1')
if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'Verify-Backups.ps1'))  { . (Join-Path $PSScriptRoot 'Verify-Backups.ps1') -LibraryOnly }
if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'Schedule-Common.ps1')) { . (Join-Path $PSScriptRoot 'Schedule-Common.ps1') }
if ($Only) { $Only = $Only -split ',' | ForEach-Object { $_.Trim() } }

# Окно запрета автобэкапа (не применяется при ручном запуске с -IgnoreBlockWindow или в -DryRun)
if (-not $DryRun -and -not $IgnoreBlockWindow -and (Get-Command Test-BackupWindowBlocked -ErrorAction SilentlyContinue) -and (Test-BackupWindowBlocked $PSScriptRoot)) {
    Write-RotatedLog (Join-Path $PSScriptRoot 'Backup-VMs.log') 'плановый бэкап пропущен: текущее время в окне запрета бэкапов (schedule.blockBackupInWindow)'
    exit 0
}

# Второй бэкап одновременно с идущим не запускаем (надёжная межпроцессная блокировка Global Mutex)
$script:backupMutex = $null
if (-not $DryRun) {
    $script:backupMutex = New-Object Threading.Mutex($false, $script:BackupMutexName)
    $gotMutex = $false
    try { $gotMutex = $script:backupMutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $gotMutex = $true }
    if (-not $gotMutex) {
        $script:backupMutex.Dispose(); $script:backupMutex = $null
        "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  уже идёт другой бэкап — этот запуск отменён" | Out-File (Join-Path $PSScriptRoot 'Backup-VMs.log') -Append -Encoding utf8
        Send-Telegram "⚠️ <b>$(Escape-TelegramHtml $env:COMPUTERNAME)</b>: бэкап не запущен — уже идёт другой бэкап" | Out-Null
        exit 2
    }
}
try {

$vmrun = $script:vmrun
$log   = Join-Path $PSScriptRoot 'Backup-VMs.log'
$cfg   = Get-Content (Join-Path $PSScriptRoot 'backup-vms.json') -Raw -Encoding utf8 | ConvertFrom-Json
$tag   = if ($DryRun) { ' (ТЕСТ, без копирования)' } else { '' }

function Write-Log($msg) { Write-RotatedLog $log $msg }
function Is-Running($vmx) { (& $vmrun list 2>$null) -contains $vmx }
function Fmt([TimeSpan]$t) { '{0} ч {1:D2} мин' -f [int][Math]::Floor($t.TotalHours), $t.Minutes }
# Новые ВМ из библиотеки VMware попадают в списки автоматически (см. Sync-VMLists в VM-Common.ps1)
if (-not $DryRun) {
    try {
        $sm = @(Sync-VMLists $PSScriptRoot)
        foreach ($m in $sm) { Write-Log "синхронизация: $m" }
        if ($sm) {
            Send-Telegram ("🆕 <b>$env:COMPUTERNAME: списки ВМ обновлены</b>`n" + ($sm -join "`n")) | Out-Null
            $cfg = Get-Content (Join-Path $PSScriptRoot 'backup-vms.json') -Raw -Encoding utf8 | ConvertFrom-Json
        }
    } catch { Write-Log "синхронизация списков не удалась: $_" }
}

# robocopy: возвращает код; при /L ничего не копирует
function Run-Robocopy([string[]]$rcArgs, [string]$rlog) {
    $rcArgs += @('/COPY:DAT', '/J', '/R:2', '/W:10', '/NP', '/NDL', '/BYTES', "/UNILOG:$rlog")
    if ($DryRun) { $rcArgs += '/L' }
    Write-Log "  robocopy $($rcArgs -join ' ')"
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $code = Invoke-RobocopyWatched $rcArgs {
        param($pct, $detail, $speed, $leftBytes)
        $script:status.percent = $pct; $script:status.detail = $detail
        $script:status.speed = [math]::Round($speed); $script:status.leftBytes = [math]::Round($leftBytes + $script:extraLeft)
        Set-BackupStatus $script:status
    }
    $script:copySec += $sw.Elapsed.TotalSeconds
    if ($code -eq 99) { $script:Interrupted = $script:RobocopyInterrupted; Write-Log "  получена команда «$($script:Interrupted)» — копирование прервано" }
    return $code
}
function GB([double]$b) { '{0:N1} ГБ' -f ($b / 1GB) }
function Speed([double]$b, [double]$sec) { if ($sec -lt 1 -or $b -le 0) { '—' } else { '{0:N1} МБ/с' -f ($b / 1MB / $sec) } }

function Backup-VM($vm) {
    $name  = $vm.name
    $vmx   = $vm.vmx
    $src   = [IO.Path]::GetDirectoryName($vmx)
    $dst   = $vm.dest
    $rbase = Join-Path $PSScriptRoot ("Backup-robocopy-{0}" -f ($name -replace '[^\w-]', '_'))
    $start = Get-Date
    $err = $null; $suspended = $false; $resumed = $null; $downStart = $null; $downEnd = $null; $codes = @(); $script:copySec = 0; $stopHow = $null
    $stCfg = Get-StorageConfig $cfg
    $pfCfg = Get-PreflightConfig $cfg
    $keepCopies = if ($null -ne $vm.PSObject.Properties['keepCopies'] -and [int]$vm.keepCopies -ge 1) { [int]$vm.keepCopies } else { 1 }
    $vmStageRoot = ($stCfg.vmStage + '').Trim()
    $safeName = $name -replace '[\\/:*?"<>|]', '_'
    $stageDir = if ($vmStageRoot) { Join-Path $vmStageRoot $safeName } else { '' }
    $useStage = [bool]$stageDir -and ($stageDir.TrimEnd('\') -ne $dst.TrimEnd('\'))
    $verifyNote = ''

    Write-Log "== $name$tag$(if ($useStage) { " (через локальный буфер: $stageDir)" })$(if ($keepCopies -gt 1) { " [хранить копий: $keepCopies]" })"
    $script:curDst = $dst; $script:curTotal = (Get-VMSize $vm)
    $script:status.leftBytes = [math]::Round($script:curTotal)   # до первых данных о прогрессе — весь размер ВМ
    $stopLabel = if ($vm.mode -eq 'suspend') { 'Приостановка ВМ' } else { 'Выключение ВМ' }
    $script:status.steps = if ($useStage) { @($stopLabel, 'Локальный буфер (stage)', 'Запуск ВМ', 'Отправка на назначение') } else { @($stopLabel, 'Копирование на NAS', 'Запуск ВМ') }
    $script:status.step = 0; $script:status.down = $false; $script:status.downSince = $null
    $script:status.vm = $name; $script:status.phase = 'подготовка и проверка места'; $script:status.detail = ''; $script:status.percent = 0; $script:status.vmStarted = (Get-Date).ToString('o')
    Set-BackupStatus $script:status
    Remove-Item "$rbase*.log" -Force -ErrorAction SilentlyContinue

    if (-not (Test-Path -LiteralPath $vmx)) { $err = "не найден $vmx" }
    foreach ($f in $vm.extraFiles) { if (-not (Test-Path -LiteralPath $f)) { $err = "не найден $f" } }
    if (-not $err) {
        $dstConn = Connect-NasShare $dst $PSScriptRoot
        if (-not $dstConn.ok) { $err = $dstConn.message }
    }
    if (-not $err -and $useStage) {
        $stageDrive = Get-ShareRootFromPath $stageDir
        if (-not $stageDrive -or -not (Test-Path -LiteralPath $stageDrive)) { $err = "локальный диск буфера недоступен: $stageDir" }
    }
    # Проверка свободного места ДО остановки ВМ
    if (-not $err -and $pfCfg.checkFreeSpace) {
        if ($useStage) {
            $curStageSz = if (Test-Path -LiteralPath $stageDir) { [double](Get-ChildItem -LiteralPath $stageDir -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } else { 0.0 }
            $spSt = Test-DiskSpaceSufficient $stageDir ([math]::Max([double]0, $script:curTotal - $curStageSz)) $pfCfg.minFreeGB
            Write-Log "  место (буфер): $($spSt.message)"
            if (-not $spSt.ok) { $err = $spSt.message + ' — ВМ не останавливалась' }
        }
        if (-not $err) {
            $needDst = if ($keepCopies -gt 1) { $script:curTotal } else { [double]0 }
            $spDst = Test-DiskSpaceSufficient $dst $needDst $pfCfg.minFreeGB
            Write-Log "  место (назначение): $($spDst.message)"
            if (-not $spDst.ok) { $err = $spDst.message + ' — ВМ не останавливалась' }
        }
    }
    # Ротация: архивируем предыдущую копию в _versions\<дата>, если keepCopies > 1
    if (-not $err -and $keepCopies -gt 1) {
        try {
            $snapRes = Save-PreviousVersionSnapshot $dst $keepCopies -DryRun:$DryRun
            if ($snapRes.archived) { Write-Log "  предыдущая копия сохранена в _versions\$($snapRes.archived)$(if ($snapRes.pruned.Count) { "; удалены старые: $($snapRes.pruned -join ', ')" })" }
        } catch { $err = $_.Exception.Message }
    }

    $wasRunning = (-not $err) -and (Is-Running $vmx)
    if (-not $err) {
        try {
            if ($wasRunning -and -not $DryRun) {
                $downStart = Get-Date
                # Способ остановки: shutdown (по умолчанию) — штатное выключение гостевой ОС, после бэкапа ВМ загружается заново;
                # suspend — приостановка (быстрее, но сервисы внутри Linux после возобновления иногда не работают).
                $tools = (& $vmrun -T ws checkToolsState $vmx 2>$null) -eq 'running'
                if ($vm.mode -ne 'suspend' -and -not $tools) { Write-Log '  VMware Tools в ВМ не работают — штатно выключить нельзя, приостанавливаю'; $stopHow = 'приостановлена (нет VMware Tools для штатного выключения)' }
                if ($vm.mode -ne 'suspend' -and $tools) {
                    Write-Log '  выключаю ВМ штатно'
                    $script:status.detail = 'жду, пока гостевая ОС выключится (до 5 мин)'; Set-BackupStatus $script:status
                    & $vmrun -T ws stop $vmx soft 2>&1 | Out-Null
                    for ($k = 0; $k -lt 60 -and (Is-Running $vmx); $k++) { Start-Sleep -Seconds 5 }
                    if (Is-Running $vmx) { Write-Log '  штатно не выключилась за 5 минут — приостанавливаю'; $stopHow = 'приостановлена (штатно не выключилась)' }
                    else { $stopHow = 'выключалась штатно' }
                }
                if (Is-Running $vmx) {
                    if (-not $stopHow) { Write-Log '  приостанавливаю ВМ'; $stopHow = 'приостанавливалась' }
                    $out = & $vmrun -T ws suspend $vmx 2>&1
                    if ($LASTEXITCODE -ne 0 -or (Is-Running $vmx)) { throw "не удалось остановить ВМ: $out" }
                }
                $suspended = $true
                $script:status.down = $true; $script:status.downSince = $downStart.ToString('o'); Set-BackupStatus $script:status
            }

            $copyTarget = if ($useStage) { $stageDir } else { $dst }
            $logPrefix  = if ($useStage) { "$rbase-stage" } else { $rbase }
            $script:status.step = 1; $script:status.phase = $(if ($useStage) { 'копирование в локальный буфер' } else { 'копирование' }); Set-BackupStatus $script:status
            # пока копируется папка ВМ, к остатку прибавляем ещё не тронутые внешние диски
            $script:extraLeft = [double](@($vm.extraFiles) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | ForEach-Object { (Get-Item -LiteralPath $_).Length } | Measure-Object -Sum).Sum
            # Папка ВМ целиком (зеркало), без файлов блокировок, _versions и манифеста
            $codes += Run-Robocopy @($src, $copyTarget, '/MIR', '/XD', '*.lck', '.stfolder', '_external', '_versions', '/XF', '*.lck', $script:ReadmeName, '.backup-manifest.json', '.pinned') "$logPrefix.log"
            $script:extraLeft = 0
            # Диски, лежащие вне папки ВМ -> copyTarget\_external
            $extIdx = 0
            foreach ($f in $vm.extraFiles) {
                $extIdx++
                $codes += Run-Robocopy @([IO.Path]::GetDirectoryName($f), (Join-Path $copyTarget '_external'), [IO.Path]::GetFileName($f)) "$logPrefix-ext$extIdx-$([IO.Path]::GetFileNameWithoutExtension($f)).log"
            }
            if ($script:Interrupted) { throw $(if ($script:Interrupted -eq 'pause') { 'пауза — копирование прервано' } else { 'остановлено пользователем' }) }
            $bad = $codes | Where-Object { $_ -ge 8 }
            if ($bad) { throw "robocopy завершился с ошибкой (коды $($codes -join ', ')), см. $logPrefix*.log" }
            if (-not $useStage -and -not $DryRun) {
                try { Write-VMReadme $vm $dst ((Get-VMSize $vm)) ((Get-Date) - $start) } catch { Write-Log "  инструкцию записать не удалось: $_" }
                if ($pfCfg.writeManifest -and (Get-Command New-BackupManifest -ErrorAction SilentlyContinue)) {
                    try { $null = New-BackupManifest $dst 'vm' $name; Write-Log '  манифест целостности .backup-manifest.json записан' } catch { Write-Log "  манифест не записан: $_" }
                }
                if ($pfCfg.verifyAfterBackup -and (Get-Command Invoke-VerifyBackup -ErrorAction SilentlyContinue)) {
                    $vr = Invoke-VerifyBackup $dst; $verifyNote = $vr.message; Write-Log "  verify: $($vr.message)"
                    if (-not $vr.ok) { throw "проверка целостности не пройдена: $($vr.message)" }
                }
            }
        }
        catch { $err = $_.Exception.Message }
        finally {
            if ($suspended) {
                $script:status.step = 2; $script:status.phase = 'запуск ВМ'; $script:status.detail = 'жду, пока ВМ запустится'; Set-BackupStatus $script:status
                Write-Log '  запускаю ВМ'
                $resumed = Start-VMRobust $vmx 300   # при неудаче — через VM-Helper в сеансе пользователя
                $downEnd = Get-Date
                $script:status.down = -not $resumed; $script:status.downSince = $null; Set-BackupStatus $script:status
            }
        }

        # Если включён локальный буфер (stage) — отправляем на NAS/назначение уже при работающей ВМ
        if ($useStage -and -not $err -and -not $script:Interrupted) {
            try {
                if ((Get-BackupCommand) -in 'stop', 'pause') {
                    $script:Interrupted = Get-BackupCommand
                    throw $(if ($script:Interrupted -eq 'pause') { 'пауза — отправка на назначение прервана' } else { 'остановлено пользователем' })
                }
                if (-not (Test-Path -LiteralPath $stageDir)) {
                    if ($DryRun) { Write-Log "  (тест) нет локального буфера $stageDir — пропуск этапа отправки" }
                    else { throw "нет локального буфера $stageDir" }
                } else {
                    $script:copySec = 0
                    $script:status.step = 3; $script:status.phase = 'отправка на назначение (ВМ уже работает)'; $script:status.percent = 0; Set-BackupStatus $script:status
                    $nasCode = Run-Robocopy @($stageDir, $dst, '/MIR', '/XD', '_versions', '/XF', $script:ReadmeName, '.backup-manifest.json', '.pinned') "$rbase-nas.log"
                    if ($script:Interrupted) { throw $(if ($script:Interrupted -eq 'pause') { 'пауза — отправка на назначение прервана' } else { 'остановлено пользователем' }) }
                    if ($nasCode -ge 8) { throw "robocopy на назначение завершился с ошибкой (код $nasCode), см. $rbase-nas.log" }
                    if (-not $DryRun) {
                        try { Write-VMReadme $vm $dst ((Get-VMSize $vm)) ((Get-Date) - $start) } catch { Write-Log "  инструкцию записать не удалось: $_" }
                        if ($pfCfg.writeManifest -and (Get-Command New-BackupManifest -ErrorAction SilentlyContinue)) {
                            try { $null = New-BackupManifest $dst 'vm' $name; Write-Log '  манифест целостности .backup-manifest.json записан' } catch { Write-Log "  манифест не записан: $_" }
                        }
                        if ($pfCfg.verifyAfterBackup -and (Get-Command Invoke-VerifyBackup -ErrorAction SilentlyContinue)) {
                            $vr = Invoke-VerifyBackup $dst; $verifyNote = $vr.message; Write-Log "  verify: $($vr.message)"
                            if (-not $vr.ok) { throw "проверка целостности не пройдена: $($vr.message)" }
                        }
                    }
                }
            }
            catch { $err = $_.Exception.Message }
        }
    }

    # Объём из журналов robocopy (/BYTES): строка "Bytes : всего скопировано ..."
    $total = 0.0; $copied = 0.0
    $logList = if ($useStage -and (Test-Path -LiteralPath "$rbase-nas.log")) { @(Get-Item -LiteralPath "$rbase-nas.log") } else { @(Get-ChildItem "$rbase*.log" -ErrorAction SilentlyContinue) }
    foreach ($rl in $logList) {
        $b = Get-Content $rl.FullName -Encoding Unicode | Where-Object { $_ -match '^\s*(Bytes|Байт)\s*:' } | Select-Object -Last 1
        if ($b) { $n = [regex]::Matches(($b -split ':', 2)[1], '\d+'); if ($n.Count -ge 2) { $total += [double]$n[0].Value; $copied += [double]$n[1].Value } }
    }
    $dur  = (Get-Date) - $start
    $ok   = (-not $err) -and -not ($suspended -and -not $resumed)
    $head = "💾 <b>Бэкап $(Escape-TelegramHtml $name)</b> — $(Escape-TelegramHtml $env:COMPUTERNAME) → NAS — $(if ($script:Interrupted -eq 'pause') {'⏸ ПАУЗА'} elseif ($script:Interrupted -eq 'stop') {'⏹ ОСТАНОВЛЕН'} elseif ($ok) {'✅ OK'} else {'❌ ОШИБКА'})$tag"
    $lines = @($head)
    if ($err) { $lines += "Ошибка: $(Escape-TelegramHtml $err)" }
    $lines += "скопировано: $(GB $copied)"
    $lines += "скорость: $(Speed $copied $script:copySec)"
    $lines += "всего размер: $(GB $total)"
    $lines += "время: $(Fmt $dur)"
    if ($suspended) {
        $downDur = $(if ($downEnd) { $downEnd } else { Get-Date }) - $downStart
        $lines += "ВМ $stopHow, простой: $(Fmt $downDur)"
        $lines += if ($resumed) { "▶️ ВМ снова работает" } else { "🔴 ВМ $name НЕ запустилась — проверьте вручную!" }
    } elseif ($DryRun) {
        $lines += "ВМ сейчас: $(if ($wasRunning) {'работает'} else {'выключена'}) (в тесте не останавливалась)"
    } elseif (-not $err -and -not $wasRunning) {
        $lines += 'ВМ была выключена — скопирована как есть'
    }

    if ($verifyNote) { $lines += "🛡 $(Escape-TelegramHtml $verifyNote)" }
    if ($keepCopies -gt 1) { $lines += "📚 Ротация: хранится до $keepCopies копий" }
    Write-Log "  итог: $(if ($err) {"ОШИБКА: $err"} else {'ok'}); скопировано $(GB $copied) за $([int]$script:copySec) с ($(Speed $copied $script:copySec)); ВМ запущена обратно: $resumed"
    if (-not $DryRun -and $copied -gt 1GB -and $script:copySec -gt 10) { Save-LastSpeed ($copied / $script:copySec) }   # для расчёта времени
    if (-not (Send-Telegram ($lines -join "`n"))) { Write-Log '  отчёт в Telegram НЕ отправлен' }
    return [pscustomobject]@{ name = $name; ok = $ok; copied = $copied; total = $total; sec = $script:copySec; dur = $dur; err = $err }
}

Write-Log "--- старт бэкапа$tag ---"
$nasConn = Connect-NasShare $cfg.nas $PSScriptRoot
if (-not $nasConn.ok) {
    Write-Log "ОШИБКА: $($nasConn.message)"
    Send-Telegram "💾 <b>Бэкап ВМ</b>$tag`n❌ $($nasConn.message)`nНи одна ВМ не останавливалась." | Out-Null
    exit 1
}
if (-not (Test-IsUncPath $cfg.nas) -and -not (Test-Path -LiteralPath $cfg.nas) -and -not $DryRun) {
    New-Item -ItemType Directory -Force $cfg.nas | Out-Null
}
if (-not (Test-Path -LiteralPath (Get-ShareRootFromPath $cfg.nas))) {
    Write-Log "ОШИБКА: назначение недоступно: $($cfg.nas)"
    Send-Telegram "💾 <b>Бэкап ВМ</b>$tag`n❌ Назначение недоступно: $($cfg.nas)`nНи одна ВМ не останавливалась." | Out-Null
    exit 1
}

# Отбор ВМ и сортировка по размеру: сначала самые маленькие (меньше ждут и быстрее освобождаются)
function Get-VMSize($vm) {
    $b = 0
    $dir = [IO.Path]::GetDirectoryName($vm.vmx)
    if (Test-Path -LiteralPath $dir) {
        $b += (Get-ChildItem -LiteralPath $dir -Recurse -File -Force -ErrorAction SilentlyContinue |
               Where-Object { $_.FullName -notlike '*.lck*' } | Measure-Object Length -Sum).Sum
    }
    foreach ($x in $vm.extraFiles) { if (Test-Path -LiteralPath $x) { $b += (Get-Item -LiteralPath $x).Length } }
    [double]$b
}

$doDocker = $Part -ne 'VMs' -and $cfg.docker -and $cfg.docker.enabled -and (-not $Only -or $Only -contains 'Docker')
$queue = @()
foreach ($vm in $cfg.vms) {
    if ($Part -eq 'Docker') { break }
    if ($Only) { if ($Only -notcontains $vm.name) { continue } }
    elseif (-not $vm.enabled) { Write-Log "== $($vm.name): выключена в backup-vms.json, пропуск"; continue }
    $queue += [pscustomobject]@{ vm = $vm; size = (Get-VMSize $vm) }
}
$queue = @($queue | Sort-Object size)
if (-not $doDocker -and $queue.Count -eq 0) {
    Write-Log "нечего бэкапить: нет включённых ВМ и Docker выключен (режим: $Part)"
    exit 0
}
Write-Log ('порядок (по размеру): ' + (($queue | ForEach-Object { '{0} {1:N1} ГБ' -f $_.vm.name, ($_.size / 1GB) }) -join ' -> '))

$allStart = Get-Date
if (-not $DryRun) { Set-BackupCommand '' }
$script:Interrupted = $null
$script:status = @{ state = 'running'; started = $allStart.ToString('o'); queue = @($queue | ForEach-Object { $_.vm.name }); done = 0; vm = ''; phase = 'подготовка'; percent = 0 }
if ($doDocker) { $script:status.queue = @('Docker') + $script:status.queue }
# размеры шагов (байт) — для расчёта «весь бэкап закончится в ...»; Docker — по размеру прошлой локальной копии
$sizes = [ordered]@{}
if ($doDocker) { $sizes['Docker'] = [math]::Max([double]300MB, [double](Get-ChildItem -LiteralPath $cfg.docker.stage -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum) }
foreach ($q in $queue) { $sizes[$q.vm.name] = [math]::Round($q.size) }
$script:status.sizes = [pscustomobject]$sizes
$script:status.speed = [math]::Round((Get-LastSpeed)); $script:status.leftBytes = 0
$script:extraLeft = 0
$script:status.part = $Part
Set-BackupStatus $script:status
Write-Log "что бэкапим: $(@($script:status.queue) -join ', ')  (режим: $Part)"
$results = @()
$stoppedByUser = $false
# Docker Desktop (контейнеры на самом ПК) — первым, он самый быстрый. Настройки — раздел "docker" в backup-vms.json.
while ($doDocker -and (Get-BackupCommand) -ne 'stop') {
    $script:status.state = 'running'; $script:status.done = 0
    $script:status.vm = 'Docker'; $script:status.phase = 'контейнеры (1–3 мин простой), затем копирование на NAS'; Set-BackupStatus $script:status
    $dArgs = @{}; if ($DryRun) { $dArgs.DryRun = $true }
    $d = & (Join-Path $PSScriptRoot 'Backup-Docker.ps1') @dArgs | Where-Object { $_ -is [pscustomobject] -and $_.name -eq 'Docker' } | Select-Object -Last 1
    $cmdAfterDock = Get-BackupCommand
    if ($cmdAfterDock -eq 'pause') {
        $script:status.state = 'paused'; $script:status.phase = 'пауза'; Set-BackupStatus $script:status
        Write-Log 'пауза во время Docker: жду команду «Продолжить» или «Стоп»'
        Send-Telegram "⏸ <b>Бэкап на паузе</b> — $(Escape-TelegramHtml $env:COMPUTERNAME)`nКонтейнеры Docker снова работают. Продолжить или остановить — окно «Настройки бэкапа», вкладка «Бэкап сейчас»." | Out-Null
        $deadline = (Get-Date).AddHours(24)
        while ((Get-Date) -lt $deadline -and (Get-BackupCommand) -notin 'resume', 'stop') { Start-Sleep -Seconds 5 }
        if ((Get-BackupCommand) -eq 'resume') { Set-BackupCommand ''; Write-Log 'продолжаю бэкап Docker'; continue }
        $stoppedByUser = $true; break
    }
    if ($d) { $results += $d } else { Write-Log 'Docker: скрипт не вернул результат' }
    if ($cmdAfterDock -eq 'stop') { $stoppedByUser = $true }
    break
}
$qi = 0; if ((Get-BackupCommand) -eq 'stop') { $stoppedByUser = $true }
while (-not $stoppedByUser -and $qi -lt $queue.Count) {
    $c = Get-BackupCommand
    if ($c -eq 'stop') { $stoppedByUser = $true; break }
    if ($c -eq 'pause') { $script:Interrupted = 'pause' }   # пауза между ВМ — просто ждём
    else {
        $script:status.state = 'running'; $script:status.done = $qi + $(if ($doDocker) { 1 } else { 0 }); Set-BackupStatus $script:status
        $r = Backup-VM $queue[$qi].vm
    }
    if ($script:Interrupted -eq 'pause') {
        $script:status.state = 'paused'; $script:status.phase = 'пауза'; Set-BackupStatus $script:status
        Write-Log 'пауза: жду команду «Продолжить» или «Стоп»'
        Send-Telegram "⏸ <b>Бэкап на паузе</b> — $(Escape-TelegramHtml $env:COMPUTERNAME)`nВМ «$(Escape-TelegramHtml $queue[$qi].vm.name)» снова работает. Продолжить или остановить — окно «Настройки бэкапа», вкладка «Бэкап сейчас»." | Out-Null
        $deadline = (Get-Date).AddHours(24)
        while ((Get-Date) -lt $deadline -and (Get-BackupCommand) -notin 'resume', 'stop') { Start-Sleep -Seconds 5 }
        $c = Get-BackupCommand
        $script:Interrupted = $null
        if ($c -eq 'resume') { Set-BackupCommand ''; Write-Log 'продолжаю'; continue }   # та же ВМ заново
        $stoppedByUser = $true; break                                                       # стоп или сутки на паузе
    }
    $results += $r
    if ($script:Interrupted -eq 'stop') { $stoppedByUser = $true; break }
    $qi++
}
if ($stoppedByUser) {
    $skipFirst = if ($script:Interrupted -eq 'stop') { 1 } else { 0 }
    $left = if ($queue.Count -gt 0 -and $qi -lt $queue.Count) {
        @($queue[$qi..($queue.Count - 1)] | ForEach-Object { $_.vm.name } | Select-Object -Skip $skipFirst)
    } else { @() }
    Write-Log "остановлено пользователем; не сделаны: $($left -join ', ')"
    Send-Telegram "⏹ <b>Бэкап остановлен</b> — $(Escape-TelegramHtml $env:COMPUTERNAME)$(if ($left) { "`nНе сделаны: $(Escape-TelegramHtml ($left -join ', '))" })" | Out-Null
}
$allOk = -not ($results | Where-Object { -not $_.ok })

# Бэкапы ВМ, убранных из VMware больше 30 дней назад, — удалить с NAS
if (-not $DryRun) {
    try {
        $rm = @(Remove-RetiredBackups $cfg.nas)
        foreach ($m in $rm) { Write-Log $m }
        if ($rm) { Send-Telegram ("🧹 <b>$env:COMPUTERNAME: очистка старых бэкапов</b>`n" + ($rm -join "`n")) | Out-Null }
    } catch { Write-Log "очистка старых бэкапов не удалась: $_" }
}

# Итоговое сообщение по всему бэкапу
if ($results.Count -gt 1) {
    $sumCopied = ($results | Measure-Object copied -Sum).Sum
    $sumTotal  = ($results | Measure-Object total -Sum).Sum
    $sumSec    = ($results | Measure-Object sec -Sum).Sum
    $okCount   = @($results | Where-Object ok).Count
    $lines = @("💾 <b>Бэкап ВМ завершён</b> — $env:COMPUTERNAME → NAS — $(if ($allOk) {'✅ OK'} else {'❌ есть ошибки'}) ($okCount из $($results.Count))$tag")
    $lines += "скопировано: $(GB $sumCopied)"
    $lines += "средняя скорость: $(Speed $sumCopied $sumSec)"
    $lines += "всего размер: $(GB $sumTotal)"
    $lines += "общее время: $(Fmt ((Get-Date) - $allStart))"
    $lines += ''
    $lines += ($results | ForEach-Object { "$(if ($_.ok) {'✅'} else {'❌'}) $($_.name): $(GB $_.copied), $(Speed $_.copied $_.sec), $(Fmt $_.dur)" })
    if (-not (Send-Telegram ($lines -join "`n"))) { Write-Log 'итоговый отчёт в Telegram НЕ отправлен' }
}
$script:status.state = $(if ($stoppedByUser) { 'stopped' } else { 'finished' }); $script:status.phase = ''; $script:status.vm = ''; $script:status.finished = (Get-Date).ToString('o'); Set-BackupStatus $script:status
if (-not $DryRun) { Set-BackupCommand '' }
Write-Log '--- конец ---'
$script:exitCode = if (-not $allOk) { 1 } else { 0 }
} finally {
    if ($script:backupMutex) {
        try { $script:backupMutex.ReleaseMutex() } catch {}
        $script:backupMutex.Dispose()
    }
}
if ($script:exitCode -ne 0) { exit $script:exitCode }