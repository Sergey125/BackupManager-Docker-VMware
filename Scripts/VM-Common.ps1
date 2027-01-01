# Общие функции для ВМ VMware. Подключается из Start-VMs.ps1 и Backup-VMs.ps1.
# Запуск ВМ из фоновых задач (сеанс 0) у VMware Workstation не срабатывает, поэтому:
#   сначала пробуем vmrun start, а если ВМ не поднялась — кладём запрос в vm-requests\,
#   его выполняет VM-Helper.ps1, работающий в обычном сеансе пользователя (автозагрузка при входе).

function Resolve-VMRunExe {
    foreach ($p in @(
        'C:\Program Files\VMware\VMware Workstation\vmrun.exe',
        'C:\Program Files (x86)\VMware\VMware Workstation\vmrun.exe'
    )) { if (Test-Path -LiteralPath $p) { return $p } }
    try {
        $reg = (Get-ItemProperty 'HKLM:\SOFTWARE\VMware, Inc.\VMware Workstation' -ErrorAction SilentlyContinue).InstallPath
        if ($reg) { $cand = Join-Path $reg 'vmrun.exe'; if (Test-Path -LiteralPath $cand) { return $cand } }
    } catch {}
    $cmd = Get-Command 'vmrun.exe' -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return 'C:\Program Files\VMware\VMware Workstation\vmrun.exe'
}

function Resolve-DockerExe {
    foreach ($p in @(
        'C:\Program Files\Docker\Docker\resources\bin\docker.exe',
        'C:\Program Files\Docker\Docker\resources\bin\com.docker.cli.exe'
    )) { if (Test-Path -LiteralPath $p) { return $p } }
    $cmd = Get-Command 'docker.exe' -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return 'C:\Program Files\Docker\Docker\resources\bin\docker.exe'
}

function Write-RotatedLog([string]$Path, [string]$Message, [int64]$MaxBytes = 2MB) {
    try {
        if ((Test-Path -LiteralPath $Path) -and (Get-Item -LiteralPath $Path).Length -gt $MaxBytes) {
            Move-Item -LiteralPath $Path -Destination "$Path.old" -Force -ErrorAction SilentlyContinue
        }
        "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $Message" | Out-File -LiteralPath $Path -Append -Encoding utf8
    } catch {}
}

$script:vmrun = Resolve-VMRunExe
$script:vmReqDir = Join-Path $PSScriptRoot 'vm-requests'

function Test-VMRunning([string]$vmx) { (& $script:vmrun list 2>$null) -contains $vmx }

# Фоновый сеанс Windows (сеанс 0: задачи «при старте ПК», «для всех пользователей»)? ВМ, запущенная оттуда,
# работает, но VMware Workstation на рабочем столе пользователя не может ею управлять — поэтому из сеанса 0 ВМ
# запускает только VM-Helper (он работает в интерактивном сеансе пользователя).
function Test-Session0 { (Get-Process -Id $PID).SessionId -eq 0 }

