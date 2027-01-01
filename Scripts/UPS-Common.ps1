# Автоопределение USB ИБП (UPS) в Windows и управление конфигурацией ups-config.json.
# Поддерживает:
#   1. Стандартные USB HID Battery ИБП (Win32_Battery: заряд %, статус 220В/батарея, остаток времени)
#   2. USB HID / USB-Serial ИБП по VID/PID (APC, CyberPower, Eaton, Ippon/Voltronic/Winpower, Powercom, MegaTec, Tripp Lite и др.)
#   3. Определение установленного ПО/служб ИБП (Winpower, PowerChute, PowerPanel, UPSilon, ViewPower, NUT)

function Get-UpsVendorName([string]$vid) {
    $v = ($vid + '').Trim().ToUpperInvariant()
    $map = @{
        '051D' = 'APC / Schneider Electric'
        '0764' = 'CyberPower'
        '0463' = 'Eaton / MGE'
        '0665' = 'Ippon / Voltronic / Cypress (Winpower)'
        '06DA' = 'Phoenixtec / Ippon / Powerware'
        '0D9F' = 'Powercom'
        '0925' = 'MegaTec / Lakeview (UPS)'
        '09AE' = 'Tripp Lite'
        '050D' = 'Belkin'
        '0F03' = 'Liebert / Vertiv'
        '10AF' = 'Liebert / Emerson'
        '0B39' = 'OmniPower / Riello'
        '0001' = 'MEC / Fry''s (MegaTec USB)'
    }
    if ($map.ContainsKey($v)) { return $map[$v] }
    return ''
}

function Get-UpsBatteryStatusText([int]$code) {
    switch ($code) {
        1  { return 'На батарее (разряд)' }
        2  { return 'От сети 220В' }
        3  { return 'От сети 220В (100%)' }
        4  { return 'Низкий заряд (батарея)' }
        5  { return 'Критический заряд (батарея)' }
        6  { return 'От сети 220В (заряжается)' }
        7  { return 'От сети 220В (заряжается, высокий)' }
        8  { return 'От сети 220В (заряжается, низкий)' }
        9  { return 'От сети 220В (заряжается, критический)' }
        11 { return 'Частично заряжен' }
        default { return "Неизвестно (код $code)" }
    }
}

function Test-IsDesktopChassis {
    try {
        $enc = @(Get-CimInstance Win32_SystemEnclosure -ErrorAction Stop)
        $portable = @(8, 9, 10, 11, 12, 14, 18, 21, 30, 31, 32)
        foreach ($e in $enc) {
            foreach ($ct in @($e.ChassisTypes)) {
                if ($portable -contains [int]$ct) { return $false }
            }
        }
    } catch {}
    return $true
}

