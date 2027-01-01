# Управление расписанием задачи бэкапа в Планировщике Windows и «тихими часами» (Quiet Hours).

function Get-ScheduleConfig($backupCfg) {
    $sc = [pscustomobject]@{
        taskName            = 'BackupManager'
        days                = @('Friday')
        time                = '01:00'
        quietHoursEnabled   = $false
        quietStart          = '23:00'
        quietEnd            = '08:00'
        blockBackupInWindow = $false
        blockStart          = '09:00'
        blockEnd            = '22:00'
    }
    if ($backupCfg -and $backupCfg.schedule) {
        $s = $backupCfg.schedule
        if ($s.taskName) { $sc.taskName = [string]$s.taskName }
        if ($s.days -and @($s.days).Count -gt 0) { $sc.days = @($s.days | ForEach-Object { [string]$_ }) }
        if ($s.time -and ([string]$s.time) -match '^\d{2}:\d{2}$') { $sc.time = [string]$s.time }
        if ($null -ne $s.PSObject.Properties['quietHoursEnabled']) { $sc.quietHoursEnabled = [bool]$s.quietHoursEnabled }
        if ($s.quietStart -and ([string]$s.quietStart) -match '^\d{2}:\d{2}$') { $sc.quietStart = [string]$s.quietStart }
        if ($s.quietEnd   -and ([string]$s.quietEnd)   -match '^\d{2}:\d{2}$') { $sc.quietEnd   = [string]$s.quietEnd }
        if ($null -ne $s.PSObject.Properties['blockBackupInWindow']) { $sc.blockBackupInWindow = [bool]$s.blockBackupInWindow }
        if ($s.blockStart -and ([string]$s.blockStart) -match '^\d{2}:\d{2}$') { $sc.blockStart = [string]$s.blockStart }
        if ($s.blockEnd   -and ([string]$s.blockEnd)   -match '^\d{2}:\d{2}$') { $sc.blockEnd   = [string]$s.blockEnd }
    }
    return $sc
}

function Test-InTimeWindow([string]$StartHHmm, [string]$EndHHmm, [datetime]$Now = (Get-Date)) {
    if ($StartHHmm -notmatch '^(\d{1,2}):(\d{2})$') { return $false }
    $sMin = [int]$Matches[1] * 60 + [int]$Matches[2]
    if ($EndHHmm -notmatch '^(\d{1,2}):(\d{2})$') { return $false }
    $eMin = [int]$Matches[1] * 60 + [int]$Matches[2]
    $nMin = $Now.Hour * 60 + $Now.Minute
    if ($sMin -eq $eMin) { return $false }
    if ($sMin -lt $eMin) {
        return ($nMin -ge $sMin -and $nMin -lt $eMin)
    }
    # Переход через полночь (например 23:00 -> 08:00)
    return ($nMin -ge $sMin -or $nMin -lt $eMin)
}

function Test-QuietHoursActive([string]$dir = $PSScriptRoot, [datetime]$Now = (Get-Date)) {
    $bPath = Join-Path $dir 'backup-vms.json'
    if (-not (Test-Path -LiteralPath $bPath)) { return $false }
    try {
        $cfg = Get-Content -LiteralPath $bPath -Raw -Encoding utf8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        $sc  = Get-ScheduleConfig $cfg
        if (-not $sc.quietHoursEnabled) { return $false }
        return (Test-InTimeWindow $sc.quietStart $sc.quietEnd $Now)
    } catch { return $false }
}

function Test-BackupWindowBlocked([string]$dir = $PSScriptRoot, [datetime]$Now = (Get-Date)) {
    $bPath = Join-Path $dir 'backup-vms.json'
    if (-not (Test-Path -LiteralPath $bPath)) { return $false }
    try {
        $cfg = Get-Content -LiteralPath $bPath -Raw -Encoding utf8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        $sc  = Get-ScheduleConfig $cfg
        if (-not $sc.blockBackupInWindow) { return $false }
        return (Test-InTimeWindow $sc.blockStart $sc.blockEnd $Now)
    } catch { return $false }
}

function Get-BackupScheduleSummary([string]$TaskName = 'BackupManager') {
    try {
        $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction Stop
        $info = $t | Get-ScheduledTaskInfo -ErrorAction SilentlyContinue
        return [pscustomobject]@{
            exists     = $true
            taskName   = $TaskName
            state      = [string]$t.State
            nextRun    = $(if ($info -and $info.NextRunTime) { $info.NextRunTime.ToString('dd.MM.yyyy HH:mm') } else { '—' })
            lastRun    = $(if ($info -and $info.LastRunTime -and $info.LastRunTime.Year -gt 2000) { $info.LastRunTime.ToString('dd.MM.yyyy HH:mm') } else { '—' })
            lastResult = $(if ($info) { [int]$info.LastTaskResult } else { 0 })
        }
    } catch {
        return [pscustomobject]@{
            exists     = $false
            taskName   = $TaskName
            state      = 'Не найдена'
            nextRun    = '—'
            lastRun    = '—'
            lastResult = -1
        }
    }
}