# Работает ли помощник (VM-Helper.ps1) в сеансе пользователя
function Test-VMHelperRunning { [bool](Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*VM-Helper.ps1*' }) }

function Get-VmSessionMode([string]$dir = $PSScriptRoot) {
    $p = Join-Path $dir 'service-config.json'
    if (Test-Path -LiteralPath $p) {
        try {
            $m = (Get-Content -LiteralPath $p -Raw -Encoding utf8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop).vmSessionMode
            if ($m -in 'auto', 'headless', 'interactive-only') { return [string]$m }
        } catch {}
    }
    return 'auto'
}

function Start-VMRobust([string]$vmx, [int]$waitSec = 300) {
    $sessMode = Get-VmSessionMode $PSScriptRoot
    $helperUp = Test-VMHelperRunning
    $canDirect = (-not (Test-Session0)) -or ($sessMode -eq 'headless') -or ($sessMode -eq 'auto' -and -not $helperUp)
    if ($canDirect) {
        & $script:vmrun -T ws start $vmx nogui 2>&1 | Out-Null
        for ($i = 0; $i -lt 3; $i++) { Start-Sleep -Seconds 5; if (Test-VMRunning $vmx) { return $true } }
    }

    # не поднялась — просим помощника в сеансе пользователя
    if (-not $helperUp) {
        $n = [IO.Path]::GetFileNameWithoutExtension($vmx)
        $warn = "🔴 <b>$(Escape-TelegramHtml $env:COMPUTERNAME)</b>: помощник ВМ (VM-Helper) НЕ запущен — ВМ «$(Escape-TelegramHtml $n)» не смогла запуститься.`nЗапустите: $(Escape-TelegramHtml (Join-Path $PSScriptRoot 'Start-VMHelper.vbs')) (или включите режим Headless в разделе «Служба Windows»)"
        if (Get-Command Send-Telegram -ErrorAction SilentlyContinue) { Send-Telegram $warn | Out-Null }
    }
    New-Item -ItemType Directory -Force $script:vmReqDir | Out-Null
    $req = Join-Path $script:vmReqDir ("{0}.req" -f [guid]::NewGuid())
    $reqTmp = "$req.tmp"
    [IO.File]::WriteAllText($reqTmp, $vmx, (New-Object Text.UTF8Encoding $false))
    [IO.File]::Move($reqTmp, $req)
    $deadline = (Get-Date).AddSeconds($waitSec)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 5
        if (Test-VMRunning $vmx) { Remove-Item $req -ErrorAction SilentlyContinue; return $true }
    }
    return $false   # запрос остаётся: помощник выполнит его, как только запустится
}
# Инструкция по восстановлению, которая кладётся в папку бэкапа ВМ на NAS
$script:ReadmeName = 'КАК ВОССТАНОВИТЬ.txt'
function Write-VMReadme($vm, [string]$dst, [double]$totalBytes, [TimeSpan]$dur) {
    $src  = [IO.Path]::GetDirectoryName($vm.vmx)
    $vmxN = [IO.Path]::GetFileName($vm.vmx)
    $L = @()
    $L += "КАК ВОССТАНОВИТЬ ВМ «$($vm.name)»"
    $L += "Бэкап от: $(Get-Date -Format 'dd.MM.yyyy HH:mm')   ПК: $env:COMPUTERNAME   Размер: {0:N1} ГБ   Копирование: {1:hh\:mm\:ss}" -f ($totalBytes / 1GB), $dur
    $L += ''
    $L += 'Что здесь: полная копия папки виртуальной машины VMware Workstation.'
    if ($vm.mode -eq 'suspend') {
        $L += 'ВМ на время копирования была ПРИОСТАНОВЛЕНА (suspend), поэтому копия целостная:'
        $L += 'после восстановления ВМ продолжит работу с того момента, когда был сделан бэкап.'
    } else {
        $L += 'ВМ на время копирования была ВЫКЛЮЧЕНА штатно, поэтому копия целостная: после восстановления ВМ просто загрузится.'
    }
    $L += ''
    $L += "Исходная папка ВМ: $src"
    if ($vm.extraFiles) {
        $L += 'Диски, лежавшие ВНЕ папки ВМ (они в подпапке _external):'
        foreach ($x in $vm.extraFiles) { $L += "   _external\$([IO.Path]::GetFileName($x))   ->   исходно $x" }
    }
    $L += ''
    $L += 'ВОССТАНОВЛЕНИЕ'
    $L += "1. Если ВМ «$($vm.name)» сейчас работает — выключите её в VMware (или: vmrun stop `"$($vm.vmx)`" hard)."
    $L += "2. Скопируйте ВСЁ содержимое этой папки (кроме этого файла$(if ($vm.extraFiles) {' и папки _external'})) в $src"
    $L += '   (можно и в другую папку — тогда откройте .vmx оттуда).'
    $step = 3
    if ($vm.extraFiles) {
        foreach ($x in $vm.extraFiles) { $L += "$step. Скопируйте _external\$([IO.Path]::GetFileName($x)) обратно в $x"; $step++ }
    }
    $L += "$step. Если в папке ВМ есть папки или файлы *.lck — удалите их (это старые блокировки)."; $step++
    $L += "$step. В VMware Workstation: Файл -> Открыть -> $vmxN."; $step++
    $L += '   На вопрос «ВМ перемещена или скопирована?» ответьте «Я её переместил» (I Moved It),'
    $L += '   чтобы сохранились MAC-адрес и сетевые настройки.'
    $L += "$step. Запустите ВМ." + $(if ($vm.mode -eq 'suspend') { ' Если просит «Discard suspended state» — НЕ сбрасывайте, если хотите вернуть состояние на момент бэкапа.' } else { '' })
    $L += ''
    $L += "Бэкап делает скрипт $(Join-Path $PSScriptRoot 'Backup-VMs.ps1') (задача Планировщика Windows)."
    $L += 'Этот файл обновляется при каждом бэкапе и не удаляется зеркалированием.'
    [IO.File]::WriteAllLines((Join-Path $dst $script:ReadmeName), [string[]]$L, (New-Object Text.UTF8Encoding $true))
}
# ---------- Автосинхронизация списков ВМ с библиотекой VMware ----------
# Новые ВМ из библиотеки VMware (inventory.vmls) сами добавляются:
#   в backup-vms.json    — ВКЛЮЧЁННЫМИ (бэкапятся с ближайшего запуска), папка на NAS = <nas>\<имя>;
#   в autostart-vms.json — ВЫКЛЮЧЕННЫМИ (автозапуск включаете сами, "enabled": true).
# Диски, лежащие вне папки ВМ (extraFiles), определяются по .vmx автоматически при каждом запуске.
# ВМ, убранная из библиотеки VMware, убирается из списков; её бэкап на NAS удаляется через 30 дней (Remove-RetiredBackups),
# если ВМ за это время не вернулась. Если библиотека VMware пуста или не читается — ничего не удаляется.

$script:InventoryPath = if ($env:APPDATA -and (Test-Path -LiteralPath (Join-Path $env:APPDATA 'VMware\inventory.vmls'))) {
    Join-Path $env:APPDATA 'VMware\inventory.vmls'
} elseif ($env:USERPROFILE) {
    Join-Path $env:USERPROFILE 'AppData\Roaming\VMware\inventory.vmls'
} else { '' }

function Get-InventoryVMs {
    if (-not (Test-Path -LiteralPath $script:InventoryPath)) { return @() }
    $cfg = @{}; $names = @{}
    foreach ($l in Get-Content -LiteralPath $script:InventoryPath -Encoding utf8) {
        if ($l -match '^(vmlist\d+)\.config\s*=\s*"(.*)"') { $cfg[$Matches[1]] = $Matches[2] }
        elseif ($l -match '^(vmlist\d+)\.DisplayName\s*=\s*"(.*)"') { $names[$Matches[1]] = $Matches[2] }
    }
    foreach ($k in $cfg.Keys) {
        $vmx = $cfg[$k]
        if ($vmx -and $vmx -like '*.vmx') {
            $n = if ($names[$k]) { $names[$k] } else { [IO.Path]::GetFileNameWithoutExtension($vmx) }
            [pscustomobject]@{ name = $n; vmx = $vmx; exists = (Test-Path -LiteralPath $vmx) }
        }
    }
}

function Get-ExternalDisks([string]$vmx) {
    $dir = [IO.Path]::GetFullPath([IO.Path]::GetDirectoryName($vmx)).TrimEnd('\'); $res = @()
    foreach ($m in (Select-String -LiteralPath $vmx -Pattern '^\s*[\w:.]+\.fileName\s*=\s*"(.+\.vmdk)"' -ErrorAction SilentlyContinue)) {
        $p = $m.Matches[0].Groups[1].Value
        $rawAbs = if ([IO.Path]::IsPathRooted($p)) { $p } else { Join-Path $dir $p }
        try { $abs = [IO.Path]::GetFullPath($rawAbs) } catch { continue }
        $absDir = [IO.Path]::GetFullPath([IO.Path]::GetDirectoryName($abs)).TrimEnd('\')
        if ($absDir -eq $dir -or -not (Test-Path -LiteralPath $abs)) { continue }
        $res += $abs
        # внешний диск-описатель с частями (twoGbMaxExtent и т.п.) — добавить и части
        if ((Get-Item -LiteralPath $abs).Length -lt 64KB) {
            $ddir = [IO.Path]::GetDirectoryName($abs)
            foreach ($e in (Select-String -LiteralPath $abs -Pattern '^(RW|RDONLY)\s+\d+\s+\w+\s+"(.+)"' -ErrorAction SilentlyContinue)) {
                $ep = [IO.Path]::GetFullPath((Join-Path $ddir $e.Matches[0].Groups[2].Value))
                if (Test-Path -LiteralPath $ep) { $res += $ep }
            }
        }
    }
    @($res | Select-Object -Unique)
}

function ConvertTo-JsonStr($s) { ($s | ConvertTo-Json -Compress) }
function ConvertTo-JsonArr($a) { if (-not $a -or @($a).Count -eq 0) { '[]' } else { '[ ' + ((@($a) | ForEach-Object { ConvertTo-JsonStr $_ }) -join ', ') + ' ]' } }

function Save-BackupConfig($c, [string]$path) {
    $o = @("{", "  `"nas`": $(ConvertTo-JsonStr $c.nas),")
    if ($c.storage) {
        $st = $c.storage
        $o += '  "storage": {'
        $o += "    `"targetType`": $(ConvertTo-JsonStr $(if ($st.targetType -eq 'local') { 'local' } else { 'nas' })),"
        $o += "    `"nasHost`": $(ConvertTo-JsonStr ([string]$st.nasHost)),"
        $o += "    `"vmShare`": $(ConvertTo-JsonStr ([string]$st.vmShare)),"
        $o += "    `"dockerShare`": $(ConvertTo-JsonStr ([string]$st.dockerShare)),"
        $o += "    `"localVmDest`": $(ConvertTo-JsonStr ([string]$st.localVmDest)),"
        $o += "    `"localDockerDest`": $(ConvertTo-JsonStr ([string]$st.localDockerDest)),"
        $o += "    `"vmStage`": $(ConvertTo-JsonStr ([string]$st.vmStage))"
        $o += '  },'
    }
    if ($c.preflight) {
        $pf = $c.preflight
        $o += '  "preflight": {'
        $o += "    `"checkFreeSpace`": $(if ($null -eq $pf.checkFreeSpace -or $pf.checkFreeSpace) {'true'} else {'false'}),"
        $o += "    `"minFreeGB`": $([Math]::Max(1, $(if ($pf.minFreeGB) { [int]$pf.minFreeGB } else { 5 }))),"
        $o += "    `"writeManifest`": $(if ($null -eq $pf.writeManifest -or $pf.writeManifest) {'true'} else {'false'}),"
        $o += "    `"verifyAfterBackup`": $(if ($pf.verifyAfterBackup) {'true'} else {'false'})"
        $o += '  },'
    }
    if ($c.schedule) {
        $sc = $c.schedule
        $o += '  "schedule": {'
        $o += "    `"taskName`": $(ConvertTo-JsonStr $(if ($sc.taskName) { [string]$sc.taskName } else { 'BackupManager' })),"
        $o += "    `"days`": $(ConvertTo-JsonArr $(if ($sc.days) { @($sc.days) } else { @('Friday') })),"
        $o += "    `"time`": $(ConvertTo-JsonStr $(if ($sc.time) { [string]$sc.time } else { '01:00' })),"
        $o += "    `"quietHoursEnabled`": $(if ($sc.quietHoursEnabled) {'true'} else {'false'}),"
        $o += "    `"quietStart`": $(ConvertTo-JsonStr $(if ($sc.quietStart) { [string]$sc.quietStart } else { '23:00' })),"
        $o += "    `"quietEnd`": $(ConvertTo-JsonStr $(if ($sc.quietEnd) { [string]$sc.quietEnd } else { '08:00' })),"
        $o += "    `"blockBackupInWindow`": $(if ($sc.blockBackupInWindow) {'true'} else {'false'}),"
        $o += "    `"blockStart`": $(ConvertTo-JsonStr $(if ($sc.blockStart) { [string]$sc.blockStart } else { '09:00' })),"
        $o += "    `"blockEnd`": $(ConvertTo-JsonStr $(if ($sc.blockEnd) { [string]$sc.blockEnd } else { '22:00' }))"
        $o += '  },'
    }
    if ($c.encryption) {
        $en = $c.encryption
        $o += '  "encryption": {'
        $o += "    `"enabled`": $(if ($en.enabled) {'true'} else {'false'}),"
        $o += "    `"encryptDockerFiles`": $(if ($en.encryptDockerFiles) {'true'} else {'false'}),"
        $o += "    `"keyHint`": $(ConvertTo-JsonStr ([string]$en.keyHint))"
        $o += '  },'
    }
    if ($c.docker) {
        $d = $c.docker
        $o += '  "docker": {'
        $o += "    `"enabled`": $(if ($d.enabled) {'true'} else {'false'}),"
        $o += "    `"keepCopies`": $([Math]::Max(1, $(if ($d.keepCopies) { [int]$d.keepCopies } else { 1 }))),"
        $o += "    `"files`": $(ConvertTo-JsonStr $d.files),"
        $o += "    `"excludeDirs`": $(ConvertTo-JsonArr $d.excludeDirs),"
        $o += "    `"stage`": $(ConvertTo-JsonStr $d.stage),"
        $o += "    `"dest`": $(ConvertTo-JsonStr $d.dest),"
        $o += "    `"keepArchives`": $(ConvertTo-JsonArr @($d.keepArchives | Where-Object { $_ })),"
        $vols = @($d.volumes | Where-Object { $_ })
        if ($vols.Count) {
            $vw = ($vols | ForEach-Object { (ConvertTo-JsonStr $_.name).Length } | Measure-Object -Maximum).Maximum
            $o += '    "volumes": ['
            $o += (($vols | ForEach-Object { "      { `"name`": $(((ConvertTo-JsonStr $_.name) + ',').PadRight($vw + 1)) `"enabled`": $(if ($_.enabled) {'true'} else {'false'}) }" }) -join ",`r`n")
            $o += '    ]'
        } else { $o += '    "volumes": []' }
        $o += '  },'
    }
    $o += '  "vms": ['
    $blocks = foreach ($v in $c.vms) {
        $kc = if ($null -ne $v.PSObject.Properties['keepCopies'] -and [int]$v.keepCopies -ge 1) { [int]$v.keepCopies } else { 1 }
        $manLine = if ($null -ne $v.PSObject.Properties['manual'] -and $v.manual) { "`r`n      `"manual`": true," } else { '' }
        "    {`r`n      `"name`": $(ConvertTo-JsonStr $v.name),`r`n      `"enabled`": $(if ($v.enabled) {'true'} else {'false'}),`r`n      `"mode`": $(ConvertTo-JsonStr $(if ($v.mode) { $v.mode } else { 'shutdown' })),`r`n      `"keepCopies`": $kc,$manLine`r`n      `"vmx`": $(ConvertTo-JsonStr $v.vmx),`r`n      `"dest`": $(ConvertTo-JsonStr $v.dest),`r`n      `"extraFiles`": $(ConvertTo-JsonArr $v.extraFiles)`r`n    }"
    }
    $o += ($blocks -join ",`r`n"); $o += '  ]'; $o += '}'
    $txt = ($o -join "`r`n") + "`r`n"; $null = $txt | ConvertFrom-Json   # проверка перед записью
    $tmp = "$path.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp, $txt, (New-Object Text.UTF8Encoding $false))
        if (Test-Path -LiteralPath $path) {
            try { [IO.File]::Replace($tmp, $path, "$path.previous") }
            catch { [IO.File]::Copy($tmp, $path, $true) }
        } else { [IO.File]::Move($tmp, $path) }
    } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } }
}

