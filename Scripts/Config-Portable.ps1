# AES-256-CBC + HMAC-SHA256 (PBKDF2 100 000 итераций) шифрование файлов и экспорт/импорт всей конфигурации
# Backup Manager (.bmbundle) для переноса на другой ПК. Использует только встроенный .NET Framework 4.x.

param([switch]$LibraryOnly)

$script:CryptoMagic = [Text.Encoding]::ASCII.GetBytes('BMENC1')   # 6 байт заголовок формата

function Derive-AesHmacKeys([string]$Passphrase, [byte[]]$Salt) {
    $kdf = New-Object Security.Cryptography.Rfc2898DeriveBytes($Passphrase, $Salt, 100000, [Security.Cryptography.HashAlgorithmName]::SHA256)
    try {
        $raw = $kdf.GetBytes(64)   # 32 байта AES-256 + 32 байта HMAC-SHA256
        $encKey = New-Object byte[] 32
        $macKey = New-Object byte[] 32
        [Array]::Copy($raw, 0, $encKey, 0, 32)
        [Array]::Copy($raw, 32, $macKey, 0, 32)
        return [pscustomobject]@{ encKey = $encKey; macKey = $macKey }
    } finally {
        $kdf.Dispose()
    }
}

function Compare-BytesConstantTime([byte[]]$a, [byte[]]$b) {
    if ($null -eq $a -or $null -eq $b -or $a.Length -ne $b.Length) { return $false }
    $diff = 0
    for ($i = 0; $i -lt $a.Length; $i++) { $diff = $diff -bor ($a[$i] -bxor $b[$i]) }
    return ($diff -eq 0)
}

