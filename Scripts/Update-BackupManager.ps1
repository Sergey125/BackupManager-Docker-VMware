# Контроль версий и безопасное обновление BackupManager из GitHub-репозитория.
# Поддерживает два режима работы с GitHub-репозиторием (публичным или приватным):
#   1. git        — через установленный Git (без токена, либо с Git Credential Manager / SSH)
#   2. github-api — через GitHub REST API (для публичного репозитория токен не нужен; для приватного — Fine-grained PAT: Contents Read-only)
# Перед обновлением проверяет синтаксис всех .ps1 (PowerShell AST) и .json, сохраняет локальный снимок
# для отката (Scripts\_backups\) и никогда не перезаписывает пользовательские конфиги.
#
# Примеры запуска:
#   .\Update-BackupManager.ps1 -Status
#   .\Update-BackupManager.ps1 -Check
#   .\Update-BackupManager.ps1 -Apply
#   .\Update-BackupManager.ps1 -Rollback
#   .\Update-BackupManager.ps1 -Rollback -Snapshot v1.1.0-20270101-120000

param(
    [switch]$Status,
    [switch]$Check,
    [switch]$Apply,
    [switch]$Rollback,
    [string]$Snapshot = '',
    [switch]$Force,
    [switch]$Json,
    [string]$ResultFile = '',
    [string]$TargetDir = '',
    [switch]$LibraryOnly
)

$script:UpdaterDir = if ($TargetDir) { $TargetDir } else { $PSScriptRoot }
$script:UpdaterLog = Join-Path $script:UpdaterDir 'Update-BackupManager.log'

function Write-UpdateLog([string]$msg, [string]$dir = $script:UpdaterDir) {
    try {
        $logPath = Join-Path $dir 'Update-BackupManager.log'
        if ((Test-Path -LiteralPath $logPath) -and (Get-Item -LiteralPath $logPath).Length -gt 2MB) {
            Move-Item -LiteralPath $logPath -Destination ($logPath + '.old') -Force
        }
        "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg" | Out-File -LiteralPath $logPath -Append -Encoding utf8
    } catch {}
}

function Compare-SemVer([string]$a, [string]$b) {
    $na = (($a + '').Trim() -replace '^[vV]', '')
    $nb = (($b + '').Trim() -replace '^[vV]', '')
    if (-not $na -and -not $nb) { return 0 }
    if (-not $na) { return -1 }
    if (-not $nb) { return 1 }

    $pa = $na -split '-', 2
    $pb = $nb -split '-', 2
    $va = @($pa[0] -split '\.')
    $vb = @($pb[0] -split '\.')
    $max = [Math]::Max($va.Count, $vb.Count)
    for ($i = 0; $i -lt $max; $i++) {
        $ia = 0; $ib = 0
        if ($i -lt $va.Count) { [void][int]::TryParse($va[$i], [ref]$ia) }
        if ($i -lt $vb.Count) { [void][int]::TryParse($vb[$i], [ref]$ib) }
        if ($ia -lt $ib) { return -1 }
        if ($ia -gt $ib) { return 1 }
    }
    $preA = if ($pa.Count -gt 1) { $pa[1] } else { '' }
    $preB = if ($pb.Count -gt 1) { $pb[1] } else { '' }
    if (-not $preA -and -not $preB) { return 0 }
    if (-not $preA -and $preB) { return 1 }
    if ($preA -and -not $preB) { return -1 }
    return [string]::Compare($preA, $preB, $true)
}

function Test-ProtectedUpdateFile([string]$fileName) {
    $n = [IO.Path]::GetFileName($fileName).ToLowerInvariant()
    $exact = @(
        'backup-vms.json',
        'autostart-vms.json',
        'watchdog-vms.json',
        'telegram.json',
        'nas-credentials.json',
        'backup-encryption.json',
        'update.json',
        'update-state.json',
        'backup-retired.json',
        'backup-status.json',
        'backup-control.txt',
        'backup-speed.txt',
        'watchdog-health.json',
        'watchdog-state.json',
        'watchdog-paused.txt',
        'watchdog-ups-until.txt',
        'ups-config.json',
        'ups-state.json',
        'ups-status.json',
        'docker-watchdog.json',
        'docker-watchdog-state.json',
        'docker-watchdog-health.json',
        'docker-watchdog-paused.txt',
        'docker-restart-after-boot.txt',
        'service-config.json',
        'service-status.json',
        'service-state.json',
        'service-docker-state.json'
    )
    if ($exact -contains $n) { return $true }
    if ($n -match '\.(log|old|previous|tmp|bak)$') { return $true }
    if ($n -like 'backup-docker-*-errors.txt') { return $true }
    return $false
}

function Test-UpdatableScriptFile([string]$fileName) {
    $n = [IO.Path]::GetFileName($fileName)
    if (-not $n) { return $false }
    if (Test-ProtectedUpdateFile $n) { return $false }
    if ($n -eq 'version.json') { return $true }
    if ($n -match '(?i)\.(ps1|vbs|cmd|ico|png)$') { return $true }
    if ($n -match '(?i)\.example\.json$') { return $true }
    return $false
}

function Get-GitRepoRoot([string]$dir) {
    if (Test-Path -LiteralPath (Join-Path $dir '.git')) { return $dir }
    $parent = Split-Path -Path $dir -Parent
    if ($parent -and (Test-Path -LiteralPath (Join-Path $parent '.git'))) { return $parent }
    return ''
}

function Get-GitExe {
    $cmd = Get-Command 'git.exe' -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($p in @(
        'C:\Program Files\Git\cmd\git.exe',
        'C:\Program Files\Git\bin\git.exe',
        'C:\Program Files (x86)\Git\cmd\git.exe'
    )) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    return ''
}

function Format-ProcessArgs([string[]]$items) {
    $parts = foreach ($item in $items) {
        $s = [string]$item
        if ($s -eq '') { '""' }
        elseif ($s -match '[\s"]') {
            $escaped = $s -replace '(\\*)"', '$1$1\"'
            $escaped = $escaped -replace '(\\+)$', '$1$1'
            '"' + $escaped + '"'
        } else { $s }
    }
    return ($parts -join ' ')
}

