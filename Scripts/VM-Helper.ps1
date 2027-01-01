# Помощник запуска ВМ в интерактивном сеансе пользователя. Запускается при входе (HKCU\...\Run "VM Helper").
# Каждые 5 секунд выполняет запросы из vm-requests\*.req (в файле — путь к .vmx).
# Разрешены только ВМ из autostart-vms.json и backup-vms.json.
# vm-requests\stopall.cmd — «выключить всё» (перед отключением питания от ИБП, см. UPS-PreShutdown.ps1):
#   все работающие ВМ выключаются штатно параллельно (без VMware Tools — приостанавливаются), затем
#   останавливаются контейнеры Docker; результат — vm-requests\stopall.done

$mtx = New-Object Threading.Mutex($false, 'Local\BackupManager-VMHelper')
$acquired = $false
try { $acquired = $mtx.WaitOne(0) }
catch [Threading.AbandonedMutexException] { $acquired = $true }
if (-not $acquired) { $mtx.Dispose(); exit }   # уже запущен

$vmrun  = 'C:\Program Files\VMware\VMware Workstation\vmrun.exe'
$reqDir = Join-Path $PSScriptRoot 'vm-requests'
$log    = Join-Path $PSScriptRoot 'VM-Helper.log'
function Write-Log($msg) {
    if ((Test-Path -LiteralPath $log) -and (Get-Item -LiteralPath $log).Length -gt 2MB) { Move-Item -LiteralPath $log -Destination "$log.old" -Force -ErrorAction SilentlyContinue }
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg" | Out-File -FilePath $log -Append -Encoding utf8
}
function Allowed {
    $a = @()
    foreach ($f in 'autostart-vms.json', 'backup-vms.json') {
        try { $a += (Get-Content (Join-Path $PSScriptRoot $f) -Raw -Encoding utf8 | ConvertFrom-Json).vms.vmx } catch {}
    }
    $a
}

function Stop-All([bool]$StopVMs = $true, [bool]$StopDocker = $true) {
    $docker = 'C:\Program Files\Docker\Docker\resources\bin\docker.exe'
    $running = @()
    $how = @{}
    $left = @()
    if ($StopVMs) {
        $running = @(& $vmrun list 2>$null | Select-Object -Skip 1 | Where-Object { $_ -like '*.vmx' })
        Write-Log "stopall: выключаю ВМ: $($running -join ', ')"
        foreach ($vmx in $running) {      # все сразу, параллельно
            if ($vmx -match '["\r\n]') { Write-Log "stopall: пропуск некорректного пути: $vmx"; continue }
            $tools = (& $vmrun -T ws checkToolsState $vmx 2>$null) -eq 'running'
            $how[$vmx] = if ($tools) { 'stop' } else { 'suspend' }
            $a = if ($tools) { "-T ws stop `"$vmx`" soft" } else { "-T ws suspend `"$vmx`"" }
            Start-Process $vmrun -ArgumentList $a -WindowStyle Hidden
        }
        $deadline = (Get-Date).AddSeconds(220)
        while ((Get-Date) -lt $deadline -and (@(& $vmrun list 2>$null | Where-Object { $running -contains $_ }).Count)) { Start-Sleep -Seconds 3 }
        $left = @(& $vmrun list 2>$null | Where-Object { $running -contains $_ })
        foreach ($vmx in $left) { Write-Log "stopall: $vmx не выключилась вовремя — приостанавливаю"; & $vmrun -T ws suspend $vmx 2>&1 | Out-Null }
        $left = @(& $vmrun list 2>$null | Where-Object { $running -contains $_ })
    }
    # контейнеры Docker
    $cont = @()
    if ($StopDocker) {
        $cont = @(& $docker ps --format '{{.Names}}' 2>$null)
        if ($cont) {
            # запомнить: после «docker stop» контейнеры с unless-stopped сами не поднимутся — их запустит Docker-Report.ps1 при входе
            [IO.File]::WriteAllLines((Join-Path $PSScriptRoot 'docker-restart-after-boot.txt'), [string[]]$cont, (New-Object Text.UTF8Encoding $false))
            & $docker stop --time 20 @cont 2>&1 | Out-Null
        }
    }
    $res = [pscustomobject]@{
        time       = (Get-Date).ToString('o')
        vms        = @($running | ForEach-Object { '{0} ({1})' -f [IO.Path]::GetFileNameWithoutExtension($_), $(if ($left -contains $_) { 'НЕ остановлена' } elseif ($how[$_] -eq 'stop') { 'выключена' } else { 'приостановлена' }) })
        notStopped = @($left | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_) })
        containers = $cont.Count
    }
    [IO.File]::WriteAllText((Join-Path $reqDir 'stopall.done'), ($res | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding $false))
    Write-Log "stopall: готово; не остановлены: $($res.notStopped -join ', '); контейнеров остановлено: $($cont.Count)"
}