function Get-UpsHardwareStatus {
    $isDesktop = Test-IsDesktopChassis
    $usbDevices = @()
    $knownVids = @('051D', '0764', '0463', '0665', '06DA', '0D9F', '0925', '09AE', '050D', '0F03', '10AF', '0B39')

    # 1. Поиск USB/HID/COM устройств ИБП через PnP
    try {
        $pnp = @(Get-CimInstance Win32_PnPEntity -Filter "PNPClass='Battery' OR PNPClass='HIDClass' OR PNPClass='USB' OR PNPClass='Ports'" -ErrorAction SilentlyContinue)
        $seen = @{}
        foreach ($dev in $pnp) {
            $id = [string]$dev.PNPDeviceID
            $nm = [string]$dev.Name
            if (-not $id -and -not $nm) { continue }
            $vid = ''; $pidHex = ''
            if ($id -match '(?i)VID_([0-9A-F]{4})&PID_([0-9A-F]{4})') {
                $vid = $Matches[1].ToUpperInvariant()
                $pidHex = $Matches[2].ToUpperInvariant()
            }
            $vendor = if ($vid) { Get-UpsVendorName $vid } else { '' }
            $isUpsByName = ($nm -match '(?i)\bUPS\b|HID UPS|Uninterruptible|Battery Backup|Back-UPS|Smart-UPS|Powercom|CyberPower|Ippon|Eaton|MegaTec|ИБП')
            $isUpsByVid  = ($knownVids -contains $vid)
            # Не путаем встроенную батарею ноутбука (ACPI\PNP0C0A) с USB ИБП
            if ($id -like 'ACPI\*' -and -not $isUpsByName) { continue }
            if (-not $isUpsByName -and -not $isUpsByVid) { continue }

            $dedupKey = if ($vid) { "${vid}:${pidHex}" } else { $nm.ToLowerInvariant() }
            if ($seen.ContainsKey($dedupKey)) {
                # Предпочитаем запись класса Battery или с более информативным именем
                if ($dev.PNPClass -eq 'Battery' -or ($nm.Length -gt $seen[$dedupKey].name.Length -and $nm -notlike 'USB Input Device*')) {
                    $seen[$dedupKey].name = $nm
                    $seen[$dedupKey].pnpClass = [string]$dev.PNPClass
                }
                continue
            }
            $entry = [pscustomobject]@{
                name      = $(if ($nm) { $nm } else { "USB UPS (${vid}:${pidHex})" })
                vendor    = $(if ($vendor) { $vendor } else { [string]$dev.Manufacturer })
                vid       = $vid
                pid       = $pidHex
                pnpClass  = [string]$dev.PNPClass
                deviceId  = $id
                status    = [string]$dev.Status
                connected = ($dev.Status -eq 'OK')
            }
            $seen[$dedupKey] = $entry
            $usbDevices += $entry
        }
    } catch {}

    # 2. Чтение стандартного драйвера Windows HID UPS Battery (Win32_Battery)
    $hasBatteryApi = $false
    $batteryName = ''
    $batteryStatusCode = 0
    $batteryStatusText = ''
    $onBattery = $false
    $chargePct = -1
    $runtimeMin = -1
    try {
        $bats = @(Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue)
        foreach ($b in $bats) {
            $bName = [string]$b.Name
            $bId   = [string]$b.DeviceID
            $isUpsBat = $isDesktop -or ($bName -match '(?i)UPS|HID') -or ($bId -match '(?i)HID|USB') -or ($usbDevices.Count -gt 0)
            if (-not $isUpsBat) { continue }
            $hasBatteryApi = $true
            $batteryName = if ($bName) { $bName } else { [string]$b.Caption }
            $batteryStatusCode = [int]$b.BatteryStatus
            $batteryStatusText = Get-UpsBatteryStatusText $batteryStatusCode
            # Коды 1, 4, 5 означают разряд от батареи (нет питания 220В)
            $onBattery = ($batteryStatusCode -in 1, 4, 5)
            if ($null -ne $b.EstimatedChargeRemaining) { $chargePct = [int]$b.EstimatedChargeRemaining }
            if ($null -ne $b.EstimatedRunTime -and [int64]$b.EstimatedRunTime -lt 100000) {
                $runtimeMin = [int]$b.EstimatedRunTime
            }
            break
        }
    } catch {}

    # 3. Поиск установленных служб / процессов ПО ИБП (Winpower, PowerChute, PowerPanel, NUT и др.)
    $upsServices = @()
    try {
        $svcs = @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue | Where-Object {
            $_.Name -match '(?i)winpower|powerchute|apcupsd|ppbe|pppe|upsd|nut|upsilon|viewpower|eaton|ippon|upsmon' -or
            $_.DisplayName -match '(?i)winpower|powerchute|powerpanel|ups\s*(agent|service|monitor|daemon)|apcupsd|upsilon|viewpower'
        })
        foreach ($s in $svcs) {
            $upsServices += [pscustomobject]@{
                name        = [string]$s.Name
                displayName = [string]$s.DisplayName
                state       = [string]$s.State
            }
        }
    } catch {}

    $detected = $hasBatteryApi -or ($usbDevices.Count -gt 0)
    $primaryUsb = if ($usbDevices.Count -gt 0) { $usbDevices[0] } else { $null }
    $displayModel = if ($primaryUsb -and $primaryUsb.name -and $primaryUsb.name -notmatch '(?i)^USB Input Device$|^HID-compliant') {
        $primaryUsb.name
    } elseif ($batteryName) {
        $batteryName
    } elseif ($primaryUsb -and $primaryUsb.vendor) {
        "$($primaryUsb.vendor) (VID_$($primaryUsb.vid)&PID_$($primaryUsb.pid))"
    } else {
        ''
    }

    $driverMode = if ($hasBatteryApi) {
        'usb-hid-battery'
    } elseif ($usbDevices.Count -gt 0) {
        'usb-vendor-only'
    } else {
        'none'
    }

    $summary = if ($hasBatteryApi) {
        $rtTxt = if ($runtimeMin -gt 0) { ", осталось ~$runtimeMin мин" } else { '' }
        $pctTxt = if ($chargePct -ge 0) { ", заряд $chargePct%" } else { '' }
        $vidTxt = if ($primaryUsb -and $primaryUsb.vid) { " [USB $($primaryUsb.vid):$($primaryUsb.pid)]" } else { '' }
        "Обнаружен USB ИБП: $displayModel$vidTxt — $batteryStatusText$pctTxt$rtTxt"
    } elseif ($primaryUsb) {
        $svcTxt = if ($upsServices.Count -gt 0) { "; найдено ПО: $(($upsServices | ForEach-Object { $_.displayName }) -join ', ')" } else { '' }
        "Обнаружен USB ИБП: $displayModel [$($primaryUsb.vid):$($primaryUsb.pid)] — работает через драйвер производителя (без Windows HID Battery)$svcTxt"
    } else {
        $svcTxt = if ($upsServices.Count -gt 0) { " (найдена служба: $(($upsServices | ForEach-Object { $_.displayName }) -join ', '))" } else { '' }
        "USB ИБП не обнаружен$svcTxt"
    }

    return [pscustomobject]@{
        checkedAt         = (Get-Date).ToString('o')
        detected          = $detected
        isDesktop         = $isDesktop
        driverMode        = $driverMode
        model             = $displayModel
        vendor            = $(if ($primaryUsb) { $primaryUsb.vendor } else { '' })
        vid               = $(if ($primaryUsb) { $primaryUsb.vid } else { '' })
        pid               = $(if ($primaryUsb) { $primaryUsb.pid } else { '' })
        hasBatteryApi     = $hasBatteryApi
        onBattery         = $onBattery
        batteryStatusCode = $batteryStatusCode
        batteryStatusText = $batteryStatusText
        chargePercent     = $chargePct
        runtimeMinutes    = $runtimeMin
        usbDevices        = @($usbDevices)
        upsServices       = @($upsServices)
        summary           = $summary
    }
}