function Invoke-GitCommand([string]$workDir, [string[]]$gitArgs, [int]$timeoutMs = 60000) {
    $git = Get-GitExe
    if (-not $git) { throw 'Git не найден в системе. Установите Git for Windows или укажите токен GitHub в настройках обновления.' }
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $git
    $psi.Arguments = Format-ProcessArgs $gitArgs
    if ($workDir -and (Test-Path -LiteralPath $workDir)) { $psi.WorkingDirectory = $workDir }
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
    $psi.EnvironmentVariables['GIT_TERMINAL_PROMPT'] = '0'

    $proc = New-Object Diagnostics.Process
    $proc.StartInfo = $psi
    try {
        [void]$proc.Start()
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit($timeoutMs)) {
            try { $proc.Kill() } catch {}
            throw ("Превышено время ожидания git ({0} с): git {1}" -f [int]($timeoutMs / 1000), ($gitArgs -join ' '))
        }
        $stdout = $outTask.GetAwaiter().GetResult()
        $stderr = $errTask.GetAwaiter().GetResult()
        return [pscustomobject]@{
            ExitCode = $proc.ExitCode
            StdOut   = $stdout
            StdErr   = $stderr
        }
    } finally {
        $proc.Dispose()
    }
}

function Get-RepoSlugFromUrl([string]$url) {
    $u = ($url + '').Trim()
    if ($u -match 'github\.com[:/]([^/\s]+/[^/\s]+?)(?:\.git)?$') { return $Matches[1] }
    return ''
}

function Get-UpdateConfig([string]$dir) {
    $cfg = [pscustomobject]@{
        repo           = 'Sergey125/BackupManager-Docker-VMware'
        branch         = 'main'
        token          = ''
        mode           = 'auto'
        autoCheck      = $true
        notifyTelegram = $false
    }
    foreach ($candidate in @('update.example.json', 'update.json')) {
        $p = Join-Path $dir $candidate
        if (Test-Path -LiteralPath $p) {
            try {
                $raw = Get-Content -LiteralPath $p -Raw -Encoding utf8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
                foreach ($prop in @('repo', 'branch', 'token', 'mode', 'autoCheck', 'notifyTelegram')) {
                    if ($null -ne $raw.PSObject.Properties[$prop]) {
                        $val = $raw.$prop
                        if ($prop -in 'repo', 'branch', 'mode' -and [string]::IsNullOrWhiteSpace([string]$val)) { continue }
                        $cfg.$prop = $val
                    }
                }
            } catch {}
        }
    }
    $repoRoot = Get-GitRepoRoot $dir
    if ($repoRoot -and (Get-GitExe) -and -not (Test-Path -LiteralPath (Join-Path $dir 'update.json'))) {
        try {
            $r = Invoke-GitCommand $repoRoot @('remote', 'get-url', 'origin') 10000
            if ($r.ExitCode -eq 0) {
                $slug = Get-RepoSlugFromUrl $r.StdOut
                if ($slug) { $cfg.repo = $slug }
            }
        } catch {}
    }
    return $cfg
}