function Save-AutostartConfig($c, [string]$path) {
    $maxW = ($c.vms | ForEach-Object { (ConvertTo-JsonStr $_.name).Length } | Measure-Object -Maximum).Maximum
    $w = if ($maxW) { [int]$maxW } else { 0 }
    $rows = foreach ($v in $c.vms) {
        $n = (ConvertTo-JsonStr $v.name) + ','
        "    { `"name`": $($n.PadRight($w + 1)) `"enabled`": $(if ($v.enabled) {'true, '} else {'false,'}) `"vmx`": $(ConvertTo-JsonStr $v.vmx) }"
    }
    $txt = "{`r`n  `"vms`": [`r`n" + ($rows -join ",`r`n") + "`r`n  ]`r`n}`r`n"; $null = $txt | ConvertFrom-Json
    $tmp = "$path.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp, $txt, (New-Object Text.UTF8Encoding $false))
        if (Test-Path -LiteralPath $path) {
            try { [IO.File]::Replace($tmp, $path, "$path.previous") }
            catch { [IO.File]::Copy($tmp, $path, $true) }
        } else { [IO.File]::Move($tmp, $path) }
    } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } }
}

$script:RetiredPath = Join-Path $PSScriptRoot 'backup-retired.json'
$script:RetireDays  = 30

function Get-Retired { if (Test-Path $script:RetiredPath) { @((Get-Content $script:RetiredPath -Raw -Encoding utf8 | ConvertFrom-Json).items | Where-Object { $_ }) } else { @() } }
function Save-Retired($items) {
    $o = [pscustomobject]@{ items = @($items | Where-Object { $_ }) }
    [IO.File]::WriteAllText($script:RetiredPath, ($o | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding $false))
}
# Запомнить бэкап на NAS, который станет ненужным (ВМ или том исчезли); удалится через 30 дней
function Add-Retired([string]$kind, [string]$name, [string]$path) {
    $r = @(Get-Retired | Where-Object { $_.path -ne $path })
    $r += [pscustomobject]@{ kind = $kind; name = $name; path = $path; retiredAt = (Get-Date).ToString('yyyy-MM-dd') }
    Save-Retired $r
}
function Remove-RetiredMark([string]$path) { $r = @(Get-Retired); if ($r | Where-Object { $_.path -eq $path }) { Save-Retired @($r | Where-Object { $_.path -ne $path }) } }

# Возвращает список строк-сообщений о том, что добавлено/удалено/изменено
function Sync-VMLists([string]$dir) {
    $msgs = @()
    $inv = @(Get-InventoryVMs)
    if (-not $inv) { return $msgs }   # библиотека не читается — ничего не трогаем

    $bPath = Join-Path $dir 'backup-vms.json'; $b = Get-Content $bPath -Raw -Encoding utf8 | ConvertFrom-Json
    $changed = $false; $list = [System.Collections.ArrayList]@($b.vms)
    foreach ($i in $inv) {
        $e = $list | Where-Object { $_.vmx -eq $i.vmx } | Select-Object -First 1
        if (-not $i.exists) { continue }   # диск/файл временно недоступен — не удаляем и не пересоздаём запись
        $ext = @(Get-ExternalDisks $i.vmx)
        if (-not $e) {
            $folder = $i.name -replace '[\\/:*?"<>|]', '_'
            $dest = if ($b.nas) { Join-Path $b.nas $folder } else { $folder }
            [void]$list.Add([pscustomobject]@{ name = $i.name; enabled = $true; mode = 'shutdown'; keepCopies = 1; vmx = $i.vmx; dest = $dest; extraFiles = $ext })
            Remove-RetiredMark $dest
            $msgs += "➕ бэкап: новая ВМ «$($i.name)» (включена) -> $dest"
            $changed = $true
        } elseif ((@($e.extraFiles) -join '|') -ne ($ext -join '|')) {
            $e.extraFiles = $ext; $changed = $true
            $msgs += "бэкап: у ВМ «$($e.name)» обновлены внешние диски: $(if ($ext) { $ext -join ', ' } else { 'нет' })"
        }
    }
    $manualVmx = @($list | Where-Object { $null -ne $_.PSObject.Properties['manual'] -and $_.manual -and (Test-Path -LiteralPath $_.vmx) } | ForEach-Object { $_.vmx })
    foreach ($e in @($list)) {
        if (-not ($inv | Where-Object { $_.vmx -eq $e.vmx })) {
            if ($manualVmx -contains $e.vmx) { continue }
            [void]$list.Remove($e); $changed = $true
            Add-Retired 'vm' $e.name $e.dest
            $msgs += "➖ бэкап: ВМ «$($e.name)» больше нет в VMware — убрана из списка. Её бэкап $($e.dest) удалится с NAS через $script:RetireDays дней, если ВМ не вернётся"
        }
    }
    if ($changed) { $b.vms = @($list); Save-BackupConfig $b $bPath }

    $aPath = Join-Path $dir 'autostart-vms.json'; $a = Get-Content $aPath -Raw -Encoding utf8 | ConvertFrom-Json
    $alist = [System.Collections.ArrayList]@($a.vms); $achanged = $false
    foreach ($i in $inv) {
        if (-not $i.exists) { continue }
        if (-not ($alist | Where-Object { $_.vmx -eq $i.vmx })) {
            [void]$alist.Add([pscustomobject]@{ name = $i.name; enabled = $false; vmx = $i.vmx })
            $msgs += "➕ автозапуск: новая ВМ «$($i.name)» (выключена — включите в настройках, если нужно)"
            $achanged = $true
        }
    }
    foreach ($e in @($alist)) {
        if (-not ($inv | Where-Object { $_.vmx -eq $e.vmx }) -and ($manualVmx -notcontains $e.vmx)) { [void]$alist.Remove($e); $achanged = $true; $msgs += "➖ автозапуск: ВМ «$($e.name)» больше нет в VMware — убрана из списка" }
    }
    if ($achanged) { $a.vms = @($alist); Save-AutostartConfig $a $aPath }
    $msgs
}

# ---------- Тома Docker ----------
$script:DockerExe = Resolve-DockerExe

# Тома для бэкапа: все именованные + анонимные, которые используются контейнерами. $null — Docker недоступен.
function Get-DockerVolumesNow {
    & $script:DockerExe info --format '{{.ServerVersion}}' 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { return $null }
    $used = @{}
    $cids = @(& $script:DockerExe ps -aq 2>$null | Where-Object { $_ })
    if ($cids.Count -gt 0) {
        foreach ($line in @(& $script:DockerExe inspect -f '{{range .Mounts}}{{.Type}}={{.Name}} {{end}}' @cids 2>$null)) {
            foreach ($m in ($line -split ' ')) { if ($m -like 'volume=?*') { $used[$m.Substring(7)] = 1 } }
        }
    }
    @(& $script:DockerExe volume ls -q 2>$null | Where-Object { $_ -and ($_ -notmatch '^[0-9a-f]{64}$' -or $used.ContainsKey($_)) })
}

# Список томов в backup-vms.json (docker.volumes): новые — включены, исчезнувшие — убираются
# (их архив на NAS остаётся ещё 30 дней — см. Backup-Docker.ps1)
function Sync-DockerVolumes([string]$dir) {
    $msgs = @()
    $now = Get-DockerVolumesNow
    if ($null -eq $now -or $now.Count -eq 0) { return $msgs }   # Docker не запущен — не трогаем
    $bPath = Join-Path $dir 'backup-vms.json'; $b = Get-Content $bPath -Raw -Encoding utf8 | ConvertFrom-Json
    $cur = @($b.docker.volumes | Where-Object { $_ })
    $new = @()
    foreach ($v in ($now | Sort-Object)) {
        $e = $cur | Where-Object { $_.name -eq $v } | Select-Object -First 1
        if ($e) { $new += $e } else { $new += [pscustomobject]@{ name = $v; enabled = $true }; if ($cur) { $msgs += "➕ Docker: новый том «$v» (включён)" } }
    }
    foreach ($e in $cur) { if ($now -notcontains $e.name) { $msgs += "➖ Docker: тома «$($e.name)» больше нет — убран из списка. " + $(if (@($b.docker.keepArchives) -contains $e.name) { "Его копия на NAS хранится всегда" } else { "Его копия на NAS удалится через $script:RetireDays дней" }) } }
    if ((($cur | ForEach-Object { "$($_.name)=$($_.enabled)" }) -join '|') -ne (($new | ForEach-Object { "$($_.name)=$($_.enabled)" }) -join '|')) {
        $b.docker | Add-Member -NotePropertyName volumes -NotePropertyValue @($new) -Force
        Save-BackupConfig $b $bPath
    }
    $msgs
}

# Удаление с NAS бэкапов ВМ, выбывших больше 30 дней назад (только папки наших бэкапов — с файлом инструкции)
function Remove-RetiredBackups([string]$nasRoot) {
    $msgs = @(); $keep = @()
    foreach ($r in (Get-Retired)) {
        $age = ((Get-Date) - [datetime]$r.retiredAt).TotalDays
        if ($age -lt $script:RetireDays) { $keep += $r; continue }
        $p = $r.path
        if ($r.kind -eq 'vm' -and $p -like "$nasRoot\*" -and (Test-Path -LiteralPath (Join-Path $p 'КАК ВОССТАНОВИТЬ.txt'))) {
            try { Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction Stop; $msgs += "🗑 удалён старый бэкап ВМ «$($r.name)»: $p (ВМ нет больше $script:RetireDays дней)" }
            catch { $keep += $r; $msgs += "⚠️ не удалось удалить старый бэкап $p : $($_.Exception.Message)" }
        } elseif (-not (Test-Path -LiteralPath $p)) {
            # уже нет — просто забываем
        } else {
            $msgs += "⚠️ старый бэкап $p не удалён автоматически (нет файла инструкции — не похож на наш бэкап). Удалите вручную, если не нужен."
        }
    }
    Save-Retired $keep
    $msgs
}
# ---------- Управление идущим бэкапом (окно «Настройки бэкапа» -> вкладка «Бэкап сейчас») ----------
# Команда пишется в backup-control.txt: stop | pause | resume. Бэкап проверяет её каждые несколько секунд.
# Состояние бэкапа — в backup-status.json (его показывает окно).
$script:CtlPath    = Join-Path $PSScriptRoot 'backup-control.txt'
$script:StatusPath = Join-Path $PSScriptRoot 'backup-status.json'
$script:BackupMutexName = 'Global\BackupManager-VMBackup'

function Test-BackupMutexActive {
    try {
        $m = [Threading.Mutex]::OpenExisting($script:BackupMutexName)
        $m.Dispose()
        return $true
    } catch [System.UnauthorizedAccessException] {
        # Mutex создан повышенным процессом (например, задачей Планировщика) -> бэкап точно идёт
        return $true
    } catch [Threading.WaitHandleCannotBeOpenedException] {
        return $false
    } catch {
        return $false
    }
}

function Get-BackupCommand { if (Test-Path $script:CtlPath) { ((Get-Content $script:CtlPath -Raw -ErrorAction SilentlyContinue) + '').Trim().ToLower() } else { '' } }
function Set-BackupCommand([string]$c) { [IO.File]::WriteAllText($script:CtlPath, $c) }
function Set-BackupStatus([hashtable]$s) {
    $s.updated = (Get-Date).ToString('o'); $s.pid = $PID
    try {
        $tmp = "$($script:StatusPath).$PID.tmp"
        [IO.File]::WriteAllText($tmp, ([pscustomobject]$s | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding $false))
        if (Test-Path -LiteralPath $script:StatusPath) {
            try { [IO.File]::Replace($tmp, $script:StatusPath, [NullString]::Value) }
            catch { [IO.File]::Copy($tmp, $script:StatusPath, $true) }
        } else { [IO.File]::Move($tmp, $script:StatusPath) }
    } catch {
        try { [IO.File]::WriteAllText($script:StatusPath, ([pscustomobject]$s | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding $false)) } catch {}
    } finally {
        if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}
function Get-BackupStatus {
    if (-not (Test-Path $script:StatusPath)) { return $null }
    try { $s = Get-Content $script:StatusPath -Raw -Encoding utf8 | ConvertFrom-Json } catch { return $null }
    # процесс бэкапа умер, а статус «идёт» — проверяем PID с защитой от повторного использования PID и прав доступа
    if ($s.state -in 'running', 'paused') {
        $alive = $false
        if (Test-BackupMutexActive) {
            $alive = $true
        } else {
            $proc = Get-Process -Id ([int]$s.pid) -ErrorAction SilentlyContinue
            if ($proc) {
                try {
                    if ($proc.ProcessName -like 'powershell*' -and $proc.StartTime -le ([datetime]$s.started).AddSeconds(30)) { $alive = $true }
                } catch {
                    $alive = $true   # Access Denied -> повышенный процесс жив
                }
            }
        }
        if (-not $alive) { $s.state = 'interrupted' }
    }
    $s
}
# ---------- Статус: частичное обновление (для вложенных скриптов, напр. Backup-Docker.ps1) ----------
function Update-BackupStatus([hashtable]$changes) {
    $s = @{}
    if (Test-Path $script:StatusPath) {
        try { (Get-Content $script:StatusPath -Raw -Encoding utf8 | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $s[$_.Name] = $_.Value } } catch {}
    }
    foreach ($k in $changes.Keys) { $s[$k] = $changes[$k] }
    Set-BackupStatus $s
}

function Format-Size([double]$b) { if ($b -ge 1GB) { '{0:N1} ГБ' -f ($b / 1GB) } else { '{0:N0} МБ' -f ($b / 1MB) } }

# robocopy с живым прогрессом: сначала пробный проход /L считает, сколько байт предстоит скопировать,
# потом robocopy работает отдельным процессом, а его вывод (начало файла + проценты) читается построчно.
# Каждые 5 с — $onProgress(процент, "X из Y, скорость, осталось"); команды stop/pause прерывают копирование.
# Возвращает код robocopy или 99 (прервано командой; какая — в $script:RobocopyInterrupted).
function Invoke-RobocopyWatched([string[]]$argList, [scriptblock]$onProgress) {
    function Q($list) { ($list | ForEach-Object { $a = $_; if ($a -match '\\$') { $a += '.' }; if ($a -match '\s') { '"' + $a + '"' } else { $a } }) -join ' ' }
    $script:RobocopyInterrupted = $null
    $base = @($argList | Where-Object { $_ -notmatch '^/(NP|UNILOG|LOG|TEE)' })

    # 1. сколько предстоит скопировать
    $toCopy = 0.0
    $pre = & robocopy.exe @($base + @('/L', '/BYTES', '/NJH', '/NFL', '/NDL', '/NP')) 2>$null
    $bl = $pre | Where-Object { $_ -match '^\s*(Bytes|Байт)\s*:' } | Select-Object -Last 1
    if ($bl) { $n = [regex]::Matches(($bl -split ':', 2)[1], '\d+'); if ($n.Count -ge 2) { $toCopy = [double]$n[1].Value } }

    # 2. копирование с чтением вывода
    $psi = New-Object Diagnostics.ProcessStartInfo 'robocopy.exe'
    $psi.Arguments = Q (@($argList | Where-Object { $_ -ne '/NP' }) + '/TEE')
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.CreateNoWindow = $true
    $p = [Diagnostics.Process]::Start($psi)
    $sw = [Diagnostics.Stopwatch]::StartNew(); $lastUpd = [Diagnostics.Stopwatch]::StartNew()
    $doneBytes = 0.0; $curSize = 0.0; $curPct = 0.0
    $task = $p.StandardOutput.ReadLineAsync()
    try {
    while ($true) {
        if ($task.Wait(300)) {
            $line = $task.Result
            if ($null -eq $line) { break }                                   # вывод закончился
            if ($line -match '^\s*(\d+(?:[.,]\d+)?)%\s*$') { $curPct = [double]($Matches[1] -replace ',', '.') }
            elseif ($line -notmatch '\*EXTRA' -and $line -match '\t\s*(\d+)\t\S') { $doneBytes += $curSize; $curSize = [double]$Matches[1]; $curPct = 0 }   # начат новый файл
            $task = $p.StandardOutput.ReadLineAsync()
        }
        if ($lastUpd.Elapsed.TotalSeconds -ge 5) {
            $lastUpd.Restart()
            $c = Get-BackupCommand
            if ($c -in 'stop', 'pause') {
                $script:RobocopyInterrupted = $c
                try { $p.Kill() } catch {}; $p.WaitForExit(10000) | Out-Null
                return 99
            }
            if ($onProgress) {
                $done = $doneBytes + $curSize * $curPct / 100
                $sec = $sw.Elapsed.TotalSeconds; $speed = if ($sec -gt 0) { $done / $sec } else { 0 }
                $pct = if ($toCopy -gt 0) { [math]::Min([double]100, [math]::Round(100 * $done / $toCopy)) } else { 0 }
                $left = if ($speed -gt 0 -and $toCopy -gt $done) { [TimeSpan]::FromSeconds(($toCopy - $done) / $speed) } else { $null }
                $detail = if ($toCopy -le 0) { 'изменений нет — копировать нечего' } else {
                    "$(Format-Size $done) из $(Format-Size $toCopy)" +
                    $(if ($speed -gt 0) { ', {0:N0} МБ/с' -f ($speed / 1MB) } else { '' }) +
                    $(if ($left) { if ($left.TotalMinutes -lt 1) { ', осталось меньше минуты' } else { ', осталось ~{0} ч {1:D2} мин' -f [int][Math]::Floor($left.TotalHours), $left.Minutes } } else { '' }) }
                try { & $onProgress $pct $detail $speed ([math]::Max([double]0, [double]($toCopy - $done))) | Out-Null } catch { }   # ошибка отображения не должна ломать копирование
            }
        }
    }
    } catch {
        try { if (-not $p.HasExited) { $p.Kill() } } catch {}
        throw
    } finally {
        try {
            if ($p -and -not $p.HasExited -and $script:RobocopyInterrupted) { $p.Kill() }
        } catch {}
    }
    $p.WaitForExit()
    $exitCode = $p.ExitCode
    try { $p.Dispose() } catch {}
    if ($onProgress) { try { & $onProgress 100 "$(Format-Size $toCopy) скопировано" $(if ($sw.Elapsed.TotalSeconds -gt 0) { $toCopy / $sw.Elapsed.TotalSeconds } else { 0 }) 0 | Out-Null } catch { } }
    return $exitCode
}
# Средняя скорость копирования на NAS (байт/с) — для расчёта времени бэкапа в окне. Запоминается после каждого шага.
$script:SpeedPath = Join-Path $PSScriptRoot 'backup-speed.txt'
function Get-LastSpeed { try { [double](Get-Content $script:SpeedPath -ErrorAction Stop | Select-Object -First 1) } catch { 60MB } }
function Save-LastSpeed([double]$bps) { if ($bps -gt 1MB) { [IO.File]::WriteAllText($script:SpeedPath, [string][math]::Round($bps)) } }

# Запуск списка Docker-контейнеров с учётом сетевых зависимостей (container:<provider>) и повторами
function Start-DockerContainersOrdered([string[]]$Names, [int]$Attempts = 6, [int]$DelaySeconds = 10, [string]$DockerExe = $script:DockerExe) {
    $pending = @($Names | Where-Object { $_ } | Select-Object -Unique)
    for ($attempt = 1; $attempt -le $Attempts -and $pending.Count; $attempt++) {
        foreach ($name in $pending) {
            $raw = @(& $DockerExe inspect --format '{{json .State}}' $name 2>&1)
            if ($LASTEXITCODE -ne 0) { continue }
            try { $st = ($raw -join "`n") | ConvertFrom-Json -ErrorAction Stop } catch { continue }
            if ($st.Running -and -not $st.Restarting) { continue }
            $net = @(& $DockerExe inspect --format '{{.HostConfig.NetworkMode}}' $name 2>&1)
            if ($LASTEXITCODE -ne 0) { continue }
            $mode = ($net -join '').Trim()
            if ($mode -like 'container:*') {
                $provider = $mode.Substring(10)
                $ready = @(& $DockerExe inspect --format '{{.State.Running}}' $provider 2>&1)
                if ($LASTEXITCODE -ne 0 -or ($ready -join '').Trim() -ne 'true') { continue }
            }
            & $DockerExe start $name 2>&1 | Out-Null
        }
        if ($DelaySeconds -gt 0) { Start-Sleep -Seconds $DelaySeconds }
        $runningNow = @(& $DockerExe ps --format '{{.Names}}' 2>&1)
        if ($LASTEXITCODE -ne 0) { continue }
        $pending = @($Names | Where-Object {
            if ($runningNow -notcontains $_) { $true } else {
                $stable = @(& $DockerExe inspect --format '{{.State.Running}} {{.State.Restarting}}' $_ 2>&1)
                $LASTEXITCODE -ne 0 -or ($stable -join '').Trim() -ne 'true false'
            }
        })
    }
    return @($pending)
}

