# Быстрое восстановление тома Docker из бэкапа на NAS (папка volumes\<том>\ или старый архив <том>.tar.gz).
#   .\Restore-DockerVolume.ps1 -List                          # какие тома есть в бэкапе
#   .\Restore-DockerVolume.ps1 -Volume app_db                 # восстановить том из последнего бэкапа
#   .\Restore-DockerVolume.ps1 -Volume X -From D:\copy\X      # из другой папки / архива
# Контейнеры, использующие том, на время восстановления останавливаются и потом запускаются снова.
# Владельцы, права и симлинки Linux восстанавливаются из .docker-perms и .docker-symlinks. Текущее содержимое тома ЗАМЕНЯЕТСЯ.

param([string]$Volume, [string]$From, [switch]$List)

if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'VM-Common.ps1')) { . (Join-Path $PSScriptRoot 'VM-Common.ps1') }
$docker = if (Get-Command Resolve-DockerExe -ErrorAction SilentlyContinue) { Resolve-DockerExe } else { 'C:\Program Files\Docker\Docker\resources\bin\docker.exe' }
$cfg    = (Get-Content (Join-Path $PSScriptRoot 'backup-vms.json') -Raw -Encoding utf8 | ConvertFrom-Json).docker
if (Get-Command Connect-NasShare -ErrorAction SilentlyContinue) {
    $nc = Connect-NasShare $cfg.dest $PSScriptRoot
    if (-not $nc.ok) { Write-Host $nc.message -ForegroundColor Red; exit 1 }
}
$nasVol = Join-Path $cfg.dest 'volumes'
$helper = 'alpine:3.20'

if ($List -or -not $Volume) {
    if (-not (Test-Path -LiteralPath $nasVol)) { Write-Host "Папка томов на NAS не найдена: $nasVol" -ForegroundColor Red; exit 1 }
    Get-ChildItem -LiteralPath $nasVol | Sort-Object Name | ForEach-Object {
        $sz = if ($_.PSIsContainer) { (Get-ChildItem -LiteralPath $_.FullName -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } else { $_.Length }
        [pscustomobject]@{ 'Том' = ($_.Name -replace '\.tar\.gz$',''); 'Вид' = $(if ($_.PSIsContainer) {'папка'} else {'архив'}); 'МБ' = [math]::Round($sz/1MB,1); 'Дата' = $_.LastWriteTime }
    } | Format-Table -AutoSize
    if (-not $Volume) { Write-Host 'Укажите том: -Volume <имя>'; exit }
}

# Защита от path traversal в имени тома
if ($Volume -notmatch '^[a-zA-Z0-9][a-zA-Z0-9_.-]*$') {
    Write-Host "Недопустимое имя тома Docker: $Volume" -ForegroundColor Red
    exit 1
}

if (-not $From) { $From = if (Test-Path -LiteralPath (Join-Path $nasVol $Volume)) { Join-Path $nasVol $Volume } else { Join-Path $nasVol "$Volume.tar.gz" } }
if (-not (Test-Path -LiteralPath $From)) { Write-Host "Нет копии тома: $From" -ForegroundColor Red; exit 1 }
$isDir = (Get-Item -LiteralPath $From).PSIsContainer
Write-Host "Том:    $Volume"
Write-Host "Из:     $From  ($(if ($isDir) {'папка'} else {'архив'}), от $((Get-Item -LiteralPath $From).LastWriteTime))"

$users   = @(& $docker ps -a --filter "volume=$Volume" --format '{{.Names}}')
$running = @(& $docker ps    --filter "volume=$Volume" --format '{{.Names}}')
if ($users) { Write-Host "Используют том: $($users -join ', ')  (работают: $(if ($running) { $running -join ', ' } else { 'нет' }))" }

$ans = Read-Host "Содержимое тома $Volume будет ЗАМЕНЕНО копией. Продолжить? (да/нет)"
if ($ans -notin 'да','д','yes','y') { Write-Host 'Отменено.'; exit }

# Локальная копия (Docker не монтирует сетевые пути)
$tmp = Join-Path (Join-Path $cfg.stage 'restore') $Volume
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
        & robocopy.exe $From $tmp /E /COPY:DAT /XJ /R:2 /W:5 /NP /NFL /NDL /NJH /NJS | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "Ошибка копирования с NAS (robocopy код $LASTEXITCODE)" }
    } else {
        Copy-Item -LiteralPath $From -Destination (Join-Path $tmp 'volume.tar.gz') -ErrorAction Stop
    }

    if ($running) {
        Write-Host "Останавливаю: $($running -join ', ')"
        & $docker stop --time 60 @running | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'Не удалось остановить контейнеры — восстановление отменено, данные тома не изменены' }
        $stoppedNow = $true
    }
    & $docker volume create $Volume | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Не удалось создать том $Volume" }
    & $docker run --rm -v "${Volume}:/v" -v "${tmp}:/r:ro" $helper sh -c $sh
    if ($LASTEXITCODE -ne 0) { throw 'ошибка восстановления содержимого тома' }
    Write-Host "Том $Volume восстановлен." -ForegroundColor Green
}
catch { Write-Host "ОШИБКА: $($_.Exception.Message)" -ForegroundColor Red; $exitErr = $true }
finally {
    if ($stoppedNow -and $running) {
        Write-Host "Запускаю: $($running -join ', ')"
        if (Get-Command Start-DockerContainersOrdered -ErrorAction SilentlyContinue) {
            $failed = @(Start-DockerContainersOrdered -Names $running -Attempts 4 -DelaySeconds 5 -DockerExe $docker)
            if ($failed.Count) { Write-Host "Не удалось запустить контейнеры: $($failed -join ', ')" -ForegroundColor Yellow }
        } else {
            & $docker start @running | Out-Null
        }
    }
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
if ($exitErr) { exit 1 }