function Get-UpsConfig([string]$dir = $PSScriptRoot) {
    $cfg = [pscustomobject]@{
        enabled             = $true
        monitorMode         = 'auto'      # auto | usb-builtin | external
        minBatteryPercent   = 30
        maxOnBatteryMinutes = 5
        notifyOnPowerLoss   = $true
        stopVMs             = $true
        stopDocker          = $true
        shutdownWindows     = $true
        shutdownDelaySec    = 15
        holdWatchdogMinutes = 30
        maxWaitSeconds      = 285
    }
    foreach ($name in @('ups-config.example.json', 'ups-config.json')) {
        $p = Join-Path $dir $name
        if (-not (Test-Path -LiteralPath $p)) { continue }
        try {
            $raw = Get-Content -LiteralPath $p -Raw -Encoding utf8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            foreach ($prop in @('enabled', 'monitorMode', 'minBatteryPercent', 'maxOnBatteryMinutes', 'notifyOnPowerLoss', 'stopVMs', 'stopDocker', 'shutdownWindows', 'shutdownDelaySec', 'holdWatchdogMinutes', 'maxWaitSeconds')) {
                if ($null -ne $raw.PSObject.Properties[$prop]) { $cfg.$prop = $raw.$prop }
            }
        } catch {}
    }
    if ($cfg.monitorMode -notin 'auto', 'usb-builtin', 'external') { $cfg.monitorMode = 'auto' }
    $cfg.minBatteryPercent   = [Math]::Max(5, [Math]::Min(95, [int]$cfg.minBatteryPercent))
    $cfg.maxOnBatteryMinutes = [Math]::Max(0, [Math]::Min(240, [int]$cfg.maxOnBatteryMinutes))
    $cfg.shutdownDelaySec    = [Math]::Max(5, [Math]::Min(120, [int]$cfg.shutdownDelaySec))
    $cfg.holdWatchdogMinutes = [Math]::Max(5, [Math]::Min(180, [int]$cfg.holdWatchdogMinutes))
    $cfg.maxWaitSeconds      = [Math]::Max(60, [Math]::Min(600, [int]$cfg.maxWaitSeconds))
    return $cfg
}

function Save-UpsConfig($cfg, [string]$dir = $PSScriptRoot) {
    $path = Join-Path $dir 'ups-config.json'
    $obj = [ordered]@{
        enabled             = [bool]$cfg.enabled
        monitorMode         = $(if ($cfg.monitorMode -in 'auto', 'usb-builtin', 'external') { [string]$cfg.monitorMode } else { 'auto' })
        minBatteryPercent   = [Math]::Max(5, [Math]::Min(95, [int]$cfg.minBatteryPercent))
        maxOnBatteryMinutes = [Math]::Max(0, [Math]::Min(240, [int]$cfg.maxOnBatteryMinutes))
        notifyOnPowerLoss   = [bool]$cfg.notifyOnPowerLoss
        stopVMs             = [bool]$cfg.stopVMs
        stopDocker          = [bool]$cfg.stopDocker
        shutdownWindows     = [bool]$cfg.shutdownWindows
        shutdownDelaySec    = [Math]::Max(5, [Math]::Min(120, [int]$cfg.shutdownDelaySec))
        holdWatchdogMinutes = [Math]::Max(5, [Math]::Min(180, [int]$cfg.holdWatchdogMinutes))
        maxWaitSeconds      = [Math]::Max(60, [Math]::Min(600, [int]$cfg.maxWaitSeconds))
    }
    $tmp = "$path.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp, ($obj | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding $false))
        if (Test-Path -LiteralPath $path) {
            try { [IO.File]::Replace($tmp, $path, "$path.previous") }
            catch { [IO.File]::Copy($tmp, $path, $true) }
        } else { [IO.File]::Move($tmp, $path) }
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}
