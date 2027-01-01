# Создание SHA256-манифестов бэкапов и проверка их целостности (Verify).
# Для файлов <= 256 МБ считается полный SHA256; для крупных дисков (VMDK > 256 МБ) по умолчанию
# используется быстрый композитный хэш (начало 4 МБ + середина 4 МБ + конец 4 МБ + размер),
# а с флагом -FullHash — полный SHA256 всех файлов.
#
# Примеры:
#   .\Verify-Backups.ps1 -BackupDir "\\192.168.1.10\Backups\VMs\AppServer"
#   .\Verify-Backups.ps1 -All -NotifyTelegram

param(
    [string]$BackupDir = '',
    [switch]$All,
    [switch]$FullHash,
    [switch]$NotifyTelegram,
    [string]$ResultFile = '',
    [switch]$LibraryOnly
)

$script:VerifyDir = $PSScriptRoot
if (Test-Path -LiteralPath (Join-Path $script:VerifyDir 'VM-Common.ps1')) { . (Join-Path $script:VerifyDir 'VM-Common.ps1') }
if (Test-Path -LiteralPath (Join-Path $script:VerifyDir 'Telegram.ps1'))  { . (Join-Path $script:VerifyDir 'Telegram.ps1') }

function Get-FileIntegrityHash([string]$FilePath, [switch]$FullHash, [int64]$SampleThresholdBytes = 268435456) {
    $fi = Get-Item -LiteralPath $FilePath -ErrorAction Stop
    $len = [int64]$fi.Length
    if ($FullHash -or $len -le $SampleThresholdBytes) {
        $h = (Get-FileHash -LiteralPath $FilePath -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
        return [pscustomobject]@{ mode = 'sha256'; hash = $h; size = $len }
    }
    # Быстрый композитный SHA256 для многогигабайтных VMDK: 4 МБ с начала + 4 МБ из середины + 4 МБ с конца + размер
    $chunkSize = 4194304
    $sha = [Security.Cryptography.SHA256]::Create()
    $fs  = [IO.File]::Open($FilePath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $buf = New-Object byte[] $chunkSize
        $lenBytes = [BitConverter]::GetBytes($len)
        [void]$sha.TransformBlock($lenBytes, 0, $lenBytes.Length, $null, 0)
        $offsets = @(
            [int64]0,
            [int64]([Math]::Max(0, [int64]($len / 2) - ($chunkSize / 2))),
            [int64]([Math]::Max(0, $len - $chunkSize))
        )
        foreach ($off in $offsets) {
            [void]$fs.Seek($off, [IO.SeekOrigin]::Begin)
            $read = $fs.Read($buf, 0, $chunkSize)
            if ($read -gt 0) { [void]$sha.TransformBlock($buf, 0, $read, $null, 0) }
        }
        [void]$sha.TransformFinalBlock((New-Object byte[] 0), 0, 0)
        $hex = ([BitConverter]::ToString($sha.Hash) -replace '-', '').ToLowerInvariant()
        return [pscustomobject]@{ mode = 'sampled-sha256'; hash = $hex; size = $len }
    } finally {
        $fs.Dispose()
        $sha.Dispose()
    }
}

function New-BackupManifest([string]$TargetDir, [string]$Kind = 'vm', [string]$Name = '', [switch]$FullHash) {
    if (-not (Test-Path -LiteralPath $TargetDir)) { throw "Папка бэкапа не найдена: $TargetDir" }
    $rootNorm = [IO.Path]::GetFullPath($TargetDir).TrimEnd('\')
    $files = @(Get-ChildItem -LiteralPath $TargetDir -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -notin '.backup-manifest.json', 'КАК ВОССТАНОВИТЬ.txt', '.pinned' -and
        $_.FullName -notlike '*\_versions\*' -and
        $_.FullName -notlike '*.lck*'
    })

    $entries = @()
    $totalBytes = 0.0
    foreach ($f in $files) {
        $rel = $f.FullName.Substring($rootNorm.Length).TrimStart('\')
        $info = Get-FileIntegrityHash $f.FullName -FullHash:$FullHash
        $totalBytes += [double]$info.size
        $entries += [pscustomobject]@{
            path     = $rel
            size     = $info.size
            mode     = $info.mode
            hash     = $info.hash
            mtimeUtc = $f.LastWriteTimeUtc.ToString('o')
        }
    }

    $manifest = [ordered]@{
        schema     = 1
        createdAt  = (Get-Date).ToString('o')
        computer   = $env:COMPUTERNAME
        kind       = $Kind
        name       = $(if ($Name) { $Name } else { [IO.Path]::GetFileName($rootNorm) })
        fileCount  = $entries.Count
        totalBytes = [math]::Round($totalBytes)
        files      = @($entries)
    }
    $outPath = Join-Path $TargetDir '.backup-manifest.json'
    $tmp = "$outPath.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp, ($manifest | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding $false))
        if (Test-Path -LiteralPath $outPath) {
            try { [IO.File]::Replace($tmp, $outPath, [NullString]::Value) }
            catch { [IO.File]::Copy($tmp, $outPath, $true) }
        } else { [IO.File]::Move($tmp, $outPath) }
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
    return [pscustomobject]@{ ok = $true; path = $outPath; fileCount = $entries.Count; totalBytes = $totalBytes }
}

function Invoke-VerifyBackup([string]$TargetDir, [switch]$FullHash) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    if (-not (Test-Path -LiteralPath $TargetDir)) {
        return [pscustomobject]@{ ok = $false; target = $TargetDir; message = "Папка бэкапа недоступна: $TargetDir"; checked = 0; missing = @(); corrupted = @(); sec = 0 }
    }
    $manPath = Join-Path $TargetDir '.backup-manifest.json'
    if (-not (Test-Path -LiteralPath $manPath)) {
        # Если манифеста ещё нет (старая копия), проверяем базовую читаемость ключевых файлов
        $allF = @(Get-ChildItem -LiteralPath $TargetDir -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notlike '*\_versions\*' })
        $vmx = @($allF | Where-Object { $_.Extension -eq '.vmx' })
        $perms = @($allF | Where-Object { $_.Name -eq '.docker-perms' })
        $readable = $true
        foreach ($probe in @($vmx + $perms | Select-Object -First 20)) {
            try { $null = [IO.File]::ReadAllBytes($probe.FullName) } catch { $readable = $false }
        }
        $okNoMan = ($allF.Count -gt 0 -and $readable)
        return [pscustomobject]@{
            ok          = $okNoMan
            target      = $TargetDir
            hasManifest = $false
            checked     = $allF.Count
            missing     = @()
            corrupted   = @()
            sec         = [math]::Round($sw.Elapsed.TotalSeconds, 1)
            message     = $(if ($okNoMan) { "Манифеста нет (старый формат), проверена базовая читаемость ($($allF.Count) файлов) — OK" } else { 'Копия пуста или ключевые файлы не читаются' })
        }
    }

    $man = Get-Content -LiteralPath $manPath -Raw -Encoding utf8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    $missing = @(); $corrupted = @(); $checked = 0
    foreach ($entry in @($man.files)) {
        $fp = Join-Path $TargetDir ([string]$entry.path)
        if (-not (Test-Path -LiteralPath $fp)) { $missing += [string]$entry.path; continue }
        $fi = Get-Item -LiteralPath $fp -ErrorAction SilentlyContinue
        if (-not $fi -or [int64]$fi.Length -ne [int64]$entry.size) {
            $corrupted += "$($entry.path) (размер не совпадает)"
            continue
        }
        $useFull = $FullHash -or ($entry.mode -eq 'sha256')
        try {
            $actual = Get-FileIntegrityHash $fp -FullHash:$useFull
            if ($actual.hash -ne $entry.hash) { $corrupted += "$($entry.path) (хэш не совпадает)" }
            else { $checked++ }
        } catch {
            $corrupted += "$($entry.path) (ошибка чтения: $($_.Exception.Message))"
        }
    }

    $ok = ($missing.Count -eq 0 -and $corrupted.Count -eq 0)
    $msg = if ($ok) {
        "Целостность подтверждена: проверено $checked файлов ($($man.name), от $(([datetime]$man.createdAt).ToString('dd.MM.yyyy HH:mm'))) за $([math]::Round($sw.Elapsed.TotalSeconds,1)) с"
    } else {
        "Нарушена целостность ($($man.name)): отсутствуют $($missing.Count), повреждены $($corrupted.Count)"
    }
    return [pscustomobject]@{
        ok          = $ok
        target      = $TargetDir
        name        = [string]$man.name
        hasManifest = $true
        checked     = $checked
        missing     = @($missing)
        corrupted   = @($corrupted)
        sec         = [math]::Round($sw.Elapsed.TotalSeconds, 1)
        message     = $msg
    }
}