function Protect-FileAes256([string]$InputPath, [string]$OutputPath, [string]$Passphrase) {
    if (-not $Passphrase) { throw 'Пароль шифрования не может быть пустым.' }
    if (-not (Test-Path -LiteralPath $InputPath)) { throw "Входной файл не найден: $InputPath" }

    $rng  = [Security.Cryptography.RandomNumberGenerator]::Create()
    $salt = New-Object byte[] 16
    $iv   = New-Object byte[] 16
    $rng.GetBytes($salt); $rng.GetBytes($iv); $rng.Dispose()
    $keys = Derive-AesHmacKeys $Passphrase $salt

    $aes = [Security.Cryptography.Aes]::Create()
    $aes.KeySize = 256; $aes.Mode = [Security.Cryptography.CipherMode]::CBC; $aes.Padding = [Security.Cryptography.PaddingMode]::PKCS7
    $aes.Key = $keys.encKey; $aes.IV = $iv
    $hmac = New-Object Security.Cryptography.HMACSHA256(,$keys.macKey)

    $tmp = "$OutputPath.$([guid]::NewGuid()).tmp"
    try {
        # 1. Записываем заголовок + salt + iv + зашифрованный поток
        $outFs = [IO.File]::Open($tmp, [IO.FileMode]::Create, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        try {
            $outFs.Write($script:CryptoMagic, 0, $script:CryptoMagic.Length)
            $outFs.Write($salt, 0, 16)
            $outFs.Write($iv, 0, 16)
            $enc = $aes.CreateEncryptor()
            $cs  = New-Object Security.Cryptography.CryptoStream($outFs, $enc, [Security.Cryptography.CryptoStreamMode]::Write)
            $inFs = [IO.File]::OpenRead($InputPath)
            try { $inFs.CopyTo($cs); $cs.FlushFinalBlock() }
            finally { $inFs.Dispose(); $enc.Dispose() }

            # 2. Считаем HMAC-SHA256 по всему [magic + salt + iv + ciphertext] и дописываем в конец (32 байта)
            [void]$outFs.Seek(0, [IO.SeekOrigin]::Begin)
            $mac = $hmac.ComputeHash($outFs)
            [void]$outFs.Seek(0, [IO.SeekOrigin]::End)
            $outFs.Write($mac, 0, $mac.Length)
        } finally {
            $outFs.Dispose()
        }
        if (Test-Path -LiteralPath $OutputPath) { Remove-Item -LiteralPath $OutputPath -Force }
        [IO.File]::Move($tmp, $OutputPath)
    } finally {
        $aes.Dispose(); $hmac.Dispose()
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

function Unprotect-FileAes256([string]$InputPath, [string]$OutputPath, [string]$Passphrase) {
    if (-not $Passphrase) { throw 'Укажите пароль расшифровки.' }
    if (-not (Test-Path -LiteralPath $InputPath)) { throw "Файл не найден: $InputPath" }

    $fi = Get-Item -LiteralPath $InputPath
    if ($fi.Length -lt 70) { throw 'Файл повреждён или не является зашифрованным пакетом BMENC1.' }

    $inFs = [IO.File]::OpenRead($InputPath)
    try {
        $magic = New-Object byte[] 6
        $salt  = New-Object byte[] 16
        $iv    = New-Object byte[] 16
        [void]$inFs.Read($magic, 0, 6)
        if (-not (Compare-BytesConstantTime $magic $script:CryptoMagic)) { throw 'Неизвестный формат файла (ожидается BMENC1).' }
        [void]$inFs.Read($salt, 0, 16)
        [void]$inFs.Read($iv, 0, 16)

        $keys = Derive-AesHmacKeys $Passphrase $salt
        $payloadLen = [int64]$fi.Length - 32
        $storedMac  = New-Object byte[] 32
        [void]$inFs.Seek($payloadLen, [IO.SeekOrigin]::Begin)
        [void]$inFs.Read($storedMac, 0, 32)

        # Проверяем HMAC-SHA256 по всем байтам до подписи
        $hmac = New-Object Security.Cryptography.HMACSHA256(,$keys.macKey)
        try {
            [void]$inFs.Seek(0, [IO.SeekOrigin]::Begin)
            $buf = New-Object byte[] 65536
            $left = $payloadLen
            while ($left -gt 0) {
                $toRead = [int][Math]::Min([int64]$buf.Length, $left)
                $got = $inFs.Read($buf, 0, $toRead)
                if ($got -le 0) { break }
                [void]$hmac.TransformBlock($buf, 0, $got, $null, 0)
                $left -= $got
            }
            [void]$hmac.TransformFinalBlock((New-Object byte[] 0), 0, 0)
            if (-not (Compare-BytesConstantTime $hmac.Hash $storedMac)) {
                throw 'Неверный пароль или файл повреждён (ошибка проверки HMAC-SHA256).'
            }
        } finally { $hmac.Dispose() }

        # Расшифровка ciphertext (от байта 38 до payloadLen)
        $aes = [Security.Cryptography.Aes]::Create()
        $aes.KeySize = 256; $aes.Mode = [Security.Cryptography.CipherMode]::CBC; $aes.Padding = [Security.Cryptography.PaddingMode]::PKCS7
        $aes.Key = $keys.encKey; $aes.IV = $iv
        $tmp = "$OutputPath.$([guid]::NewGuid()).tmp"
        try {
            [void]$inFs.Seek(38, [IO.SeekOrigin]::Begin)
            $cipherLen = $payloadLen - 38
            $dec = $aes.CreateDecryptor()
            $outFs = [IO.File]::Create($tmp)
            try {
                $cs = New-Object Security.Cryptography.CryptoStream($outFs, $dec, [Security.Cryptography.CryptoStreamMode]::Write)
                $buf = New-Object byte[] 65536
                $left = $cipherLen
                while ($left -gt 0) {
                    $toRead = [int][Math]::Min([int64]$buf.Length, $left)
                    $got = $inFs.Read($buf, 0, $toRead)
                    if ($got -le 0) { break }
                    $cs.Write($buf, 0, $got)
                    $left -= $got
                }
                $cs.FlushFinalBlock()
            } finally { $outFs.Dispose(); $dec.Dispose() }
            if (Test-Path -LiteralPath $OutputPath) { Remove-Item -LiteralPath $OutputPath -Force }
            [IO.File]::Move($tmp, $OutputPath)
        } finally {
            $aes.Dispose()
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        }
    } finally {
        $inFs.Dispose()
    }
}

function Get-BackupEncryptionKey([string]$dir = $PSScriptRoot) {
    $path = Join-Path $dir 'backup-encryption.json'
    if (-not (Test-Path -LiteralPath $path)) { return '' }
    try {
        $raw = Get-Content -LiteralPath $path -Raw -Encoding utf8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if (-not $raw.keyEnc) { return '' }
        $sec = ConvertTo-SecureString -String ([string]$raw.keyEnc) -ErrorAction Stop
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
        try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
        finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    } catch { return '' }
}

function Save-BackupEncryptionKey([string]$keyText, [string]$hint = '', [string]$dir = $PSScriptRoot) {
    $path = Join-Path $dir 'backup-encryption.json'
    if (-not $keyText) {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
        return
    }
    $sec = ConvertTo-SecureString -String $keyText -AsPlainText -Force
    $enc = ConvertFrom-SecureString -SecureString $sec
    $obj = [ordered]@{ keyEnc = $enc; hint = $hint; updatedAt = (Get-Date).ToString('o'); scope = 'CurrentUser' }
    $tmp = "$path.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp, ($obj | ConvertTo-Json -Depth 3), (New-Object Text.UTF8Encoding $false))
        if (Test-Path -LiteralPath $path) {
            try { [IO.File]::Replace($tmp, $path, "$path.previous") }
            catch { [IO.File]::Copy($tmp, $path, $true) }
        } else { [IO.File]::Move($tmp, $path) }
    } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } }
}