function Save-UpdateConfig($cfg, [string]$dir) {
    $path = Join-Path $dir 'update.json'
    $tmp = "$path.$([guid]::NewGuid()).tmp"
    $clean = [ordered]@{
        repo           = ([string]$cfg.repo).Trim()
        branch         = $(if ([string]::IsNullOrWhiteSpace([string]$cfg.branch)) { 'main' } else { ([string]$cfg.branch).Trim() })
        token          = ([string]$cfg.token).Trim()
        mode           = $(if ($cfg.mode -in 'auto', 'git', 'github-api') { [string]$cfg.mode } else { 'auto' })
        autoCheck      = [bool]$cfg.autoCheck
        notifyTelegram = [bool]$cfg.notifyTelegram
    }
    try {
        [IO.File]::WriteAllText($tmp, ($clean | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding $false))
        if (Test-Path -LiteralPath $path) {
            try { [IO.File]::Replace($tmp, $path, "$path.previous") }
            catch { [IO.File]::Copy($tmp, $path, $true) }
        } else { [IO.File]::Move($tmp, $path) }
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

function Get-UpdateState([string]$dir) {
    $p = Join-Path $dir 'update-state.json'
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    try { return (Get-Content -LiteralPath $p -Raw -Encoding utf8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop) }
    catch { return $null }
}

function Save-UpdateState([hashtable]$state, [string]$dir) {
    $p = Join-Path $dir 'update-state.json'
    $tmp = "$p.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp, ([pscustomobject]$state | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding $false))
        if (Test-Path -LiteralPath $p) {
            try { [IO.File]::Replace($tmp, $p, "$p.previous") }
            catch { [IO.File]::Copy($tmp, $p, $true) }
        } else { [IO.File]::Move($tmp, $p) }
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

function Get-LocalVersionInfo([string]$dir) {
    $ver = '1.0.0'
    $date = ''
    $channel = 'main'
    $verPath = Join-Path $dir 'version.json'
    if (Test-Path -LiteralPath $verPath) {
        try {
            $v = Get-Content -LiteralPath $verPath -Raw -Encoding utf8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            if ($v.version) { $ver = [string]$v.version }
            if ($v.date) { $date = [string]$v.date }
            if ($v.channel) { $channel = [string]$v.channel }
        } catch {}
    } else {
        $parent = Split-Path -Path $dir -Parent
        if ($parent) {
            $rootVer = Join-Path $parent 'VERSION'
            if (Test-Path -LiteralPath $rootVer) {
                $t = ((Get-Content -LiteralPath $rootVer -Raw -Encoding utf8 -ErrorAction SilentlyContinue) + '').Trim()
                if ($t) { $ver = $t }
            }
        }
    }

    $state = Get-UpdateState $dir
    $commit = if ($state -and $state.commit) { [string]$state.commit } else { '' }
    $repoRoot = Get-GitRepoRoot $dir
    $installType = if ($repoRoot) { 'git-repo' } else { 'standalone' }
    $gitBranch = ''
    $gitDirty = $false
    if ($repoRoot -and (Get-GitExe)) {
        try {
            $r = Invoke-GitCommand $repoRoot @('rev-parse', 'HEAD') 10000
            if ($r.ExitCode -eq 0 -and $r.StdOut.Trim()) { $commit = $r.StdOut.Trim() }
            $b = Invoke-GitCommand $repoRoot @('rev-parse', '--abbrev-ref', 'HEAD') 10000
            if ($b.ExitCode -eq 0) { $gitBranch = $b.StdOut.Trim() }
            $st = Invoke-GitCommand $repoRoot @('status', '--porcelain') 10000
            if ($st.ExitCode -eq 0 -and $st.StdOut.Trim()) { $gitDirty = $true }
        } catch {}
    }

    $shortCommit = if ($commit.Length -ge 7) { $commit.Substring(0, 7) } else { $commit }
    return [pscustomobject]@{
        version     = $ver
        date        = $date
        channel     = $channel
        commit      = $commit
        shortCommit = $shortCommit
        installType = $installType
        repoRoot    = $repoRoot
        gitBranch   = $gitBranch
        gitDirty    = $gitDirty
        updatedAt   = $(if ($state -and $state.updatedAt) { [string]$state.updatedAt } else { '' })
    }
}

function Resolve-UpdateMode($cfg, [string]$dir) {
    if ($cfg.mode -in 'git', 'github-api') { return [string]$cfg.mode }
    if ($cfg.token -and $cfg.token.Trim()) { return 'github-api' }
    if (Get-GitExe) { return 'git' }
    return 'github-api'
}

function Test-BackupBusy([string]$dir) {
    $statusPath = Join-Path $dir 'backup-status.json'
    if (Test-Path -LiteralPath $statusPath) {
        try {
            $st = Get-Content -LiteralPath $statusPath -Raw -Encoding utf8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            if ($st.state -in 'running', 'paused') {
                $proc = Get-Process -Id ([int]$st.pid) -ErrorAction SilentlyContinue
                if ($proc) {
                    try {
                        if ($proc.StartTime -le ([datetime]$st.started).AddSeconds(15)) { return $true }
                    } catch {
                        # Access Denied означает, что процесс запущен с повышенными правами (задача планировщика)
                        return $true
                    }
                }
            }
        } catch {
            return $true
        }
    }
    try {
        $p = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -match '(?i)(Backup-VMs|Backup-Docker)\.ps1' }
        if ($p) { return $true }
    } catch {}
    return $false
}

function Invoke-GitHubApi([string]$url, [string]$token) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $headers = @{
        'User-Agent' = 'BackupManager-Updater/1.1'
        'Accept'     = 'application/vnd.github+json'
    }
    if ($token -and $token.Trim()) { $headers['Authorization'] = "Bearer $($token.Trim())" }
    try {
        return Invoke-RestMethod -Uri $url -Headers $headers -Method Get -TimeoutSec 20 -ErrorAction Stop
    } catch {
        $statusCode = 0
        try { $statusCode = [int]$_.Exception.Response.StatusCode.value__ } catch {}
        if ($statusCode -eq 401) { throw 'GitHub API вернул 401 (неверный токен). Проверьте токен в настройках обновления.' }
        if ($statusCode -eq 403) { throw 'GitHub API вернул 403 (нет доступа или лимит запросов). Проверьте права токена (Contents: Read-only).' }
        if ($statusCode -eq 404) { throw 'GitHub API вернул 404 (репозиторий, ветка или файл не найдены). Для приватного репозитория нужен токен доступа или режим Git.' }
        throw "Ошибка обращения к GitHub API: $($_.Exception.Message)"
    }
}

function Expand-ZipSafe([string]$zipPath, [string]$destDir) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    if (Test-Path -LiteralPath $destDir) { Remove-Item -LiteralPath $destDir -Recurse -Force }
    New-Item -ItemType Directory -Force $destDir | Out-Null
    $destFull = [IO.Path]::GetFullPath($destDir)
    if (-not $destFull.EndsWith([IO.Path]::DirectorySeparatorChar)) { $destFull += [IO.Path]::DirectorySeparatorChar }

    $archive = [IO.Compression.ZipFile]::OpenRead($zipPath)
    try {
        foreach ($entry in $archive.Entries) {
            if ([string]::IsNullOrEmpty($entry.Name)) { continue }
            $targetPath = [IO.Path]::GetFullPath((Join-Path $destDir $entry.FullName))
            if (-not $targetPath.StartsWith($destFull, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Обнаружен небезопасный путь в архиве: $($entry.FullName)"
            }
            $parentDir = [IO.Path]::GetDirectoryName($targetPath)
            if (-not (Test-Path -LiteralPath $parentDir)) { New-Item -ItemType Directory -Force $parentDir | Out-Null }
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $targetPath, $true)
        }
    } finally {
        $archive.Dispose()
    }
}