New-Item -ItemType Directory -Force $reqDir | Out-Null
Write-Log "помощник запущен (сеанс $env:SESSIONNAME)"
try {
    while ($true) {
        $sa = Join-Path $reqDir 'stopall.cmd'
        if (Test-Path -LiteralPath $sa) {
            $doVMs = $true; $doDock = $true
            try {
                $saRaw = (Get-Content -LiteralPath $sa -Raw -Encoding utf8 -ErrorAction SilentlyContinue)
                if ($saRaw -and $saRaw.Trim().StartsWith('{')) {
                    $saObj = $saRaw | ConvertFrom-Json -ErrorAction Stop
                    if ($null -ne $saObj.PSObject.Properties['stopVMs']) { $doVMs = [bool]$saObj.stopVMs }
                    if ($null -ne $saObj.PSObject.Properties['stopDocker']) { $doDock = [bool]$saObj.stopDocker }
                }
            } catch {}
            Remove-Item -LiteralPath $sa -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath (Join-Path $reqDir 'stopall.done') -Force -ErrorAction SilentlyContinue
            try { Stop-All $doVMs $doDock } catch { Write-Log "stopall: ошибка $_" }
            Get-ChildItem -LiteralPath $reqDir -Filter '*.req' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
            continue
        }
        foreach ($r in @(Get-ChildItem -LiteralPath $reqDir -Filter '*.req' -ErrorAction SilentlyContinue)) {
            try {
                if (-not (Test-Path -LiteralPath $r.FullName)) { continue }
                # Устаревшие запросы старше 30 минут не выполняем (чтобы не запускать ВМ случайно спустя часы)
                if (((Get-Date) - $r.LastWriteTime).TotalMinutes -gt 30) {
                    Write-Log "удалён устаревший запрос: $($r.Name)"
                    Remove-Item -LiteralPath $r.FullName -Force -ErrorAction SilentlyContinue
                    continue
                }
                $raw = Get-Content -LiteralPath $r.FullName -Raw -Encoding utf8 -ErrorAction Stop
                $vmx = ($raw + '').Trim()
                if (-not $vmx -or $vmx -match '["\r\n]' -or (Allowed) -notcontains $vmx) {
                    Write-Log "отклонён запрос (ВМ не в списках или некорректный путь): $vmx"
                    Remove-Item -LiteralPath $r.FullName -Force -ErrorAction SilentlyContinue
                    continue
                }
                if ((& $vmrun list 2>$null) -contains $vmx) { Remove-Item -LiteralPath $r.FullName -Force -ErrorAction SilentlyContinue; continue }
                $out = & $vmrun -T ws start $vmx nogui 2>&1
                Write-Log "start $vmx -> код $LASTEXITCODE $out"
                Remove-Item -LiteralPath $r.FullName -Force -ErrorAction SilentlyContinue
                Start-Sleep -Seconds 10   # ВМ по очереди, не все разом
            } catch {
                Write-Log "ошибка обработки запроса $($r.Name): $_"
                Remove-Item -LiteralPath $r.FullName -Force -ErrorAction SilentlyContinue
            }
        }
        Start-Sleep -Seconds 5
    }
} finally {
    try { $mtx.ReleaseMutex() } catch {}
    $mtx.Dispose()
}