function Export-BackupManagerProfile([string]$OutputFile, [string]$Passphrase = '', [string]$dir = $PSScriptRoot) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("bm-exp-" + [guid]::NewGuid().ToString('N'))
    $stage = Join-Path $tmp 'profile'
    New-Item -ItemType Directory -Force $stage | Out-Null

    try {
        $exported = @()
        # Основные конфигурации (всегда включаем)
        foreach ($f in @('backup-vms.json', 'autostart-vms.json', 'watchdog-vms.json', 'ups-config.json', 'docker-watchdog.json', 'service-config.json')) {
            $p = Join-Path $dir $f
            if (Test-Path -LiteralPath $p) { Copy-Item -LiteralPath $p -Destination (Join-Path $stage $f) -Force; $exported += $f }
        }
        # Секреты (telegram, update, NAS-пароль, ключ шифрования) включаем ТОЛЬКО при наличии пароля экспорта!
        if ($Passphrase) {
            foreach ($sf in @('telegram.json', 'update.json')) {
                $p = Join-Path $dir $sf
                if (Test-Path -LiteralPath $p) { Copy-Item -LiteralPath $p -Destination (Join-Path $stage $sf) -Force; $exported += $sf }
            }
            if (Get-Command Get-NasCredentials -ErrorAction SilentlyContinue) {
                $nc = Get-NasCredentials $dir
                if ($nc -and -not $nc.decryptError -and ($nc.username -or $nc.password)) {
                    $plainNas = [ordered]@{ host = $nc.host; username = $nc.username; password = $nc.password }
                    [IO.File]::WriteAllText((Join-Path $stage 'nas-credentials.portable.json'), ($plainNas | ConvertTo-Json -Depth 3), (New-Object Text.UTF8Encoding $false))
                    $exported += 'nas-credentials'
                }
            }
            $encKey = Get-BackupEncryptionKey $dir
            if ($encKey) {
                $plainKey = [ordered]@{ key = $encKey }
                [IO.File]::WriteAllText((Join-Path $stage 'backup-encryption.portable.json'), ($plainKey | ConvertTo-Json -Depth 3), (New-Object Text.UTF8Encoding $false))
                $exported += 'backup-encryption-key'
            }
        }
        $meta = [ordered]@{ exportedAt = (Get-Date).ToString('o'); computer = $env:COMPUTERNAME; encrypted = [bool]$Passphrase; items = @($exported) }
        [IO.File]::WriteAllText((Join-Path $stage 'profile-meta.json'), ($meta | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding $false))

        $zipPath = Join-Path $tmp 'profile.zip'
        [IO.Compression.ZipFile]::CreateFromDirectory($stage, $zipPath)
        if ($Passphrase) {
            Protect-FileAes256 $zipPath $OutputFile $Passphrase
        } else {
            Copy-Item -LiteralPath $zipPath -Destination $OutputFile -Force
        }
        return [pscustomobject]@{ ok = $true; file = $OutputFile; encrypted = [bool]$Passphrase; items = @($exported); message = "Профиль экспортирован ($($exported.Count) конфигов)$(if ($Passphrase) {' [зашифровано AES-256]'} else {' [без секретов]'}): $OutputFile" }
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Import-BackupManagerProfile([string]$InputFile, [string]$Passphrase = '', [string]$dir = $PSScriptRoot) {
    if (-not (Test-Path -LiteralPath $InputFile)) { throw "Файл профиля не найден: $InputFile" }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("bm-imp-" + [guid]::NewGuid().ToString('N'))
    $ext = Join-Path $tmp 'extracted'
    New-Item -ItemType Directory -Force $ext | Out-Null

    try {
        # Автоопределение: зашифрован (BMENC1) или обычный ZIP
        $hdr = New-Object byte[] 6
        $fs = [IO.File]::OpenRead($InputFile)
        try { [void]$fs.Read($hdr, 0, 6) } finally { $fs.Dispose() }
        $isEnc = Compare-BytesConstantTime $hdr $script:CryptoMagic

        $zipToRead = $InputFile
        if ($isEnc) {
            if (-not $Passphrase) { throw 'Этот файл профиля зашифрован (AES-256) — введите пароль для импорта.' }
            $zipToRead = Join-Path $tmp 'decrypted.zip'
            Unprotect-FileAes256 $InputFile $zipToRead $Passphrase
        }

        # Безопасная распаковка с проверкой пути
        $archive = [IO.Compression.ZipFile]::OpenRead($zipToRead)
        $extFull = [IO.Path]::GetFullPath($ext) + [IO.Path]::DirectorySeparatorChar
        try {
            foreach ($entry in $archive.Entries) {
                if (-not $entry.Name) { continue }
                $tp = [IO.Path]::GetFullPath((Join-Path $ext $entry.FullName))
                if (-not $tp.StartsWith($extFull, [StringComparison]::OrdinalIgnoreCase)) { throw "Небезопасный путь в архиве: $($entry.FullName)" }
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $tp, $true)
            }
        } finally { $archive.Dispose() }

        # Резервная копия текущих конфигов перед импортом
        $preBak = Join-Path (Join-Path $dir '_backups') ("pre-import-" + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        New-Item -ItemType Directory -Force $preBak | Out-Null
        foreach ($cf in @('backup-vms.json', 'autostart-vms.json', 'watchdog-vms.json', 'ups-config.json', 'docker-watchdog.json', 'service-config.json', 'telegram.json', 'update.json', 'nas-credentials.json')) {
            $cp = Join-Path $dir $cf
            if (Test-Path -LiteralPath $cp) { Copy-Item -LiteralPath $cp -Destination (Join-Path $preBak $cf) -Force }
        }

        $restored = @()
        foreach ($f in @('backup-vms.json', 'autostart-vms.json', 'watchdog-vms.json', 'ups-config.json', 'docker-watchdog.json', 'service-config.json', 'telegram.json', 'update.json')) {
            $sp = Join-Path $ext $f
            if (Test-Path -LiteralPath $sp) {
                $null = (Get-Content -LiteralPath $sp -Raw -Encoding utf8 -ErrorAction Stop) | ConvertFrom-Json -ErrorAction Stop
                Copy-Item -LiteralPath $sp -Destination (Join-Path $dir $f) -Force
                $restored += $f
            }
        }
        # Перешифровываем NAS-пароль и ключ шифрования под DPAPI текущего ПК/пользователя
        $nasPort = Join-Path $ext 'nas-credentials.portable.json'
        if ((Test-Path -LiteralPath $nasPort) -and (Get-Command Save-NasCredentials -ErrorAction SilentlyContinue)) {
            $np = Get-Content -LiteralPath $nasPort -Raw -Encoding utf8 | ConvertFrom-Json
            Save-NasCredentials ([string]$np.host) ([string]$np.username) ([string]$np.password) $dir
            $restored += 'nas-credentials (DPAPI)'
        }
        $keyPort = Join-Path $ext 'backup-encryption.portable.json'
        if (Test-Path -LiteralPath $keyPort) {
            $kp = Get-Content -LiteralPath $keyPort -Raw -Encoding utf8 | ConvertFrom-Json
            if ($kp.key) { Save-BackupEncryptionKey ([string]$kp.key) '' $dir; $restored += 'backup-encryption-key (DPAPI)' }
        }
        return [pscustomobject]@{ ok = $true; restored = @($restored); backupDir = $preBak; message = "Импортировано $($restored.Count) конфигов. Предыдущие сохранены в $([IO.Path]::GetFileName($preBak))." }
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