function Test-IncomingBundle([string]$scriptsSourceDir, [switch]$RelaxRequired) {
    if (-not (Test-Path -LiteralPath $scriptsSourceDir)) { throw "В пакете обновления не найден каталог Scripts: $scriptsSourceDir" }
    if (-not $RelaxRequired) {
        foreach ($req in @('Backup-Settings.ps1', 'Backup-VMs.ps1', 'VM-Common.ps1', 'Update-BackupManager.ps1')) {
            if (-not (Test-Path -LiteralPath (Join-Path $scriptsSourceDir $req))) {
                throw "В пакете обновления отсутствует обязательный файл: $req"
            }
        }
    }
    $psFiles = @(Get-ChildItem -LiteralPath $scriptsSourceDir -Filter '*.ps1' -File -ErrorAction SilentlyContinue)
    if (-not $psFiles.Count) { throw 'В пакете обновления не найдено ни одного файла .ps1' }
    foreach ($f in $psFiles) {
        $tokens = $null; $errors = $null
        $null = [Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
        if ($errors -and $errors.Count -gt 0) {
            $first = $errors[0]
            throw ("Синтаксическая ошибка в {0} (строка {1}): {2}" -f $f.Name, $first.Extent.StartLineNumber, $first.Message)
        }
    }
    foreach ($jf in @(Get-ChildItem -LiteralPath $scriptsSourceDir -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        try {
            $raw = (Get-Content -LiteralPath $jf.FullName -Raw -Encoding utf8 -ErrorAction Stop) -replace '^\uFEFF', ''
            $null = $raw | ConvertFrom-Json -ErrorAction Stop
        } catch {
            throw ("Некорректный JSON в {0}: {1}" -f $jf.Name, $_.Exception.Message)
        }
    }
    return $true
}

function New-UpdateSnapshot([string]$dir, [string]$ver, [string]$commit = '', [string]$prefix = '') {
    $backupsRoot = Join-Path $dir '_backups'
    New-Item -ItemType Directory -Force $backupsRoot | Out-Null
    $safeVer = (($ver + '').Trim() -replace '[^0-9A-Za-z._-]', '_')
    if (-not $safeVer) { $safeVer = 'unknown' }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $name = if ($prefix) { "$prefix-v$safeVer-$stamp" } else { "v$safeVer-$stamp" }
    $snapDir = Join-Path $backupsRoot $name
    $suffix = 0
    while (Test-Path -LiteralPath $snapDir) { $suffix++; $snapDir = Join-Path $backupsRoot "$name-$suffix" }
    New-Item -ItemType Directory -Force $snapDir | Out-Null

    $copied = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue)) {
        if (Test-UpdatableScriptFile $f.Name) {
            Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $snapDir $f.Name) -Force
            $copied += $f.Name
        }
    }
    $meta = [ordered]@{
        name      = [IO.Path]::GetFileName($snapDir)
        version   = $ver
        commit    = $commit
        createdAt = (Get-Date).ToString('o')
        fileCount = $copied.Count
        files     = $copied
    }
    [IO.File]::WriteAllText((Join-Path $snapDir 'snapshot.json'), ($meta | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding $false))

    # Храним не более 8 последних снимков
    $all = @(Get-ChildItem -LiteralPath $backupsRoot -Directory -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
    if ($all.Count -gt 8) {
        foreach ($old in ($all | Select-Object -Skip 8)) {
            Remove-Item -LiteralPath $old.FullName -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    return [IO.Path]::GetFileName($snapDir)
}

function Get-UpdateSnapshots([string]$dir) {
    $backupsRoot = Join-Path $dir '_backups'
    if (-not (Test-Path -LiteralPath $backupsRoot)) { return @() }
    $items = @()
    foreach ($d in @(Get-ChildItem -LiteralPath $backupsRoot -Directory -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)) {
        $ver = ''; $created = $d.LastWriteTime.ToString('o'); $commit = ''; $count = 0
        $metaPath = Join-Path $d.FullName 'snapshot.json'
        if (Test-Path -LiteralPath $metaPath) {
            try {
                $m = Get-Content -LiteralPath $metaPath -Raw -Encoding utf8 | ConvertFrom-Json
                $ver = [string]$m.version; $created = [string]$m.createdAt; $commit = [string]$m.commit; $count = [int]$m.fileCount
            } catch {}
        }
        $items += [pscustomobject]@{
            name      = $d.Name
            version   = $ver
            commit    = $commit
            createdAt = $created
            fileCount = $count
        }
    }
    return @($items)
}

function Copy-ProgramFiles([string]$srcScriptsDir, [string]$dstScriptsDir) {
    $changed = @(); $added = @(); $unchanged = 0
    foreach ($f in @(Get-ChildItem -LiteralPath $srcScriptsDir -File -ErrorAction Stop)) {
        if (-not (Test-UpdatableScriptFile $f.Name)) { continue }
        $dstPath = Join-Path $dstScriptsDir $f.Name
        if (Test-Path -LiteralPath $dstPath) {
            $h1 = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash
            $h2 = (Get-FileHash -LiteralPath $dstPath -Algorithm SHA256).Hash
            if ($h1 -eq $h2) { $unchanged++; continue }
            $changed += $f.Name
        } else {
            $added += $f.Name
        }
        [IO.File]::Copy($f.FullName, $dstPath, $true)
    }

    # Если работаем внутри структуры проекта (<root>\Scripts), обновляем также VERSION/CHANGELOG/README/Launcher/tests
    $srcRoot = Split-Path -Path $srcScriptsDir -Parent
    $dstRoot = Split-Path -Path $dstScriptsDir -Parent
    $tasksChanged = $false
    $hasProjectLayout = $srcRoot -and $dstRoot -and (
        ([IO.Path]::GetFileName($dstScriptsDir) -ieq 'Scripts') -or
        (Test-Path -LiteralPath (Join-Path $dstRoot 'VERSION')) -or
        (Test-Path -LiteralPath (Join-Path $dstRoot 'BackupManager.exe')) -or
        (Test-Path -LiteralPath (Join-Path $dstRoot 'Launcher')) -or
        (Test-Path -LiteralPath (Join-Path $dstRoot 'tests')) -or
        (Test-Path -LiteralPath (Join-Path $dstRoot '.git'))
    )
    if ($hasProjectLayout) {
        foreach ($rf in @('VERSION', 'CHANGELOG.md', 'README.md', 'LICENSE', '.gitignore', '.gitattributes')) {
            $sp = Join-Path $srcRoot $rf
            if (Test-Path -LiteralPath $sp) {
                try { [IO.File]::Copy($sp, (Join-Path $dstRoot $rf), $true) } catch {}
            }
        }
        $srcLauncher = Join-Path $srcRoot 'Launcher'
        if (Test-Path -LiteralPath $srcLauncher) {
            $dstLauncher = Join-Path $dstRoot 'Launcher'
            New-Item -ItemType Directory -Force $dstLauncher | Out-Null
            foreach ($lf in @(Get-ChildItem -LiteralPath $srcLauncher -Filter '*.cs' -File -ErrorAction SilentlyContinue)) {
                [IO.File]::Copy($lf.FullName, (Join-Path $dstLauncher $lf.Name), $true)
            }
        }
        $srcTests = Join-Path $srcRoot 'tests'
        if ((Test-Path -LiteralPath $srcTests) -and (Test-Path -LiteralPath (Join-Path $dstRoot 'tests'))) {
            $dstTests = Join-Path $dstRoot 'tests'
            foreach ($tf in @(Get-ChildItem -LiteralPath $srcTests -Filter '*.ps1' -File -ErrorAction SilentlyContinue)) {
                [IO.File]::Copy($tf.FullName, (Join-Path $dstTests $tf.Name), $true)
            }
        }
        $srcTasks = Join-Path $srcRoot 'tasks'
        $dstTasks = Join-Path $dstRoot 'tasks'
        if ((Test-Path -LiteralPath $srcTasks) -and (Test-Path -LiteralPath $dstTasks)) {
            foreach ($xf in @(Get-ChildItem -LiteralPath $srcTasks -Filter '*.xml' -File -ErrorAction SilentlyContinue)) {
                $dp = Join-Path $dstTasks $xf.Name
                if (-not (Test-Path -LiteralPath $dp) -or ((Get-FileHash -LiteralPath $xf.FullName -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $dp -Algorithm SHA256).Hash)) {
                    $tasksChanged = $true
                    try { [IO.File]::Copy($xf.FullName, $dp, $true) } catch {}
                }
            }
        }
    }

    return [pscustomobject]@{
        changedFiles    = @($changed)
        addedFiles      = @($added)
        unchangedCount  = $unchanged
        vmHelperChanged = (($changed + $added) -contains 'VM-Helper.ps1')
        tasksChanged    = $tasksChanged
    }
}

function Sync-ProgramExecutables([string]$dir) {
    $rebuilt = @()
    $buildScript = Join-Path $dir 'Build-Exe.ps1'
    if (-not (Test-Path -LiteralPath $buildScript)) { return @() }
    $parent = Split-Path -Path $dir -Parent
    $launcherDir = @(
        $(if ($parent) { Join-Path $parent 'Launcher' } else { '' }),
        (Join-Path $dir 'Launcher')
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    if (-not $launcherDir) { return @() }

    # Пересобираем единый BackupManager.exe (GUI-лаунчер + служба Windows)
    $guiTargets = @((Join-Path $dir 'BackupManager.exe'), $(if ($parent) { Join-Path $parent 'BackupManager.exe' } else { '' })) |
        Where-Object { $_ -and (Test-Path -LiteralPath $_) }
    if ($guiTargets.Count -gt 0 -and (Test-Path -LiteralPath (Join-Path $launcherDir 'BackupManagerLauncher.cs'))) {
        $tmpExe = Join-Path ([IO.Path]::GetTempPath()) ("BackupManager-upd-" + [guid]::NewGuid().ToString('N') + '.exe')
        try {
            & $buildScript -OutFile $tmpExe | Out-Null
            if (Test-Path -LiteralPath $tmpExe) {
                foreach ($gt in $guiTargets) {
                    try {
                        [IO.File]::Copy($tmpExe, $gt, $true)
                        $rebuilt += ([IO.Path]::GetFileName($gt))
                    } catch {
                        Write-UpdateLog "Не удалось заменить $gt (файл занят работающей службой — обновите через BackupManager-Setup.exe от имени администратора): $($_.Exception.Message)" $dir
                    }
                }
            }
        } catch {
            Write-UpdateLog "Не удалось пересобрать BackupManager.exe: $($_.Exception.Message)" $dir
        } finally {
            if (Test-Path -LiteralPath $tmpExe) { Remove-Item -LiteralPath $tmpExe -Force -ErrorAction SilentlyContinue }
        }
    }
    return @($rebuilt | Select-Object -Unique)
}

function Sync-GitCacheRepo([string]$dir, $cfg) {
    $cacheDir = Join-Path (Join-Path $dir '_update_cache') 'repo'
    $remoteUrl = "https://github.com/$($cfg.repo).git"
    $branch = [string]$cfg.branch
    if (-not (Test-Path -LiteralPath (Join-Path $cacheDir '.git'))) {
        if (Test-Path -LiteralPath $cacheDir) { Remove-Item -LiteralPath $cacheDir -Recurse -Force }
        New-Item -ItemType Directory -Force (Split-Path -Path $cacheDir -Parent) | Out-Null
        $r = Invoke-GitCommand $dir @('clone', '--depth', '1', '--branch', $branch, $remoteUrl, $cacheDir) 90000
        if ($r.ExitCode -ne 0) {
            throw "Не удалось клонировать репозиторий через Git ($($cfg.repo)): $($r.StdErr.Trim())"
        }
    } else {
        $null = Invoke-GitCommand $cacheDir @('remote', 'set-url', 'origin', $remoteUrl) 15000
        $r = Invoke-GitCommand $cacheDir @('fetch', '--depth', '1', 'origin', $branch) 90000
        if ($r.ExitCode -ne 0) {
            throw "Не удалось получить обновления через Git ($($cfg.repo)): $($r.StdErr.Trim())"
        }
        $r2 = Invoke-GitCommand $cacheDir @('reset', '--hard', "origin/$branch") 30000
        if ($r2.ExitCode -ne 0) {
            throw "Не удалось переключить локальный кэш Git на origin/${branch}: $($r2.StdErr.Trim())"
        }
    }
    return $cacheDir
}

function Get-RemoteUpdateInfo([string]$dir, $cfg, $local) {
    $mode = Resolve-UpdateMode $cfg $dir
    $branch = [string]$cfg.branch
    $repo = [string]$cfg.repo
    $remoteVer = ''
    $remoteDate = ''
    $remoteCommit = ''
    $commitMsg = ''
    $commitDate = ''
    $changelog = ''
    $commits = @()

    if ($mode -eq 'git') {
        $workRepo = if ($local.repoRoot) { $local.repoRoot } else { Sync-GitCacheRepo $dir $cfg }
        if ($local.repoRoot) {
            $rf = Invoke-GitCommand $workRepo @('fetch', 'origin', $branch) 90000
            if ($rf.ExitCode -ne 0) { throw "git fetch не удался: $($rf.StdErr.Trim())" }
        }
        $refName = "origin/$branch"
        $rc = Invoke-GitCommand $workRepo @('rev-parse', $refName) 15000
        if ($rc.ExitCode -ne 0) { throw "Ветка $refName не найдена в репозитории." }
        $remoteCommit = $rc.StdOut.Trim()

        $rv = Invoke-GitCommand $workRepo @('show', "${refName}:Scripts/version.json") 15000
        if ($rv.ExitCode -eq 0 -and $rv.StdOut.Trim()) {
            $vj = ($rv.StdOut -replace '^\uFEFF', '') | ConvertFrom-Json
            $remoteVer = [string]$vj.version
            $remoteDate = [string]$vj.date
        } else {
            $rv2 = Invoke-GitCommand $workRepo @('show', "${refName}:VERSION") 15000
            if ($rv2.ExitCode -eq 0) { $remoteVer = $rv2.StdOut.Trim() }
        }
        $ri = Invoke-GitCommand $workRepo @('log', '-1', '--format=%s|%cI', $refName) 15000
        if ($ri.ExitCode -eq 0 -and $ri.StdOut.Trim()) {
            $parts = $ri.StdOut.Trim() -split '\|', 2
            $commitMsg = $parts[0]
            if ($parts.Count -gt 1) { $commitDate = $parts[1] }
        }
        if ($local.repoRoot -and $local.commit) {
            $rl = Invoke-GitCommand $workRepo @('log', "$($local.commit)..$refName", '--oneline', '-n', '15') 15000
            if ($rl.ExitCode -eq 0 -and $rl.StdOut.Trim()) {
                $commits = @($rl.StdOut.Trim() -split '\r?\n' | Where-Object { $_ })
            }
        }
        $rcl = Invoke-GitCommand $workRepo @('show', "${refName}:CHANGELOG.md") 15000
        if ($rcl.ExitCode -eq 0) { $changelog = ($rcl.StdOut -split '\r?\n' | Select-Object -First 45) -join "`r`n" }
    } else {
        $verUrl = "https://api.github.com/repos/$repo/contents/Scripts/version.json?ref=$branch"
        $vObj = Invoke-GitHubApi $verUrl $cfg.token
        $vRaw = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(($vObj.content -replace '\s', ''))) -replace '^\uFEFF', ''
        $vj = $vRaw | ConvertFrom-Json
        $remoteVer = [string]$vj.version
        $remoteDate = [string]$vj.date

        $cUrl = "https://api.github.com/repos/$repo/commits/$branch"
        $cObj = Invoke-GitHubApi $cUrl $cfg.token
        $remoteCommit = [string]$cObj.sha
        $commitMsg = (($cObj.commit.message + '') -split '\r?\n')[0]
        $commitDate = [string]$cObj.commit.committer.date

        try {
            $clUrl = "https://api.github.com/repos/$repo/contents/CHANGELOG.md?ref=$branch"
            $clObj = Invoke-GitHubApi $clUrl $cfg.token
            $clRaw = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(($clObj.content -replace '\s', ''))) -replace '^\uFEFF', ''
            $changelog = ($clRaw -split '\r?\n' | Select-Object -First 45) -join "`r`n"
        } catch {}
    }

    if (-not $remoteVer) { $remoteVer = '0.0.0' }
    $cmp = Compare-SemVer $remoteVer $local.version
    $updateAvailable = ($cmp -gt 0) -or ($cmp -eq 0 -and $remoteCommit -and $local.commit -and ($remoteCommit -ne $local.commit))
    $shortRemote = if ($remoteCommit.Length -ge 7) { $remoteCommit.Substring(0, 7) } else { $remoteCommit }
    $reason = if ($cmp -gt 0) { "Доступна новая версия v$remoteVer (сейчас v$($local.version))" }
              elseif ($updateAvailable) { "В ветке $branch есть новые коммиты ($shortRemote)" }
              else { "Установлена актуальная версия v$($local.version)" }

    return [pscustomobject]@{
        ok              = $true
        action          = 'check'
        mode            = $mode
        repo            = $repo
        branch          = $branch
        localVersion    = $local.version
        localCommit     = $local.shortCommit
        remoteVersion   = $remoteVer
        remoteDate      = $remoteDate
        remoteCommit    = $remoteCommit
        shortCommit     = $shortRemote
        commitMessage   = $commitMsg
        commitDate      = $commitDate
        commits         = @($commits)
        changelog       = $changelog
        updateAvailable = $updateAvailable
        message         = $reason
    }
}

function Invoke-ApplyUpdate([string]$dir, $cfg, $local, [switch]$ForceApply) {
    if (-not $ForceApply -and (Test-BackupBusy $dir)) {
        throw 'Сейчас выполняется или стоит на паузе бэкап. Дождитесь завершения бэкапа перед обновлением.'
    }

    $check = Get-RemoteUpdateInfo $dir $cfg $local
    if (-not $check.updateAvailable -and -not $ForceApply) {
        return [pscustomobject]@{
            ok              = $true
            action          = 'apply'
            updated         = $false
            fromVersion     = $local.version
            toVersion       = $local.version
            commit          = $local.shortCommit
            snapshot        = ''
            changedFiles    = @()
            addedFiles      = @()
            vmHelperChanged = $false
            tasksChanged    = $false
            message         = $check.message
        }
    }

    $mode = $check.mode
    $tmpRoot = Join-Path ([IO.Path]::GetTempPath()) ("BackupManager-Update-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force $tmpRoot | Out-Null

    try {
        $srcScripts = ''
        if ($mode -eq 'git') {
            if ($local.repoRoot) {
                $archiveZip = Join-Path $tmpRoot 'bundle.zip'
                $ra = Invoke-GitCommand $local.repoRoot @('archive', '--format=zip', "--output=$archiveZip", "origin/$($cfg.branch)") 60000
                if ($ra.ExitCode -ne 0) { throw "Не удалось выгрузить архив из git: $($ra.StdErr.Trim())" }
                $extractDir = Join-Path $tmpRoot 'src'
                Expand-ZipSafe $archiveZip $extractDir
                $srcScripts = Join-Path $extractDir 'Scripts'
            } else {
                $cacheRepo = Sync-GitCacheRepo $dir $cfg
                $srcScripts = Join-Path $cacheRepo 'Scripts'
            }
        } else {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $zipUrl = "https://api.github.com/repos/$($cfg.repo)/zipball/$($cfg.branch)"
            $zipPath = Join-Path $tmpRoot 'repo.zip'
            $headers = @{
                'User-Agent' = 'BackupManager-Updater/1.1'
                'Accept'     = 'application/vnd.github+json'
            }
            if ($cfg.token -and $cfg.token.Trim()) { $headers['Authorization'] = "Bearer $($cfg.token.Trim())" }
            try {
                Invoke-WebRequest -Uri $zipUrl -Headers $headers -OutFile $zipPath -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
            } catch {
                $sc = 0
                try { $sc = [int]$_.Exception.Response.StatusCode.value__ } catch {}
                if ($sc -eq 401 -or $sc -eq 403 -or $sc -eq 404) {
                    throw "Не удалось скачать архив с GitHub (HTTP $sc). Проверьте имя репозитория, ветку и токен (Contents: Read-only)."
                }
                throw "Ошибка скачивания архива с GitHub: $($_.Exception.Message)"
            }
            $extractDir = Join-Path $tmpRoot 'src'
            Expand-ZipSafe $zipPath $extractDir
            $topDir = Get-ChildItem -LiteralPath $extractDir -Directory | Select-Object -First 1
            if (-not $topDir) { throw 'Скачанный архив GitHub пуст.' }
            $srcScripts = Join-Path $topDir.FullName 'Scripts'
        }

        # 1. Предварительная проверка синтаксиса всех .ps1 и .json до изменения рабочих файлов
        $null = Test-IncomingBundle $srcScripts

        # 2. В режиме локального git-репозитория проверяем, нет ли несохранённых правок в коде
        $savedProtected = @{}
        if ($mode -eq 'git' -and $local.repoRoot) {
            $st = Invoke-GitCommand $local.repoRoot @('status', '--porcelain') 15000
            $dirtyCode = @()
            $dirtyProtected = @()
            foreach ($line in @($st.StdOut -split '\r?\n' | Where-Object { $_ -and $_.Length -ge 4 })) {
                $relPath = $line.Substring(3).Trim().Trim('"')
                if ($relPath -like 'Scripts/*' -and (Test-ProtectedUpdateFile $relPath)) {
                    $dirtyProtected += $relPath
                } elseif (-not $line.StartsWith('??')) {
                    $dirtyCode += $relPath
                }
            }
            if ($dirtyCode.Count -gt 0 -and -not $ForceApply) {
                throw ("В локальном репозитории есть несохранённые изменения в коде ({0}). Сохраните их или используйте принудительное обновление." -f ($dirtyCode -join ', '))
            }
            # Сохраняем пользовательские конфиги перед обновлением ветки Git
            foreach ($rel in $dirtyProtected) {
                $full = Join-Path $local.repoRoot ($rel -replace '/', '\')
                if (Test-Path -LiteralPath $full) { $savedProtected[$full] = [IO.File]::ReadAllBytes($full) }
            }
        }

        # 3. Локальный снимок текущей версии для отката
        $snapName = New-UpdateSnapshot $dir $local.version $local.commit

        # 4. Применение обновления
        $copyInfo = $null
        if ($mode -eq 'git' -and $local.repoRoot) {
            $diffFiles = @()
            $rd = Invoke-GitCommand $local.repoRoot @('diff', '--name-only', 'HEAD', "origin/$($cfg.branch)") 15000
            if ($rd.ExitCode -eq 0 -and $rd.StdOut.Trim()) {
                $diffFiles = @($rd.StdOut.Trim() -split '\r?\n' | Where-Object { $_ })
            }
            $repoNorm = [IO.Path]::GetFullPath($local.repoRoot).TrimEnd('\')
            try {
                if ($savedProtected.Count -gt 0) {
                    $relToReset = @($savedProtected.Keys | ForEach-Object { $_.Substring($repoNorm.Length + 1) -replace '\\', '/' })
                    $null = Invoke-GitCommand $local.repoRoot (@('checkout', '--') + $relToReset) 15000
                }
                if ($ForceApply) {
                    $rm = Invoke-GitCommand $local.repoRoot @('reset', '--hard', "origin/$($cfg.branch)") 30000
                } else {
                    $rm = Invoke-GitCommand $local.repoRoot @('merge', '--ff-only', "origin/$($cfg.branch)") 30000
                }
                if ($rm.ExitCode -ne 0) {
                    throw "Не удалось обновить ветку Git: $($rm.StdErr.Trim()) $($rm.StdOut.Trim())"
                }
            } finally {
                foreach ($kv in $savedProtected.GetEnumerator()) {
                    [IO.File]::WriteAllBytes($kv.Key, $kv.Value)
                }
            }
            $copyInfo = [pscustomobject]@{
                changedFiles    = $(if ($diffFiles.Count) { $diffFiles } else { @('git:' + $check.shortCommit) })
                addedFiles      = @()
                unchangedCount  = 0
                vmHelperChanged = [bool]($diffFiles | Where-Object { $_ -like '*VM-Helper.ps1' })
                tasksChanged    = [bool]($diffFiles | Where-Object { $_ -like 'tasks/*.xml' })
            }
        } else {
            $copyInfo = Copy-ProgramFiles $srcScripts $dir
        }

        # 5. Автоматически пересобираем BackupManager.exe / BackupManagerService.exe, чтобы EXE и скрипты всегда совпадали
        $rebuiltExes = @(Sync-ProgramExecutables $dir)
        if ($rebuiltExes.Count -gt 0) {
            $copyInfo.changedFiles = @($copyInfo.changedFiles) + @($rebuiltExes)
        }

        Save-UpdateState @{
            version   = $check.remoteVersion
            commit    = $check.remoteCommit
            updatedAt = (Get-Date).ToString('o')
            snapshot  = $snapName
            mode      = $mode
        } $dir

        $exeNote = if ($rebuiltExes.Count -gt 0) { " Обновлены EXE: $($rebuiltExes -join ', ')." } else { '' }
        $msg = "Обновлено: v$($local.version) -> v$($check.remoteVersion) ($($check.shortCommit)).$exeNote Снимок для отката: $snapName"
        Write-UpdateLog $msg $dir
        if ($cfg.notifyTelegram -and (Test-Path -LiteralPath (Join-Path $dir 'Telegram.ps1'))) {
            try {
                . (Join-Path $dir 'Telegram.ps1')
                Send-Telegram "⬆️ <b>$env:COMPUTERNAME</b>: BackupManager обновлён до <b>v$($check.remoteVersion)</b> ($($check.shortCommit))" | Out-Null
            } catch {}
        }

        return [pscustomobject]@{
            ok              = $true
            action          = 'apply'
            updated         = $true
            fromVersion     = $local.version
            toVersion       = $check.remoteVersion
            commit          = $check.shortCommit
            snapshot        = $snapName
            changedFiles    = @($copyInfo.changedFiles)
            addedFiles      = @($copyInfo.addedFiles)
            vmHelperChanged = [bool]$copyInfo.vmHelperChanged
            tasksChanged    = [bool]$copyInfo.tasksChanged
            message         = $msg
        }
    } finally {
        if (Test-Path -LiteralPath $tmpRoot) { Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Invoke-RollbackUpdate([string]$dir, [string]$snapshotName, $local, [switch]$ForceRollback) {
    if (-not $ForceRollback -and (Test-BackupBusy $dir)) {
        throw 'Сейчас выполняется бэкап. Дождитесь его завершения перед откатом версии.'
    }
    $snaps = @(Get-UpdateSnapshots $dir)
    if (-not $snaps.Count) { throw 'Нет сохранённых снимков в Scripts\_backups\ для отката.' }
    $chosen = if ($snapshotName) { $snapshotName } else { $snaps[0].name }
    if ($chosen -match '[\\/:*?"<>|]' -or $chosen -like '*..*') { throw "Недопустимое имя снимка: $chosen" }
    $snapDir = Join-Path (Join-Path $dir '_backups') $chosen
    if (-not (Test-Path -LiteralPath $snapDir)) { throw "Снимок не найден: $chosen" }

    $null = Test-IncomingBundle $snapDir -RelaxRequired
    $preSnap = New-UpdateSnapshot $dir $local.version $local.commit 'pre-rollback'
    $copyInfo = Copy-ProgramFiles $snapDir $dir

    $newLocal = Get-LocalVersionInfo $dir
    $snapMeta = $snaps | Where-Object { $_.name -eq $chosen } | Select-Object -First 1
    Save-UpdateState @{
        version      = $newLocal.version
        commit       = $(if ($snapMeta -and $snapMeta.commit) { $snapMeta.commit } else { '' })
        updatedAt    = (Get-Date).ToString('o')
        rolledBackTo = $chosen
        snapshot     = $preSnap
    } $dir

    $msg = "Выполнен откат с v$($local.version) на снимок $chosen (v$($newLocal.version)). Предыдущее состояние сохранено в $preSnap."
    Write-UpdateLog $msg $dir
    return [pscustomobject]@{
        ok           = $true
        action       = 'rollback'
        fromVersion  = $local.version
        toVersion    = $newLocal.version
        snapshot     = $chosen
        preSnapshot  = $preSnap
        changedFiles = @($copyInfo.changedFiles)
        message      = $msg
    }
}

# --- Точка входа CLI (не выполняется при dot-sourcing из Backup-Settings.ps1) ---
if ($MyInvocation.InvocationName -ne '.' -and -not $LibraryOnly) {
    $result = $null
    try {
        $cfg = Get-UpdateConfig $script:UpdaterDir
        $local = Get-LocalVersionInfo $script:UpdaterDir
        if ($Apply) {
            $result = Invoke-ApplyUpdate $script:UpdaterDir $cfg $local -ForceApply:$Force
        } elseif ($Rollback) {
            $result = Invoke-RollbackUpdate $script:UpdaterDir $Snapshot $local -ForceRollback:$Force
        } elseif ($Check) {
            $result = Get-RemoteUpdateInfo $script:UpdaterDir $cfg $local
        } else {
            $result = [pscustomobject]@{
                ok        = $true
                action    = 'status'
                mode      = (Resolve-UpdateMode $cfg $script:UpdaterDir)
                repo      = $cfg.repo
                branch    = $cfg.branch
                local     = $local
                snapshots = @(Get-UpdateSnapshots $script:UpdaterDir)
                gitFound  = [bool](Get-GitExe)
            }
        }
    } catch {
        $errText = $_.Exception.Message
        Write-UpdateLog "ОШИБКА: $errText"
        $result = [pscustomobject]@{
            ok      = $false
            action  = $(if ($Apply) { 'apply' } elseif ($Rollback) { 'rollback' } elseif ($Check) { 'check' } else { 'status' })
            message = $errText
        }
    }

    $jsonText = $result | ConvertTo-Json -Depth 6
    if ($ResultFile) {
        [IO.File]::WriteAllText($ResultFile, $jsonText, (New-Object Text.UTF8Encoding $false))
    }
    if ($Json) {
        Write-Output $jsonText
    } else {
        if ($result.ok) {
            if ($result.action -eq 'status') {
                Write-Host ("BackupManager v{0} ({1}, режим: {2}, репо: {3} [{4}])" -f $result.local.version, $result.local.installType, $result.mode, $result.repo, $result.branch)
                Write-Host ("Снимков для отката: {0}" -f $result.snapshots.Count)
            } else {
                Write-Host $result.message -ForegroundColor Green
            }
        } else {
            Write-Host ("ОШИБКА: {0}" -f $result.message) -ForegroundColor Red
        }
    }
    if (-not $result.ok) { exit 1 }
}
