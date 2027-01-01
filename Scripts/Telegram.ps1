# Общие функции работы с Telegram Bot API.
# Настройки (токен и один или несколько chat_id) хранятся в telegram.json рядом со скриптом.
# Поддерживаются:
#   - старый формат: { "token": "...", "chat_id": "12345" }
#   - список ID:     { "token": "...", "chat_ids": ["12345", "-10098765"] }
#   - расширенный:   { "token": "...", "apiBase": "https://api.telegram.org", "recipients": [ { "id": "12345", "name": "Личный", "enabled": true } ] }

function Escape-TelegramHtml([string]$Text) {
    if ($null -eq $Text) { return '' }
    return ($Text -replace '&', '&amp;' -replace '<', '&lt;' -replace '>', '&gt;')
}

function Get-TelegramConfig([string]$dir = $PSScriptRoot) {
    $cfgPath = Join-Path $dir 'telegram.json'
    $res = [pscustomobject]@{
        token         = ''
        apiBase       = 'https://api.telegram.org'
        recipients    = @()
        activeChatIds = @()
    }
    if (-not (Test-Path -LiteralPath $cfgPath)) { return $res }
    try {
        $raw = Get-Content -LiteralPath $cfgPath -Raw -Encoding utf8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    } catch { return $res }

    if ($raw.token) { $res.token = ([string]$raw.token).Trim() }
    if ($raw.apiBase -and -not [string]::IsNullOrWhiteSpace([string]$raw.apiBase)) {
        $res.apiBase = ([string]$raw.apiBase).Trim().TrimEnd('/')
    }

    $seen = @{}
    $list = @()
    if ($raw.recipients) {
        foreach ($r in @($raw.recipients | Where-Object { $_ })) {
            $id = ([string]$r.id).Trim()
            if (-not $id -or $seen.ContainsKey($id)) { continue }
            $seen[$id] = $true
            $enabled = if ($null -ne $r.PSObject.Properties['enabled']) { [bool]$r.enabled } else { $true }
            $name = if ($null -ne $r.PSObject.Properties['name']) { ([string]$r.name).Trim() } else { '' }
            $list += [pscustomobject]@{ id = $id; name = $name; enabled = $enabled }
        }
    }
    if ($raw.chat_ids) {
        foreach ($cid in @($raw.chat_ids | Where-Object { $_ })) {
            $id = ([string]$cid).Trim()
            if (-not $id -or $seen.ContainsKey($id)) { continue }
            $seen[$id] = $true
            $list += [pscustomobject]@{ id = $id; name = ''; enabled = $true }
        }
    }
    if ($raw.chat_id) {
        foreach ($cid in (([string]$raw.chat_id) -split '[,;\s]+' | Where-Object { $_ })) {
            $id = $cid.Trim()
            if (-not $id -or $seen.ContainsKey($id)) { continue }
            $seen[$id] = $true
            $list += [pscustomobject]@{ id = $id; name = ''; enabled = $true }
        }
    }

    $res.recipients = @($list)
    $res.activeChatIds = @($list | Where-Object { $_.enabled } | ForEach-Object { $_.id })
    return $res
}