if ($MyInvocation.InvocationName -ne '.' -and -not $LibraryOnly) {
    $out = $null
    try {
        if ($BackupDir) {
            if (Get-Command Connect-NasShare -ErrorAction SilentlyContinue) { $null = Connect-NasShare $BackupDir $script:VerifyDir }
            $out = Invoke-VerifyBackup $BackupDir -FullHash:$FullHash
        } elseif ($All) {
            $cfg = Get-Content -LiteralPath (Join-Path $script:VerifyDir 'backup-vms.json') -Raw -Encoding utf8 | ConvertFrom-Json
            $items = @()
            if ($cfg.docker -and $cfg.docker.enabled -and $cfg.docker.dest) {
                $null = Connect-NasShare $cfg.docker.dest $script:VerifyDir
                $items += Invoke-VerifyBackup $cfg.docker.dest -FullHash:$FullHash
            }
            foreach ($vm in @($cfg.vms | Where-Object { $_.enabled })) {
                $null = Connect-NasShare $vm.dest $script:VerifyDir
                $items += Invoke-VerifyBackup $vm.dest -FullHash:$FullHash
            }
            $allOk = (@($items | Where-Object { -not $_.ok }).Count -eq 0)
            $out = [pscustomobject]@{
                ok      = $allOk
                items   = @($items)
                message = $(if ($allOk) { "Все проверенные бэкапы ($($items.Count)) целы и читаемы" } else { "Обнаружены проблемы целостности бэкапов" })
            }
        } else {
            throw 'Укажите -BackupDir <путь> или -All'
        }
        if ($NotifyTelegram -and (Get-Command Send-Telegram -ErrorAction SilentlyContinue)) {
            $em = if ($out.ok) { '✅' } else { '❌' }
            Send-Telegram "$em <b>Проверка бэкапов ($env:COMPUTERNAME)</b>`n$(Escape-TelegramHtml $out.message)" -Retries 2 -RetryDelaySeconds 10 | Out-Null
        }
    } catch {
        $out = [pscustomobject]@{ ok = $false; message = $_.Exception.Message }
    }
    if ($ResultFile) {
        [IO.File]::WriteAllText($ResultFile, ($out | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding $false))
    } else {
        Write-Host $out.message -ForegroundColor $(if ($out.ok) { 'Green' } else { 'Red' })
    }
    if (-not $out.ok) { exit 1 }
}