# ---------- Хранилище, NAS (SMB) и зашифрованные учётные данные ----------
function Get-ShareRootFromPath([string]$path) {
    $p = ($path + '').Trim()
    if (-not $p) { return '' }
    if ($p -match '^(\\\\[^\\]+\\[^\\]+)') { return $Matches[1] }
    try { return [IO.Path]::GetPathRoot($p) } catch { return $p }
}

function Test-IsUncPath([string]$path) {
    return (($path + '').Trim() -match '^\\\\[^\\]+\\[^\\]+')
}

function Split-UncParts([string]$uncPath) {
    $p = ($uncPath + '').Trim().TrimEnd('\')
    if ($p -match '^\\\\([^\\]+)\\(.+)$') {
        return [pscustomobject]@{ host = $Matches[1]; sharePath = $Matches[2] }
    }
    return $null
}

function Get-StorageConfig($backupCfg) {
    $nasUnc = Split-UncParts ([string]$backupCfg.nas)
    $dockUnc = if ($backupCfg.docker) { Split-UncParts ([string]$backupCfg.docker.dest) } else { $null }
    $st = [pscustomobject]@{
        targetType      = $(if ($nasUnc -or $dockUnc) { 'nas' } else { 'local' })
        nasHost         = $(if ($nasUnc) { $nasUnc.host } elseif ($dockUnc) { $dockUnc.host } else { '' })
        vmShare         = $(if ($nasUnc) { $nasUnc.sharePath } else { 'NetBackup' })
        dockerShare     = $(if ($dockUnc) { $dockUnc.sharePath } else { 'Backup\Docker' })
        localVmDest     = $(if (-not $nasUnc -and $backupCfg.nas) { [string]$backupCfg.nas } else { '' })
        localDockerDest = $(if (-not $dockUnc -and $backupCfg.docker -and $backupCfg.docker.dest) { [string]$backupCfg.docker.dest } else { '' })
        vmStage         = ''
    }
    if ($backupCfg.storage) {
        foreach ($prop in @('targetType', 'nasHost', 'vmShare', 'dockerShare', 'localVmDest', 'localDockerDest', 'vmStage')) {
            if ($null -ne $backupCfg.storage.PSObject.Properties[$prop]) {
                $v = [string]$backupCfg.storage.$prop
                if ($prop -eq 'targetType' -and $v -notin 'nas', 'local') { continue }
                $st.$prop = $v
            }
        }
    }
    return $st
}

function Get-NasCredentials([string]$dir = $PSScriptRoot) {
    $path = Join-Path $dir 'nas-credentials.json'
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        $raw = Get-Content -LiteralPath $path -Raw -Encoding utf8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        $plain = ''
        $decryptError = $false
        if ($raw.passwordEnc) {
            try {
                $sec = ConvertTo-SecureString -String ([string]$raw.passwordEnc) -ErrorAction Stop
                $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
                try { $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
                finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
            } catch {
                $decryptError = $true
            }
        } elseif ($raw.password) {
            $plain = [string]$raw.password
        }
        return [pscustomobject]@{
            host         = ([string]$raw.host).Trim()
            username     = ([string]$raw.username).Trim()
            password     = $plain
            decryptError = $decryptError
        }
    } catch {
        return $null
    }
}

function Save-NasCredentials([string]$nasHost, [string]$username, [string]$password, [string]$dir = $PSScriptRoot) {
    $path = Join-Path $dir 'nas-credentials.json'
    $u = ($username + '').Trim()
    $p = ($password + '')
    $h = ($nasHost + '').Trim()
    if (-not $u -and -not $p) {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
        return
    }
    $enc = ''
    if ($p) {
        $sec = ConvertTo-SecureString -String $p -AsPlainText -Force
        $enc = ConvertFrom-SecureString -SecureString $sec
    }
    $obj = [ordered]@{
        host        = $h
        username    = $u
        passwordEnc = $enc
        scope       = 'CurrentUser'
    }
    $tmp = "$path.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp, ($obj | ConvertTo-Json -Depth 3), (New-Object Text.UTF8Encoding $false))
        if (Test-Path -LiteralPath $path) {
            try { [IO.File]::Replace($tmp, $path, "$path.previous") }
            catch { [IO.File]::Copy($tmp, $path, $true) }
        } else { [IO.File]::Move($tmp, $path) }
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

function Ensure-WinNetHelper {
    if (-not ('BMWinNet.Mpr' -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
namespace BMWinNet {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public class NetResource {
        public int Scope = 0;
        public int Type = 1;
        public int DisplayType = 0;
        public int Usage = 0;
        public string LocalName = null;
        public string RemoteName = null;
        public string Comment = null;
        public string Provider = null;
    }
    public static class Mpr {
        [DllImport("mpr.dll", CharSet = CharSet.Unicode)]
        public static extern int WNetAddConnection2W(NetResource lpNetResource, string lpPassword, string lpUserName, int dwFlags);
        [DllImport("mpr.dll", CharSet = CharSet.Unicode)]
        public static extern int WNetCancelConnection2W(string lpName, int dwFlags, bool fForce);
    }
}
"@ -ErrorAction Stop
    }
}

function Connect-NasShare(
    [string]$targetPath,
    [string]$dir = $PSScriptRoot,
    [string]$username = '',
    [string]$password = '',
    [switch]$ForceReconnect
) {
    $p = ($targetPath + '').Trim()
    if (-not $p) { return [pscustomobject]@{ ok = $false; message = 'Путь назначения не указан' } }
    if (-not (Test-IsUncPath $p)) {
        $root = Get-ShareRootFromPath $p
        $exists = $root -and (Test-Path -LiteralPath $root)
        return [pscustomobject]@{
            ok      = $exists
            share   = $root
            message = $(if ($exists) { "Локальный диск доступен: $root" } else { "Локальный диск недоступен: $root" })
        }
    }

    $shareRoot = Get-ShareRootFromPath $p
    if (-not $ForceReconnect -and (Test-Path -LiteralPath $shareRoot)) {
        return [pscustomobject]@{ ok = $true; share = $shareRoot; message = "Сетевая папка уже доступна: $shareRoot" }
    }

    $u = ($username + '').Trim()
    $pw = ($password + '')
    if (-not $u) {
        $saved = Get-NasCredentials $dir
        if ($saved -and $saved.username) {
            $uncParts = Split-UncParts $shareRoot
            if (-not $saved.host -or ($uncParts -and $saved.host -eq $uncParts.host)) {
                if ($saved.decryptError) {
                    return [pscustomobject]@{ ok = $false; share = $shareRoot; message = 'Не удалось расшифровать сохранённый пароль NAS (возможно, файл перенесён с другого ПК/пользователя). Введите пароль заново.' }
                }
                $u = $saved.username
                $pw = $saved.password
            }
        }
    }

    if (-not $u) {
        $okNow = Test-Path -LiteralPath $shareRoot
        return [pscustomobject]@{
            ok      = $okNow
            share   = $shareRoot
            message = $(if ($okNow) { "Доступно без ввода пароля: $shareRoot" } else { "NAS недоступен ($shareRoot). Укажите логин и пароль на вкладке «Хранилище и NAS» или проверьте сеть." })
        }
    }

    Ensure-WinNetHelper
    if ($ForceReconnect) {
        [void][BMWinNet.Mpr]::WNetCancelConnection2W($shareRoot, 0, $true)
    }
    $nr = New-Object BMWinNet.NetResource
    $nr.Type = 1
    $nr.RemoteName = $shareRoot
    $rc = [BMWinNet.Mpr]::WNetAddConnection2W($nr, $pw, $u, 0)
    if ($rc -eq 1219) {
        # Конфликт существующей SMB-сессии с тем же сервером под другим логином — пробуем переподключить шару
        [void][BMWinNet.Mpr]::WNetCancelConnection2W($shareRoot, 0, $true)
        $rc = [BMWinNet.Mpr]::WNetAddConnection2W($nr, $pw, $u, 0)
    }
    if ($rc -eq 0 -or (Test-Path -LiteralPath $shareRoot)) {
        return [pscustomobject]@{ ok = $true; share = $shareRoot; message = "Подключено к $shareRoot (логин: $u)" }
    }
    $hint = switch ($rc) {
        53   { 'сетевой путь не найден (проверьте IP и включён ли NAS)' }
        67   { 'сетевая папка (share) не найдена' }
        86   { 'неверный пароль' }
        1219 { 'уже открыта SMB-сессия к этому NAS под другим логином (закройте её через net use \\IP /delete)' }
        1326 { 'неверный логин или пароль' }
        default { "код ошибки Windows $rc" }
    }
    return [pscustomobject]@{ ok = $false; share = $shareRoot; code = $rc; message = "Не удалось подключиться к ${shareRoot}: $hint" }
}

# ---------- Свободное место (локальные диски и UNC/NAS) и ротация N копий (Retention) ----------
function Ensure-DiskSpaceHelper {
    if (-not ('BMWinDisk.Space' -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
namespace BMWinDisk {
    public static class Space {
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        [return: MarshalAs(UnmanagedType.Bool)]
        public static extern bool GetDiskFreeSpaceExW(
            string lpDirectoryName,
            out ulong lpFreeBytesAvailable,
            out ulong lpTotalNumberOfBytes,
            out ulong lpTotalNumberOfFreeBytes
        );
    }
}
"@ -ErrorAction Stop
    }
}

function Get-PathDiskSpace([string]$path) {
    $p = ($path + '').Trim()
    if (-not $p) { return $null }
    $probe = $p
    while ($probe -and -not (Test-Path -LiteralPath $probe)) {
        $parent = Split-Path -Path $probe -Parent
        if (-not $parent -or $parent -eq $probe) { break }
        $probe = $parent
    }
    if (-not $probe -or -not (Test-Path -LiteralPath $probe)) {
        $probe = Get-ShareRootFromPath $p
    }
    if (-not $probe) { return $null }
    try {
        Ensure-DiskSpaceHelper
        [uint64]$avail = 0; [uint64]$total = 0; [uint64]$free = 0
        if ([BMWinDisk.Space]::GetDiskFreeSpaceExW($probe, [ref]$avail, [ref]$total, [ref]$free)) {
            return [pscustomobject]@{
                path       = $probe
                freeBytes  = [double]$avail
                totalBytes = [double]$total
                freeGB     = [math]::Round(([double]$avail / 1GB), 2)
                totalGB    = [math]::Round(([double]$total / 1GB), 2)
            }
        }
    } catch {}
    return $null
}

function Test-DiskSpaceSufficient([string]$path, [double]$requiredBytes, [int]$minReserveGB = 5) {
    $info = Get-PathDiskSpace $path
    if (-not $info) {
        return [pscustomobject]@{ ok = $false; freeBytes = 0.0; neededBytes = [double]$requiredBytes; message = "Не удалось определить свободное место для $path" }
    }
    $reserve = [double]$minReserveGB * 1GB
    $needed  = [math]::Max($reserve, [double]$requiredBytes + $reserve)
    $ok      = ($info.freeBytes -ge $needed)
    $msg     = if ($ok) {
        "Свободно {0:N1} ГБ в {1} (нужно ~{2:N1} ГБ с запасом {3} ГБ)" -f ($info.freeBytes / 1GB), $info.path, ($needed / 1GB), $minReserveGB
    } else {
        "Недостаточно места в {0}: свободно {1:N1} ГБ, требуется минимум {2:N1} ГБ (запас {3} ГБ)" -f $info.path, ($info.freeBytes / 1GB), ($needed / 1GB), $minReserveGB
    }
    return [pscustomobject]@{ ok = $ok; freeBytes = $info.freeBytes; totalBytes = $info.totalBytes; neededBytes = $needed; message = $msg }
}

function Get-PreflightConfig($backupCfg) {
    $pf = [pscustomobject]@{ checkFreeSpace = $true; minFreeGB = 5; writeManifest = $true; verifyAfterBackup = $false }
    if ($backupCfg -and $backupCfg.preflight) {
        if ($null -ne $backupCfg.preflight.PSObject.Properties['checkFreeSpace']) { $pf.checkFreeSpace = [bool]$backupCfg.preflight.checkFreeSpace }
        if ($null -ne $backupCfg.preflight.PSObject.Properties['minFreeGB']) { $pf.minFreeGB = [Math]::Max(1, [int]$backupCfg.preflight.minFreeGB) }
        if ($null -ne $backupCfg.preflight.PSObject.Properties['writeManifest']) { $pf.writeManifest = [bool]$backupCfg.preflight.writeManifest }
        if ($null -ne $backupCfg.preflight.PSObject.Properties['verifyAfterBackup']) { $pf.verifyAfterBackup = [bool]$backupCfg.preflight.verifyAfterBackup }
    }
    return $pf
}

function Get-BackupVersions([string]$destPath) {
    $list = @()
    if (-not $destPath -or -not (Test-Path -LiteralPath $destPath)) { return @() }
    # Текущая (последняя) копия в корне destPath
    $hasTopFiles = @(Get-ChildItem -LiteralPath $destPath -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne '_versions' }).Count -gt 0
    if ($hasTopFiles) {
        $manifestPath = Join-Path $destPath '.backup-manifest.json'
        $dt = (Get-Item -LiteralPath $destPath).LastWriteTime
        $sz = 0.0; $hasMan = Test-Path -LiteralPath $manifestPath
        if ($hasMan) {
            try {
                $m = Get-Content -LiteralPath $manifestPath -Raw -Encoding utf8 | ConvertFrom-Json
                if ($m.createdAt) { $dt = [datetime]$m.createdAt }
                if ($null -ne $m.totalBytes) { $sz = [double]$m.totalBytes }
            } catch {}
        }
        if ($sz -le 0) {
            $sz = [double](Get-ChildItem -LiteralPath $destPath -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notlike '*\_versions\*' } | Measure-Object Length -Sum).Sum
        }
        $list += [pscustomobject]@{
            id          = 'latest'
            label       = "Последняя ($($dt.ToString('dd.MM.yyyy HH:mm')))"
            path        = $destPath
            date        = $dt.ToString('o')
            sizeBytes   = $sz
            pinned      = $false
            hasManifest = $hasMan
            isLatest    = $true
        }
    }
    # Исторические копии в destPath\_versions\<yyyy-MM-dd_HH-mm>
    $vRoot = Join-Path $destPath '_versions'
    if (Test-Path -LiteralPath $vRoot) {
        foreach ($vd in @(Get-ChildItem -LiteralPath $vRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending)) {
            $manPath = Join-Path $vd.FullName '.backup-manifest.json'
            $hasMan  = Test-Path -LiteralPath $manPath
            $dt      = $vd.LastWriteTime
            $sz      = 0.0
            if ($hasMan) {
                try {
                    $m = Get-Content -LiteralPath $manPath -Raw -Encoding utf8 | ConvertFrom-Json
                    if ($m.createdAt) { $dt = [datetime]$m.createdAt }
                    if ($null -ne $m.totalBytes) { $sz = [double]$m.totalBytes }
                } catch {}
            }
            if ($sz -le 0) {
                $sz = [double](Get-ChildItem -LiteralPath $vd.FullName -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
            }
            $pinned = Test-Path -LiteralPath (Join-Path $vd.FullName '.pinned')
            $list += [pscustomobject]@{
                id          = $vd.Name
                label       = "$($vd.Name)$(if ($pinned) { ' [закреплена]' })"
                path        = $vd.FullName
                date        = $dt.ToString('o')
                sizeBytes   = $sz
                pinned      = $pinned
                hasManifest = $hasMan
                isLatest    = $false
            }
        }
    }
    return @($list)
}

function Set-BackupVersionPinned([string]$versionPath, [bool]$pinned) {
    if (-not $versionPath -or -not (Test-Path -LiteralPath $versionPath)) { throw "Папка копии не найдена: $versionPath" }
    $pinFile = Join-Path $versionPath '.pinned'
    if ($pinned) { [IO.File]::WriteAllText($pinFile, (Get-Date).ToString('o'), (New-Object Text.UTF8Encoding $false)) }
    elseif (Test-Path -LiteralPath $pinFile) { Remove-Item -LiteralPath $pinFile -Force -ErrorAction SilentlyContinue }
}

function Save-PreviousVersionSnapshot([string]$destPath, [int]$keepCopies, [switch]$DryRun) {
    if ($keepCopies -le 1 -or -not (Test-Path -LiteralPath $destPath)) { return [pscustomobject]@{ archived = ''; pruned = @() } }
    $existingItems = @(Get-ChildItem -LiteralPath $destPath -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne '_versions' })
    if (-not $existingItems.Count) { return [pscustomobject]@{ archived = ''; pruned = @() } }

    $vRoot = Join-Path $destPath '_versions'
    $stampDate = (Get-Item -LiteralPath $destPath).LastWriteTime
    $manPath = Join-Path $destPath '.backup-manifest.json'
    if (Test-Path -LiteralPath $manPath) {
        try {
            $m = Get-Content -LiteralPath $manPath -Raw -Encoding utf8 | ConvertFrom-Json
            if ($m.createdAt) { $stampDate = [datetime]$m.createdAt }
        } catch {}
    }
    $snapId = $stampDate.ToString('yyyy-MM-dd_HH-mm')
    $snapDir = Join-Path $vRoot $snapId
    $n = 0
    while (Test-Path -LiteralPath $snapDir) { $n++; $snapDir = Join-Path $vRoot ("{0}-{1}" -f $snapId, $n) }

    $pruned = @()
    if (-not $DryRun) {
        New-Item -ItemType Directory -Force $snapDir | Out-Null
        & robocopy.exe $destPath $snapDir /E /COPY:DAT /XJ /R:1 /W:3 /NP /NFL /NDL /NJH /NJS /XD '_versions' '*.lck' | Out-Null
        if ($LASTEXITCODE -ge 8) {
            Remove-Item -LiteralPath $snapDir -Recurse -Force -ErrorAction SilentlyContinue
            throw "Не удалось архивировать предыдущую копию в $snapDir (robocopy код $LASTEXITCODE)"
        }
        # Ротация: оставляем keepCopies - 1 незакреплённых исторических копий (+1 текущая = keepCopies)
        $maxArchive = [Math]::Max(0, $keepCopies - 1)
        $unpinned = @(Get-ChildItem -LiteralPath $vRoot -Directory -ErrorAction SilentlyContinue |
            Where-Object { -not (Test-Path -LiteralPath (Join-Path $_.FullName '.pinned')) } |
            Sort-Object Name -Descending)
        if ($unpinned.Count -gt $maxArchive) {
            foreach ($old in ($unpinned | Select-Object -Skip $maxArchive)) {
                Remove-Item -LiteralPath $old.FullName -Recurse -Force -ErrorAction SilentlyContinue
                $pruned += $old.Name
            }
        }
    }
    return [pscustomobject]@{ archived = [IO.Path]::GetFileName($snapDir); pruned = @($pruned) }
}