function Save-TelegramConfig($cfg, [string]$dir = $PSScriptRoot) {
    $cfgPath = Join-Path $dir 'telegram.json'
    $apiBase = if ($cfg.apiBase -and -not [string]::IsNullOrWhiteSpace([string]$cfg.apiBase)) { ([string]$cfg.apiBase).Trim().TrimEnd('/') } else { 'https://api.telegram.org' }
    $cleanRecips = @()
    $seen = @{}
    foreach ($r in @($cfg.recipients | Where-Object { $_ })) {
        $id = ([string]$r.id).Trim()
        if (-not $id -or $seen.ContainsKey($id)) { continue }
        $seen[$id] = $true
        $cleanRecips += [ordered]@{
            id      = $id
            name    = ([string]$r.name).Trim()
            enabled = [bool]$r.enabled
        }
    }
    $activeIds = @($cleanRecips | Where-Object { $_.enabled } | ForEach-Object { $_.id })
    $obj = [ordered]@{
        token      = ([string]$cfg.token).Trim()
        apiBase    = $apiBase
        chat_id    = $(if ($activeIds.Count -gt 0) { $activeIds[0] } else { '' })
        chat_ids   = @($activeIds)
        recipients = @($cleanRecips)
    }
    $tmp = "$cfgPath.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp, ($obj | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding $false))
        if (Test-Path -LiteralPath $cfgPath) {
            try { [IO.File]::Replace($tmp, $cfgPath, "$cfgPath.previous") }
            catch { [IO.File]::Copy($tmp, $cfgPath, $true) }
        } else { [IO.File]::Move($tmp, $cfgPath) }
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

function Send-Telegram(
    [string]$Text,
    [int]$Retries = 5,
    [int]$RetryDelaySeconds = 30,
    [int]$TimeoutSec = 20,
    [string]$TokenOverride = '',
    [string[]]$ChatIdsOverride = @(),
    [string]$ApiBaseOverride = '',
    [switch]$Detailed,
    [switch]$Silent,
    [switch]$Urgent
) {
    $cfg = Get-TelegramConfig $PSScriptRoot
    $token = if ($TokenOverride) { $TokenOverride.Trim() } else { $cfg.token }
    $apiBase = if ($ApiBaseOverride) { $ApiBaseOverride.Trim().TrimEnd('/') } else { $cfg.apiBase }
    $chatIds = if ($ChatIdsOverride -and @($ChatIdsOverride).Count -gt 0) {
        @($ChatIdsOverride | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ } | Select-Object -Unique)
    } else {
        @($cfg.activeChatIds)
    }

    if (-not $token -or -not $chatIds.Count) {
        if ($Detailed) { return @([pscustomobject]@{ chat_id = ''; ok = $false; error = 'Не задан токен бота или нет активных Chat ID' }) }
        return $false
    }

    $msgText = $Text
    $truncated = $false
    if ($msgText.Length -gt 4000) {
        $msgText = $msgText.Substring(0, 3950) + "`n... (сообщение обрезано)"
        $truncated = $true
    }

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $uri = "$apiBase/bot$token/sendMessage"
    $maxTries = [Math]::Max(1, $Retries)
    $results = @()

    # Тихие часы: штатные отчёты отправляем без звука (disable_notification=true), но ошибки/ИБП всегда со звуком
    $isQuiet = [bool]$Silent
    if (-not $isQuiet -and -not $Urgent) {
        $isAlertText = ($msgText -match '❌|🔴|⚡|⚠️|ОШИБКА|ИБП')
        if (-not $isAlertText) {
            if (-not (Get-Command Test-QuietHoursActive -ErrorAction SilentlyContinue)) {
                $scFile = Join-Path $PSScriptRoot 'Schedule-Common.ps1'
                if (Test-Path -LiteralPath $scFile) { try { . $scFile } catch {} }
            }
            if (Get-Command Test-QuietHoursActive -ErrorAction SilentlyContinue) {
                try { $isQuiet = Test-QuietHoursActive $PSScriptRoot } catch {}
            }
        }
    }

    foreach ($cid in $chatIds) {
        $sent = $false
        $lastErr = ''
        $useHtml = -not $truncated
        for ($i = 1; $i -le $maxTries; $i++) {
            $payload = if ($useHtml) { @{ chat_id = $cid; text = $msgText; parse_mode = 'HTML' } } else { @{ chat_id = $cid; text = $msgText } }
            if ($isQuiet) { $payload['disable_notification'] = $true }
            $body = $payload | ConvertTo-Json -Compress
            try {
                Invoke-RestMethod -Uri $uri -Method Post -ContentType 'application/json; charset=utf-8' `
                    -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec $TimeoutSec -ErrorAction Stop | Out-Null
                $sent = $true
                break
            } catch {
                $statusCode = 0
                try { $statusCode = [int]$_.Exception.Response.StatusCode.value__ } catch {}
                $lastErr = $_.Exception.Message
                # Если HTML-разметка сломана неэкранированными < >, сразу пробуем отправить обычным текстом
                if ($statusCode -eq 400 -and $useHtml) {
                    $useHtml = $false
                    $plainPayload = @{ chat_id = $cid; text = ($msgText -replace '</?(?:b|i|u|s|code|pre|a[^>]*)>', '') }
                    if ($isQuiet) { $plainPayload['disable_notification'] = $true }
                    $plainBody = $plainPayload | ConvertTo-Json -Compress
                    try {
                        Invoke-RestMethod -Uri $uri -Method Post -ContentType 'application/json; charset=utf-8' `
                            -Body ([Text.Encoding]::UTF8.GetBytes($plainBody)) -TimeoutSec $TimeoutSec -ErrorAction Stop | Out-Null
                        $sent = $true
                        break
                    } catch {
                        $lastErr = $_.Exception.Message
                    }
                    break
                }
                # Постоянные ошибки клиента (400/401/403/404) нет смысла повторять с ожиданием 30 с
                if ($statusCode -in 400, 401, 403, 404) { break }
                if ($i -lt $maxTries -and $RetryDelaySeconds -gt 0) {
                    Start-Sleep -Seconds $RetryDelaySeconds
                }
            }
        }
        $results += [pscustomobject]@{ chat_id = $cid; ok = $sent; error = $(if ($sent) { '' } else { $lastErr }) }
    }

    if ($Detailed) { return @($results) }
    return (@($results | Where-Object { $_.ok }).Count -gt 0)
}
