# Backup Manager — окно настроек и управления бэкапом, автозапуском, сторожем ВМ, хранилищем, ИБП, Telegram и обновлениями.
# Современный Windows 11 Fluent-интерфейс (DPI-aware, боковая навигация, карточки).
# Параметры:
#   -WatchdogTab   сразу открыть раздел «Сторож ВМ»
#   -SplashEvent   имя системного события (EventWaitHandle) для закрытия заставки BackupManager.exe (также читается из $env:BM_SPLASH_EVENT)
#   -SmokeTest     автоматическая проверка запуска GUI (для CI-тестирования)

param([switch]$WatchdogTab, [string]$SplashEvent = '', [switch]$SmokeTest)

if (-not $SplashEvent -and $env:BM_SPLASH_EVENT) { $SplashEvent = $env:BM_SPLASH_EVENT }

Add-Type -AssemblyName System.Windows.Forms, System.Drawing

trap {
    try { if (Get-Command Close-SplashWindow -ErrorAction SilentlyContinue) { Close-SplashWindow } } catch {}
    $errMsg = "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] UNHANDLED GUI ERROR:`r`n$_`r`n$($_.InvocationInfo.PositionMessage)`r`n$($_.ScriptStackTrace)`r`n"
    try { [IO.File]::AppendAllText((Join-Path $PSScriptRoot 'Backup-Settings-error.log'), $errMsg, (New-Object Text.UTF8Encoding $false)) } catch {}
    if (-not $SmokeTest) {
        try { [Windows.Forms.MessageBox]::Show("Ошибка при работе Backup Manager:`n$($_.Exception.Message)`n`nПодробности записаны в Scripts\Backup-Settings-error.log", 'Backup Manager — Ошибка', 'OK', 'Error') | Out-Null } catch {}
    } else {
        Write-Error $errMsg
    }
    exit 1
}

function Clamp-Int($val, [int]$min, [int]$max, [int]$fallback) {
    $n = $fallback
    try { if ($null -ne $val -and "$val" -ne '') { $n = [int]$val } } catch { $n = $fallback }
    return [Math]::Max($min, [Math]::Min($max, $n))
}

# Включаем Per-Monitor DPI Awareness до создания окон (чёткий шрифт на 125%/150%/200% масштабировании)
if (-not ('BMWinDpi.Helper' -as [type])) {
    try {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
namespace BMWinDpi {
    public static class Helper {
        [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
        [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr dpiContext);
        public static void Enable() {
            try { if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return; } catch {}
            try { SetProcessDPIAware(); } catch {}
        }
    }
}
"@ -ErrorAction SilentlyContinue
        [BMWinDpi.Helper]::Enable()
    } catch {}
}

[Windows.Forms.Application]::EnableVisualStyles()
[Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)
try {
    [Windows.Forms.Application]::SetUnhandledExceptionMode([Windows.Forms.UnhandledExceptionMode]::CatchException)
    [Windows.Forms.Application]::add_ThreadException({
        param($sender, $ev)
        try { if (Get-Command Close-SplashWindow -ErrorAction SilentlyContinue) { Close-SplashWindow } } catch {}
        $ex = $ev.Exception
        $errMsg = "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] WINFORMS THREAD EXCEPTION:`r`n$ex`r`n"
        try { [IO.File]::AppendAllText((Join-Path $PSScriptRoot 'Backup-Settings-error.log'), $errMsg, (New-Object Text.UTF8Encoding $false)) } catch {}
        if (-not $SmokeTest) {
            try { [Windows.Forms.MessageBox]::Show("Ошибка интерфейса Backup Manager:`n$($ex.Message)`n`nПодробности записаны в Scripts\Backup-Settings-error.log", 'Backup Manager — Ошибка', 'OK', 'Error') | Out-Null } catch {}
        }
    })
} catch {}

$Dir = $PSScriptRoot

# Мгновенная заставка при прямом запуске .ps1 (если не запущено через BackupManager.exe с собственной C#-заставкой)
$script:psSplash = $null
$script:psSplashLbl = $null
$script:splashClosed = $false
function Close-SplashWindow {
    if ($script:splashClosed) { return }
    $script:splashClosed = $true
    if ($SplashEvent) {
        try {
            $ev = [Threading.EventWaitHandle]::OpenExisting($SplashEvent)
            try { [void]$ev.Set() } finally { $ev.Dispose() }
        } catch {}
    }
    if ($script:psSplash) {
        try { $script:psSplash.Close(); $script:psSplash.Dispose() } catch {}
        $script:psSplash = $null
    }
}
function Get-LogoBitmapFromDisk([string]$dirPath) {
    $parentDir = Split-Path -Path $dirPath -Parent
    foreach ($p in @((Join-Path $dirPath 'BackupManager.png'), (Join-Path (Join-Path $parentDir 'assets') 'icon.png'))) {
        if ($p -and (Test-Path -LiteralPath $p)) {
            try {
                $bytes = [IO.File]::ReadAllBytes($p)
                $ms = New-Object IO.MemoryStream(,$bytes)
                $img = [Drawing.Image]::FromStream($ms)
                $bmp = New-Object Drawing.Bitmap($img)
                $img.Dispose(); $ms.Dispose()
                return $bmp
            } catch {}
        }
    }
    $icoP = Join-Path $dirPath 'BackupManager.ico'
    if (Test-Path -LiteralPath $icoP) {
        try {
            $bytes = [IO.File]::ReadAllBytes($icoP)
            $ms = New-Object IO.MemoryStream(,$bytes)
            $ic = New-Object Drawing.Icon($ms, 48, 48)
            $bmp = $ic.ToBitmap()
            $ic.Dispose(); $ms.Dispose()
            return $bmp
        } catch {}
    }
    return $null
}

function Get-AppIconFromDisk([string]$dirPath) {
    $icoP = Join-Path $dirPath 'BackupManager.ico'
    if (Test-Path -LiteralPath $icoP) {
        try {
            $bytes = [IO.File]::ReadAllBytes($icoP)
            $ms = New-Object IO.MemoryStream(,$bytes)
            $ic = New-Object Drawing.Icon($ms)
            $cloned = [Drawing.Icon]$ic.Clone()
            $ic.Dispose(); $ms.Dispose()
            return $cloned
        } catch {}
    }
    return $null
}

if (-not $SplashEvent) {
    try {
        $sp = New-Object Windows.Forms.Form
        $sp.FormBorderStyle = 'None'; $sp.StartPosition = 'CenterScreen'; $sp.TopMost = $true
        $sp.Text = 'Backup Manager — Запуск...'; $sp.ClientSize = New-Object Drawing.Size(400, 136); $sp.BackColor = [Drawing.Color]::White
        $spIcon = Get-AppIconFromDisk $Dir
        if ($spIcon) { $sp.Icon = $spIcon }
        $spLogo = Get-LogoBitmapFromDisk $Dir
        if ($spLogo) {
            $pbS = New-Object Windows.Forms.PictureBox; $pbS.Image = $spLogo; $pbS.SizeMode = 'Zoom'
            $pbS.Location = New-Object Drawing.Point(20, 22); $pbS.Size = New-Object Drawing.Size(44, 44); $sp.Controls.Add($pbS)
        }
        $lbST = New-Object Windows.Forms.Label; $lbST.Text = 'Backup Manager'; $lbST.Font = New-Object Drawing.Font('Segoe UI Semibold', 14); $lbST.Location = New-Object Drawing.Point(76, 20); $lbST.AutoSize = $true
        $lbSS = New-Object Windows.Forms.Label; $lbSS.Text = 'Загрузка модулей и интерфейса...'; $lbSS.Font = New-Object Drawing.Font('Segoe UI', 9.5); $lbSS.ForeColor = [Drawing.Color]::FromArgb(96, 112, 134); $lbSS.Location = New-Object Drawing.Point(78, 50); $lbSS.Size = New-Object Drawing.Size(305, 22)
        $pbSp = New-Object Windows.Forms.ProgressBar; $pbSp.Style = 'Marquee'; $pbSp.MarqueeAnimationSpeed = 28; $pbSp.Location = New-Object Drawing.Point(20, 92); $pbSp.Size = New-Object Drawing.Size(360, 12)
        $sp.Add_Paint({ param($s, $e); $p = New-Object Drawing.Pen([Drawing.Color]::FromArgb(180, 198, 220), 1); $e.Graphics.DrawRectangle($p, 0, 0, $s.Width - 1, $s.Height - 1); $p.Dispose(); $br = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(15, 108, 189)); $e.Graphics.FillRectangle($br, 0, 0, $s.Width, 4); $br.Dispose() })
        foreach ($c in @($lbST, $lbSS, $pbSp)) { $sp.Controls.Add($c) }
        $script:psSplash = $sp; $script:psSplashLbl = $lbSS
        $sp.Show(); $sp.Refresh(); [Windows.Forms.Application]::DoEvents()
    } catch {}
}

. (Join-Path $Dir 'Telegram.ps1')
. (Join-Path $Dir 'VM-Common.ps1')
. (Join-Path $Dir 'Watchdog-Common.ps1')
$upsCommon  = Join-Path $Dir 'UPS-Common.ps1'
$hasUps     = Test-Path -LiteralPath $upsCommon
if ($hasUps) { . $upsCommon }
$schedCommon = Join-Path $Dir 'Schedule-Common.ps1'
$hasSched    = Test-Path -LiteralPath $schedCommon
if ($hasSched) { . $schedCommon }
$portScript  = Join-Path $Dir 'Config-Portable.ps1'
$hasPortable = Test-Path -LiteralPath $portScript
if ($hasPortable) { . $portScript -LibraryOnly }
$dwScript    = Join-Path $Dir 'Watchdog-Docker.ps1'
$hasDw       = Test-Path -LiteralPath $dwScript
if ($hasDw) { . $dwScript -LibraryOnly }
$svcCommon   = Join-Path $Dir 'Service-Common.ps1'
$hasSvc      = Test-Path -LiteralPath $svcCommon
if ($hasSvc) { . $svcCommon }
$restoreScript = Join-Path $Dir 'Restore-Backup.ps1'
$verifyScript  = Join-Path $Dir 'Verify-Backups.ps1'
$updScript  = Join-Path $Dir 'Update-BackupManager.ps1'
$hasUpdater = Test-Path -LiteralPath $updScript
if ($hasUpdater) { . $updScript -LibraryOnly -TargetDir $Dir }
$appVerInfo = if ($hasUpdater) { Get-LocalVersionInfo $Dir } else { [pscustomobject]@{ version = '1.0.0'; date = ''; shortCommit = ''; installType = 'standalone'; gitBranch = '' } }

# Быстрый старт: сразу читаем сохранённые JSON (с защитой от отсутствующих/устаревших полей), а сканирование ВМ/Docker/размеров запускаем асинхронно после показа окна
$syncMsgs = @()
$dockerUp = $false
$bPath = Join-Path $Dir 'backup-vms.json'
$aPath = Join-Path $Dir 'autostart-vms.json'
$b = if (Test-Path -LiteralPath $bPath) { Get-Content $bPath -Raw -Encoding utf8 | ConvertFrom-Json } else { [pscustomobject]@{ nas = ''; vms = @() } }
if (-not $b.PSObject.Properties['nas']) { $b | Add-Member -NotePropertyName nas -NotePropertyValue '' -Force }
if (-not $b.PSObject.Properties['vms'] -or $null -eq $b.vms) { $b | Add-Member -NotePropertyName vms -NotePropertyValue @() -Force }
if (-not $b.PSObject.Properties['docker'] -or $null -eq $b.docker) {
    $b | Add-Member -NotePropertyName docker -NotePropertyValue ([pscustomobject]@{ enabled = $false; keepCopies = 3; files = ''; excludeDirs = @(); stage = ''; dest = ''; keepArchives = @(); volumes = @() }) -Force
}
$a = if (Test-Path -LiteralPath $aPath) { Get-Content $aPath -Raw -Encoding utf8 | ConvertFrom-Json } else { [pscustomobject]@{ vms = @() } }
if (-not $a.PSObject.Properties['vms'] -or $null -eq $a.vms) { $a | Add-Member -NotePropertyName vms -NotePropertyValue @() -Force }

# --- Палитра и типографика (Windows 11 Fluent Light) ---
$C_Bg       = [Drawing.Color]::FromArgb(243, 246, 250)   # фон рабочей области
$C_Side     = [Drawing.Color]::FromArgb(234, 240, 248)   # фон боковой панели
$C_SideHov  = [Drawing.Color]::FromArgb(222, 232, 245)   # hover в меню
$C_Card     = [Drawing.Color]::White                     # поверхность карточек
$C_Border   = [Drawing.Color]::FromArgb(214, 223, 235)   # тонкая граница 1px
$C_Text     = [Drawing.Color]::FromArgb(26, 36, 51)      # основной текст
$C_Muted    = [Drawing.Color]::FromArgb(96, 112, 134)    # вторичный текст
$C_Accent   = [Drawing.Color]::FromArgb(15, 108, 189)    # Fluent Blue
$C_AccentH  = [Drawing.Color]::FromArgb(17, 94, 163)
$C_Success  = [Drawing.Color]::FromArgb(15, 123, 15)     # Emerald
$C_Danger   = [Drawing.Color]::FromArgb(196, 43, 28)     # Crimson
$C_DangerBg = [Drawing.Color]::FromArgb(253, 242, 242)
$C_Warn     = [Drawing.Color]::FromArgb(165, 92, 0)      # Amber
$C_LogBg    = [Drawing.Color]::FromArgb(248, 250, 252)

$F_Base     = New-Object Drawing.Font('Segoe UI', 9.5)
$F_Bold     = New-Object Drawing.Font('Segoe UI Semibold', 9.5)
$F_Title    = New-Object Drawing.Font('Segoe UI Semibold', 15)
$F_Brand    = New-Object Drawing.Font('Segoe UI Semibold', 11.5)
$F_CardH    = New-Object Drawing.Font('Segoe UI Semibold', 10.5)
$F_NavSec   = New-Object Drawing.Font('Segoe UI Semibold', 8)
$F_Small    = New-Object Drawing.Font('Segoe UI', 8.5)
$F_Mono     = New-Object Drawing.Font('Consolas', 9)
$script:managedFonts = @($F_Base, $F_Bold, $F_Title, $F_Brand, $F_CardH, $F_NavSec, $F_Small, $F_Mono)

function Enable-DoubleBuffer($ctrl) {
    try {
        $prop = $ctrl.GetType().GetProperty('DoubleBuffered', [Reflection.BindingFlags]'Instance,NonPublic')
        if ($prop) { $prop.SetValue($ctrl, $true, $null) }
    } catch {}
}

function New-FlatButton([string]$Text, [string]$Style = 'secondary', [int]$Width = 0, [int]$Height = 32, [scriptblock]$OnClick = $null) {
    $bt = New-Object Windows.Forms.Button
    $bt.Text = $Text
    $bt.FlatStyle = 'Flat'
    $bt.Cursor = [Windows.Forms.Cursors]::Hand
    $bt.UseVisualStyleBackColor = $false
    $bt.Height = $Height
    if ($Width -gt 0) { $bt.Width = $Width } else { $bt.AutoSize = $true; $bt.Padding = New-Object Windows.Forms.Padding(10, 0, 10, 0) }
    $bt.Font = if ($Style -eq 'primary' -or $Style -eq 'success') { $F_Bold } else { $F_Base }
    switch ($Style) {
        'primary' {
            $bt.BackColor = $C_Accent; $bt.ForeColor = [Drawing.Color]::White
            $bt.FlatAppearance.BorderSize = 0; $bt.FlatAppearance.MouseOverBackColor = $C_AccentH
        }
        'success' {
            $bt.BackColor = $C_Success; $bt.ForeColor = [Drawing.Color]::White
            $bt.FlatAppearance.BorderSize = 0; $bt.FlatAppearance.MouseOverBackColor = [Drawing.Color]::FromArgb(11, 99, 11)
        }
        'danger' {
            $bt.BackColor = [Drawing.Color]::White; $bt.ForeColor = $C_Danger
            $bt.FlatAppearance.BorderSize = 1; $bt.FlatAppearance.BorderColor = [Drawing.Color]::FromArgb(228, 173, 168)
            $bt.FlatAppearance.MouseOverBackColor = $C_DangerBg
        }
        default {
            $bt.BackColor = [Drawing.Color]::White; $bt.ForeColor = $C_Text
            $bt.FlatAppearance.BorderSize = 1; $bt.FlatAppearance.BorderColor = $C_Border
            $bt.FlatAppearance.MouseOverBackColor = [Drawing.Color]::FromArgb(241, 245, 249)
        }
    }
    if ($OnClick) { $bt.Add_Click($OnClick) }
    return $bt
}

function New-Card([string]$Title = '', [int]$X = 0, [int]$Y = 0, [int]$W = 760, [int]$H = 140, [string]$Dock = '') {
    $card = New-Object Windows.Forms.Panel
    $card.BackColor = $C_Card
    $card.Padding = New-Object Windows.Forms.Padding(14, 10, 14, 12)
    Enable-DoubleBuffer $card
    if ($Dock) { $card.Dock = $Dock; if ($H -gt 0 -and $Dock -ne 'Fill') { $card.Height = $H } }
    else { $card.Location = New-Object Drawing.Point($X, $Y); $card.Size = New-Object Drawing.Size($W, $H); $card.Anchor = 'Top,Left' }
    $card.Add_Paint({
        param($s, $e)
        $pen = New-Object Drawing.Pen($C_Border, 1)
        $e.Graphics.DrawRectangle($pen, 0, 0, $s.Width - 1, $s.Height - 1)
        $pen.Dispose()
    })
    if ($Title) {
        $lbl = New-Object Windows.Forms.Label
        $lbl.Text = $Title; $lbl.Font = $F_CardH; $lbl.ForeColor = $C_Text
        if ($Dock) {
            $lbl.Dock = 'Top'; $lbl.Height = 26
        } else {
            $lbl.Location = New-Object Drawing.Point(14, 10); $lbl.AutoSize = $true
        }
        $card.Controls.Add($lbl)
    }
    return $card
}

function Pick-Folder([string]$cur, [string]$desc) {
    $dlg = New-Object Windows.Forms.FolderBrowserDialog
    $dlg.Description = $desc; $dlg.ShowNewFolderButton = $true
    if ($cur -and (Test-Path -LiteralPath $cur)) { $dlg.SelectedPath = $cur }
    try { if ($dlg.ShowDialog() -eq 'OK') { return $dlg.SelectedPath } }
    finally { $dlg.Dispose() }
    return $null
}

function Show-PathInputDialog([string]$title, [string]$prompt, [string]$initial = '') {
    $df = New-Object Windows.Forms.Form
    $df.Text = $title; $df.Size = New-Object Drawing.Size(560, 175); $df.FormBorderStyle = 'FixedDialog'
    $df.StartPosition = 'CenterParent'; $df.MaximizeBox = $false; $df.MinimizeBox = $false; $df.Font = $F_Base; $df.BackColor = $C_Card
    $lb = New-Object Windows.Forms.Label; $lb.Text = $prompt; $lb.Location = New-Object Drawing.Point(16, 14); $lb.Size = New-Object Drawing.Size(512, 22)
    $tb = New-Object Windows.Forms.TextBox; $tb.Text = $initial; $tb.Location = New-Object Drawing.Point(16, 42); $tb.Size = New-Object Drawing.Size(420, 24)
    $btBr = New-FlatButton 'Обзор...' 'secondary' 84 26 { $p = Pick-Folder $tb.Text $prompt; if ($p) { $tb.Text = $p } }
    $btBr.Location = New-Object Drawing.Point(444, 41)
    $btOk = New-FlatButton 'OK' 'primary' 92 30 $null; $btOk.Location = New-Object Drawing.Point(344, 88); $btOk.DialogResult = 'OK'
    $btCn = New-FlatButton 'Отмена' 'secondary' 92 30 $null; $btCn.Location = New-Object Drawing.Point(444, 88); $btCn.DialogResult = 'Cancel'
    $df.AcceptButton = $btOk; $df.CancelButton = $btCn
    foreach ($c in @($lb, $tb, $btBr, $btOk, $btCn)) { $df.Controls.Add($c) }
    try { if ($df.ShowDialog($form) -eq 'OK') { return $tb.Text.Trim() } }
    finally { $df.Dispose() }
    return $null
}

function Show-StringListDialog([string]$title, [string]$hint, [string[]]$items, [switch]$BrowseFile, [string]$FileFilter = 'Все файлы (*.*)|*.*', [string[]]$Suggestions = @()) {
    $df = New-Object Windows.Forms.Form
    $df.Text = $title; $df.Size = New-Object Drawing.Size(590, 400); $df.FormBorderStyle = 'FixedDialog'
    $df.StartPosition = 'CenterParent'; $df.MaximizeBox = $false; $df.MinimizeBox = $false; $df.Font = $F_Base; $df.BackColor = $C_Card
    $lbH = New-Object Windows.Forms.Label; $lbH.Text = $hint; $lbH.Location = New-Object Drawing.Point(16, 12); $lbH.Size = New-Object Drawing.Size(542, 34); $lbH.Font = $F_Small; $lbH.ForeColor = $C_Muted
    $listBox = New-Object Windows.Forms.ListBox; $listBox.Location = New-Object Drawing.Point(16, 52); $listBox.Size = New-Object Drawing.Size(542, 200); $listBox.Font = $F_Base
    foreach ($x in @($items | Where-Object { $_ })) { [void]$listBox.Items.Add([string]$x) }

    $cbAdd = New-Object Windows.Forms.ComboBox; $cbAdd.Location = New-Object Drawing.Point(16, 264); $cbAdd.Size = New-Object Drawing.Size(345, 24)
    foreach ($sg in @($Suggestions | Where-Object { $_ })) { [void]$cbAdd.Items.Add([string]$sg) }
    $btAdd = New-FlatButton '+ Добавить' 'primary' 96 26 {
        $val = $cbAdd.Text.Trim()
        if ($val -and ($listBox.Items -notcontains $val)) { [void]$listBox.Items.Add($val); $cbAdd.Text = '' }
    }; $btAdd.Location = New-Object Drawing.Point(368, 263)
    $btDel = New-FlatButton 'Удалить' 'danger' 88 26 {
        if ($listBox.SelectedIndex -ge 0) { $listBox.Items.RemoveAt($listBox.SelectedIndex) }
    }; $btDel.Location = New-Object Drawing.Point(470, 263)

    if ($BrowseFile) {
        $cbAdd.Width = 258; $btAdd.Left = 368
        $btPickF = New-FlatButton 'Файл...' 'secondary' 80 26 {
            $ofd = New-Object Windows.Forms.OpenFileDialog; $ofd.Filter = $FileFilter
            try { if ($ofd.ShowDialog($df) -eq 'OK' -and ($listBox.Items -notcontains $ofd.FileName)) { [void]$listBox.Items.Add($ofd.FileName) } }
            finally { $ofd.Dispose() }
        }; $btPickF.Location = New-Object Drawing.Point(281, 263)
        $df.Controls.Add($btPickF)
    }

    $btOk = New-FlatButton 'Сохранить' 'success' 105 30 $null; $btOk.Location = New-Object Drawing.Point(356, 314); $btOk.DialogResult = 'OK'
    $btCn = New-FlatButton 'Отмена' 'secondary' 90 30 $null; $btCn.Location = New-Object Drawing.Point(468, 314); $btCn.DialogResult = 'Cancel'
    $df.AcceptButton = $btOk; $df.CancelButton = $btCn
    foreach ($c in @($lbH, $listBox, $cbAdd, $btAdd, $btDel, $btOk, $btCn)) { $df.Controls.Add($c) }
    try {
        if ($df.ShowDialog($form) -eq 'OK') {
            return ,(@($listBox.Items | ForEach-Object { [string]$_ }))
        }
    } finally { $df.Dispose() }
    return $null
}

# --- Главное окно ---
$form = New-Object Windows.Forms.Form
$form.Text = "Backup Manager  v$($appVerInfo.version)"
$form.Size = New-Object Drawing.Size(1080, 770)
$form.MinimumSize = New-Object Drawing.Size(940, 640)
$form.StartPosition = 'CenterScreen'
$form.Font = $F_Base
$form.BackColor = $C_Bg
$form.ForeColor = $C_Text
$form.AutoScaleMode = 'Dpi'
Enable-DoubleBuffer $form

$script:appIcon = Get-AppIconFromDisk $Dir
$script:logoBmp = Get-LogoBitmapFromDisk $Dir
if ($script:appIcon) { $form.Icon = $script:appIcon }

function Restart-BackupManagerUI {
    try {
        foreach ($t in @($timer, $watchTimer, $bgSyncTimer, $updTimer, $restTimer)) {
            if ($t) { try { $t.Stop(); $t.Dispose() } catch {} }
        }
        $parentDir = Split-Path -Path $Dir -Parent
        $exeCand = @((Join-Path $Dir 'BackupManager.exe'), (Join-Path $parentDir 'BackupManager.exe')) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if ($exeCand) {
            Start-Process -FilePath $exeCand -WorkingDirectory ([IO.Path]::GetDirectoryName($exeCand))
        } else {
            Start-Process powershell.exe -ArgumentList "-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$Dir\Backup-Settings.ps1`""
        }
        $form.Hide()
        $form.DialogResult = [Windows.Forms.DialogResult]::Cancel
        $form.Close()
        [Windows.Forms.Application]::Exit()
    } finally {
        [Environment]::Exit(0)
    }
}

# --- Каркас: Левый сайдбар + Правая область (Шапка + Страница + Нижняя панель) ---
$pSide = New-Object Windows.Forms.Panel
$pSide.Dock = 'Left'; $pSide.Width = 232; $pSide.BackColor = $C_Side; $pSide.Padding = New-Object Windows.Forms.Padding(10, 12, 10, 10)
Enable-DoubleBuffer $pSide
$pSide.Add_Paint({
    param($s, $e)
    $pen = New-Object Drawing.Pen($C_Border, 1)
    $e.Graphics.DrawLine($pen, $s.Width - 1, 0, $s.Width - 1, $s.Height)
    $pen.Dispose()
})

# Бренд вверху сайдбара
$pBrand = New-Object Windows.Forms.Panel; $pBrand.Dock = 'Top'; $pBrand.Height = 56; $pBrand.BackColor = $C_Side
if ($script:logoBmp) {
    $pbLogo = New-Object Windows.Forms.PictureBox
    $pbLogo.Image = $script:logoBmp; $pbLogo.SizeMode = 'Zoom'
    $pbLogo.Location = New-Object Drawing.Point(4, 8); $pbLogo.Size = New-Object Drawing.Size(34, 34)
    $pBrand.Controls.Add($pbLogo)
}
$lBrand = New-Object Windows.Forms.Label
$lBrand.Text = 'Backup Manager'; $lBrand.Font = $F_Brand; $lBrand.ForeColor = $C_Text
$lBrand.Location = New-Object Drawing.Point(46, 6); $lBrand.AutoSize = $true
$lBrandVer = New-Object Windows.Forms.Label
$lBrandVer.Text = "v$($appVerInfo.version)  ·  Docker + VMware"; $lBrandVer.Font = $F_Small; $lBrandVer.ForeColor = $C_Muted
$lBrandVer.Location = New-Object Drawing.Point(47, 27); $lBrandVer.AutoSize = $true
$pBrand.Controls.Add($lBrand); $pBrand.Controls.Add($lBrandVer)

# Меню навигации (прокручиваемое, если окно низкое)
$pNavList = New-Object Windows.Forms.Panel; $pNavList.Dock = 'Fill'; $pNavList.AutoScroll = $true; $pNavList.BackColor = $C_Side
$script:navY = 4
$script:navButtons = @{}
$script:navIndicators = @{}
$script:pages = @{}
$script:pageMeta = @{}
$script:activePage = ''

function Add-NavSection([string]$title) {
    $lbl = New-Object Windows.Forms.Label
    $lbl.Text = $title.ToUpperInvariant(); $lbl.Font = $F_NavSec; $lbl.ForeColor = $C_Muted
    $lbl.Location = New-Object Drawing.Point(10, ($script:navY + 6)); $lbl.AutoSize = $true
    $pNavList.Controls.Add($lbl)
    $script:navY += 23
}

# Утилиты внизу сайдбара
$pSideTools = New-Object Windows.Forms.Panel; $pSideTools.Dock = 'Bottom'; $pSideTools.Height = 114; $pSideTools.BackColor = $C_Side
$pSideTools.Add_Paint({
    param($s, $e)
    $pen = New-Object Drawing.Pen($C_Border, 1)
    $e.Graphics.DrawLine($pen, 2, 0, $s.Width - 4, 0)
    $pen.Dispose()
})
function Add-SideToolBtn([string]$txt, [int]$top, [scriptblock]$cb) {
    $bTool = New-Object Windows.Forms.Button
    $bTool.Text = $txt; $bTool.Font = $F_Small; $bTool.ForeColor = $C_Muted; $bTool.BackColor = $C_Side
    $bTool.FlatStyle = 'Flat'; $bTool.FlatAppearance.BorderSize = 0; $bTool.FlatAppearance.MouseOverBackColor = $C_SideHov
    $bTool.TextAlign = 'MiddleLeft'; $bTool.Padding = New-Object Windows.Forms.Padding(8, 0, 0, 0)
    $bTool.Location = New-Object Drawing.Point(0, $top); $bTool.Size = New-Object Drawing.Size(210, 30)
    $bTool.Cursor = [Windows.Forms.Cursors]::Hand; $bTool.Add_Click($cb)
    $pSideTools.Controls.Add($bTool)
}
Add-SideToolBtn '📅  Планировщик задач' 10 { Start-Process "$env:WINDIR\System32\taskschd.msc" }
Add-SideToolBtn '📂  Папка скриптов и логов' 42 { Start-Process explorer.exe $Dir }
Add-SideToolBtn '⭐  Создать ярлык на рабочем столе' 74 {
    $scInst = Join-Path $Dir 'Install-Shortcut.ps1'
    if (Test-Path -LiteralPath $scInst) {
        Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$scInst`"" -Wait
        [Windows.Forms.MessageBox]::Show('Ярлык «Настройки бэкапа и автозапуска» с фирменным значком создан на рабочем столе.', 'Ярлык', 'OK', 'Information') | Out-Null
    } else {
        [Windows.Forms.MessageBox]::Show("Не найден скрипт $scInst", 'Ошибка', 'OK', 'Error') | Out-Null
    }
}

$pSide.Controls.Add($pNavList)
$pSide.Controls.Add($pBrand)
$pSide.Controls.Add($pSideTools)

# Правая часть: Шапка страницы + Холст страниц + Нижний бар
$pRight = New-Object Windows.Forms.Panel; $pRight.Dock = 'Fill'; $pRight.BackColor = $C_Bg

$pHeader = New-Object Windows.Forms.Panel
$pHeader.Dock = 'Top'; $pHeader.Height = 66; $pHeader.BackColor = $C_Card; $pHeader.Padding = New-Object Windows.Forms.Padding(20, 10, 20, 8)
$pHeader.Add_Paint({
    param($s, $e)
    $pen = New-Object Drawing.Pen($C_Border, 1)
    $e.Graphics.DrawLine($pen, 0, $s.Height - 1, $s.Width, $s.Height - 1)
    $pen.Dispose()
})
$lPageTitle = New-Object Windows.Forms.Label; $lPageTitle.Font = $F_Title; $lPageTitle.ForeColor = $C_Text; $lPageTitle.Location = New-Object Drawing.Point(20, 8); $lPageTitle.AutoSize = $true
$lPageSub   = New-Object Windows.Forms.Label; $lPageSub.Font = $F_Small; $lPageSub.ForeColor = $C_Muted; $lPageSub.Location = New-Object Drawing.Point(21, 38); $lPageSub.Size = New-Object Drawing.Size(740, 20)
$pHeader.Add_SizeChanged({ $lPageSub.Width = [Math]::Max(300, $pHeader.ClientSize.Width - 40) })
$pHeader.Controls.Add($lPageTitle); $pHeader.Controls.Add($lPageSub)

$pContent = New-Object Windows.Forms.Panel; $pContent.Dock = 'Fill'; $pContent.BackColor = $C_Bg; $pContent.Padding = New-Object Windows.Forms.Padding(16)
Enable-DoubleBuffer $pContent

$pFooter = New-Object Windows.Forms.Panel
$pFooter.Dock = 'Bottom'; $pFooter.Height = 56; $pFooter.BackColor = $C_Card
$pFooter.Add_Paint({
    param($s, $e)
    $pen = New-Object Drawing.Pen($C_Border, 1)
    $e.Graphics.DrawLine($pen, 0, 0, $s.Width, 0)
    $pen.Dispose()
})
$lFooterInfo = New-Object Windows.Forms.Label
$lFooterInfo.Font = $F_Small; $lFooterInfo.ForeColor = $(if ($syncMsgs) { $C_Success } else { $C_Muted })
$lFooterInfo.Location = New-Object Drawing.Point(20, 12); $lFooterInfo.Size = New-Object Drawing.Size(460, 32)
$lFooterInfo.Text = if ($syncMsgs) { "Списки обновлены: " + (($syncMsgs | Select-Object -First 2) -join ' · ') } else { 'Новые ВМ и тома Docker определяются автоматически при открытии и перед бэкапом.' }

$pFooterBtns = New-Object Windows.Forms.FlowLayoutPanel
$pFooterBtns.Dock = 'Right'; $pFooterBtns.Width = 285; $pFooterBtns.FlowDirection = 'RightToLeft'
$pFooterBtns.Padding = New-Object Windows.Forms.Padding(0, 11, 16, 0); $pFooterBtns.BackColor = $C_Card
$pFooter.Add_SizeChanged({ $lFooterInfo.Width = [Math]::Max(180, $pFooter.ClientSize.Width - $pFooterBtns.Width - 36) })

$pFooter.Controls.Add($lFooterInfo); $pFooter.Controls.Add($pFooterBtns)
$pRight.Controls.Add($pContent); $pRight.Controls.Add($pHeader); $pRight.Controls.Add($pFooter)

function New-TelegramBadgeBitmap([int]$size = 18) {
    try {
        $bmp = New-Object Drawing.Bitmap($size, $size, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $g = [Drawing.Graphics]::FromImage($bmp)
        try {
            $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
            $g.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
            $g.Clear([Drawing.Color]::Transparent)
            $s = [float]($size / 24.0)
            $rect = New-Object Drawing.RectangleF((0.6 * $s), (0.6 * $s), (22.8 * $s), (22.8 * $s))
            $bgBrush = New-Object Drawing.Drawing2D.LinearGradientBrush(
                (New-Object Drawing.PointF(0, 0)),
                (New-Object Drawing.PointF(0, [float]$size)),
                [Drawing.Color]::FromArgb(42, 171, 238),
                [Drawing.Color]::FromArgb(34, 158, 217)
            )
            $g.FillEllipse($bgBrush, $rect)
            $bgBrush.Dispose()

            $pt = { param([float]$x, [float]$y) New-Object Drawing.PointF(($x * $s), ($y * $s)) }
            $brWhite = New-Object Drawing.SolidBrush([Drawing.Color]::White)
            $brFold  = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(200, 218, 234))
            $brDeep  = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(169, 201, 221))
            try {
                [Drawing.PointF[]]$leftWing  = @((& $pt 4.4 11.8), (& $pt 18.6 6.4), (& $pt 9.3 13.4))
                [Drawing.PointF[]]$crease    = @((& $pt 9.3 13.4), (& $pt 18.6 6.4), (& $pt 11.1 14.5), (& $pt 10.2 17.4))
                [Drawing.PointF[]]$tailShade = @((& $pt 11.1 14.5), (& $pt 12.8 15.8), (& $pt 10.2 17.4))
                [Drawing.PointF[]]$rightWing = @((& $pt 18.6 6.4), (& $pt 16.0 18.1), (& $pt 11.1 14.5))
                $g.FillPolygon($brFold, $crease)
                $g.FillPolygon($brDeep, $tailShade)
                $g.FillPolygon($brWhite, $leftWing)
                $g.FillPolygon($brWhite, $rightWing)
            } finally {
                $brWhite.Dispose(); $brFold.Dispose(); $brDeep.Dispose()
            }
        } finally {
            $g.Dispose()
        }
        return $bmp
    } catch { return $null }
}

$script:tgIconBmp = New-TelegramBadgeBitmap 18

function New-Page([string]$key, [string]$iconGlyph, [string]$navTitle, [string]$title, [string]$subtitle) {
    $page = New-Object Windows.Forms.Panel
    $page.Dock = 'Fill'; $page.BackColor = $C_Bg; $page.Visible = $false
    Enable-DoubleBuffer $page
    $pContent.Controls.Add($page)
    $script:pages[$key] = $page
    $script:pageMeta[$key] = @{ title = $title; sub = $subtitle }

    $row = New-Object Windows.Forms.Panel
    $row.Location = New-Object Drawing.Point(0, $script:navY); $row.Size = New-Object Drawing.Size(210, 31); $row.BackColor = $C_Side

    $ind = New-Object Windows.Forms.Panel
    $ind.Location = New-Object Drawing.Point(0, 5); $ind.Size = New-Object Drawing.Size(3, 21); $ind.BackColor = $C_Accent; $ind.Visible = $false

    $nb = New-Object Windows.Forms.Button
    $nb.Font = $F_Base; $nb.ForeColor = $C_Text; $nb.BackColor = $C_Side
    $nb.FlatStyle = 'Flat'; $nb.FlatAppearance.BorderSize = 0; $nb.FlatAppearance.MouseOverBackColor = $C_SideHov
    $nb.TextAlign = 'MiddleLeft'; $nb.Padding = New-Object Windows.Forms.Padding(12, 0, 6, 0)
    if ($key -eq 'telegram' -and $script:tgIconBmp) {
        $nb.Image = $script:tgIconBmp
        $nb.ImageAlign = 'MiddleLeft'
        $nb.TextImageRelation = 'ImageBeforeText'
        $nb.Text = "  $navTitle"
    } else {
        $nb.Text = "$iconGlyph  $navTitle"
    }
    $nb.Location = New-Object Drawing.Point(0, 0); $nb.Size = New-Object Drawing.Size(210, 31)
    $nb.Cursor = [Windows.Forms.Cursors]::Hand
    $kLocal = $key
    $nb.Add_Click({ Select-Page $kLocal }.GetNewClosure())

    $row.Controls.Add($ind); $row.Controls.Add($nb)
    $ind.BringToFront()
    $pNavList.Controls.Add($row)
    $script:navButtons[$key] = $nb
    $script:navIndicators[$key] = $ind
    $script:navY += 32
    return $page
}

function Select-Page([string]$key) {
    if (-not $script:pages.ContainsKey($key)) { return }
    $script:activePage = $key
    foreach ($k in $script:pages.Keys) {
        $isAct = ($k -eq $key)
        $script:pages[$k].Visible = $isAct
        $script:navIndicators[$k].Visible = $isAct
        $btn = $script:navButtons[$k]
        $btn.BackColor = if ($isAct) { $C_Card } else { $C_Side }
        $btn.Font      = if ($isAct) { $F_Bold } else { $F_Base }
        $btn.ForeColor = if ($isAct) { $C_Accent } else { $C_Text }
    }
    $script:pages[$key].BringToFront()
    $lPageTitle.Text = $script:pageMeta[$key].title
    $lPageSub.Text   = $script:pageMeta[$key].sub
    if ($key -eq 'now') { Scroll-LogEnd }
    elseif ($key -eq 'ups' -and -not $script:upsScanned) { Refresh-UpsHardware }
    elseif ($key -eq 'sched') { Refresh-ScheduleSummary }
    elseif ($key -eq 'dwatch') { Refresh-DockerWatchdogStatus }
    elseif ($key -eq 'service') { Refresh-ServiceView }
}

# ==============================================================================
# РАЗДЕЛ 1: МОНИТОРИНГ И БЭКАП
# ==============================================================================
Add-NavSection 'Мониторинг и бэкап'

# --- 1. Бэкап сейчас ---
$pNow = New-Page 'now' '▶' 'Бэкап сейчас' 'Бэкап сейчас' 'Состояние текущего резервного копирования, управление и живой журнал.'

$cNowStat = New-Card '' 0 0 0 198 'Top'
$lNow = New-Object Windows.Forms.Label; $lNow.Dock = 'Top'; $lNow.Height = 76; $lNow.Font = $F_Base; $lNow.ForeColor = $C_Text
$lDown = New-Object Windows.Forms.Label; $lDown.Dock = 'Top'; $lDown.Height = 24; $lDown.Font = $F_Bold
$barNow = New-Object Windows.Forms.ProgressBar; $barNow.Dock = 'Top'; $barNow.Height = 18
$lDetail = New-Object Windows.Forms.Label; $lDetail.Dock = 'Top'; $lDetail.Height = 24; $lDetail.Font = $F_Bold; $lDetail.ForeColor = $C_Accent; $lDetail.Padding = New-Object Windows.Forms.Padding(0, 4, 0, 0)
$lEta = New-Object Windows.Forms.Label; $lEta.Dock = 'Top'; $lEta.Height = 22; $lEta.Font = $F_Bold; $lEta.ForeColor = $C_Success
$cNowStat.Controls.Add($lEta); $cNowStat.Controls.Add($lDetail); $cNowStat.Controls.Add($barNow); $cNowStat.Controls.Add($lDown); $cNowStat.Controls.Add($lNow)

$spNow1 = New-Object Windows.Forms.Panel; $spNow1.Dock = 'Top'; $spNow1.Height = 12; $spNow1.BackColor = $C_Bg

# Оценка полного бэкапа вычисляется асинхронно в фоне после показа окна
$script:idleEstimate = if ($WatchdogTab) { '' } else { 'Оценка размера полного бэкапа выполняется в фоне...' }

# Карточка кнопок управления бэкапом (внизу)
$cNowAct = New-Card '' 0 0 0 128 'Bottom'
$pRun = New-Object Windows.Forms.FlowLayoutPanel; $pRun.Dock = 'Top'; $pRun.Height = 40; $pRun.BackColor = $C_Card
$pBtn = New-Object Windows.Forms.FlowLayoutPanel; $pBtn.Dock = 'Top'; $pBtn.Height = 38; $pBtn.BackColor = $C_Card
$lNowHint = New-Object Windows.Forms.Label; $lNowHint.Dock = 'Bottom'; $lNowHint.Height = 20; $lNowHint.Font = $F_Small; $lNowHint.ForeColor = $C_Muted
$lNowHint.Text = 'Стоп и Пауза прерывают копирование и сразу запускают ВМ обратно. Пауза дольше суток = стоп.'

function Start-BackupNow([string]$part, [string]$only) {
    $argArr = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', (Join-Path $Dir 'Backup-VMs.ps1'), '-Part', $part, '-IgnoreBlockWindow')
    if ($only) { $argArr += @('-Only', $only) }
    $argLine = if (Get-Command Format-ProcessArgs -ErrorAction SilentlyContinue) { Format-ProcessArgs $argArr } else { ($argArr | ForEach-Object { if ($_ -match '\s') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' ' }
    Start-Process powershell.exe -ArgumentList $argLine -WindowStyle Hidden
    foreach ($x in $btAll, $btVMs, $btDock, $btOneVM) { if ($x) { $x.Enabled = $false } }
    $lNow.Text = "Запускаю: $(if ($only) { $only } else { @{ All = 'всё (Docker + ВМ)'; VMs = 'только ВМ'; Docker = 'только Docker' }[$part] })..."
    Select-Page 'now'
}

$btAll    = New-FlatButton '▶  Всё (Docker + ВМ)' 'primary'   180 32 { Start-BackupNow 'All' '' }
$btVMs    = New-FlatButton '▶  Только ВМ'         'secondary' 140 32 { Start-BackupNow 'VMs' '' }
$btDock   = New-FlatButton '▶  Только Docker'     'secondary' 150 32 { Start-BackupNow 'Docker' '' }
$btPause  = New-FlatButton '⏸  Пауза'             'secondary' 130 30 { Set-BackupCommand 'pause';  $lNow.Text += "`n→ отправлена команда «Пауза»..." }
$btResume = New-FlatButton '▶  Продолжить'        'success'   145 30 { Set-BackupCommand 'resume'; $lNow.Text += "`n→ отправлена команда «Продолжить»..." }
$btStop   = New-FlatButton '⏹  Стоп'              'danger'    120 30 {
    if ([Windows.Forms.MessageBox]::Show('Остановить бэкап? Текущая ВМ будет запущена обратно, остальные ВМ в этот раз не скопируются.', 'Стоп', 'YesNo', 'Question') -eq 'Yes') {
        Set-BackupCommand 'stop'; $lNow.Text += "`n→ отправлена команда «Стоп»..."
    }
}
foreach ($x in @($btAll, $btVMs, $btDock)) { $x.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0); $pRun.Controls.Add($x) }
foreach ($x in @($btPause, $btResume, $btStop)) { $x.Margin = New-Object Windows.Forms.Padding(0, 2, 8, 0); $pBtn.Controls.Add($x) }
$cNowAct.Controls.Add($lNowHint); $cNowAct.Controls.Add($pBtn); $cNowAct.Controls.Add($pRun)

$spNow2 = New-Object Windows.Forms.Panel; $spNow2.Dock = 'Bottom'; $spNow2.Height = 12; $spNow2.BackColor = $C_Bg

# Карточка журнала (Fill)
$cNowLog = New-Card 'Журнал выполнения' 0 0 0 0 'Fill'
$tbLog = New-Object Windows.Forms.TextBox
$tbLog.Dock = 'Fill'; $tbLog.Multiline = $true; $tbLog.ReadOnly = $true; $tbLog.ScrollBars = 'Vertical'
$tbLog.BorderStyle = 'None'; $tbLog.Font = $F_Mono; $tbLog.BackColor = $C_LogBg; $tbLog.ForeColor = $C_Text
$cNowLog.Controls.Add($tbLog); $tbLog.BringToFront()

$pNow.Controls.Add($cNowLog); $pNow.Controls.Add($spNow1); $pNow.Controls.Add($cNowStat); $pNow.Controls.Add($spNow2); $pNow.Controls.Add($cNowAct)

function Ago($iso) {
    if (-not $iso) { return '' }
    try { $d = (Get-Date) - [datetime]$iso; return ('{0} ч {1:D2} мин' -f [int][Math]::Floor($d.TotalHours), $d.Minutes) } catch { return '' }
}
function Get-LogTail([int]$n = 22) {
    try {
        $lines = foreach ($lf in 'Backup-VMs.log', 'Backup-Docker.log') {
            $p = Join-Path $Dir $lf
            if (Test-Path -LiteralPath $p) { Get-Content -LiteralPath $p -Tail 60 -Encoding utf8 -ErrorAction SilentlyContinue | Where-Object { $_ -match '^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d' -and $_ -notmatch 'robocopy ' } }
        }
        return (($lines | Sort-Object | Select-Object -Last $n | ForEach-Object { $_.Substring(11) }) -join "`r`n")
    } catch { return '' }
}
function Scroll-LogEnd { if ($tbLog.IsHandleCreated) { $tbLog.SelectionStart = $tbLog.TextLength; $tbLog.SelectionLength = 0; $tbLog.ScrollToCaret() } }

function Refresh-Now {
    try {
        $s = Get-BackupStatus
        $names = @{ running = '● идёт'; paused = '‖ на паузе'; finished = '✔ завершён'; stopped = '■ остановлен'; interrupted = '! прерван (процесс завершился)' }
        $log = Get-LogTail
        if ($tbLog.Text -ne $log) { $tbLog.Text = $log; Scroll-LogEnd }
        if (-not $s) {
            $lNow.Text = "Состояние: готов к запуску`nБэкап ещё не запускался с этой версией скриптов."; $lDetail.Text = ''; $lDown.Text = ''; $lEta.Text = $script:idleEstimate; $barNow.Value = 0
            foreach ($x in $btAll, $btVMs, $btDock, $btOneVM) { if ($x) { $x.Enabled = $true } }; $btPause.Enabled = $false; $btResume.Enabled = $false; $btStop.Enabled = $false
            return
        }
        $active = $s.state -in 'running', 'paused'
        $q = @($s.queue | Where-Object { $_ })
        $stateTitle = if ($s.state -and $names.ContainsKey([string]$s.state)) { $names[[string]$s.state] } else { [string]$s.state }
        $txt = "Состояние: $stateTitle`n"
        if ($active) {
            $txt += "Сейчас: $($s.vm)   (шаг $([int]$s.done + 1) из $($q.Count): $($q -join ' → '))`n"
            $st = @($s.steps | Where-Object { $_ })
            if ($st.Count) {
                $cs = [int]$s.step
                $txt += "Этапы:  " + ((0..($st.Count - 1) | ForEach-Object { if ($_ -lt $cs) { "✔ $($st[$_])" } elseif ($_ -eq $cs) { "▶ $($st[$_].ToUpper())" } else { $st[$_] } }) -join '  →  ') + "`n"
            } else { $txt += "Этап: $($s.phase)`n" }
            $who = if ($s.vm -eq 'Docker') { 'Контейнеры Docker' } else { "ВМ «$($s.vm)»" }
            if ($s.down) {
                $lDown.Text = "■ $who сейчас $(if ($s.vm -eq 'Docker') { 'НЕ РАБОТАЮТ' } else { 'НЕ РАБОТАЕТ' })$(if ($s.downSince) { " — простой $(Ago $s.downSince)" })"; $lDown.ForeColor = $C_Danger
            } else {
                $lDown.Text = "● $who $(if ($s.vm -eq 'Docker') { 'работают' } else { 'работает' })"; $lDown.ForeColor = $C_Success
            }
            $txt += "Всего идёт: $(Ago $s.started)$(if ($s.vmStarted) { "    этот шаг: $(Ago $s.vmStarted)" })"
            $speed = if ([double]$s.speed -gt 1MB) { [double]$s.speed } else { Get-LastSpeed }
            $cur = [int]$s.done
            $rest = 0.0; $vmsLeft = 0
            for ($k = $cur + 1; $k -lt $q.Count; $k++) {
                if ($s.sizes) { try { $rest += [double]($s.sizes.($q[$k])) } catch {} }
                if ($q[$k] -ne 'Docker') { $vmsLeft++ }
            }
            $curLeft = if ($null -ne $s.leftBytes) { [double]$s.leftBytes } elseif ($s.sizes -and $cur -ge 0 -and $cur -lt $q.Count) { try { [double]($s.sizes.($q[$cur])) } catch { 0.0 } } else { 0.0 }
            $sec = ($curLeft + $rest) / [Math]::Max(1.0, $speed) + 120 * $vmsLeft
            $endAt = (Get-Date).AddSeconds($sec)
            $lEta.Text = "Осталось ~{0} ч {1:D2} мин, окончание ~{2:HH:mm}{3}   ({4:N0} МБ/с)" -f `
                [int][Math]::Floor($sec / 3600), [int][Math]::Floor(($sec % 3600) / 60), $endAt, $(if ($endAt.Date -ne (Get-Date).Date) { $endAt.ToString(' (dd.MM)') } else { '' }), ($speed / 1MB)
            $barNow.Value = [Math]::Max(0, [Math]::Min(100, [int]$s.percent))
            $lDetail.Text = $(if ($s.detail) { "Этот шаг: $([int]$s.percent)%  —  $($s.detail)" } else { '' })
        } else {
            $stStr = try { if ($s.started) { ([datetime]$s.started).ToString('dd.MM HH:mm') } else { '—' } } catch { [string]$s.started }
            $fnStr = try { if ($s.finished) { "    закончен: $(([datetime]$s.finished).ToString('dd.MM HH:mm'))" } else { '' } } catch { '' }
            $txt += "Начат: $stStr$fnStr`nОчередь: $($q -join ', ')"
            $barNow.Value = $(if ($s.state -eq 'finished') { 100 } else { 0 }); $lDetail.Text = ''; $lDown.Text = ''
            $lEta.Text = $script:idleEstimate
        }
        $cmd = Get-BackupCommand; if ($cmd -and $active) { $txt += "`n→ ожидает выполнения команда: $cmd" }
        $lNow.Text = $txt
        foreach ($x in $btAll, $btVMs, $btDock, $btOneVM) { if ($x) { $x.Enabled = -not $active } }
        $btPause.Enabled = $s.state -eq 'running'; $btResume.Enabled = $s.state -eq 'paused'; $btStop.Enabled = $active
    } catch {
        $lNow.Text = "Не удалось прочитать backup-status.json: $($_.Exception.Message)"
        foreach ($x in $btAll, $btVMs, $btDock, $btOneVM) { if ($x) { $x.Enabled = $true } }
    }
}

# --- 1б. Восстановление и проверка целостности ---
$pRest = New-Page 'restore' '♻' 'Восстановление' 'Восстановление из бэкапа и проверка целостности' 'Выбор конкретной копии по дате (последняя или исторические версии), закрепление копий и проверка SHA256.'
$script:restProc = $null; $script:restResFile = ''; $script:restAction = ''

$cRestTop = New-Card '' 0 0 0 64 'Top'
$pRestSel = New-Object Windows.Forms.FlowLayoutPanel; $pRestSel.Dock = 'Fill'; $pRestSel.BackColor = $C_Card; $pRestSel.Padding = New-Object Windows.Forms.Padding(0, 4, 0, 0)
$lRestKind = New-Object Windows.Forms.Label; $lRestKind.Text = 'Тип:'; $lRestKind.AutoSize = $true; $lRestKind.Margin = New-Object Windows.Forms.Padding(0, 6, 4, 0)
$cbRestKind = New-Object Windows.Forms.ComboBox; $cbRestKind.DropDownStyle = 'DropDownList'; $cbRestKind.Width = 175; $cbRestKind.Margin = New-Object Windows.Forms.Padding(0, 2, 10, 0)
[void]$cbRestKind.Items.Add('Виртуальная машина'); [void]$cbRestKind.Items.Add('Том Docker'); [void]$cbRestKind.Items.Add('Файлы проектов Docker')
$cbRestKind.SelectedIndex = 0
$lRestObj = New-Object Windows.Forms.Label; $lRestObj.Text = 'Объект:'; $lRestObj.AutoSize = $true; $lRestObj.Margin = New-Object Windows.Forms.Padding(0, 6, 4, 0)
$cbRestObj = New-Object Windows.Forms.ComboBox; $cbRestObj.DropDownStyle = 'DropDownList'; $cbRestObj.Width = 225; $cbRestObj.Margin = New-Object Windows.Forms.Padding(0, 2, 10, 0)
$btRestLoad = New-FlatButton 'Загрузить копии' 'primary' 145 28 $null
foreach ($c in @($lRestKind, $cbRestKind, $lRestObj, $btRestLoad)) { $pRestSel.Controls.Add($c) }
$cRestTop.Controls.Add($pRestSel)

$spRs1 = New-Object Windows.Forms.Panel; $spRs1.Dock = 'Top'; $spRs1.Height = 10; $spRs1.BackColor = $C_Bg
$cRestList = New-Card 'Доступные копии в хранилище (последняя и исторические версии _versions)' 0 0 0 0 'Fill'
$lvRest = New-Object Windows.Forms.ListView; $lvRest.View = 'Details'; $lvRest.FullRowSelect = $true; $lvRest.GridLines = $true; $lvRest.BorderStyle = 'None'; $lvRest.Dock = 'Fill'; $lvRest.Font = $F_Base
[void]$lvRest.Columns.Add('Копия / Дата', 210); [void]$lvRest.Columns.Add('Размер', 95); [void]$lvRest.Columns.Add('SHA256 манифест', 120); [void]$lvRest.Columns.Add('Статус', 105); [void]$lvRest.Columns.Add('Путь', 235)
$cRestList.Controls.Add($lvRest); $lvRest.BringToFront()

$spRs2 = New-Object Windows.Forms.Panel; $spRs2.Dock = 'Bottom'; $spRs2.Height = 10; $spRs2.BackColor = $C_Bg
$cRestAct = New-Card '' 0 0 0 144 'Bottom'
$pRestAlt = New-Object Windows.Forms.FlowLayoutPanel; $pRestAlt.Dock = 'Top'; $pRestAlt.Height = 34; $pRestAlt.BackColor = $C_Card
$lRestAlt = New-Object Windows.Forms.Label; $lRestAlt.Text = 'В другую папку (опц.):'; $lRestAlt.AutoSize = $true; $lRestAlt.Margin = New-Object Windows.Forms.Padding(0, 6, 4, 0)
$tbRestAlt = New-Object Windows.Forms.TextBox; $tbRestAlt.Width = 265; $tbRestAlt.Margin = New-Object Windows.Forms.Padding(0, 3, 6, 0)
$btRestAlt = New-FlatButton 'Обзор...' 'secondary' 78 26 { $p = Pick-Folder $tbRestAlt.Text 'Альтернативная папка для восстановления'; if ($p) { $tbRestAlt.Text = $p } }; $btRestAlt.Margin = New-Object Windows.Forms.Padding(0, 1, 8, 0)
$chkRestStart = New-Object Windows.Forms.CheckBox; $chkRestStart.Text = 'Запустить ВМ после восст.'; $chkRestStart.AutoSize = $true; $chkRestStart.Checked = $true; $chkRestStart.Margin = New-Object Windows.Forms.Padding(0, 4, 0, 0)
foreach ($c in @($lRestAlt, $tbRestAlt, $btRestAlt, $chkRestStart)) { $pRestAlt.Controls.Add($c) }

$pRestBtns = New-Object Windows.Forms.FlowLayoutPanel; $pRestBtns.Dock = 'Top'; $pRestBtns.Height = 38; $pRestBtns.BackColor = $C_Card; $pRestBtns.Padding = New-Object Windows.Forms.Padding(0, 4, 0, 0)
$btRestRun    = New-FlatButton '♻ Восстановить копию' 'primary'   180 30 $null; $btRestRun.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0)
$btRestVerify = New-FlatButton '✔ Проверить копию'    'secondary' 155 30 $null; $btRestVerify.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0)
$btRestVerAll = New-FlatButton '✔ Проверить всё'      'secondary' 135 30 $null; $btRestVerAll.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0)
$btRestPin    = New-FlatButton '📌 Закрепить / снять' 'secondary' 155 30 $null
foreach ($c in @($btRestRun, $btRestVerify, $btRestVerAll, $btRestPin)) { $pRestBtns.Controls.Add($c) }

$lRestStatus = New-Object Windows.Forms.Label; $lRestStatus.Dock = 'Fill'; $lRestStatus.Font = $F_Small; $lRestStatus.ForeColor = $C_Muted
$lRestStatus.Text = 'Выберите объект и нажмите «Загрузить копии». Закреплённые версии (.pinned) не удаляются при ротации.'
$cRestAct.Controls.Add($lRestStatus); $cRestAct.Controls.Add($pRestBtns); $cRestAct.Controls.Add($pRestAlt); $lRestStatus.BringToFront()
$pRest.Controls.Add($cRestList); $pRest.Controls.Add($spRs1); $pRest.Controls.Add($cRestTop); $pRest.Controls.Add($spRs2); $pRest.Controls.Add($cRestAct)

function Fill-RestoreObjects {
    $cbRestObj.Items.Clear()
    $idx = $cbRestKind.SelectedIndex
    if ($idx -eq 0) {
        $srcVms = if ($script:vmItems) { $script:vmItems } else { @($b.vms) }
        foreach ($v in $srcVms) { [void]$cbRestObj.Items.Add([string]$v.name) }
        $cbRestObj.Enabled = $true; $chkRestStart.Enabled = $true; $tbRestAlt.Enabled = $true; $btRestAlt.Enabled = $true
    } elseif ($idx -eq 1) {
        foreach ($v in @($b.docker.volumes | Where-Object { $_ })) { [void]$cbRestObj.Items.Add([string]$v.name) }
        $cbRestObj.Enabled = $true; $chkRestStart.Enabled = $false; $tbRestAlt.Enabled = $false; $btRestAlt.Enabled = $false
    } else {
        [void]$cbRestObj.Items.Add('Docker (файлы проектов)')
        $cbRestObj.Enabled = $false; $chkRestStart.Enabled = $false; $tbRestAlt.Enabled = $true; $btRestAlt.Enabled = $true
    }
    if ($cbRestObj.Items.Count -gt 0) { $cbRestObj.SelectedIndex = 0 }
}
$cbRestKind.Add_SelectedIndexChanged({ Fill-RestoreObjects; $lvRest.Items.Clear() })
Fill-RestoreObjects

function Refresh-RestoreVersions {
    $lvRest.Items.Clear()
    $form.Cursor = [Windows.Forms.Cursors]::WaitCursor
    $lRestStatus.Text = 'Подключаюсь к хранилищу и сканирую копии...'; $lRestStatus.ForeColor = $C_Accent; $form.Refresh()
    try {
        $idx = $cbRestKind.SelectedIndex
        $objName = [string]$cbRestObj.SelectedItem
        $vmPool = if ($script:vmItems) { $script:vmItems } else { @($b.vms) }
        $destPath = if ($idx -eq 0) {
            ($vmPool | Where-Object { $_.name -eq $objName } | Select-Object -First 1).dest
        } else { [string]$b.docker.dest }
        if (-not $destPath) { throw 'Путь бэкапа не задан.' }
        $nc = Connect-NasShare $destPath $Dir
        if (-not $nc.ok) { throw $nc.message }
        $vers = @(Get-BackupVersions $destPath)
        foreach ($v in $vers) {
            $it = New-Object Windows.Forms.ListViewItem([string]$v.label)
            [void]$it.SubItems.Add((Format-Size ([double]$v.sizeBytes)))
            [void]$it.SubItems.Add($(if ($v.hasManifest) { '✔ Есть' } else { '— Нет' }))
            [void]$it.SubItems.Add($(if ($v.isLatest) { 'Последняя' } elseif ($v.pinned) { '📌 Закреплена' } else { 'Архив' }))
            [void]$it.SubItems.Add([string]$v.path)
            $it.Tag = $v
            [void]$lvRest.Items.Add($it)
        }
        $lRestStatus.Text = if ($vers.Count) { "Найдено копий: $($vers.Count) в $destPath" } else { "Копии не найдены в $destPath" }
        $lRestStatus.ForeColor = if ($vers.Count) { $C_Success } else { $C_Warn }
    } catch {
        $lRestStatus.Text = "Ошибка загрузки копий: $_"; $lRestStatus.ForeColor = $C_Danger
    } finally { $form.Cursor = [Windows.Forms.Cursors]::Default }
}
$btRestLoad.Add_Click({ Refresh-RestoreVersions })

$restTimer = New-Object Windows.Forms.Timer; $restTimer.Interval = 500
function Start-RestoreOrVerify([string]$scriptToRun, [string]$actionLabel, [string[]]$extraArgs) {
    if ($script:restProc) { return }
    if (-not (Test-Path -LiteralPath $scriptToRun)) { [Windows.Forms.MessageBox]::Show("Не найден скрипт $scriptToRun", 'Ошибка', 'OK', 'Error') | Out-Null; return }
    $script:restAction = $actionLabel
    $script:restResFile = Join-Path ([IO.Path]::GetTempPath()) ("bm-rv-" + [guid]::NewGuid().ToString('N') + '.json')
    $argParts = @('-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', $scriptToRun) + $extraArgs + @('-ResultFile', $script:restResFile)
    $psi = New-Object Diagnostics.ProcessStartInfo 'powershell.exe'
    $psi.Arguments = Format-ProcessArgs $argParts; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $script:restProc = [Diagnostics.Process]::Start($psi)
    foreach ($x in @($btRestRun, $btRestVerify, $btRestVerAll, $btRestLoad)) { $x.Enabled = $false }
    $lRestStatus.Text = "$actionLabel — выполняется в фоне..."; $lRestStatus.ForeColor = $C_Accent
    $restTimer.Start()
}
$restTimer.Add_Tick({
    if (-not $script:restProc -or -not $script:restProc.HasExited) { return }
    $restTimer.Stop()
    $ec = $script:restProc.ExitCode
    try { $script:restProc.Dispose() } catch {}
    $script:restProc = $null
    $res = $null
    if ($script:restResFile -and (Test-Path -LiteralPath $script:restResFile)) {
        try { $res = Get-Content -LiteralPath $script:restResFile -Raw -Encoding utf8 | ConvertFrom-Json } catch {}
        Remove-Item -LiteralPath $script:restResFile -Force -ErrorAction SilentlyContinue
    }
    foreach ($x in @($btRestRun, $btRestVerify, $btRestVerAll, $btRestLoad)) { $x.Enabled = $true }
    if (-not $res) { $res = [pscustomobject]@{ ok = ($ec -eq 0); message = "Операция «$($script:restAction)» завершилась с кодом $ec." } }
    $lRestStatus.Text = $res.message
    $lRestStatus.ForeColor = if ($res.ok) { $C_Success } else { $C_Danger }
    [Windows.Forms.MessageBox]::Show($res.message, $script:restAction, 'OK', $(if ($res.ok) { 'Information' } else { 'Error' })) | Out-Null
})

$btRestRun.Add_Click({
    if ($lvRest.SelectedItems.Count -eq 0) { [Windows.Forms.MessageBox]::Show('Выберите копию в списке.', 'Восстановление', 'OK', 'Information') | Out-Null; return }
    $ver = $lvRest.SelectedItems[0].Tag
    $kindStr = @('VM', 'DockerVolume', 'DockerFiles')[$cbRestKind.SelectedIndex]
    $objName = [string]$cbRestObj.SelectedItem
    $altDir  = $tbRestAlt.Text.Trim()
    $ask = "Восстановить «$objName» ($kindStr) из копии:`n$($ver.path)?`n`nТекущие данные $(if ($altDir) { "в $altDir" } else { 'объекта' }) будут заменены. Продолжить?"
    if ([Windows.Forms.MessageBox]::Show($ask, 'Подтверждение восстановления', 'YesNo', 'Warning') -ne 'Yes') { return }
    $ea = @('-Kind', $kindStr, '-Name', $objName, '-VersionPath', [string]$ver.path)
    if ($altDir) { $ea += @('-TargetDir', $altDir) }
    if ($kindStr -eq 'VM' -and $chkRestStart.Checked) { $ea += '-AutoStart' }
    Start-RestoreOrVerify $restoreScript "Восстановление «$objName»" $ea
})
$btRestVerify.Add_Click({
    if ($lvRest.SelectedItems.Count -eq 0) { [Windows.Forms.MessageBox]::Show('Выберите копию для проверки.', 'Проверка целостности', 'OK', 'Information') | Out-Null; return }
    $ver = $lvRest.SelectedItems[0].Tag
    Start-RestoreOrVerify $verifyScript 'Проверка целостности (SHA256)' @('-BackupDir', [string]$ver.path)
})
$btRestVerAll.Add_Click({
    Start-RestoreOrVerify $verifyScript 'Проверка всех бэкапов' @('-All', '-NotifyTelegram')
})
$btRestPin.Add_Click({
    if ($lvRest.SelectedItems.Count -eq 0) { return }
    $ver = $lvRest.SelectedItems[0].Tag
    if ($ver.isLatest) { [Windows.Forms.MessageBox]::Show('Текущая («Последняя») копия и так не удаляется. Закреплять можно архивные копии из _versions.', 'Закрепление', 'OK', 'Information') | Out-Null; return }
    try { Set-BackupVersionPinned ([string]$ver.path) (-not [bool]$ver.pinned); Refresh-RestoreVersions }
    catch { [Windows.Forms.MessageBox]::Show("Ошибка: $_", 'Ошибка', 'OK', 'Error') | Out-Null }
})

# --- 2. Бэкап ВМ ---
$scTaskLabel = if ($b.schedule -and $b.schedule.taskName) { [string]$b.schedule.taskName } else { 'BackupManager' }
$pVms = New-Page 'vms' '🖥' 'Бэкап ВМ' 'Виртуальные машины VMware' "Задача «$scTaskLabel» · Назначение: $($b.nas). Новые ВМ из VMware определяются автоматически или добавляются кнопкой ниже."

$cVmList = New-Card 'Отметьте ВМ для резервного копирования (копируются от меньшей к большей)' 0 0 0 0 'Fill'
$lbBackup = New-Object Windows.Forms.CheckedListBox
$lbBackup.Dock = 'Fill'; $lbBackup.CheckOnClick = $true; $lbBackup.IntegralHeight = $false; $lbBackup.BorderStyle = 'None'; $lbBackup.Font = $F_Base
$modeNames = @{ 'shutdown' = 'выключать штатно'; 'suspend' = 'приостанавливать' }
$script:vmItems = New-Object System.Collections.ArrayList
foreach ($v in @($b.vms | Where-Object { $_ })) {
    $kc = if ($null -ne $v.PSObject.Properties['keepCopies'] -and [int]$v.keepCopies -ge 1) { [int]$v.keepCopies } else { 1 }
    $isMan = ($null -ne $v.PSObject.Properties['manual'] -and [bool]$v.manual)
    [void]$script:vmItems.Add([pscustomobject]@{
        name       = [string]$v.name
        enabled    = [bool]$v.enabled
        mode       = $(if ($v.mode -eq 'suspend') { 'suspend' } else { 'shutdown' })
        keepCopies = $kc
        manual     = $isMan
        vmx        = [string]$v.vmx
        dest       = [string]$v.dest
        extraFiles = @($v.extraFiles | Where-Object { $_ })
    })
}
function VMText($k) {
    $v = $script:vmItems[$k]
    $extTxt = if ($v.extraFiles -and @($v.extraFiles).Count -gt 0) { ", дисков: +$(@($v.extraFiles).Count)" } else { '' }
    "{0}   [{1}, копий: {2}{3}]   →  {4}" -f $v.name, $modeNames[$v.mode], $v.keepCopies, $extTxt, $v.dest
}
function Rebuild-VmListBox([int]$selectIdx = -1) {
    $lbBackup.Items.Clear()
    for ($k = 0; $k -lt $script:vmItems.Count; $k++) {
        $i = $lbBackup.Items.Add((VMText $k))
        $lbBackup.SetItemChecked($i, [bool]$script:vmItems[$k].enabled)
    }
    if ($selectIdx -ge 0 -and $selectIdx -lt $lbBackup.Items.Count) { $lbBackup.SelectedIndex = $selectIdx }
    $hasSel = ($lbBackup.SelectedIndex -ge 0)
    if ($cbMode) { $cbMode.Enabled = $hasSel; $numVmKeep.Enabled = $hasSel }
}
$lbBackup.Add_ItemCheck({
    param($s, $e)
    if ($e.Index -ge 0 -and $e.Index -lt $script:vmItems.Count) {
        $script:vmItems[$e.Index].enabled = ($e.NewValue -eq [Windows.Forms.CheckState]::Checked)
    }
})
$cVmList.Controls.Add($lbBackup); $lbBackup.BringToFront()

$spVm = New-Object Windows.Forms.Panel; $spVm.Dock = 'Bottom'; $spVm.Height = 12; $spVm.BackColor = $C_Bg
$cVmMode = New-Card '' 0 0 0 104 'Bottom'
$pMode = New-Object Windows.Forms.FlowLayoutPanel; $pMode.Dock = 'Top'; $pMode.Height = 38; $pMode.BackColor = $C_Card; $pMode.Padding = New-Object Windows.Forms.Padding(0, 2, 0, 0)
$lMode = New-Object Windows.Forms.Label; $lMode.Text = 'Остановка:'; $lMode.AutoSize = $true; $lMode.Margin = New-Object Windows.Forms.Padding(0, 6, 4, 0)
$cbMode = New-Object Windows.Forms.ComboBox; $cbMode.DropDownStyle = 'DropDownList'; $cbMode.Width = 240; $cbMode.Enabled = $false; $cbMode.Margin = New-Object Windows.Forms.Padding(0, 3, 10, 0)
[void]$cbMode.Items.Add('выключать штатно (рекомендуется)'); [void]$cbMode.Items.Add('приостанавливать (быстрее)')
$lVmKeep = New-Object Windows.Forms.Label; $lVmKeep.Text = 'Копий (рек. 2–3):'; $lVmKeep.AutoSize = $true; $lVmKeep.Margin = New-Object Windows.Forms.Padding(0, 6, 4, 0)
$numVmKeep = New-Object Windows.Forms.NumericUpDown; $numVmKeep.Minimum = 1; $numVmKeep.Maximum = 30; $numVmKeep.Value = 1; $numVmKeep.Width = 52; $numVmKeep.Enabled = $false; $numVmKeep.Margin = New-Object Windows.Forms.Padding(0, 3, 10, 0)
$lbBackup.Add_SelectedIndexChanged({
    $k = $lbBackup.SelectedIndex
    if ($k -ge 0 -and $k -lt $script:vmItems.Count) {
        $cbMode.Enabled = $true; $numVmKeep.Enabled = $true; $script:modeLock = $true
        $cbMode.SelectedIndex = $(if ($script:vmItems[$k].mode -eq 'suspend') { 1 } else { 0 })
        $numVmKeep.Value = [Math]::Max(1, [Math]::Min(30, [int]$script:vmItems[$k].keepCopies))
        $script:modeLock = $false
    } else {
        $cbMode.Enabled = $false; $numVmKeep.Enabled = $false
    }
})
$cbMode.Add_SelectedIndexChanged({ $k = $lbBackup.SelectedIndex; if ($k -ge 0 -and -not $script:modeLock) { $script:vmItems[$k].mode = $(if ($cbMode.SelectedIndex -eq 1) { 'suspend' } else { 'shutdown' }); $chk = $lbBackup.GetItemChecked($k); $lbBackup.Items[$k] = (VMText $k); $lbBackup.SetItemChecked($k, $chk) } })
$numVmKeep.Add_ValueChanged({ $k = $lbBackup.SelectedIndex; if ($k -ge 0 -and -not $script:modeLock) { $script:vmItems[$k].keepCopies = [int]$numVmKeep.Value; $chk = $lbBackup.GetItemChecked($k); $lbBackup.Items[$k] = (VMText $k); $lbBackup.SetItemChecked($k, $chk) } })
$btOneVM = New-FlatButton '▶ Бэкап ВМ' 'primary' 118 30 {
    $k = $lbBackup.SelectedIndex
    if ($k -lt 0) { [Windows.Forms.MessageBox]::Show('Сначала выберите ВМ в списке.', 'Бэкап ВМ', 'OK', 'Information') | Out-Null; return }
    $n = $script:vmItems[$k].name
    $origVm = $b.vms | Where-Object { $_.vmx -eq $script:vmItems[$k].vmx } | Select-Object -First 1
    $savedMode = if ($origVm -and $origVm.mode -eq 'suspend') { 'suspend' } else { 'shutdown' }
    if (-not $origVm -or $script:vmItems[$k].mode -ne $savedMode) {
        $saveAns = [Windows.Forms.MessageBox]::Show("Параметры ВМ «$n» изменены или ВМ только добавлена. Сохранить перед запуском?", 'Несохранённые изменения', 'YesNoCancel', 'Question')
        if ($saveAns -eq 'Cancel') { return }
        if ($saveAns -eq 'Yes') {
            $b.vms = @($script:vmItems)
            Save-BackupConfig $b $bPath
        }
    }
    if ([Windows.Forms.MessageBox]::Show("Сделать бэкап ВМ «$n» сейчас? На время копирования она будет $(if ($script:vmItems[$k].mode -eq 'suspend') {'приостановлена'} else {'выключена'}).", 'Бэкап ВМ', 'YesNo', 'Question') -eq 'Yes') { Start-BackupNow 'VMs' $n }
}
$pMode.Controls.Add($lMode); $pMode.Controls.Add($cbMode); $pMode.Controls.Add($lVmKeep); $pMode.Controls.Add($numVmKeep); $pMode.Controls.Add($btOneVM)

$pVmEdit = New-Object Windows.Forms.FlowLayoutPanel; $pVmEdit.Dock = 'Top'; $pVmEdit.Height = 36; $pVmEdit.BackColor = $C_Card; $pVmEdit.Padding = New-Object Windows.Forms.Padding(0, 4, 0, 0)
$btVmAdd = New-FlatButton '+ Добавить ВМ (.vmx)...' 'secondary' 175 28 {
    $ofd = New-Object Windows.Forms.OpenFileDialog
    $ofd.Filter = 'Виртуальная машина VMware (*.vmx)|*.vmx|Все файлы (*.*)|*.*'
    $ofd.Title  = 'Выберите .vmx файл виртуальной машины'
    try {
        if ($ofd.ShowDialog($form) -ne 'OK') { return }
        $vmxPath = $ofd.FileName
        if ($script:vmItems | Where-Object { $_.vmx -eq $vmxPath }) {
            [Windows.Forms.MessageBox]::Show('Эта ВМ уже есть в списке.', 'Бэкап ВМ', 'OK', 'Information') | Out-Null; return
        }
        $vmName = [IO.Path]::GetFileNameWithoutExtension($vmxPath)
        try {
            $dn = Select-String -LiteralPath $vmxPath -Pattern '^\s*displayName\s*=\s*"([^"]+)"' -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($dn -and $dn.Matches[0].Groups[1].Value) { $vmName = $dn.Matches[0].Groups[1].Value }
        } catch {}
        $extDisks = @(Get-ExternalDisks $vmxPath)
        $effNow = Get-EffectiveTargetsFromUI
        $baseDest = if ($effNow.vmDest) { $effNow.vmDest } else { [string]$b.nas }
        $safeFolder = $vmName -replace '[\\/:*?"<>|]', '_'
        $vmDest = if ($baseDest) { Join-Path $baseDest $safeFolder } else { $safeFolder }
        $newIdx = $script:vmItems.Add([pscustomobject]@{
            name = $vmName; enabled = $true; mode = 'shutdown'; keepCopies = 2; manual = $true
            vmx = $vmxPath; dest = $vmDest; extraFiles = $extDisks
        })
        Rebuild-VmListBox $newIdx
        if (-not ($script:autoItems | Where-Object { $_.vmx -eq $vmxPath })) {
            [void]$script:autoItems.Add([pscustomobject]@{ name = $vmName; enabled = $false; vmx = $vmxPath })
            $ai = $lbAuto.Items.Add(("{0}     ({1})" -f $vmName, $vmxPath)); $lbAuto.SetItemChecked($ai, $false)
        }
        if (-not ($script:watchItems | Where-Object { $_.vmx -eq $vmxPath })) {
            [void]$script:watchItems.Add([pscustomobject]@{ name = $vmName; enabled = $false; vmx = $vmxPath })
            $wi = $lbWatch.Items.Add(("{0}     ({1})" -f $vmName, $vmxPath)); $lbWatch.SetItemChecked($wi, $false)
        }
        Fill-RestoreObjects
    } finally { $ofd.Dispose() }
}; $btVmAdd.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0)

$btVmDest = New-FlatButton 'Папка бэкапа...' 'secondary' 130 28 {
    $k = $lbBackup.SelectedIndex; if ($k -lt 0) { return }
    $newD = Show-PathInputDialog "Папка бэкапа для «$($script:vmItems[$k].name)»" 'Укажите локальную папку или сетевой путь (\\NAS\Share\VM):' $script:vmItems[$k].dest
    if ($newD) { $script:vmItems[$k].dest = $newD; $chk = $lbBackup.GetItemChecked($k); $lbBackup.Items[$k] = (VMText $k); $lbBackup.SetItemChecked($k, $chk) }
}; $btVmDest.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0)

$btVmExt = New-FlatButton 'Внешние диски...' 'secondary' 135 28 {
    $k = $lbBackup.SelectedIndex; if ($k -lt 0) { return }
    $resList = Show-StringListDialog "Внешние диски ВМ «$($script:vmItems[$k].name)»" 'Диски .vmdk, лежащие вне папки ВМ (копируются в подпапку _external). Обычно определяются автоматически из .vmx.' @($script:vmItems[$k].extraFiles) -BrowseFile -FileFilter 'Диск VMware (*.vmdk)|*.vmdk|Все файлы (*.*)|*.*'
    if ($null -ne $resList) { $script:vmItems[$k].extraFiles = @($resList); $chk = $lbBackup.GetItemChecked($k); $lbBackup.Items[$k] = (VMText $k); $lbBackup.SetItemChecked($k, $chk) }
}; $btVmExt.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0)

$btVmDel = New-FlatButton 'Удалить ВМ' 'danger' 105 28 {
    $k = $lbBackup.SelectedIndex; if ($k -lt 0) { return }
    $nm = $script:vmItems[$k].name
    if ([Windows.Forms.MessageBox]::Show("Убрать ВМ «$nm» из списка бэкапа? Сами файлы ВМ на диске не удаляются.", 'Удалить ВМ', 'YesNo', 'Question') -eq 'Yes') {
        $script:vmItems.RemoveAt($k)
        Rebuild-VmListBox ([Math]::Min($k, $script:vmItems.Count - 1))
        Fill-RestoreObjects
    }
}
foreach ($c in @($btVmAdd, $btVmDest, $btVmExt, $btVmDel)) { $pVmEdit.Controls.Add($c) }

$cVmMode.Controls.Add($pVmEdit); $cVmMode.Controls.Add($pMode)
Rebuild-VmListBox
$pVms.Controls.Add($cVmList); $pVms.Controls.Add($spVm); $pVms.Controls.Add($cVmMode)

# --- 3. Docker и тома ---
$pDock = New-Page 'docker' '🐳' 'Docker и тома' 'Docker Desktop и тома' 'Копирование проектов и томов Docker через локальный буфер с минимальным простоем.'
$script:dockKeepArchives = @($b.docker.keepArchives | Where-Object { $_ })

$cDockTop = New-Card '' 0 0 0 102 'Top'
$chkDock = New-Object Windows.Forms.CheckBox
$chkDock.Text = "Включить бэкап Docker ($($b.docker.files) + отмеченные тома → $($b.docker.dest))"
$chkDock.Dock = 'Top'; $chkDock.Height = 26; $chkDock.Font = $F_Bold; $chkDock.Checked = [bool]$b.docker.enabled
$pDockKeep = New-Object Windows.Forms.FlowLayoutPanel; $pDockKeep.Dock = 'Top'; $pDockKeep.Height = 30; $pDockKeep.BackColor = $C_Card
$lDockKeep = New-Object Windows.Forms.Label; $lDockKeep.Text = 'Хранить копий Docker (рек. 3–5):'; $lDockKeep.AutoSize = $true; $lDockKeep.Margin = New-Object Windows.Forms.Padding(0, 6, 6, 0)
$numDockKeep = New-Object Windows.Forms.NumericUpDown; $numDockKeep.Minimum = 1; $numDockKeep.Maximum = 30; $numDockKeep.Width = 56; $numDockKeep.Margin = New-Object Windows.Forms.Padding(0, 3, 12, 0)
$numDockKeep.Value = if ($null -ne $b.docker.PSObject.Properties['keepCopies'] -and [int]$b.docker.keepCopies -ge 1) { [Math]::Min(30, [int]$b.docker.keepCopies) } else { 3 }
$lDockKeepHint = New-Object Windows.Forms.Label; $lDockKeepHint.Text = '(1 = одна актуальная копия; >1 = архив _versions\дата)'; $lDockKeepHint.AutoSize = $true; $lDockKeepHint.Font = $F_Small; $lDockKeepHint.ForeColor = $C_Muted; $lDockKeepHint.Margin = New-Object Windows.Forms.Padding(0, 7, 0, 0)
$pDockKeep.Controls.Add($lDockKeep); $pDockKeep.Controls.Add($numDockKeep); $pDockKeep.Controls.Add($lDockKeepHint)
$lDock = New-Object Windows.Forms.Label; $lDock.Dock = 'Top'; $lDock.Height = 22; $lDock.Font = $F_Small; $lDock.ForeColor = $C_Muted
$lDock.Text = if ($dockerUp) { 'Тома копируются папками с сохранением прав (.docker-perms) и симлинков (.docker-symlinks).' } else { 'Docker сейчас не запущен — показан последний известный список томов (нажмите «Обновить тома» после запуска Docker).' }
$cDockTop.Controls.Add($lDock); $cDockTop.Controls.Add($pDockKeep); $cDockTop.Controls.Add($chkDock)

$spDk1 = New-Object Windows.Forms.Panel; $spDk1.Dock = 'Top'; $spDk1.Height = 12; $spDk1.BackColor = $C_Bg
$cDockList = New-Card 'Тома Docker для резервного копирования' 0 0 0 0 'Fill'
$lbDock = New-Object Windows.Forms.CheckedListBox
$lbDock.Dock = 'Fill'; $lbDock.CheckOnClick = $true; $lbDock.IntegralHeight = $false; $lbDock.BorderStyle = 'None'; $lbDock.Font = $F_Base
foreach ($v in @($b.docker.volumes | Where-Object { $_ })) { $i = $lbDock.Items.Add($v.name); $lbDock.SetItemChecked($i, [bool]$v.enabled) }
$pDkBtns = New-Object Windows.Forms.FlowLayoutPanel; $pDkBtns.Dock = 'Bottom'; $pDkBtns.Height = 40; $pDkBtns.BackColor = $C_Card; $pDkBtns.Padding = New-Object Windows.Forms.Padding(0, 6, 0, 0)
foreach ($x in @(@('Отметить все', $true), @('Снять все', $false))) {
    $val = $x[1]
    $bt = New-FlatButton $x[0] 'secondary' 115 28 ({ for ($k = 0; $k -lt $lbDock.Items.Count; $k++) { $lbDock.SetItemChecked($k, $val) } }.GetNewClosure())
    $bt.Margin = New-Object Windows.Forms.Padding(0, 0, 6, 0)
    $pDkBtns.Controls.Add($bt)
}
$btDkRefresh = New-FlatButton 'Обновить тома' 'secondary' 120 28 {
    $nowVols = Get-DockerVolumesNow
    if ($null -eq $nowVols) { [Windows.Forms.MessageBox]::Show('Docker Desktop сейчас не запущен.', 'Тома Docker', 'OK', 'Warning') | Out-Null; return }
    $curState = @{}
    for ($k = 0; $k -lt $lbDock.Items.Count; $k++) { $curState[[string]$lbDock.Items[$k]] = $lbDock.GetItemChecked($k) }
    $lbDock.Items.Clear()
    $newVolObjs = @()
    foreach ($vn in ($nowVols | Sort-Object)) {
        $isOn = if ($curState.ContainsKey($vn)) { $curState[$vn] } else { $true }
        $idx = $lbDock.Items.Add($vn); $lbDock.SetItemChecked($idx, $isOn)
        $newVolObjs += [pscustomobject]@{ name = $vn; enabled = $isOn }
    }
    $b.docker | Add-Member -NotePropertyName volumes -NotePropertyValue @($newVolObjs) -Force
    Fill-RestoreObjects
    $lDock.Text = "Найдено томов Docker: $($nowVols.Count). Отметьте нужные и нажмите «Сохранить всё»."
}; $btDkRefresh.Margin = New-Object Windows.Forms.Padding(0, 0, 6, 0)
$btDkKeepArch = New-FlatButton "📌 Вечные архивы ($($script:dockKeepArchives.Count))" 'secondary' 165 28 {
    $sugg = @(for ($k = 0; $k -lt $lbDock.Items.Count; $k++) { [string]$lbDock.Items[$k] })
    $resA = Show-StringListDialog 'Вечные архивы томов Docker (keepArchives)' 'Копии этих томов на NAS НИКОГДА не удаляются автоматически, даже если сам том удалён из Docker более 30 дней назад.' $script:dockKeepArchives -Suggestions $sugg
    if ($null -ne $resA) {
        $script:dockKeepArchives = @($resA)
        $btDkKeepArch.Text = "📌 Вечные архивы ($($script:dockKeepArchives.Count))"
    }
}; $btDkKeepArch.Margin = New-Object Windows.Forms.Padding(0, 0, 6, 0)
$btDkRepInst = New-FlatButton 'Установить отчёт при старте' 'primary' 190 28 {
    $inst = Join-Path $Dir 'Install-DockerReport.ps1'
    if (Test-Path -LiteralPath $inst) { Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$inst`"" }
}
foreach ($c in @($btDkRefresh, $btDkKeepArch, $btDkRepInst)) { $pDkBtns.Controls.Add($c) }
$cDockList.Controls.Add($lbDock); $cDockList.Controls.Add($pDkBtns); $lbDock.BringToFront()
$pDock.Controls.Add($cDockList); $pDock.Controls.Add($spDk1); $pDock.Controls.Add($cDockTop)

# --- 4. Автозапуск ВМ ---
$pAuto = New-Page 'autostart' '🚀' 'Автозапуск ВМ' 'Автозапуск виртуальных машин' 'Отмеченные ВМ автоматически запускаются в фоне при включении ПК (задача «VMware Autostart VMs» + помощник VM-Helper).'
$script:autoItems = New-Object System.Collections.ArrayList
foreach ($v in @($a.vms | Where-Object { $_ })) { [void]$script:autoItems.Add([pscustomobject]@{ name = [string]$v.name; enabled = [bool]$v.enabled; vmx = [string]$v.vmx }) }
$cAuto = New-Card 'Новые ВМ из библиотеки VMware добавляются в список выключенными' 0 0 0 0 'Fill'
$lbAuto = New-Object Windows.Forms.CheckedListBox
$lbAuto.Dock = 'Fill'; $lbAuto.CheckOnClick = $true; $lbAuto.IntegralHeight = $false; $lbAuto.BorderStyle = 'None'; $lbAuto.Font = $F_Base
foreach ($v in $script:autoItems) { $i = $lbAuto.Items.Add(("{0}     ({1})" -f $v.name, $v.vmx)); $lbAuto.SetItemChecked($i, [bool]$v.enabled) }
$cAuto.Controls.Add($lbAuto); $lbAuto.BringToFront()

$spAuto = New-Object Windows.Forms.Panel; $spAuto.Dock = 'Bottom'; $spAuto.Height = 12; $spAuto.BackColor = $C_Bg
$cAutoAct = New-Card '' 0 0 0 86 'Bottom'
$pAutoBtns = New-Object Windows.Forms.FlowLayoutPanel; $pAutoBtns.Dock = 'Top'; $pAutoBtns.Height = 36; $pAutoBtns.BackColor = $C_Card
$btAutoTask = New-FlatButton 'Установить задачу автозапуска ВМ' 'primary' 235 28 {
    $inst = Join-Path $Dir 'Install-VMAutostart.ps1'
    if (Test-Path -LiteralPath $inst) { Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$inst`"" }
}; $btAutoTask.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0)
$btAutoHelp = New-FlatButton 'Включить автозапуск VM-Helper' 'success' 220 28 {
    $inst = Join-Path $Dir 'Install-VMHelper.ps1'
    if (Test-Path -LiteralPath $inst) {
        Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$inst`" -Silent" -Wait
        $lAutoHint.Text = '✅ VM-Helper добавлен в автозагрузку Windows (HKCU\...\Run) и запущен для текущего пользователя.'
        $lAutoHint.ForeColor = $C_Success
    }
}; $btAutoHelp.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0)
$pAutoBtns.Controls.Add($btAutoTask); $pAutoBtns.Controls.Add($btAutoHelp)
$lAutoHint = New-Object Windows.Forms.Label; $lAutoHint.Dock = 'Bottom'; $lAutoHint.Height = 22; $lAutoHint.Font = $F_Small; $lAutoHint.ForeColor = $C_Muted
$lAutoHint.Text = 'Установщики автоматически подставляют текущего пользователя Windows и текущую папку Scripts.'
$cAutoAct.Controls.Add($lAutoHint); $cAutoAct.Controls.Add($pAutoBtns)
$pAuto.Controls.Add($cAuto); $pAuto.Controls.Add($spAuto); $pAuto.Controls.Add($cAutoAct)

# --- 5. Сторож ВМ ---
$pWatch = New-Page 'watchdog' '🛡' 'Сторож ВМ' 'Сторож виртуальных машин (Watchdog)' 'Автоматически перезапускает упавшие ВМ. Паузится во время бэкапа, работы от ИБП и обслуживания.'
$w = Get-WatchdogConfig $Dir
$script:watchItems = New-Object System.Collections.ArrayList
foreach ($v in $script:autoItems) { [void]$script:watchItems.Add([pscustomobject]@{ name = $v.name; vmx = $v.vmx; enabled = $false }) }
foreach ($wv in @($w.vms | Where-Object { $_ })) {
    if (-not ($script:watchItems | Where-Object { $_.vmx -eq $wv.vmx })) {
        [void]$script:watchItems.Add([pscustomobject]@{ name = $wv.name; vmx = $wv.vmx; enabled = $false })
    }
}

$cWStat = New-Card 'Текущее состояние сторожа' 0 0 0 112 'Top'
$watchStatus = New-Object Windows.Forms.Label; $watchStatus.Dock = 'Fill'; $watchStatus.Font = $F_Base; $watchStatus.ForeColor = $C_Accent
$cWStat.Controls.Add($watchStatus); $watchStatus.BringToFront()

$spW1 = New-Object Windows.Forms.Panel; $spW1.Dock = 'Top'; $spW1.Height = 12; $spW1.BackColor = $C_Bg
$cWList = New-Card 'ВМ под наблюдением сторожа' 0 0 0 0 'Fill'
$lbWatch = New-Object Windows.Forms.CheckedListBox
$lbWatch.Dock = 'Fill'; $lbWatch.CheckOnClick = $true; $lbWatch.IntegralHeight = $false; $lbWatch.BorderStyle = 'None'; $lbWatch.Font = $F_Base
foreach ($v in $script:watchItems) {
    $i = $lbWatch.Items.Add(("{0}     ({1})" -f $v.name, $v.vmx))
    $selected = @($w.vms | Where-Object { $_.vmx -eq $v.vmx -and $_.enabled }).Count -gt 0
    $lbWatch.SetItemChecked($i, $selected)
}
$cWList.Controls.Add($lbWatch); $lbWatch.BringToFront()

$spW2 = New-Object Windows.Forms.Panel; $spW2.Dock = 'Bottom'; $spW2.Height = 12; $spW2.BackColor = $C_Bg
$cWCtl = New-Card '' 0 0 0 132 'Bottom'
$watchPanel = New-Object Windows.Forms.FlowLayoutPanel; $watchPanel.Dock = 'Top'; $watchPanel.Height = 36; $watchPanel.BackColor = $C_Card
$chkWatch = New-Object Windows.Forms.CheckBox; $chkWatch.Text = 'Включить сторожа'; $chkWatch.Width = 155; $chkWatch.Font = $F_Bold; $chkWatch.Checked = [bool]$w.enabled; $chkWatch.Margin = New-Object Windows.Forms.Padding(0, 4, 8, 0)
$watchDelayLabel = New-Object Windows.Forms.Label; $watchDelayLabel.Text = 'Задержка (мин, рек. 3–5):'; $watchDelayLabel.AutoSize = $true; $watchDelayLabel.Margin = New-Object Windows.Forms.Padding(0, 6, 4, 0)
$watchDelay = New-Object Windows.Forms.NumericUpDown; $watchDelay.Minimum = 1; $watchDelay.Maximum = 60; $watchDelay.Value = (Clamp-Int $w.delayMinutes 1 60 3); $watchDelay.Width = 54; $watchDelay.Margin = New-Object Windows.Forms.Padding(0, 3, 10, 0)
$watchRec    = New-FlatButton '★ Рекомендуемые' 'secondary' 138 28 { $chkWatch.Checked = $true; $watchDelay.Value = 3 }
$watchPause  = New-FlatButton '⏸ Пауза' 'secondary' 94 28 { [IO.File]::WriteAllText((Join-Path $Dir 'watchdog-paused.txt'), (Get-Date).ToString('o')); Refresh-Watchdog }
$watchResume = New-FlatButton '▶ Снять паузу' 'success' 116 28 {
    foreach ($f in 'watchdog-paused.txt', 'watchdog-ups-until.txt') {
        $path = Join-Path $Dir $f; if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
    Refresh-Watchdog
}
$watchRec.Margin = New-Object Windows.Forms.Padding(0, 1, 6, 0)
$watchPause.Margin = New-Object Windows.Forms.Padding(0, 1, 6, 0)
$watchPanel.Controls.Add($chkWatch); $watchPanel.Controls.Add($watchDelayLabel); $watchPanel.Controls.Add($watchDelay); $watchPanel.Controls.Add($watchRec); $watchPanel.Controls.Add($watchPause); $watchPanel.Controls.Add($watchResume)
$watchPanel2 = New-Object Windows.Forms.FlowLayoutPanel; $watchPanel2.Dock = 'Top'; $watchPanel2.Height = 34; $watchPanel2.BackColor = $C_Card; $watchPanel2.Padding = New-Object Windows.Forms.Padding(0, 2, 0, 0)
$btWatchInst = New-FlatButton 'Установить задачу сторожа ВМ' 'primary' 220 28 {
    $inst = Join-Path $Dir 'Install-VMWatchdog.ps1'
    if (Test-Path -LiteralPath $inst) { Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$inst`"" }
}
$watchPanel2.Controls.Add($btWatchInst)
$watchHint = New-Object Windows.Forms.Label; $watchHint.Dock = 'Bottom'; $watchHint.Height = 34; $watchHint.Font = $F_Small; $watchHint.ForeColor = $C_Muted
$watchHint.Text = '💡 Рекомендуется: включить сторожа и задержку 3–5 мин. Для намеренного выключения ВМ снимите галочку и нажмите «Сохранить всё» или нажмите «Пауза».'
$cWCtl.Controls.Add($watchHint); $cWCtl.Controls.Add($watchPanel2); $cWCtl.Controls.Add($watchPanel)
$pWatch.Controls.Add($cWList); $pWatch.Controls.Add($spW1); $pWatch.Controls.Add($cWStat); $pWatch.Controls.Add($spW2); $pWatch.Controls.Add($cWCtl)

function Refresh-Watchdog {
    try {
        $hold = Get-WatchdogHold $Dir
        $healthFile = Join-Path $Dir 'watchdog-health.json'
        $text = if ($hold) { "⏸ Пауза: $hold" } else { '● Проверка выполняется каждую минуту. Изменения галочек и задержки применятся после «Сохранить всё».' }
        if (Test-Path -LiteralPath $healthFile) {
            $h = Get-Content -LiteralPath $healthFile -Raw -Encoding UTF8 | ConvertFrom-Json
            $text += "`nПоследняя проверка: $(([datetime]$h.checked).ToString('dd.MM HH:mm:ss')) — $($h.state)"
            if (((Get-Date) - [datetime]$h.checked).TotalMinutes -gt 3) { $text += '  (давно не было проверок!)' }
            if ($h.detail) { $text += "  ·  $($h.detail)" }
        }
        $watchStatus.Text = $text
        $watchStatus.ForeColor = if ($hold) { $C_Warn } else { $C_Accent }
    } catch { $watchStatus.Text = "Не удалось прочитать состояние: $_"; $watchStatus.ForeColor = $C_Danger }
}

# --- 5б. Сторож Docker ---
$pDw = New-Page 'dwatch' '🐾' 'Сторож Docker' 'Сторож контейнеров Docker (Watchdog)' 'Следит за выбранными контейнерами: перезапускает упавшие (с учётом container:vpn) и шлёт алерты при Restarting/Unhealthy.'
$dwInit = if ($hasDw) { Get-DockerWatchdogConfig $Dir } else { [pscustomobject]@{ enabled = $false; delayMinutes = 3; autoRestart = $true; alertOnRestartingLoop = $true; containers = @() } }
$dwNames = @()
if ($dockerUp) {
    try { $dwNames = @(& (Resolve-DockerExe) ps -a --format '{{.Names}}' 2>$null | Where-Object { $_ } | Sort-Object -Unique) } catch {}
}
foreach ($cItem in @($dwInit.containers | Where-Object { $_ })) {
    if ($dwNames -notcontains [string]$cItem.name) { $dwNames += [string]$cItem.name }
}
$dwNames = @($dwNames | Sort-Object -Unique)

$cDwStat = New-Card 'Состояние сторожа Docker' 0 0 0 94 'Top'
$lDwStat = New-Object Windows.Forms.Label; $lDwStat.Dock = 'Fill'; $lDwStat.Font = $F_Base; $lDwStat.ForeColor = $C_Accent
$cDwStat.Controls.Add($lDwStat); $lDwStat.BringToFront()

$spDw1 = New-Object Windows.Forms.Panel; $spDw1.Dock = 'Top'; $spDw1.Height = 10; $spDw1.BackColor = $C_Bg
$cDwList = New-Card 'Контейнеры под наблюдением (автопауза во время бэкапа и ИБП)' 0 0 0 0 'Fill'
$lbDw = New-Object Windows.Forms.CheckedListBox; $lbDw.Dock = 'Fill'; $lbDw.CheckOnClick = $true; $lbDw.IntegralHeight = $false; $lbDw.BorderStyle = 'None'; $lbDw.Font = $F_Base
foreach ($cn in $dwNames) {
    $idx = $lbDw.Items.Add($cn)
    $isOn = @($dwInit.containers | Where-Object { $_.name -eq $cn -and $_.enabled }).Count -gt 0
    $lbDw.SetItemChecked($idx, $isOn)
}
$cDwList.Controls.Add($lbDw); $lbDw.BringToFront()

$spDw2 = New-Object Windows.Forms.Panel; $spDw2.Dock = 'Bottom'; $spDw2.Height = 10; $spDw2.BackColor = $C_Bg
$cDwCtl = New-Card '' 0 0 0 120 'Bottom'
$pDwR1 = New-Object Windows.Forms.FlowLayoutPanel; $pDwR1.Dock = 'Top'; $pDwR1.Height = 34; $pDwR1.BackColor = $C_Card
$chkDwEn    = New-Object Windows.Forms.CheckBox; $chkDwEn.Text = 'Включить сторожа Docker'; $chkDwEn.Font = $F_Bold; $chkDwEn.AutoSize = $true; $chkDwEn.Checked = [bool]$dwInit.enabled; $chkDwEn.Margin = New-Object Windows.Forms.Padding(0, 4, 12, 0)
$lDwDel     = New-Object Windows.Forms.Label; $lDwDel.Text = 'Задержка (мин, рек. 3):'; $lDwDel.AutoSize = $true; $lDwDel.Margin = New-Object Windows.Forms.Padding(0, 6, 4, 0)
$numDwDel   = New-Object Windows.Forms.NumericUpDown; $numDwDel.Minimum = 1; $numDwDel.Maximum = 60; $numDwDel.Value = (Clamp-Int $dwInit.delayMinutes 1 60 3); $numDwDel.Width = 54; $numDwDel.Margin = New-Object Windows.Forms.Padding(0, 3, 12, 0)
$chkDwRest  = New-Object Windows.Forms.CheckBox; $chkDwRest.Text = 'Автоперезапуск'; $chkDwRest.AutoSize = $true; $chkDwRest.Checked = [bool]$dwInit.autoRestart; $chkDwRest.Margin = New-Object Windows.Forms.Padding(0, 4, 10, 0)
$chkDwAlert = New-Object Windows.Forms.CheckBox; $chkDwAlert.Text = 'Алерт Restarting/Unhealthy'; $chkDwAlert.AutoSize = $true; $chkDwAlert.Checked = [bool]$dwInit.alertOnRestartingLoop; $chkDwAlert.Margin = New-Object Windows.Forms.Padding(0, 4, 0, 0)
foreach ($c in @($chkDwEn, $lDwDel, $numDwDel, $chkDwRest, $chkDwAlert)) { $pDwR1.Controls.Add($c) }

$pDwR2 = New-Object Windows.Forms.FlowLayoutPanel; $pDwR2.Dock = 'Top'; $pDwR2.Height = 36; $pDwR2.BackColor = $C_Card; $pDwR2.Padding = New-Object Windows.Forms.Padding(0, 4, 0, 0)
$btDwRec   = New-FlatButton '★ Рекомендуемые' 'secondary' 140 28 { $chkDwEn.Checked = $true; $numDwDel.Value = 3; $chkDwRest.Checked = $true; $chkDwAlert.Checked = $true }; $btDwRec.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0)
$btDwInst  = New-FlatButton 'Установить задачу сторожа Docker' 'primary' 230 28 {
    $inst = Join-Path $Dir 'Install-DockerWatchdog.ps1'
    if (Test-Path -LiteralPath $inst) { Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$inst`"" }
}; $btDwInst.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0)
$btDwSave  = New-FlatButton 'Сохранить' 'success' 105 28 {
    if ($hasDw) { Save-DockerWatchdogConfig (Get-DockerWatchdogConfigFromUI) $Dir; Refresh-DockerWatchdogStatus }
}
foreach ($c in @($btDwRec, $btDwInst, $btDwSave)) { $pDwR2.Controls.Add($c) }
$lDwHint = New-Object Windows.Forms.Label; $lDwHint.Dock = 'Bottom'; $lDwHint.Height = 20; $lDwHint.Font = $F_Small; $lDwHint.ForeColor = $C_Muted
$lDwHint.Text = '💡 Рекомендуется отметить критичные контейнеры (vpn, proxy, БД) и задать задержку 3 мин.'
$cDwCtl.Controls.Add($lDwHint); $cDwCtl.Controls.Add($pDwR2); $cDwCtl.Controls.Add($pDwR1)
$pDw.Controls.Add($cDwList); $pDw.Controls.Add($spDw1); $pDw.Controls.Add($cDwStat); $pDw.Controls.Add($spDw2); $pDw.Controls.Add($cDwCtl)

function Get-DockerWatchdogConfigFromUI {
    $cs = @()
    for ($k = 0; $k -lt $lbDw.Items.Count; $k++) { $cs += [pscustomobject]@{ name = [string]$lbDw.Items[$k]; enabled = $lbDw.GetItemChecked($k) } }
    return [pscustomobject]@{ enabled = $chkDwEn.Checked; delayMinutes = [int]$numDwDel.Value; autoRestart = $chkDwRest.Checked; alertOnRestartingLoop = $chkDwAlert.Checked; containers = @($cs) }
}
function Refresh-DockerWatchdogStatus {
    $hp = Join-Path $Dir 'docker-watchdog-health.json'
    if (Test-Path -LiteralPath $hp) {
        try {
            $h = Get-Content -LiteralPath $hp -Raw -Encoding utf8 | ConvertFrom-Json
            $lDwStat.Text = "Последняя проверка: $(([datetime]$h.checked).ToString('dd.MM HH:mm:ss')) — $($h.state)$(if ($h.detail) { " · $($h.detail)" })"
            $lDwStat.ForeColor = if ($h.state -eq 'error') { $C_Danger } elseif ($h.state -eq 'paused') { $C_Warn } else { $C_Success }
            return
        } catch {}
    }
    $lDwStat.Text = 'Сторож Docker ещё не запускался. Отметьте контейнеры, нажмите «Сохранить» и «Установить задачу сторожа Docker».'
    $lDwStat.ForeColor = $C_Muted
}

# ==============================================================================
# РАЗДЕЛ 2: ИНФРАСТРУКТУРА
# ==============================================================================
Add-NavSection 'Инфраструктура'

# --- 5в. Служба Windows (автозапуск при старте ПК до входа в систему) ---
$pSvc = New-Page 'service' '⚙' 'Служба Windows' 'Служба Windows (автозапуск до входа в систему)' 'Запускает Backup Manager, Docker и ВМ при включении ПК. Пароль указанной учётной записи хранится только в Windows SCM (LSA Secrets).'
$svcInit = if ($hasSvc) { Get-ServiceConfig $Dir } else {
    [pscustomobject]@{ runAsMode = 'user'; runAsUser = ''; startType = 'delayed'; bootDelaySec = 15; dockerMode = 'docker-desktop'; dockerDesktopPath = ''; wslDistro = ''; dockerStartTimeoutSec = 240; autoStartContainers = @(); sendDockerBootReport = $true; autostartVMs = $true; vmSessionMode = 'auto'; runUpsMonitor = $true; runVmWatchdog = $true; runDockerWatchdog = $true; runScheduledBackup = $true }
}
$curWinUser = try { [Security.Principal.WindowsIdentity]::GetCurrent().Name } catch { "$env:USERDOMAIN\$env:USERNAME" }
$scSvc = New-Object Windows.Forms.Panel; $scSvc.Dock = 'Fill'; $scSvc.AutoScroll = $true; $scSvc.BackColor = $C_Bg; Enable-DoubleBuffer $scSvc

$cSvcStat = New-Card 'Состояние службы BackupManagerService' 0 0 760 148 ''
$lSvcStat = New-Object Windows.Forms.Label; $lSvcStat.Location = New-Object Drawing.Point(16, 38); $lSvcStat.Size = New-Object Drawing.Size(724, 54); $lSvcStat.Font = $F_Base; $lSvcStat.ForeColor = $C_Muted
$lSvcStat.Text = 'Откройте этот раздел или нажмите «Обновить», чтобы проверить статус службы Windows.'
$btSvcInst  = New-FlatButton 'Установить / обновить службу' 'primary'   215 30 $null; $btSvcInst.Location  = New-Object Drawing.Point(16, 102)
$btSvcStart = New-FlatButton '▶ Запустить'                  'success'   106 30 $null; $btSvcStart.Location = New-Object Drawing.Point(238, 102)
$btSvcStop  = New-FlatButton '⏹ Остановить'                 'secondary' 112 30 $null; $btSvcStop.Location  = New-Object Drawing.Point(350, 102)
$btSvcUnin  = New-FlatButton 'Удалить'                      'danger'     82 30 $null; $btSvcUnin.Location  = New-Object Drawing.Point(468, 102)
$btSvcRefr  = New-FlatButton 'Обновить'                     'secondary'  84 30 $null; $btSvcRefr.Location  = New-Object Drawing.Point(556, 102)
$btSvcRec   = New-FlatButton '★ Реком.'                     'secondary'  86 30 $null; $btSvcRec.Location   = New-Object Drawing.Point(646, 102)
foreach ($c in @($lSvcStat, $btSvcInst, $btSvcStart, $btSvcStop, $btSvcUnin, $btSvcRefr, $btSvcRec)) { $cSvcStat.Controls.Add($c) }

$cSvcAcct = New-Card 'Учётная запись службы и тип запуска (безопасно через Windows LSA)' 0 160 760 156 ''
$rbSvcUser = New-Object Windows.Forms.RadioButton; $rbSvcUser.Text = 'От указанного пользователя Windows (рекомендуется для Docker, DPAPI и ВМ)'; $rbSvcUser.Font = $F_Bold; $rbSvcUser.Location = New-Object Drawing.Point(16, 38); $rbSvcUser.AutoSize = $true; $rbSvcUser.Checked = ($svcInit.runAsMode -ne 'localsystem')
$rbSvcSys  = New-Object Windows.Forms.RadioButton; $rbSvcSys.Text = 'LocalSystem (без пароля — только ИБП и ВМ)'; $rbSvcSys.Location = New-Object Drawing.Point(16, 62); $rbSvcSys.AutoSize = $true; $rbSvcSys.Checked = ($svcInit.runAsMode -eq 'localsystem')

$lSvcUsr  = New-Object Windows.Forms.Label; $lSvcUsr.Text = 'Пользователь:'; $lSvcUsr.Location = New-Object Drawing.Point(16, 92); $lSvcUsr.Size = New-Object Drawing.Size(102, 22)
$tbSvcUsr = New-Object Windows.Forms.TextBox; $tbSvcUsr.Location = New-Object Drawing.Point(122, 89); $tbSvcUsr.Size = New-Object Drawing.Size(210, 24); $tbSvcUsr.Text = $(if ($svcInit.runAsUser) { [string]$svcInit.runAsUser } else { $curWinUser })
$lSvcSt   = New-Object Windows.Forms.Label; $lSvcSt.Text = 'Запуск:'; $lSvcSt.Location = New-Object Drawing.Point(344, 92); $lSvcSt.Size = New-Object Drawing.Size(55, 22)
$cbSvcSt  = New-Object Windows.Forms.ComboBox; $cbSvcSt.DropDownStyle = 'DropDownList'; $cbSvcSt.Location = New-Object Drawing.Point(402, 89); $cbSvcSt.Size = New-Object Drawing.Size(172, 24)
$svcStartMap = @('delayed', 'auto', 'manual')
[void]$cbSvcSt.Items.Add('Авто (отложенный, рек.)'); [void]$cbSvcSt.Items.Add('Авто (сразу)'); [void]$cbSvcSt.Items.Add('Вручную')
$cbSvcSt.SelectedIndex = [Math]::Max(0, [Array]::IndexOf($svcStartMap, [string]$svcInit.startType))
$lSvcDel   = New-Object Windows.Forms.Label; $lSvcDel.Text = 'Пауза (с):'; $lSvcDel.Location = New-Object Drawing.Point(584, 92); $lSvcDel.Size = New-Object Drawing.Size(68, 22)
$numSvcDel = New-Object Windows.Forms.NumericUpDown; $numSvcDel.Location = New-Object Drawing.Point(656, 89); $numSvcDel.Width = 60; $numSvcDel.Minimum = 0; $numSvcDel.Maximum = 300; $numSvcDel.Value = (Clamp-Int $svcInit.bootDelaySec 0 300 15)
$lSvcSec   = New-Object Windows.Forms.Label; $lSvcSec.Location = New-Object Drawing.Point(16, 122); $lSvcSec.Size = New-Object Drawing.Size(724, 24); $lSvcSec.Font = $F_Small; $lSvcSec.ForeColor = $C_Accent
$lSvcSec.Text = '🔐 Пароль вводится в окне Windows при установке службы и хранится только в Windows SCM (LSA Secrets) — никогда в JSON или логах.'
foreach ($c in @($rbSvcUser, $rbSvcSys, $lSvcUsr, $tbSvcUsr, $lSvcSt, $cbSvcSt, $lSvcDel, $numSvcDel, $lSvcSec)) { $cSvcAcct.Controls.Add($c) }

$cSvcDock = New-Card 'Запуск Docker и ВМ при старте ПК (без входа в систему)' 0 328 760 232 ''
$lSvcDkM  = New-Object Windows.Forms.Label; $lSvcDkM.Text = 'Режим Docker:'; $lSvcDkM.Location = New-Object Drawing.Point(16, 42); $lSvcDkM.Size = New-Object Drawing.Size(118, 22)
$cbSvcDkM = New-Object Windows.Forms.ComboBox; $cbSvcDkM.DropDownStyle = 'DropDownList'; $cbSvcDkM.Location = New-Object Drawing.Point(138, 39); $cbSvcDkM.Size = New-Object Drawing.Size(410, 24)
$svcDkMap = @('docker-desktop', 'wsl-docker', 'off')
[void]$cbSvcDkM.Items.Add('Docker Desktop (от указанного пользователя службы)')
[void]$cbSvcDkM.Items.Add('Docker CE в WSL2 (100% надёжный headless без входа)')
[void]$cbSvcDkM.Items.Add('Не запускать Docker из службы')
$cbSvcDkM.SelectedIndex = [Math]::Max(0, [Array]::IndexOf($svcDkMap, [string]$svcInit.dockerMode))
$lSvcTo   = New-Object Windows.Forms.Label; $lSvcTo.Text = 'Таймаут (с):'; $lSvcTo.Location = New-Object Drawing.Point(560, 42); $lSvcTo.Size = New-Object Drawing.Size(82, 22)
$numSvcTo = New-Object Windows.Forms.NumericUpDown; $numSvcTo.Location = New-Object Drawing.Point(646, 39); $numSvcTo.Width = 70; $numSvcTo.Minimum = 30; $numSvcTo.Maximum = 600; $numSvcTo.Value = (Clamp-Int $svcInit.dockerStartTimeoutSec 30 600 240)

$lSvcWsl  = New-Object Windows.Forms.Label; $lSvcWsl.Text = 'Дистр. WSL2:'; $lSvcWsl.Location = New-Object Drawing.Point(16, 72); $lSvcWsl.Size = New-Object Drawing.Size(118, 22)
$cbSvcWsl = New-Object Windows.Forms.ComboBox; $cbSvcWsl.DropDownStyle = 'DropDown'; $cbSvcWsl.Location = New-Object Drawing.Point(138, 69); $cbSvcWsl.Size = New-Object Drawing.Size(200, 24); $cbSvcWsl.Text = [string]$svcInit.wslDistro
$script:wslLoaded = $false
$lSvcCnt  = New-Object Windows.Forms.Label; $lSvcCnt.Text = 'Контейнеры (опц.):'; $lSvcCnt.Location = New-Object Drawing.Point(350, 72); $lSvcCnt.Size = New-Object Drawing.Size(128, 22)
$tbSvcCnt = New-Object Windows.Forms.TextBox; $tbSvcCnt.Location = New-Object Drawing.Point(482, 69); $tbSvcCnt.Size = New-Object Drawing.Size(234, 24); $tbSvcCnt.Text = (@($svcInit.autoStartContainers) -join ', ')

$lSvcVmM  = New-Object Windows.Forms.Label; $lSvcVmM.Text = 'Режим ВМ (Session 0):'; $lSvcVmM.Location = New-Object Drawing.Point(16, 104); $lSvcVmM.Size = New-Object Drawing.Size(145, 22)
$cbSvcVmM = New-Object Windows.Forms.ComboBox; $cbSvcVmM.DropDownStyle = 'DropDownList'; $cbSvcVmM.Location = New-Object Drawing.Point(166, 101); $cbSvcVmM.Size = New-Object Drawing.Size(550, 24)
$svcVmMap = @('auto', 'headless', 'interactive-only')
[void]$cbSvcVmM.Items.Add('Авто — через VM-Helper если вошли, либо напрямую в Session 0 без входа (рекомендуется)')
[void]$cbSvcVmM.Items.Add('Всегда Headless — запускать ВМ напрямую в Session 0 сразу при старте ПК')
[void]$cbSvcVmM.Items.Add('Только интерактивно — ждать вход пользователя и VM-Helper')
$cbSvcVmM.SelectedIndex = [Math]::Max(0, [Array]::IndexOf($svcVmMap, [string]$svcInit.vmSessionMode))

$chkSvcDkRep = New-Object Windows.Forms.CheckBox; $chkSvcDkRep.Text = 'Отправлять в Telegram отчёт после запуска Docker из службы'; $chkSvcDkRep.Location = New-Object Drawing.Point(16, 136); $chkSvcDkRep.AutoSize = $true; $chkSvcDkRep.Checked = [bool]$svcInit.sendDockerBootReport
$btSvcLock   = New-FlatButton '🔒 Автоблокировка экрана при автовходе' 'secondary' 285 28 {
    $inst = Join-Path $Dir 'Install-AutoLock.ps1'
    if (Test-Path -LiteralPath $inst) { Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$inst`"" }
}; $btSvcLock.Location = New-Object Drawing.Point(16, 166)
$lSvcDockHint = New-Object Windows.Forms.Label; $lSvcDockHint.Location = New-Object Drawing.Point(16, 198); $lSvcDockHint.Size = New-Object Drawing.Size(724, 28); $lSvcDockHint.Font = $F_Small; $lSvcDockHint.ForeColor = $C_Muted
$lSvcDockHint.Text = '💡 Контейнеры с restart: unless-stopped стартуют сами; в «Контейнеры» можно дописать имена через запятую. Кнопка 🔒 полезна при паре Sysinternals Autologon + Docker Desktop.'
foreach ($c in @($lSvcDkM, $cbSvcDkM, $lSvcTo, $numSvcTo, $lSvcWsl, $cbSvcWsl, $lSvcCnt, $tbSvcCnt, $lSvcVmM, $cbSvcVmM, $chkSvcDkRep, $btSvcLock, $lSvcDockHint)) { $cSvcDock.Controls.Add($c) }

$cSvcMods = New-Card 'Модули под управлением службы (применяются автоматически без перезапуска)' 0 572 760 132 ''
$chkSvcAutoVm = New-Object Windows.Forms.CheckBox; $chkSvcAutoVm.Text = 'Автозапуск ВМ при старте'; $chkSvcAutoVm.Location = New-Object Drawing.Point(16, 40); $chkSvcAutoVm.AutoSize = $true; $chkSvcAutoVm.Checked = [bool]$svcInit.autostartVMs
$chkSvcUps    = New-Object Windows.Forms.CheckBox; $chkSvcUps.Text = 'Мониторинг USB ИБП'; $chkSvcUps.Location = New-Object Drawing.Point(245, 40); $chkSvcUps.AutoSize = $true; $chkSvcUps.Checked = [bool]$svcInit.runUpsMonitor
$chkSvcVmW    = New-Object Windows.Forms.CheckBox; $chkSvcVmW.Text = 'Сторож ВМ (Watchdog)'; $chkSvcVmW.Location = New-Object Drawing.Point(455, 40); $chkSvcVmW.AutoSize = $true; $chkSvcVmW.Checked = [bool]$svcInit.runVmWatchdog
$chkSvcDkW    = New-Object Windows.Forms.CheckBox; $chkSvcDkW.Text = 'Сторож Docker'; $chkSvcDkW.Location = New-Object Drawing.Point(16, 68); $chkSvcDkW.AutoSize = $true; $chkSvcDkW.Checked = [bool]$svcInit.runDockerWatchdog
$chkSvcBk     = New-Object Windows.Forms.CheckBox; $chkSvcBk.Text = 'Плановый бэкап по расписанию (из раздела «Расписание»)'; $chkSvcBk.Location = New-Object Drawing.Point(245, 68); $chkSvcBk.AutoSize = $true; $chkSvcBk.Checked = [bool]$svcInit.runScheduledBackup
$btSvcSaveCfg = New-FlatButton 'Сохранить параметры службы' 'success' 220 28 {
    if ($hasSvc) {
        Save-ServiceConfig (Get-ServiceConfigFromUI) $Dir
        $lSvcStat.Text = 'Параметры сохранены в Scripts\service-config.json (служба подхватит их в течение минуты).'
        $lSvcStat.ForeColor = $C_Success
    }
}; $btSvcSaveCfg.Location = New-Object Drawing.Point(16, 94)
foreach ($c in @($chkSvcAutoVm, $chkSvcUps, $chkSvcVmW, $chkSvcDkW, $chkSvcBk, $btSvcSaveCfg)) { $cSvcMods.Controls.Add($c) }

function Refresh-SvcControlsEnabled {
    $tbSvcUsr.Enabled = $rbSvcUser.Checked
    $cbSvcWsl.Enabled = ($cbSvcDkM.SelectedIndex -eq 1)
}
$rbSvcUser.Add_CheckedChanged({ Refresh-SvcControlsEnabled })
$rbSvcSys.Add_CheckedChanged({ Refresh-SvcControlsEnabled })
$cbSvcDkM.Add_SelectedIndexChanged({ Refresh-SvcControlsEnabled })
Refresh-SvcControlsEnabled

function Get-ServiceConfigFromUI {
    $stIdx = [Math]::Max(0, [Math]::Min($svcStartMap.Count - 1, $cbSvcSt.SelectedIndex))
    $dkIdx = [Math]::Max(0, [Math]::Min($svcDkMap.Count - 1, $cbSvcDkM.SelectedIndex))
    $vmIdx = [Math]::Max(0, [Math]::Min($svcVmMap.Count - 1, $cbSvcVmM.SelectedIndex))
    $cnts = @($tbSvcCnt.Text -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    return [pscustomobject]@{
        runAsMode             = $(if ($rbSvcSys.Checked) { 'localsystem' } else { 'user' })
        runAsUser             = $tbSvcUsr.Text.Trim()
        startType             = $svcStartMap[$stIdx]
        bootDelaySec          = [int]$numSvcDel.Value
        dockerMode            = $svcDkMap[$dkIdx]
        dockerDesktopPath     = [string]$svcInit.dockerDesktopPath
        wslDistro             = $cbSvcWsl.Text.Trim()
        dockerStartTimeoutSec = [int]$numSvcTo.Value
        autoStartContainers   = @($cnts)
        sendDockerBootReport  = $chkSvcDkRep.Checked
        autostartVMs          = $chkSvcAutoVm.Checked
        vmSessionMode         = $svcVmMap[$vmIdx]
        runUpsMonitor         = $chkSvcUps.Checked
        runVmWatchdog         = $chkSvcVmW.Checked
        runDockerWatchdog     = $chkSvcDkW.Checked
        runScheduledBackup    = $chkSvcBk.Checked
    }
}

function Refresh-ServiceView {
    if (-not $hasSvc) { $lSvcStat.Text = 'Модуль Service-Common.ps1 не найден.'; return }
    if (-not $script:wslLoaded) {
        $script:wslLoaded = $true
        try {
            $curW = $cbSvcWsl.Text
            $cbSvcWsl.Items.Clear()
            foreach ($wd in @(Get-InstalledWslDistros)) { [void]$cbSvcWsl.Items.Add($wd) }
            $cbSvcWsl.Text = $curW
        } catch {}
    }
    try {
        $st = Get-BackupManagerServiceStatus $Dir
        if ($st.installed) {
            $tick = if ($st.lastTick) { try { ([datetime]$st.lastTick).ToLocalTime().ToString('dd.MM HH:mm:ss') } catch { $st.lastTick } } else { '—' }
            $lines = @(
                "Служба: $($st.status)   ·   Учётная запись: $($st.account)   ·   Тип запуска: $($st.startMode)$(if ($st.pid) { "   ·   PID: $($st.pid)" })",
                "Docker: $(if ($st.dockerState) { $st.dockerState } else { '—' })   ·   Последний тик: $tick$(if ($st.message) { "   ·   $($st.message)" })"
            )
            $lSvcStat.Text = ($lines -join "`n")
            $lSvcStat.ForeColor = if ($st.status -eq 'Running') { $C_Success } else { $C_Warn }
        } else {
            $exeTxt = if ($st.exePath) { "Исполняемый файл найден: $($st.exePath)" } else { 'BackupManager.exe будет собран автоматически при установке службы.' }
            $lSvcStat.Text = "⚪ Служба BackupManagerService ещё не установлена.`n$exeTxt"
            $lSvcStat.ForeColor = $C_Muted
        }
    } catch { $lSvcStat.Text = "Ошибка проверки службы: $_"; $lSvcStat.ForeColor = $C_Danger }
}

function Invoke-ServiceInstaller([string]$action) {
    $inst = Join-Path $Dir 'Install-Service.ps1'
    if (-not (Test-Path -LiteralPath $inst)) { [Windows.Forms.MessageBox]::Show("Не найден $inst", 'Ошибка', 'OK', 'Error') | Out-Null; return }
    $cfgNow = Get-ServiceConfigFromUI
    if ($hasSvc) { Save-ServiceConfig $cfgNow $Dir }
    $argStr = "-NoProfile -ExecutionPolicy Bypass -File `"$inst`" -Action $action -StartType $($cfgNow.startType)"
    if ($action -eq 'Install') {
        $acct = if ($cfgNow.runAsMode -eq 'localsystem') { 'LocalSystem' } elseif ($cfgNow.runAsUser) { $cfgNow.runAsUser } else { $curWinUser }
        $argStr += " -RunAsUser `"$acct`""
    }
    Start-Process powershell.exe -Verb RunAs -ArgumentList $argStr
}
$btSvcInst.Add_Click({ Invoke-ServiceInstaller 'Install' })
$btSvcStart.Add_Click({ Invoke-ServiceInstaller 'Start' })
$btSvcStop.Add_Click({ Invoke-ServiceInstaller 'Stop' })
$btSvcUnin.Add_Click({
    if ([Windows.Forms.MessageBox]::Show('Удалить службу Windows BackupManagerService?', 'Удаление службы', 'YesNo', 'Question') -eq 'Yes') {
        Invoke-ServiceInstaller 'Uninstall'
    }
})
$btSvcRefr.Add_Click({ Refresh-ServiceView })
$btSvcRec.Add_Click({
    $rbSvcUser.Checked = $true; if (-not $tbSvcUsr.Text.Trim()) { $tbSvcUsr.Text = $curWinUser }
    $cbSvcSt.SelectedIndex = 0; $numSvcDel.Value = 15; $cbSvcDkM.SelectedIndex = 0; $numSvcTo.Value = 240
    $cbSvcVmM.SelectedIndex = 0; $chkSvcDkRep.Checked = $true; $chkSvcAutoVm.Checked = $true
    $chkSvcUps.Checked = $true; $chkSvcVmW.Checked = $true; $chkSvcDkW.Checked = $true; $chkSvcBk.Checked = $true
    $lSvcStat.Text = 'Применены рекомендуемые параметры службы. Нажмите «Установить / обновить службу» или «Сохранить всё».'
    $lSvcStat.ForeColor = $C_Accent
})
$scSvc.Controls.Add($cSvcStat); $scSvc.Controls.Add($cSvcAcct); $scSvc.Controls.Add($cSvcDock); $scSvc.Controls.Add($cSvcMods)
$scSvc.Add_SizeChanged({ $cw = [Math]::Max(755, $scSvc.ClientSize.Width - 6); foreach ($c in @($cSvcStat, $cSvcAcct, $cSvcDock, $cSvcMods)) { $c.Width = $cw } })
$pSvc.Controls.Add($scSvc)

# --- 6. Хранилище и NAS ---
$pStore = New-Page 'storage' '💾' 'Хранилище и NAS' 'Хранилище, NAS и локальный буфер' 'Куда складывать бэкапы (NAS SMB с логином/паролем или локальный диск) и куда сохранять локальную копию перед отправкой.'
$stInit = Get-StorageConfig $b
$nasCredInit = Get-NasCredentials $Dir

$scStore = New-Object Windows.Forms.Panel; $scStore.Dock = 'Fill'; $scStore.AutoScroll = $true; $scStore.BackColor = $C_Bg
Enable-DoubleBuffer $scStore

$cDest = New-Card 'Куда копировать бэкапы (назначение)' 0 0 760 264 ''
$rbTargetNas   = New-Object Windows.Forms.RadioButton; $rbTargetNas.Text = 'На NAS (сетевая папка SMB)'; $rbTargetNas.Location = New-Object Drawing.Point(16, 40); $rbTargetNas.AutoSize = $true; $rbTargetNas.Font = $F_Bold; $rbTargetNas.Checked = ($stInit.targetType -ne 'local')
$rbTargetLocal = New-Object Windows.Forms.RadioButton; $rbTargetLocal.Text = 'На локальный / внешний диск'; $rbTargetLocal.Location = New-Object Drawing.Point(275, 40); $rbTargetLocal.AutoSize = $true; $rbTargetLocal.Font = $F_Bold; $rbTargetLocal.Checked = ($stInit.targetType -eq 'local')

$lNasHost  = New-Object Windows.Forms.Label; $lNasHost.Text = 'IP / адрес NAS:'; $lNasHost.Location = New-Object Drawing.Point(16, 74); $lNasHost.Size = New-Object Drawing.Size(145, 22)
$tbNasHost = New-Object Windows.Forms.TextBox; $tbNasHost.Location = New-Object Drawing.Point(168, 71); $tbNasHost.Size = New-Object Drawing.Size(175, 24); $tbNasHost.Text = [string]$stInit.nasHost
$lNasVmSh  = New-Object Windows.Forms.Label; $lNasVmSh.Text = 'Папка ВМ (share):'; $lNasVmSh.Location = New-Object Drawing.Point(360, 74); $lNasVmSh.Size = New-Object Drawing.Size(130, 22)
$tbNasVmSh = New-Object Windows.Forms.TextBox; $tbNasVmSh.Location = New-Object Drawing.Point(496, 71); $tbNasVmSh.Size = New-Object Drawing.Size(244, 24); $tbNasVmSh.Text = [string]$stInit.vmShare

$lNasDkSh  = New-Object Windows.Forms.Label; $lNasDkSh.Text = 'Папка Docker (share):'; $lNasDkSh.Location = New-Object Drawing.Point(16, 104); $lNasDkSh.Size = New-Object Drawing.Size(145, 22)
$tbNasDkSh = New-Object Windows.Forms.TextBox; $tbNasDkSh.Location = New-Object Drawing.Point(168, 101); $tbNasDkSh.Size = New-Object Drawing.Size(572, 24); $tbNasDkSh.Text = [string]$stInit.dockerShare

$lNasUser  = New-Object Windows.Forms.Label; $lNasUser.Text = 'Логин NAS:'; $lNasUser.Location = New-Object Drawing.Point(16, 134); $lNasUser.Size = New-Object Drawing.Size(145, 22)
$tbNasUser = New-Object Windows.Forms.TextBox; $tbNasUser.Location = New-Object Drawing.Point(168, 131); $tbNasUser.Size = New-Object Drawing.Size(175, 24); $tbNasUser.Text = $(if ($nasCredInit) { [string]$nasCredInit.username } else { '' })
$lNasPass  = New-Object Windows.Forms.Label; $lNasPass.Text = 'Пароль NAS:'; $lNasPass.Location = New-Object Drawing.Point(360, 134); $lNasPass.Size = New-Object Drawing.Size(130, 22)
$tbNasPass = New-Object Windows.Forms.TextBox; $tbNasPass.Location = New-Object Drawing.Point(496, 131); $tbNasPass.Size = New-Object Drawing.Size(244, 24); $tbNasPass.UseSystemPasswordChar = $true; $tbNasPass.Text = $(if ($nasCredInit -and -not $nasCredInit.decryptError) { [string]$nasCredInit.password } else { '' })

$lNasSecHint = New-Object Windows.Forms.Label; $lNasSecHint.Location = New-Object Drawing.Point(16, 158); $lNasSecHint.Size = New-Object Drawing.Size(724, 18); $lNasSecHint.Font = $F_Small; $lNasSecHint.ForeColor = $(if ($nasCredInit -and $nasCredInit.decryptError) { $C_Danger } else { $C_Muted })
$lNasSecHint.Text = if ($nasCredInit -and $nasCredInit.decryptError) { 'Внимание: сохранённый пароль не расшифрован (другой ПК/пользователь) — введите пароль заново.' } else { 'Пароль шифруется Windows DPAPI в Scripts\nas-credentials.json (вне Git). Оставьте пустым, если хватает входа Windows.' }

$lLocVm  = New-Object Windows.Forms.Label; $lLocVm.Text = 'Локальная папка ВМ:'; $lLocVm.Location = New-Object Drawing.Point(16, 184); $lLocVm.Size = New-Object Drawing.Size(145, 22)
$tbLocVm = New-Object Windows.Forms.TextBox; $tbLocVm.Location = New-Object Drawing.Point(168, 181); $tbLocVm.Size = New-Object Drawing.Size(476, 24); $tbLocVm.Text = [string]$stInit.localVmDest
$btLocVm = New-FlatButton 'Обзор...' 'secondary' 88 26 { $p = Pick-Folder $tbLocVm.Text 'Выберите папку для бэкапов ВМ'; if ($p) { $tbLocVm.Text = $p } }
$btLocVm.Location = New-Object Drawing.Point(652, 180)

$lLocDk  = New-Object Windows.Forms.Label; $lLocDk.Text = 'Лок. папка Docker:'; $lLocDk.Location = New-Object Drawing.Point(16, 214); $lLocDk.Size = New-Object Drawing.Size(145, 22)
$tbLocDk = New-Object Windows.Forms.TextBox; $tbLocDk.Location = New-Object Drawing.Point(168, 211); $tbLocDk.Size = New-Object Drawing.Size(476, 24); $tbLocDk.Text = [string]$stInit.localDockerDest
$btLocDk = New-FlatButton 'Обзор...' 'secondary' 88 26 { $p = Pick-Folder $tbLocDk.Text 'Выберите папку для бэкапов Docker'; if ($p) { $tbLocDk.Text = $p } }
$btLocDk.Location = New-Object Drawing.Point(652, 210)

$lStorePreview  = New-Object Windows.Forms.Label; $lStorePreview.Location = New-Object Drawing.Point(16, 240); $lStorePreview.Size = New-Object Drawing.Size(430, 18); $lStorePreview.Font = $F_Small; $lStorePreview.ForeColor = $C_Success
$chkSyncVmDests = New-Object Windows.Forms.CheckBox; $chkSyncVmDests.Text = 'Обновить пути у всех ВМ при смене адреса'; $chkSyncVmDests.Location = New-Object Drawing.Point(456, 238); $chkSyncVmDests.AutoSize = $true; $chkSyncVmDests.Checked = $true; $chkSyncVmDests.Font = $F_Small

foreach ($ctl in @($rbTargetNas, $rbTargetLocal, $lNasHost, $tbNasHost, $lNasVmSh, $tbNasVmSh, $lNasDkSh, $tbNasDkSh, $lNasUser, $tbNasUser, $lNasPass, $tbNasPass, $lNasSecHint, $lLocVm, $tbLocVm, $btLocVm, $lLocDk, $tbLocDk, $btLocDk, $lStorePreview, $chkSyncVmDests)) { $cDest.Controls.Add($ctl) }

$cStage = New-Card 'Локальная папка перед отправкой на NAS (буфер / stage) и Docker' 0 276 760 190 ''
$lDockStage  = New-Object Windows.Forms.Label; $lDockStage.Text = 'Буфер Docker (stage):'; $lDockStage.Location = New-Object Drawing.Point(16, 42); $lDockStage.Size = New-Object Drawing.Size(155, 22)
$tbDockStage = New-Object Windows.Forms.TextBox; $tbDockStage.Location = New-Object Drawing.Point(176, 39); $tbDockStage.Size = New-Object Drawing.Size(468, 24); $tbDockStage.Text = [string]$b.docker.stage
$btDockStage = New-FlatButton 'Обзор...' 'secondary' 88 26 { $p = Pick-Folder $tbDockStage.Text 'Локальный буфер Docker перед отправкой на NAS'; if ($p) { $tbDockStage.Text = $p } }
$btDockStage.Location = New-Object Drawing.Point(652, 38)

$lVmStage    = New-Object Windows.Forms.Label; $lVmStage.Text = 'Буфер ВМ (опц.):'; $lVmStage.Location = New-Object Drawing.Point(16, 72); $lVmStage.Size = New-Object Drawing.Size(155, 22)
$tbVmStage   = New-Object Windows.Forms.TextBox; $tbVmStage.Location = New-Object Drawing.Point(176, 69); $tbVmStage.Size = New-Object Drawing.Size(378, 24); $tbVmStage.Text = [string]$stInit.vmStage
$btVmStage   = New-FlatButton 'Обзор...' 'secondary' 84 26 { $p = Pick-Folder $tbVmStage.Text 'Локальный буфер ВМ перед отправкой на NAS'; if ($p) { $tbVmStage.Text = $p } }
$btVmStage.Location = New-Object Drawing.Point(562, 68)
$btVmStageCl = New-FlatButton 'Очистить' 'secondary' 88 26 { $tbVmStage.Text = '' }
$btVmStageCl.Location = New-Object Drawing.Point(652, 68)

$lDockFiles  = New-Object Windows.Forms.Label; $lDockFiles.Text = 'Проекты Docker (files):'; $lDockFiles.Location = New-Object Drawing.Point(16, 102); $lDockFiles.Size = New-Object Drawing.Size(155, 22)
$tbDockFiles = New-Object Windows.Forms.TextBox; $tbDockFiles.Location = New-Object Drawing.Point(176, 99); $tbDockFiles.Size = New-Object Drawing.Size(468, 24); $tbDockFiles.Text = [string]$b.docker.files
$btDockFiles = New-FlatButton 'Обзор...' 'secondary' 88 26 { $p = Pick-Folder $tbDockFiles.Text 'Папка проектов Docker (compose, stacks, data)'; if ($p) { $tbDockFiles.Text = $p } }
$btDockFiles.Location = New-Object Drawing.Point(652, 98)

$lDockExcl   = New-Object Windows.Forms.Label; $lDockExcl.Text = 'Исключить папки (Docker):'; $lDockExcl.Location = New-Object Drawing.Point(16, 132); $lDockExcl.Size = New-Object Drawing.Size(155, 22)
$tbDockExcl  = New-Object Windows.Forms.TextBox; $tbDockExcl.Location = New-Object Drawing.Point(176, 129); $tbDockExcl.Size = New-Object Drawing.Size(378, 24); $tbDockExcl.Text = (@($b.docker.excludeDirs | Where-Object { $_ }) -join '; ')
$btDockExcl  = New-FlatButton '+ Папка...' 'secondary' 84 26 { $p = Pick-Folder $tbDockFiles.Text 'Папка, которую нужно исключить из бэкапа Docker (например DockerDesktopWSL)'; if ($p) { $cur = @($tbDockExcl.Text -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ }); if ($cur -notcontains $p) { $cur += $p }; $tbDockExcl.Text = ($cur -join '; ') } }
$btDockExcl.Location = New-Object Drawing.Point(562, 128)
$btDockExCl  = New-FlatButton 'Очистить' 'secondary' 88 26 { $tbDockExcl.Text = '' }
$btDockExCl.Location = New-Object Drawing.Point(652, 128)

$lStageHint = New-Object Windows.Forms.Label; $lStageHint.Location = New-Object Drawing.Point(16, 158); $lStageHint.Size = New-Object Drawing.Size(724, 28); $lStageHint.Font = $F_Small; $lStageHint.ForeColor = $C_Accent
$lStageHint.Text = '💡 Рекомендуется: буфер Docker — на быстром локальном SSD (от 20 ГБ свободно); исключите папку диска WSL (DockerDesktopWSL) через «+ Папка...».'
foreach ($ctl in @($lDockStage, $tbDockStage, $btDockStage, $lVmStage, $tbVmStage, $btVmStage, $btVmStageCl, $lDockFiles, $tbDockFiles, $btDockFiles, $lDockExcl, $tbDockExcl, $btDockExcl, $btDockExCl, $lStageHint)) { $cStage.Controls.Add($ctl) }

$cStTest = New-Card 'Проверка места, целостности и подключения' 0 478 760 174 ''
$pfInit = Get-PreflightConfig $b
$chkPfSpace  = New-Object Windows.Forms.CheckBox; $chkPfSpace.Text = 'Проверять свободное место до остановки ВМ/Docker'; $chkPfSpace.Location = New-Object Drawing.Point(16, 38); $chkPfSpace.AutoSize = $true; $chkPfSpace.Checked = [bool]$pfInit.checkFreeSpace
$lPfMin      = New-Object Windows.Forms.Label; $lPfMin.Text = 'Мин. запас (ГБ, рек. 5):'; $lPfMin.Location = New-Object Drawing.Point(395, 40); $lPfMin.AutoSize = $true
$numPfMin    = New-Object Windows.Forms.NumericUpDown; $numPfMin.Location = New-Object Drawing.Point(565, 37); $numPfMin.Width = 58; $numPfMin.Minimum = 1; $numPfMin.Maximum = 500; $numPfMin.Value = (Clamp-Int $pfInit.minFreeGB 1 500 5)
$chkPfMan    = New-Object Windows.Forms.CheckBox; $chkPfMan.Text = 'Записывать SHA256-манифест (.backup-manifest.json)'; $chkPfMan.Location = New-Object Drawing.Point(16, 66); $chkPfMan.AutoSize = $true; $chkPfMan.Checked = [bool]$pfInit.writeManifest
$chkPfVer    = New-Object Windows.Forms.CheckBox; $chkPfVer.Text = 'Автопроверка целостности (Verify) сразу после бэкапа'; $chkPfVer.Location = New-Object Drawing.Point(395, 66); $chkPfVer.AutoSize = $true; $chkPfVer.Checked = [bool]$pfInit.verifyAfterBackup
$btTestStore = New-FlatButton 'Проверить подключение и место' 'primary' 235 30 $null
$btTestStore.Location = New-Object Drawing.Point(16, 98)
$lStoreCheck = New-Object Windows.Forms.Label; $lStoreCheck.Location = New-Object Drawing.Point(16, 134); $lStoreCheck.Size = New-Object Drawing.Size(724, 34); $lStoreCheck.Font = $F_Small; $lStoreCheck.ForeColor = $C_Muted
$lStoreCheck.Text = 'Тестирует SMB-доступ с указанными логином/паролем (или локальный диск) и показывает свободное место на NAS и в буфере.'
foreach ($ctl in @($chkPfSpace, $lPfMin, $numPfMin, $chkPfMan, $chkPfVer, $btTestStore, $lStoreCheck)) { $cStTest.Controls.Add($ctl) }

function Get-EffectiveTargetsFromUI {
    if ($rbTargetNas.Checked) {
        $h = $tbNasHost.Text.Trim().Trim('\'); $vs = $tbNasVmSh.Text.Trim().Trim('\'); $ds = $tbNasDkSh.Text.Trim().Trim('\')
        $vmDst = if ($h -and $vs) { "\\$h\$vs" } else { '' }
        $dkDst = if ($h -and $ds) { "\\$h\$ds" } elseif ($vmDst) { "$vmDst\Docker" } else { '' }
        return [pscustomobject]@{ type = 'nas'; host = $h; vmShare = $vs; dockerShare = $ds; vmDest = $vmDst; dockerDest = $dkDst }
    }
    return [pscustomobject]@{ type = 'local'; host = ''; vmShare = ''; dockerShare = ''; vmDest = $tbLocVm.Text.Trim().TrimEnd('\'); dockerDest = $tbLocDk.Text.Trim().TrimEnd('\') }
}
function Refresh-StorageUI {
    $isNas = $rbTargetNas.Checked
    foreach ($c in @($tbNasHost, $tbNasVmSh, $tbNasDkSh, $tbNasUser, $tbNasPass)) { $c.Enabled = $isNas }
    foreach ($c in @($tbLocVm, $btLocVm, $tbLocDk, $btLocDk)) { $c.Enabled = -not $isNas }
    $eff = Get-EffectiveTargetsFromUI
    $lStorePreview.Text = "ВМ → $(if ($eff.vmDest) { $eff.vmDest } else { '(не задано)' })   |   Docker → $(if ($eff.dockerDest) { $eff.dockerDest } else { '(не задано)' })"
}
foreach ($ev in @($rbTargetNas, $rbTargetLocal)) { $ev.Add_CheckedChanged({ Refresh-StorageUI }) }
foreach ($tb in @($tbNasHost, $tbNasVmSh, $tbNasDkSh, $tbLocVm, $tbLocDk)) { $tb.Add_TextChanged({ Refresh-StorageUI }) }
Refresh-StorageUI

$btTestStore.Add_Click({
    $form.Cursor = [Windows.Forms.Cursors]::WaitCursor
    try {
        $eff = Get-EffectiveTargetsFromUI
        $msgs = @(); $hasErr = $false
        $useForce = ($eff.type -eq 'nas') -and ([bool]$tbNasUser.Text.Trim())
        foreach ($pair in @(@('ВМ', $eff.vmDest), @('Docker', $eff.dockerDest))) {
            if (-not $pair[1]) { $msgs += "⚠️ $($pair[0]): путь не задан"; $hasErr = $true; continue }
            $r = Connect-NasShare $pair[1] $Dir $tbNasUser.Text.Trim() $tbNasPass.Text -ForceReconnect:$useForce
            if ($r.ok) {
                $spInfo = Get-PathDiskSpace $pair[1]
                $spTxt = if ($spInfo) { " (свободно $($spInfo.freeGB) из $($spInfo.totalGB) ГБ)" } else { '' }
                $msgs += "✅ $($pair[0]): ОК$spTxt"
            } else { $msgs += "❌ $($pair[0]): $($r.message)"; $hasErr = $true }
        }
        foreach ($sp in @(@('Буфер Docker', $tbDockStage.Text.Trim()), @('Буфер ВМ', $tbVmStage.Text.Trim()))) {
            if (-not $sp[1]) { continue }
            $root = Get-ShareRootFromPath $sp[1]
            if ($root -and (Test-Path -LiteralPath $root)) {
                $free = ''
                try { $di = New-Object IO.DriveInfo($root); $free = (' ({0:N1} ГБ свободно)' -f ($di.AvailableFreeSpace / 1GB)) } catch {}
                $msgs += "✅ $($sp[0]): $($sp[1])$free"
            } else { $msgs += "❌ $($sp[0]): недоступно ($($sp[1]))"; $hasErr = $true }
        }
        $lStoreCheck.Text = ($msgs -join '   ·   ')
        $lStoreCheck.ForeColor = if ($hasErr) { $C_Danger } else { $C_Success }
    } finally { $form.Cursor = [Windows.Forms.Cursors]::Default }
})

$scStore.Controls.Add($cDest); $scStore.Controls.Add($cStage); $scStore.Controls.Add($cStTest)
$scStore.Add_SizeChanged({
    $cw = [Math]::Max(755, $scStore.ClientSize.Width - 6)
    foreach ($c in @($cDest, $cStage, $cStTest)) { $c.Width = $cw }
})
$pStore.Controls.Add($scStore)

# --- 6б. Расписание и тихие часы ---
$pSched = New-Page 'sched' '📅' 'Расписание' 'Расписание бэкапа и тихие часы' 'Настройка имени задачи, дней и времени автобэкапа в Планировщике Windows, а также ночных тихих часов для Telegram.'
$scInit = if ($hasSched) { Get-ScheduleConfig $b } else { [pscustomobject]@{ taskName = 'BackupManager'; days = @('Friday'); time = '01:00'; quietHoursEnabled = $false; quietStart = '23:00'; quietEnd = '08:00'; blockBackupInWindow = $false; blockStart = '09:00'; blockEnd = '22:00' } }
$scSched = New-Object Windows.Forms.Panel; $scSched.Dock = 'Fill'; $scSched.AutoScroll = $true; $scSched.BackColor = $C_Bg; Enable-DoubleBuffer $scSched

$cScTask = New-Card 'Расписание задачи Планировщика Windows' 0 0 760 242 ''
$lScStat = New-Object Windows.Forms.Label; $lScStat.Location = New-Object Drawing.Point(16, 38); $lScStat.Size = New-Object Drawing.Size(724, 34); $lScStat.Font = $F_Base; $lScStat.ForeColor = $C_Accent
$lScStat.Text = 'Создайте задачу кнопкой ниже или обновите триггер существующей задачи Планировщика.'
$lScName = New-Object Windows.Forms.Label; $lScName.Text = 'Имя задачи:'; $lScName.Location = New-Object Drawing.Point(16, 80); $lScName.Size = New-Object Drawing.Size(95, 22)
$tbScTask = New-Object Windows.Forms.TextBox; $tbScTask.Location = New-Object Drawing.Point(118, 77); $tbScTask.Size = New-Object Drawing.Size(260, 24); $tbScTask.Text = [string]$scInit.taskName
$btScCheck = New-FlatButton 'Проверить статус' 'secondary' 135 26 { Refresh-ScheduleSummary }; $btScCheck.Location = New-Object Drawing.Point(388, 76)
$lScDays = New-Object Windows.Forms.Label; $lScDays.Text = 'Дни запуска:'; $lScDays.Location = New-Object Drawing.Point(16, 114); $lScDays.Size = New-Object Drawing.Size(95, 22)
$dayDefs = @(@('Monday','Пн'), @('Tuesday','Вт'), @('Wednesday','Ср'), @('Thursday','Чт'), @('Friday','Пт'), @('Saturday','Сб'), @('Sunday','Вс'))
$script:dayChecks = @{}
$dx = 118
foreach ($dd in $dayDefs) {
    $cbD = New-Object Windows.Forms.CheckBox; $cbD.Text = $dd[1]; $cbD.Location = New-Object Drawing.Point($dx, 112); $cbD.Width = 54; $cbD.Checked = ($scInit.days -contains $dd[0])
    $script:dayChecks[$dd[0]] = $cbD; $cScTask.Controls.Add($cbD); $dx += 58
}
$lScTime = New-Object Windows.Forms.Label; $lScTime.Text = 'Время (ЧЧ:ММ, рек. 01:00):'; $lScTime.Location = New-Object Drawing.Point(16, 148); $lScTime.Size = New-Object Drawing.Size(185, 22)
$tbScTime = New-Object Windows.Forms.TextBox; $tbScTime.Location = New-Object Drawing.Point(206, 145); $tbScTime.Size = New-Object Drawing.Size(75, 24); $tbScTime.Text = [string]$scInit.time
$btScInstall = New-FlatButton 'Создать / переустановить задачу' 'primary' 230 30 {
    $tn = if ($tbScTask.Text.Trim()) { $tbScTask.Text.Trim() } else { 'BackupManager' }
    $selDays = @($dayDefs | ForEach-Object { if ($script:dayChecks[$_[0]].Checked) { $_[0] } })
    if (-not $selDays.Count) { $selDays = @('Friday') }
    $tm = if ($tbScTime.Text.Trim() -match '^\d{2}:\d{2}$') { $tbScTime.Text.Trim() } else { '01:00' }
    $inst = Join-Path $Dir 'Install-VMBackup.ps1'
    if (Test-Path -LiteralPath $inst) { Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$inst`" -TaskName `"$tn`" -Days `"$($selDays -join ',')`" -Time `"$tm`"" }
}; $btScInstall.Location = New-Object Drawing.Point(16, 186)
$btScApply = New-FlatButton 'Обновить расписание' 'success' 175 30 {
    $tn = if ($tbScTask.Text.Trim()) { $tbScTask.Text.Trim() } else { 'BackupManager' }
    $selDays = @($dayDefs | ForEach-Object { if ($script:dayChecks[$_[0]].Checked) { $_[0] } })
    if (-not $selDays.Count) { [Windows.Forms.MessageBox]::Show('Выберите хотя бы один день недели.', 'Расписание', 'OK', 'Warning') | Out-Null; return }
    $tm = $tbScTime.Text.Trim()
    if ($tm -notmatch '^\d{2}:\d{2}$') { [Windows.Forms.MessageBox]::Show('Введите время в формате ЧЧ:ММ (например 01:00).', 'Расписание', 'OK', 'Warning') | Out-Null; return }
    $ap = Join-Path $Dir 'Apply-BackupSchedule.ps1'
    if (Test-Path -LiteralPath $ap) { Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$ap`" -TaskName `"$tn`" -Days `"$($selDays -join ',')`" -Time `"$tm`"" }
}; $btScApply.Location = New-Object Drawing.Point(254, 186)
$btScRec = New-FlatButton '★ Рекомендуемые' 'secondary' 145 30 {
    foreach ($dd in $dayDefs) { $script:dayChecks[$dd[0]].Checked = ($dd[0] -eq 'Friday') }
    $tbScTime.Text = '01:00'; $chkQuiet.Checked = $true; $tbQuietS.Text = '23:00'; $tbQuietE.Text = '08:00'
}; $btScRec.Location = New-Object Drawing.Point(438, 186)
foreach ($c in @($lScStat, $lScName, $tbScTask, $btScCheck, $lScDays, $lScTime, $tbScTime, $btScInstall, $btScApply, $btScRec)) { $cScTask.Controls.Add($c) }

$cScQuiet = New-Card 'Тихие часы Telegram и окно запрета автобэкапа' 0 254 760 170 ''
$chkQuiet = New-Object Windows.Forms.CheckBox; $chkQuiet.Text = 'Тихие часы Telegram (штатные ✅ отчёты без звука; ошибки ❌ и ИБП ⚡ всегда со звуком)'; $chkQuiet.Font = $F_Bold; $chkQuiet.Location = New-Object Drawing.Point(16, 40); $chkQuiet.AutoSize = $true; $chkQuiet.Checked = [bool]$scInit.quietHoursEnabled
$lQuietR  = New-Object Windows.Forms.Label; $lQuietR.Text = 'Тихие часы с:'; $lQuietR.Location = New-Object Drawing.Point(36, 68); $lQuietR.Size = New-Object Drawing.Size(95, 22)
$tbQuietS = New-Object Windows.Forms.TextBox; $tbQuietS.Location = New-Object Drawing.Point(135, 65); $tbQuietS.Size = New-Object Drawing.Size(68, 24); $tbQuietS.Text = [string]$scInit.quietStart
$lQuietTo = New-Object Windows.Forms.Label; $lQuietTo.Text = 'до:'; $lQuietTo.Location = New-Object Drawing.Point(214, 68); $lQuietTo.Size = New-Object Drawing.Size(28, 22)
$tbQuietE = New-Object Windows.Forms.TextBox; $tbQuietE.Location = New-Object Drawing.Point(246, 65); $tbQuietE.Size = New-Object Drawing.Size(68, 24); $tbQuietE.Text = [string]$scInit.quietEnd

$chkBlk   = New-Object Windows.Forms.CheckBox; $chkBlk.Text = 'Не запускать плановый автобэкап в указанное окно (например днём в рабочие часы)'; $chkBlk.Location = New-Object Drawing.Point(16, 102); $chkBlk.AutoSize = $true; $chkBlk.Checked = [bool]$scInit.blockBackupInWindow
$lBlkR    = New-Object Windows.Forms.Label; $lBlkR.Text = 'Окно запрета с:'; $lBlkR.Location = New-Object Drawing.Point(36, 130); $lBlkR.Size = New-Object Drawing.Size(108, 22)
$tbBlkS   = New-Object Windows.Forms.TextBox; $tbBlkS.Location = New-Object Drawing.Point(148, 127); $tbBlkS.Size = New-Object Drawing.Size(68, 24); $tbBlkS.Text = [string]$scInit.blockStart
$lBlkTo   = New-Object Windows.Forms.Label; $lBlkTo.Text = 'до:'; $lBlkTo.Location = New-Object Drawing.Point(226, 130); $lBlkTo.Size = New-Object Drawing.Size(28, 22)
$tbBlkE   = New-Object Windows.Forms.TextBox; $tbBlkE.Location = New-Object Drawing.Point(258, 127); $tbBlkE.Size = New-Object Drawing.Size(68, 24); $tbBlkE.Text = [string]$scInit.blockEnd
foreach ($c in @($chkQuiet, $lQuietR, $tbQuietS, $lQuietTo, $tbQuietE, $chkBlk, $lBlkR, $tbBlkS, $lBlkTo, $tbBlkE)) { $cScQuiet.Controls.Add($c) }

function Refresh-ScheduleSummary {
    if (-not $hasSched) { return }
    $tn = if ($tbScTask.Text.Trim()) { $tbScTask.Text.Trim() } else { 'BackupManager' }
    $s = Get-BackupScheduleSummary $tn
    if ($s.exists) {
        $lScStat.Text = "Задача «$($s.taskName)»: $($s.state)   ·   Следующий запуск: $($s.nextRun)   ·   Прошлый: $($s.lastRun)"
        $lScStat.ForeColor = $C_Success
    } else {
        $lScStat.Text = "Задача «$($s.taskName)» не найдена в Планировщике. Нажмите «Создать / переустановить задачу»."
        $lScStat.ForeColor = $C_Warn
    }
}
$scSched.Controls.Add($cScTask); $scSched.Controls.Add($cScQuiet)
$scSched.Add_SizeChanged({ $cw = [Math]::Max(755, $scSched.ClientSize.Width - 6); foreach ($c in @($cScTask, $cScQuiet)) { $c.Width = $cw } })
$pSched.Controls.Add($scSched)

# --- 7. ИБП (UPS) ---
$pUps = New-Page 'ups' '🔌' 'ИБП (UPS)' 'Источник бесперебойного питания (USB ИБП)' 'Автоматическое определение подключённого по USB ИБП, уведомления о 220В и штатное выключение ВМ/Docker.'
$upsInit = if ($hasUps) { Get-UpsConfig $Dir } else {
    [pscustomobject]@{ enabled = $true; monitorMode = 'auto'; minBatteryPercent = 30; maxOnBatteryMinutes = 5; notifyOnPowerLoss = $true; stopVMs = $true; stopDocker = $true; shutdownWindows = $true; shutdownDelaySec = 15; holdWatchdogMinutes = 30; maxWaitSeconds = 285 }
}
$scUps = New-Object Windows.Forms.Panel; $scUps.Dock = 'Fill'; $scUps.AutoScroll = $true; $scUps.BackColor = $C_Bg
Enable-DoubleBuffer $scUps

$cUpsHw = New-Card 'Подключённый USB ИБП (автоопределение)' 0 0 760 144 ''
$lUpsDetect = New-Object Windows.Forms.Label; $lUpsDetect.Location = New-Object Drawing.Point(16, 38); $lUpsDetect.Size = New-Object Drawing.Size(724, 56); $lUpsDetect.Font = $F_Base; $lUpsDetect.ForeColor = $C_Muted
$lUpsDetect.Text = 'Нажмите «Определить USB ИБП» (сканирование также запускается автоматически при открытии раздела).'
$btUpsScan = New-FlatButton 'Определить USB ИБП' 'primary'   165 30 $null; $btUpsScan.Location = New-Object Drawing.Point(16, 100); $btUpsScan.Enabled = $hasUps
$btUpsTest = New-FlatButton 'Тест связи' 'secondary' 115 30 $null; $btUpsTest.Location = New-Object Drawing.Point(188, 100)
$btUpsTask = New-FlatButton 'Установить мониторинг' 'secondary' 175 30 $null; $btUpsTask.Location = New-Object Drawing.Point(310, 100)
$btUpsRec  = New-FlatButton '★ Рекомендуемые' 'secondary' 145 30 $null; $btUpsRec.Location = New-Object Drawing.Point(492, 100)
$btUpsSave = New-FlatButton 'Сохранить' 'success' 96 30 $null; $btUpsSave.Location = New-Object Drawing.Point(644, 100); $btUpsSave.Enabled = $hasUps
foreach ($c in @($lUpsDetect, $btUpsScan, $btUpsTest, $btUpsTask, $btUpsRec, $btUpsSave)) { $cUpsHw.Controls.Add($c) }

$cUpsCfg = New-Card 'Параметры срабатывания и остановки сервисов' 0 156 760 282 ''
$chkUpsEn = New-Object Windows.Forms.CheckBox; $chkUpsEn.Text = 'Включить защиту от отключения питания (ИБП)'; $chkUpsEn.Font = $F_Bold; $chkUpsEn.Location = New-Object Drawing.Point(16, 40); $chkUpsEn.AutoSize = $true; $chkUpsEn.Checked = [bool]$upsInit.enabled

$lUpsMode = New-Object Windows.Forms.Label; $lUpsMode.Text = 'Режим работы:'; $lUpsMode.Location = New-Object Drawing.Point(16, 72); $lUpsMode.Size = New-Object Drawing.Size(145, 22)
$cbUpsMode = New-Object Windows.Forms.ComboBox; $cbUpsMode.DropDownStyle = 'DropDownList'; $cbUpsMode.Location = New-Object Drawing.Point(168, 69); $cbUpsMode.Size = New-Object Drawing.Size(440, 24)
$upsModeMap = @('auto', 'usb-builtin', 'external')
[void]$cbUpsMode.Items.Add('Авто — встроенный USB HID + Winpower (рекомендуется)')
[void]$cbUpsMode.Items.Add('Встроенный мониторинг USB ИБП Windows (Win32_Battery)')
[void]$cbUpsMode.Items.Add('Только внешнее ПО ИБП (Winpower / PowerChute / NUT)')
$cbUpsMode.SelectedIndex = [Math]::Max(0, [Array]::IndexOf($upsModeMap, [string]$upsInit.monitorMode))

$lUpsBat   = New-Object Windows.Forms.Label; $lUpsBat.Text = 'Заряд <= (%, рек. 30%):'; $lUpsBat.Location = New-Object Drawing.Point(16, 104); $lUpsBat.Size = New-Object Drawing.Size(210, 22)
$numUpsBat = New-Object Windows.Forms.NumericUpDown; $numUpsBat.Location = New-Object Drawing.Point(230, 101); $numUpsBat.Width = 65; $numUpsBat.Minimum = 5; $numUpsBat.Maximum = 95; $numUpsBat.Value = (Clamp-Int $upsInit.minBatteryPercent 5 95 30)
$lUpsMin   = New-Object Windows.Forms.Label; $lUpsMin.Text = 'Или на батарее (мин, рек. 5):'; $lUpsMin.Location = New-Object Drawing.Point(325, 104); $lUpsMin.Size = New-Object Drawing.Size(255, 22)
$numUpsMin = New-Object Windows.Forms.NumericUpDown; $numUpsMin.Location = New-Object Drawing.Point(586, 101); $numUpsMin.Width = 65; $numUpsMin.Minimum = 0; $numUpsMin.Maximum = 240; $numUpsMin.Value = (Clamp-Int $upsInit.maxOnBatteryMinutes 0 240 5)

$chkUpsNotif = New-Object Windows.Forms.CheckBox; $chkUpsNotif.Text = 'Уведомлять в Telegram при пропадании и восстановлении 220В'; $chkUpsNotif.Location = New-Object Drawing.Point(16, 134); $chkUpsNotif.AutoSize = $true; $chkUpsNotif.Checked = [bool]$upsInit.notifyOnPowerLoss
$chkUpsVMs   = New-Object Windows.Forms.CheckBox; $chkUpsVMs.Text = 'Штатно выключать ВМ VMware'; $chkUpsVMs.Location = New-Object Drawing.Point(16, 160); $chkUpsVMs.AutoSize = $true; $chkUpsVMs.Checked = [bool]$upsInit.stopVMs
$chkUpsDock  = New-Object Windows.Forms.CheckBox; $chkUpsDock.Text = 'Останавливать контейнеры Docker (с автозапуском после включения)'; $chkUpsDock.Location = New-Object Drawing.Point(270, 160); $chkUpsDock.AutoSize = $true; $chkUpsDock.Checked = [bool]$upsInit.stopDocker
$chkUpsWin   = New-Object Windows.Forms.CheckBox; $chkUpsWin.Text = 'Выключать Windows после остановки сервисов (для встроенного USB-мониторинга)'; $chkUpsWin.Location = New-Object Drawing.Point(16, 186); $chkUpsWin.AutoSize = $true; $chkUpsWin.Checked = [bool]$upsInit.shutdownWindows

$lUpsHold   = New-Object Windows.Forms.Label; $lUpsHold.Text = 'Пауза сторожа (мин, рек. 30):'; $lUpsHold.Location = New-Object Drawing.Point(16, 216); $lUpsHold.Size = New-Object Drawing.Size(195, 22)
$numUpsHold = New-Object Windows.Forms.NumericUpDown; $numUpsHold.Location = New-Object Drawing.Point(216, 213); $numUpsHold.Width = 65; $numUpsHold.Minimum = 5; $numUpsHold.Maximum = 180; $numUpsHold.Value = (Clamp-Int $upsInit.holdWatchdogMinutes 5 180 30)
$lUpsWait   = New-Object Windows.Forms.Label; $lUpsWait.Text = 'Макс. ожидание (сек, рек. 285):'; $lUpsWait.Location = New-Object Drawing.Point(325, 216); $lUpsWait.Size = New-Object Drawing.Size(255, 22)
$numUpsWait = New-Object Windows.Forms.NumericUpDown; $numUpsWait.Location = New-Object Drawing.Point(586, 213); $numUpsWait.Width = 65; $numUpsWait.Minimum = 60; $numUpsWait.Maximum = 600; $numUpsWait.Value = (Clamp-Int $upsInit.maxWaitSeconds 60 600 285)

$lUpsRecInfo = New-Object Windows.Forms.Label; $lUpsRecInfo.Location = New-Object Drawing.Point(16, 246); $lUpsRecInfo.Size = New-Object Drawing.Size(724, 28); $lUpsRecInfo.Font = $F_Small; $lUpsRecInfo.ForeColor = $C_Accent
$lUpsRecInfo.Text = '💡 Рекомендуемые параметры: Авто · порог 30% · лимит 5 мин · уведомления 220В Вкл · останавливать ВМ + Docker + Windows · пауза сторожа 30 мин · ожидание 285 с.'
foreach ($c in @($chkUpsEn, $lUpsMode, $cbUpsMode, $lUpsBat, $numUpsBat, $lUpsMin, $numUpsMin, $chkUpsNotif, $chkUpsVMs, $chkUpsDock, $chkUpsWin, $lUpsHold, $numUpsHold, $lUpsWait, $numUpsWait, $lUpsRecInfo)) { $cUpsCfg.Controls.Add($c) }

$cUpsExt = New-Card 'Интеграция с внешним ПО ИБП (Winpower / PowerChute / NUT)' 0 450 760 100 ''
$lUpsCmd = New-Object Windows.Forms.Label; $lUpsCmd.Text = 'Командный файл перед завершением работы:'; $lUpsCmd.Location = New-Object Drawing.Point(16, 38); $lUpsCmd.Size = New-Object Drawing.Size(400, 18); $lUpsCmd.Font = $F_Small; $lUpsCmd.ForeColor = $C_Muted
$tbUpsCmd = New-Object Windows.Forms.TextBox; $tbUpsCmd.Location = New-Object Drawing.Point(16, 60); $tbUpsCmd.Size = New-Object Drawing.Size(616, 24); $tbUpsCmd.ReadOnly = $true; $tbUpsCmd.Text = (Join-Path $Dir 'UPS-PreShutdown.cmd')
$btUpsCopy = New-FlatButton 'Копировать' 'secondary' 100 26 { try { [Windows.Forms.Clipboard]::SetText($tbUpsCmd.Text); $lUpsCmd.Text = 'Путь скопирован в буфер обмена.'; $lUpsCmd.ForeColor = $C_Success } catch {} }
$btUpsCopy.Location = New-Object Drawing.Point(640, 59)
foreach ($c in @($lUpsCmd, $tbUpsCmd, $btUpsCopy)) { $cUpsExt.Controls.Add($c) }

function Get-UpsConfigFromUI {
    $mIdx = [Math]::Max(0, [Math]::Min($upsModeMap.Count - 1, $cbUpsMode.SelectedIndex))
    return [pscustomobject]@{
        enabled = $chkUpsEn.Checked; monitorMode = $upsModeMap[$mIdx]; minBatteryPercent = [int]$numUpsBat.Value
        maxOnBatteryMinutes = [int]$numUpsMin.Value; notifyOnPowerLoss = $chkUpsNotif.Checked
        stopVMs = $chkUpsVMs.Checked; stopDocker = $chkUpsDock.Checked; shutdownWindows = $chkUpsWin.Checked
        shutdownDelaySec = [int]$upsInit.shutdownDelaySec; holdWatchdogMinutes = [int]$numUpsHold.Value; maxWaitSeconds = [int]$numUpsWait.Value
    }
}
$script:upsScanned = $false
function Refresh-UpsHardware {
    if (-not $hasUps) { $lUpsDetect.Text = 'Модуль UPS-Common.ps1 не найден.'; return }
    $script:upsScanned = $true
    $form.Cursor = [Windows.Forms.Cursors]::WaitCursor
    $lUpsDetect.Text = 'Сканирую USB-шину, драйвер батареи Windows и службы ИБП...'; $lUpsDetect.ForeColor = $C_Accent
    $form.Refresh()
    try {
        $hw = Get-UpsHardwareStatus
        $lines = @()
        if ($hw.detected) {
            $iconMark = if ($hw.onBattery) { '🔋' } else { '🔌' }
            $lines += "$iconMark $($hw.summary)"
            if ($hw.hasBatteryApi) {
                $lines += 'Доступен стандартный Windows HID UPS Battery — встроенный мониторинг работает автоматически.'
                $lUpsDetect.ForeColor = if ($hw.onBattery) { $C_Danger } else { $C_Success }
            } else {
                $lines += 'USB-устройство найдено без драйвера Windows HID Battery — используйте Winpower + командный файл ниже.'
                $lUpsDetect.ForeColor = $C_Warn
            }
        } else {
            $lines += "⚪ $($hw.summary)"
            $lines += 'Подключите ИБП по USB и нажмите «Определить USB ИБП».'
            $lUpsDetect.ForeColor = $C_Muted
        }
        if ($hw.upsServices -and @($hw.upsServices).Count -gt 0) {
            $lines += "Службы ИБП: " + ((@($hw.upsServices) | ForEach-Object { "$($_.displayName) [$($_.state)]" }) -join ', ')
        }
        $lUpsDetect.Text = ($lines -join "`n")
    } catch { $lUpsDetect.Text = "Ошибка определения USB ИБП: $_"; $lUpsDetect.ForeColor = $C_Danger }
    finally { $form.Cursor = [Windows.Forms.Cursors]::Default }
}
$btUpsScan.Add_Click({ Refresh-UpsHardware })
$btUpsRec.Add_Click({
    $chkUpsEn.Checked = $true
    $cbUpsMode.SelectedIndex = 0
    $numUpsBat.Value = 30
    $numUpsMin.Value = 5
    $chkUpsNotif.Checked = $true
    $chkUpsVMs.Checked = $true
    $chkUpsDock.Checked = $true
    $chkUpsWin.Checked = $true
    $numUpsHold.Value = 30
    $numUpsWait.Value = 285
    $lUpsDetect.Text = 'Применены рекомендуемые настройки ИБП. Нажмите «Сохранить» или «Сохранить всё».'
    $lUpsDetect.ForeColor = $C_Accent
})
$btUpsSave.Add_Click({
    try { Save-UpsConfig (Get-UpsConfigFromUI) $Dir; $lUpsDetect.Text = 'Настройки ИБП сохранены в Scripts\ups-config.json.'; $lUpsDetect.ForeColor = $C_Success }
    catch { [Windows.Forms.MessageBox]::Show("Не удалось сохранить ups-config.json: $_", 'Ошибка', 'OK', 'Error') | Out-Null }
})
$btUpsTest.Add_Click({
    try {
        $upsScript = Join-Path $Dir 'UPS-PreShutdown.ps1'
        if (-not (Test-Path -LiteralPath $upsScript)) { throw "Не найден $upsScript" }
        Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$upsScript`" -Test" -Wait
        [Windows.Forms.MessageBox]::Show('Тест ИБП выполнен (ничего не выключалось). Проверьте Telegram и UPS-PreShutdown.log.', 'Тест ИБП', 'OK', 'Information') | Out-Null
    } catch { [Windows.Forms.MessageBox]::Show("Ошибка теста ИБП: $_", 'Ошибка', 'OK', 'Error') | Out-Null }
})
$btUpsTask.Add_Click({
    $inst = Join-Path $Dir 'Install-UPSMonitor.ps1'
    if (-not (Test-Path -LiteralPath $inst)) { [Windows.Forms.MessageBox]::Show("Не найден $inst", 'Ошибка', 'OK', 'Error') | Out-Null; return }
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$inst`""
})
$scUps.Controls.Add($cUpsHw); $scUps.Controls.Add($cUpsCfg); $scUps.Controls.Add($cUpsExt)
$scUps.Add_SizeChanged({
    $cw = [Math]::Max(755, $scUps.ClientSize.Width - 6)
    foreach ($c in @($cUpsHw, $cUpsCfg, $cUpsExt)) { $c.Width = $cw }
})
$pUps.Controls.Add($scUps)

# --- 8. Telegram ---
$pTg = New-Page 'telegram' '✈' 'Telegram' 'Уведомления Telegram Bot API' 'Укажите токен бота и один или несколько Chat ID (личные аккаунты, группы -100..., каналы). Хранится в telegram.json (вне Git).'
$tgInit = Get-TelegramConfig $Dir

$cTgApi = New-Card 'Параметры подключения Bot API' 0 0 0 112 'Top'
$pTgApiIn = New-Object Windows.Forms.Panel; $pTgApiIn.Dock = 'Fill'; $pTgApiIn.BackColor = $C_Card
$lTgTok = New-Object Windows.Forms.Label; $lTgTok.Text = 'Bot API Token:'; $lTgTok.Location = New-Object Drawing.Point(0, 6); $lTgTok.Size = New-Object Drawing.Size(115, 22)
$tbTgTok = New-Object Windows.Forms.TextBox; $tbTgTok.Location = New-Object Drawing.Point(120, 3); $tbTgTok.Size = New-Object Drawing.Size(470, 24); $tbTgTok.UseSystemPasswordChar = $true; $tbTgTok.Text = [string]$tgInit.token
$chkTgShow = New-Object Windows.Forms.CheckBox; $chkTgShow.Text = 'Показать'; $chkTgShow.Location = New-Object Drawing.Point(600, 5); $chkTgShow.AutoSize = $true
$chkTgShow.Add_CheckedChanged({ $tbTgTok.UseSystemPasswordChar = -not $chkTgShow.Checked })
$lTgApi = New-Object Windows.Forms.Label; $lTgApi.Text = 'API URL:'; $lTgApi.Location = New-Object Drawing.Point(0, 38); $lTgApi.Size = New-Object Drawing.Size(115, 22)
$tbTgApi = New-Object Windows.Forms.TextBox; $tbTgApi.Location = New-Object Drawing.Point(120, 35); $tbTgApi.Size = New-Object Drawing.Size(470, 24); $tbTgApi.Text = [string]$tgInit.apiBase
$pTgApiIn.Add_SizeChanged({
    $wTok = [Math]::Max(260, $pTgApiIn.ClientSize.Width - 220)
    $tbTgTok.Width = $wTok; $tbTgApi.Width = $wTok; $chkTgShow.Left = $tbTgTok.Right + 10
})
foreach ($c in @($lTgTok, $tbTgTok, $chkTgShow, $lTgApi, $tbTgApi)) { $pTgApiIn.Controls.Add($c) }
$cTgApi.Controls.Add($pTgApiIn); $pTgApiIn.BringToFront()

$spTg1 = New-Object Windows.Forms.Panel; $spTg1.Dock = 'Top'; $spTg1.Height = 12; $spTg1.BackColor = $C_Bg
$cTgList = New-Card 'Получатели (галочка — отправлять уведомления)' 0 0 0 0 'Fill'
$lvTg = New-Object Windows.Forms.ListView; $lvTg.View = 'Details'; $lvTg.CheckBoxes = $true; $lvTg.FullRowSelect = $true; $lvTg.GridLines = $true; $lvTg.BorderStyle = 'None'; $lvTg.Dock = 'Fill'; $lvTg.Font = $F_Base
[void]$lvTg.Columns.Add('Chat ID', 220); [void]$lvTg.Columns.Add('Подпись / заметка', 470)
foreach ($rcp in @($tgInit.recipients)) {
    $it = New-Object Windows.Forms.ListViewItem([string]$rcp.id); $it.Checked = [bool]$rcp.enabled
    [void]$it.SubItems.Add([string]$rcp.name); [void]$lvTg.Items.Add($it)
}
$cTgList.Controls.Add($lvTg); $lvTg.BringToFront()

$spTg2 = New-Object Windows.Forms.Panel; $spTg2.Dock = 'Bottom'; $spTg2.Height = 12; $spTg2.BackColor = $C_Bg
$cTgAct = New-Card '' 0 0 0 150 'Bottom'
$pTgAdd = New-Object Windows.Forms.FlowLayoutPanel; $pTgAdd.Dock = 'Top'; $pTgAdd.Height = 36; $pTgAdd.BackColor = $C_Card
$lTgNewId = New-Object Windows.Forms.Label; $lTgNewId.Text = 'Chat ID:'; $lTgNewId.AutoSize = $true; $lTgNewId.Margin = New-Object Windows.Forms.Padding(0, 6, 4, 0)
$tbTgNewId = New-Object Windows.Forms.TextBox; $tbTgNewId.Width = 175; $tbTgNewId.Margin = New-Object Windows.Forms.Padding(0, 3, 10, 0)
$lTgNewName = New-Object Windows.Forms.Label; $lTgNewName.Text = 'Подпись:'; $lTgNewName.AutoSize = $true; $lTgNewName.Margin = New-Object Windows.Forms.Padding(0, 6, 4, 0)
$tbTgNewName = New-Object Windows.Forms.TextBox; $tbTgNewName.Width = 195; $tbTgNewName.Margin = New-Object Windows.Forms.Padding(0, 3, 10, 0)
$btTgAdd = New-FlatButton '+ Добавить' 'primary'   105 28 $null; $btTgAdd.Margin = New-Object Windows.Forms.Padding(0, 1, 6, 0)
$btTgDel = New-FlatButton 'Удалить'    'danger'     90 28 $null; $btTgDel.Margin = New-Object Windows.Forms.Padding(0, 1, 0, 0)
foreach ($c in @($lTgNewId, $tbTgNewId, $lTgNewName, $tbTgNewName, $btTgAdd, $btTgDel)) { $pTgAdd.Controls.Add($c) }

$pTgBtns = New-Object Windows.Forms.FlowLayoutPanel; $pTgBtns.Dock = 'Top'; $pTgBtns.Height = 38; $pTgBtns.BackColor = $C_Card; $pTgBtns.Padding = New-Object Windows.Forms.Padding(0, 4, 0, 0)
$btTgTest = New-FlatButton 'Отправить тест всем отмеченным' 'secondary' 235 30 $null; $btTgTest.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0)
$btTgSave = New-FlatButton 'Сохранить Telegram' 'success' 165 30 $null
$pTgBtns.Controls.Add($btTgTest); $pTgBtns.Controls.Add($btTgSave)

$lTgRes = New-Object Windows.Forms.Label; $lTgRes.Dock = 'Fill'; $lTgRes.Font = $F_Small; $lTgRes.ForeColor = $C_Muted
$lTgRes.Text = 'Добавьте один или несколько Chat ID и нажмите «Отправить тест», чтобы проверить доставку.'
$cTgAct.Controls.Add($lTgRes); $cTgAct.Controls.Add($pTgBtns); $cTgAct.Controls.Add($pTgAdd); $lTgRes.BringToFront()

function Get-TelegramConfigFromUI {
    $recips = @()
    foreach ($it in $lvTg.Items) { $recips += [pscustomobject]@{ id = $it.Text.Trim(); name = $it.SubItems[1].Text.Trim(); enabled = $it.Checked } }
    return [pscustomobject]@{ token = $tbTgTok.Text.Trim(); apiBase = $(if ($tbTgApi.Text.Trim()) { $tbTgApi.Text.Trim() } else { 'https://api.telegram.org' }); recipients = @($recips) }
}
$btTgAdd.Add_Click({
    $cid = $tbTgNewId.Text.Trim()
    if ($cid -notmatch '^-?\d+$' -and $cid -notmatch '^@[A-Za-z0-9_]{4,}$') {
        [Windows.Forms.MessageBox]::Show('Введите корректный числовой Chat ID (например 123456789 или -1001234567890) либо @channel.', 'Telegram', 'OK', 'Warning') | Out-Null; return
    }
    foreach ($it in $lvTg.Items) { if ($it.Text.Trim() -eq $cid) { [Windows.Forms.MessageBox]::Show("Chat ID $cid уже есть в списке.", 'Telegram', 'OK', 'Information') | Out-Null; return } }
    $it = New-Object Windows.Forms.ListViewItem($cid); $it.Checked = $true
    [void]$it.SubItems.Add($tbTgNewName.Text.Trim()); [void]$lvTg.Items.Add($it)
    $tbTgNewId.Text = ''; $tbTgNewName.Text = ''
})
$btTgDel.Add_Click({ foreach ($it in @($lvTg.SelectedItems)) { $lvTg.Items.Remove($it) } })
$btTgSave.Add_Click({
    try { Save-TelegramConfig (Get-TelegramConfigFromUI) $Dir; $lTgRes.Text = 'Настройки Telegram сохранены в Scripts\telegram.json.'; $lTgRes.ForeColor = $C_Success }
    catch { [Windows.Forms.MessageBox]::Show("Не удалось сохранить telegram.json: $_", 'Ошибка', 'OK', 'Error') | Out-Null }
})
$btTgTest.Add_Click({
    $tc = Get-TelegramConfigFromUI
    $ids = @($tc.recipients | Where-Object { $_.enabled } | ForEach-Object { $_.id })
    if (-not $tc.token -or -not $ids.Count) { $lTgRes.Text = 'Укажите Bot API Token и отметьте хотя бы один Chat ID.'; $lTgRes.ForeColor = $C_Danger; return }
    $form.Cursor = [Windows.Forms.Cursors]::WaitCursor
    $lTgRes.Text = "Отправляю тест на $($ids.Count) получателей..."; $lTgRes.ForeColor = $C_Accent; $form.Refresh()
    try {
        $res = @(Send-Telegram "🧪 <b>$(Escape-TelegramHtml $env:COMPUTERNAME)</b>: тестовое сообщение из BackupManager v$($appVerInfo.version)" `
            -Retries 1 -RetryDelaySeconds 0 -TimeoutSec 10 -TokenOverride $tc.token -ChatIdsOverride $ids -ApiBaseOverride $tc.apiBase -Detailed)
        $lines = foreach ($r in $res) { if ($r.ok) { "✅ $($r.chat_id) — доставлено" } else { "❌ $($r.chat_id) — $($r.error)" } }
        $lTgRes.Text = ($lines -join '   ·   ')
        $lTgRes.ForeColor = if ((@($res | Where-Object { -not $_.ok }).Count -eq 0)) { $C_Success } else { $C_Danger }
    } finally { $form.Cursor = [Windows.Forms.Cursors]::Default }
})
$pTg.Controls.Add($cTgList); $pTg.Controls.Add($spTg1); $pTg.Controls.Add($cTgApi); $pTg.Controls.Add($spTg2); $pTg.Controls.Add($cTgAct)

# ==============================================================================
# РАЗДЕЛ 3: ОБСЛУЖИВАНИЕ
# ==============================================================================
Add-NavSection 'Обслуживание'

# --- 9. Очистка NAS ---
$pRet = New-Page 'retired' '🧹' 'Очистка NAS' 'Бэкапы, ожидающие удаления с NAS' 'Копии ВМ, удалённых из VMware. Хранятся 30 дней, затем удаляются автоматически.'
$cRet = New-Card 'Отметьте бэкап и нажмите «Оставить навсегда», чтобы отменить автоудаление' 0 0 0 0 'Fill'
$lv = New-Object Windows.Forms.ListView; $lv.View = 'Details'; $lv.FullRowSelect = $true; $lv.GridLines = $true; $lv.BorderStyle = 'None'; $lv.Dock = 'Fill'; $lv.Font = $F_Base
[void]$lv.Columns.Add('ВМ', 170); [void]$lv.Columns.Add('Путь бэкапа на NAS', 410); [void]$lv.Columns.Add('Дата удаления', 130)
function Fill-Retired {
    $lv.Items.Clear()
    try {
        foreach ($r in (Get-Retired)) {
            if (-not $r) { continue }
            $it = New-Object Windows.Forms.ListViewItem([string]$r.name)
            [void]$it.SubItems.Add([string]$r.path)
            $dtStr = try { ([datetime]$r.retiredAt).AddDays($script:RetireDays).ToString('dd.MM.yyyy') } catch { [string]$r.retiredAt }
            [void]$it.SubItems.Add($dtStr)
            $it.Tag = $r.path; [void]$lv.Items.Add($it)
        }
    } catch {}
}
Fill-Retired
$pRetBar = New-Object Windows.Forms.FlowLayoutPanel; $pRetBar.Dock = 'Bottom'; $pRetBar.Height = 40; $pRetBar.BackColor = $C_Card; $pRetBar.Padding = New-Object Windows.Forms.Padding(0, 6, 0, 0)
$btKeep = New-FlatButton 'Оставить навсегда' 'primary' 165 30 { foreach ($it in $lv.SelectedItems) { Remove-RetiredMark $it.Tag }; Fill-Retired }
$pRetBar.Controls.Add($btKeep)
$cRet.Controls.Add($lv); $cRet.Controls.Add($pRetBar); $lv.BringToFront()
$pRet.Controls.Add($cRet)

# --- 9б. Профиль и защита (Экспорт/Импорт + AES-256 шифрование) ---
$pSec = New-Page 'security' '🔐' 'Профиль и защита' 'Экспорт/импорт настроек и AES-256 шифрование' 'Перенос всей конфигурации (включая пароли NAS и Telegram) в зашифрованном файле .bmbundle и шифрование проектов Docker.'
$scSec = New-Object Windows.Forms.Panel; $scSec.Dock = 'Fill'; $scSec.AutoScroll = $true; $scSec.BackColor = $C_Bg; Enable-DoubleBuffer $scSec

$cPort = New-Card 'Экспорт и импорт всех настроек (перенос на другой ПК)' 0 0 760 176 ''
$lPortInfo = New-Object Windows.Forms.Label; $lPortInfo.Location = New-Object Drawing.Point(16, 38); $lPortInfo.Size = New-Object Drawing.Size(724, 34); $lPortInfo.Font = $F_Small; $lPortInfo.ForeColor = $C_Muted
$lPortInfo.Text = 'С паролем — экспортируются ВСЕ настройки и секреты (NAS, Telegram, токен GitHub) в зашифрованный AES-256 файл .bmbundle. Без пароля — только несекретные JSON в .zip.'
$lPortPw = New-Object Windows.Forms.Label; $lPortPw.Text = 'Пароль архива:'; $lPortPw.Location = New-Object Drawing.Point(16, 80); $lPortPw.Size = New-Object Drawing.Size(115, 22)
$tbPortPw = New-Object Windows.Forms.TextBox; $tbPortPw.Location = New-Object Drawing.Point(136, 77); $tbPortPw.Size = New-Object Drawing.Size(260, 24); $tbPortPw.UseSystemPasswordChar = $true
$btExpProf = New-FlatButton 'Экспортировать профиль...' 'primary' 200 30 {
    if (-not $hasPortable) { return }
    $pw = $tbPortPw.Text
    $sfd = New-Object Windows.Forms.SaveFileDialog
    $sfd.FileName = "BackupManager-Profile-$(Get-Date -Format 'yyyyMMdd')" + $(if ($pw) { '.bmbundle' } else { '.zip' })
    $sfd.Filter = if ($pw) { 'Зашифрованный профиль (*.bmbundle)|*.bmbundle' } else { 'ZIP без секретов (*.zip)|*.zip' }
    if ($sfd.ShowDialog() -eq 'OK') {
        try {
            $r = Export-BackupManagerProfile $sfd.FileName $pw $Dir
            $lPortStat.Text = $r.message; $lPortStat.ForeColor = $C_Success
        } catch { $lPortStat.Text = "Ошибка экспорта: $_"; $lPortStat.ForeColor = $C_Danger }
    }
    $sfd.Dispose()
}; $btExpProf.Location = New-Object Drawing.Point(16, 112)
$btImpProf = New-FlatButton 'Импортировать профиль...' 'secondary' 195 30 {
    if (-not $hasPortable) { return }
    $ofd = New-Object Windows.Forms.OpenFileDialog; $ofd.Filter = 'Профиль BackupManager (*.bmbundle;*.zip)|*.bmbundle;*.zip|Все файлы (*.*)|*.*'
    if ($ofd.ShowDialog() -eq 'OK') {
        try {
            $r = Import-BackupManagerProfile $ofd.FileName $tbPortPw.Text $Dir
            $lPortStat.Text = $r.message; $lPortStat.ForeColor = $C_Success
            if ([Windows.Forms.MessageBox]::Show("$($r.message)`n`nПерезапустить окно настроек, чтобы загрузить импортированные параметры?", 'Импорт выполнен', 'YesNo', 'Information') -eq 'Yes') {
                Restart-BackupManagerUI
                return
            }
        } catch { $lPortStat.Text = "Ошибка импорта: $_"; $lPortStat.ForeColor = $C_Danger }
    }
    $ofd.Dispose()
}; $btImpProf.Location = New-Object Drawing.Point(224, 112)
$lPortStat = New-Object Windows.Forms.Label; $lPortStat.Location = New-Object Drawing.Point(16, 148); $lPortStat.Size = New-Object Drawing.Size(724, 20); $lPortStat.Font = $F_Small; $lPortStat.ForeColor = $C_Muted
foreach ($c in @($lPortInfo, $lPortPw, $tbPortPw, $btExpProf, $btImpProf, $lPortStat)) { $cPort.Controls.Add($c) }

$cEnc = New-Card 'Опциональное AES-256 шифрование бэкапа проектов Docker' 0 188 760 202 ''
$encInit = if ($b.encryption) { $b.encryption } else { [pscustomobject]@{ enabled = $false; encryptDockerFiles = $false; keyHint = '' } }
$encKeyLoaded = if ($hasPortable) { Get-BackupEncryptionKey $Dir } else { '' }
$chkEncEn   = New-Object Windows.Forms.CheckBox; $chkEncEn.Text = 'Включить AES-256-CBC + HMAC-SHA256 шифрование'; $chkEncEn.Font = $F_Bold; $chkEncEn.Location = New-Object Drawing.Point(16, 40); $chkEncEn.AutoSize = $true; $chkEncEn.Checked = [bool]$encInit.enabled
$chkEncDock = New-Object Windows.Forms.CheckBox; $chkEncDock.Text = 'Шифровать папку проектов Docker (files.zip.enc вместо открытых compose/.env файлов на NAS)'; $chkEncDock.Location = New-Object Drawing.Point(16, 68); $chkEncDock.AutoSize = $true; $chkEncDock.Checked = [bool]$encInit.encryptDockerFiles
$lEncKey    = New-Object Windows.Forms.Label; $lEncKey.Text = 'Мастер-ключ:'; $lEncKey.Location = New-Object Drawing.Point(16, 102); $lEncKey.Size = New-Object Drawing.Size(115, 22)
$tbEncKey   = New-Object Windows.Forms.TextBox; $tbEncKey.Location = New-Object Drawing.Point(136, 99); $tbEncKey.Size = New-Object Drawing.Size(260, 24); $tbEncKey.UseSystemPasswordChar = $true; $tbEncKey.Text = $encKeyLoaded
$lEncHint   = New-Object Windows.Forms.Label; $lEncHint.Text = 'Подсказка:'; $lEncHint.Location = New-Object Drawing.Point(412, 102); $lEncHint.Size = New-Object Drawing.Size(80, 22)
$tbEncHint  = New-Object Windows.Forms.TextBox; $tbEncHint.Location = New-Object Drawing.Point(496, 99); $tbEncHint.Size = New-Object Drawing.Size(244, 24); $tbEncHint.Text = [string]$encInit.keyHint
$btEncSave  = New-FlatButton 'Сохранить ключ (DPAPI)' 'success' 180 28 {
    if ($hasPortable) {
        Save-BackupEncryptionKey $tbEncKey.Text $tbEncHint.Text.Trim() $Dir
        $lEncWarn.Text = 'Мастер-ключ сохранён в Scripts\backup-encryption.json (зашифрован Windows DPAPI).'
        $lEncWarn.ForeColor = $C_Success
    }
}; $btEncSave.Location = New-Object Drawing.Point(16, 134)
$lEncWarn = New-Object Windows.Forms.Label; $lEncWarn.Location = New-Object Drawing.Point(16, 168); $lEncWarn.Size = New-Object Drawing.Size(724, 26); $lEncWarn.Font = $F_Small; $lEncWarn.ForeColor = $C_Warn
$lEncWarn.Text = '⚠️ Сохраните мастер-ключ в менеджере паролей — без него расшифровать files.zip.enc на новом ПК невозможно.'
foreach ($c in @($chkEncEn, $chkEncDock, $lEncKey, $tbEncKey, $lEncHint, $tbEncHint, $btEncSave, $lEncWarn)) { $cEnc.Controls.Add($c) }

$scSec.Controls.Add($cPort); $scSec.Controls.Add($cEnc)
$scSec.Add_SizeChanged({ $cw = [Math]::Max(755, $scSec.ClientSize.Width - 6); foreach ($c in @($cPort, $cEnc)) { $c.Width = $cw } })
$pSec.Controls.Add($scSec)

# --- 10. Обновление ---
$pUpd = New-Page 'update' '🔄' 'Обновление' 'Контроль версий и обновление' 'Проверка новых релизов на GitHub, безопасное обновление с AST-проверкой и откат по локальным снимкам.'
$updCfg = if ($hasUpdater) { Get-UpdateConfig $Dir } else { [pscustomobject]@{ repo = ''; branch = 'main'; token = ''; mode = 'auto'; autoCheck = $false; notifyTelegram = $false } }
$script:updProc = $null; $script:updResFile = ''; $script:updAction = ''; $script:updSilent = $false; $script:updAvailable = $false

$cUpdTop = New-Card '' 0 0 0 144 'Top'
$lUpdCur = New-Object Windows.Forms.Label; $lUpdCur.Dock = 'Top'; $lUpdCur.Height = 40; $lUpdCur.Font = $F_Base
$lUpdStatus = New-Object Windows.Forms.Label; $lUpdStatus.Dock = 'Top'; $lUpdStatus.Height = 28; $lUpdStatus.Font = $F_Bold; $lUpdStatus.ForeColor = $C_Accent
$lUpdStatus.Text = if ($hasUpdater) { 'Нажмите «Проверить обновления», чтобы сверить версию с GitHub.' } else { 'Скрипт Update-BackupManager.ps1 не найден.' }
$pUpdAct = New-Object Windows.Forms.FlowLayoutPanel; $pUpdAct.Dock = 'Top'; $pUpdAct.Height = 38; $pUpdAct.BackColor = $C_Card; $pUpdAct.Padding = New-Object Windows.Forms.Padding(0, 4, 0, 0)
$btUpdCheck = New-FlatButton 'Проверить обновления' 'primary'   180 30 $null; $btUpdCheck.Enabled = $hasUpdater; $btUpdCheck.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0)
$btUpdApply = New-FlatButton 'Обновить программу'   'success'   170 30 $null; $btUpdApply.Enabled = $false; $btUpdApply.Margin = New-Object Windows.Forms.Padding(0, 0, 12, 0)
$chkUpdForce = New-Object Windows.Forms.CheckBox; $chkUpdForce.Text = 'Принудительно'; $chkUpdForce.AutoSize = $true; $chkUpdForce.Margin = New-Object Windows.Forms.Padding(0, 6, 0, 0)
$pUpdAct.Controls.Add($btUpdCheck); $pUpdAct.Controls.Add($btUpdApply); $pUpdAct.Controls.Add($chkUpdForce)
$cUpdTop.Controls.Add($pUpdAct); $cUpdTop.Controls.Add($lUpdStatus); $cUpdTop.Controls.Add($lUpdCur)

$spUpd1 = New-Object Windows.Forms.Panel; $spUpd1.Dock = 'Top'; $spUpd1.Height = 12; $spUpd1.BackColor = $C_Bg
$cUpdLog = New-Card 'Журнал изменений и результат проверки' 0 0 0 0 'Fill'
$tbUpdLog = New-Object Windows.Forms.TextBox; $tbUpdLog.Dock = 'Fill'; $tbUpdLog.Multiline = $true; $tbUpdLog.ReadOnly = $true; $tbUpdLog.ScrollBars = 'Vertical'; $tbUpdLog.BorderStyle = 'None'; $tbUpdLog.Font = $F_Mono; $tbUpdLog.BackColor = $C_LogBg
$cUpdLog.Controls.Add($tbUpdLog); $tbUpdLog.BringToFront()

$spUpd2 = New-Object Windows.Forms.Panel; $spUpd2.Dock = 'Bottom'; $spUpd2.Height = 12; $spUpd2.BackColor = $C_Bg
$cUpdCfg = New-Card '' 0 0 0 140 'Bottom'
$pUpdCfg1 = New-Object Windows.Forms.FlowLayoutPanel; $pUpdCfg1.Dock = 'Top'; $pUpdCfg1.Height = 34; $pUpdCfg1.BackColor = $C_Card
$lUpdRepo = New-Object Windows.Forms.Label; $lUpdRepo.Text = 'Репозиторий:'; $lUpdRepo.AutoSize = $true; $lUpdRepo.Margin = New-Object Windows.Forms.Padding(0, 6, 4, 0)
$tbUpdRepo = New-Object Windows.Forms.TextBox; $tbUpdRepo.Width = 250; $tbUpdRepo.Text = [string]$updCfg.repo; $tbUpdRepo.Margin = New-Object Windows.Forms.Padding(0, 3, 10, 0)
$lUpdBr = New-Object Windows.Forms.Label; $lUpdBr.Text = 'Ветка:'; $lUpdBr.AutoSize = $true; $lUpdBr.Margin = New-Object Windows.Forms.Padding(0, 6, 4, 0)
$tbUpdBranch = New-Object Windows.Forms.TextBox; $tbUpdBranch.Width = 80; $tbUpdBranch.Text = [string]$updCfg.branch; $tbUpdBranch.Margin = New-Object Windows.Forms.Padding(0, 3, 10, 0)
$lUpdMode = New-Object Windows.Forms.Label; $lUpdMode.Text = 'Режим:'; $lUpdMode.AutoSize = $true; $lUpdMode.Margin = New-Object Windows.Forms.Padding(0, 6, 4, 0)
$cbUpdMode = New-Object Windows.Forms.ComboBox; $cbUpdMode.DropDownStyle = 'DropDownList'; $cbUpdMode.Width = 100; $cbUpdMode.Margin = New-Object Windows.Forms.Padding(0, 2, 0, 0)
foreach ($m in @('auto', 'git', 'github-api')) { [void]$cbUpdMode.Items.Add($m) }
$cbUpdMode.SelectedItem = $(if ($updCfg.mode -in 'auto', 'git', 'github-api') { [string]$updCfg.mode } else { 'auto' })
foreach ($c in @($lUpdRepo, $tbUpdRepo, $lUpdBr, $tbUpdBranch, $lUpdMode, $cbUpdMode)) { $pUpdCfg1.Controls.Add($c) }

$pUpdCfg2 = New-Object Windows.Forms.FlowLayoutPanel; $pUpdCfg2.Dock = 'Top'; $pUpdCfg2.Height = 34; $pUpdCfg2.BackColor = $C_Card
$lUpdTok = New-Object Windows.Forms.Label; $lUpdTok.Text = 'Токен GitHub:'; $lUpdTok.AutoSize = $true; $lUpdTok.Margin = New-Object Windows.Forms.Padding(0, 6, 4, 0)
$tbUpdTok = New-Object Windows.Forms.TextBox; $tbUpdTok.Width = 235; $tbUpdTok.UseSystemPasswordChar = $true; $tbUpdTok.Text = [string]$updCfg.token; $tbUpdTok.Margin = New-Object Windows.Forms.Padding(0, 3, 10, 0)
$chkUpdAuto = New-Object Windows.Forms.CheckBox; $chkUpdAuto.Text = 'Проверять при запуске'; $chkUpdAuto.AutoSize = $true; $chkUpdAuto.Checked = [bool]$updCfg.autoCheck; $chkUpdAuto.Margin = New-Object Windows.Forms.Padding(0, 4, 10, 0)
$btUpdSave = New-FlatButton 'Сохранить параметры' 'secondary' 165 26 $null; $btUpdSave.Enabled = $hasUpdater
foreach ($c in @($lUpdTok, $tbUpdTok, $chkUpdAuto, $btUpdSave)) { $pUpdCfg2.Controls.Add($c) }

$pUpdRoll = New-Object Windows.Forms.FlowLayoutPanel; $pUpdRoll.Dock = 'Top'; $pUpdRoll.Height = 34; $pUpdRoll.BackColor = $C_Card
$lUpdRoll = New-Object Windows.Forms.Label; $lUpdRoll.Text = 'Откат к снимку:'; $lUpdRoll.AutoSize = $true; $lUpdRoll.Margin = New-Object Windows.Forms.Padding(0, 6, 4, 0)
$cbUpdSnap = New-Object Windows.Forms.ComboBox; $cbUpdSnap.DropDownStyle = 'DropDownList'; $cbUpdSnap.Width = 310; $cbUpdSnap.Margin = New-Object Windows.Forms.Padding(0, 2, 10, 0)
$btUpdRoll = New-FlatButton '↩ Откатить версию' 'danger' 155 26 $null; $btUpdRoll.Enabled = $false
foreach ($c in @($lUpdRoll, $cbUpdSnap, $btUpdRoll)) { $pUpdRoll.Controls.Add($c) }
$cUpdCfg.Controls.Add($pUpdRoll); $cUpdCfg.Controls.Add($pUpdCfg2); $cUpdCfg.Controls.Add($pUpdCfg1)

$pUpd.Controls.Add($cUpdLog); $pUpd.Controls.Add($spUpd1); $pUpd.Controls.Add($cUpdTop); $pUpd.Controls.Add($spUpd2); $pUpd.Controls.Add($cUpdCfg)

function Refresh-UpdateView {
    if (-not $hasUpdater) { return }
    $vi = Get-LocalVersionInfo $Dir
    $form.Text = "Backup Manager  v$($vi.version)"
    $lBrandVer.Text = "v$($vi.version)  ·  Docker + VMware"
    $modeEff = Resolve-UpdateMode $updCfg $Dir
    $commitTxt = if ($vi.shortCommit) { " (коммит $($vi.shortCommit))" } else { '' }
    $typeTxt = if ($vi.installType -eq 'git-repo') { "Git-репозиторий ($($vi.gitBranch))" } else { 'каталог Scripts' }
    $lUpdCur.Text = "Установлена версия: v$($vi.version)$commitTxt$(if ($vi.date) { " от $($vi.date)" })`nРежим установки: $typeTxt   ·   Источник: $modeEff   ·   Конфиги защищены при обновлении"
    $cbUpdSnap.Items.Clear()
    foreach ($sn in @(Get-UpdateSnapshots $Dir)) { [void]$cbUpdSnap.Items.Add($sn.name) }
    if ($cbUpdSnap.Items.Count -gt 0) { $cbUpdSnap.SelectedIndex = 0 }
    $btUpdRoll.Enabled = ($cbUpdSnap.Items.Count -gt 0) -and (-not $script:updProc)
}
function Set-UpdateButtonsBusy([bool]$busy) {
    $btUpdCheck.Enabled = $hasUpdater -and (-not $busy)
    $btUpdApply.Enabled = $hasUpdater -and (-not $busy) -and ($script:updAvailable -or $chkUpdForce.Checked)
    $btUpdRoll.Enabled  = $hasUpdater -and (-not $busy) -and ($cbUpdSnap.Items.Count -gt 0)
    $btUpdSave.Enabled  = $hasUpdater -and (-not $busy)
}
$chkUpdForce.Add_CheckedChanged({ if (-not $script:updProc) { $btUpdApply.Enabled = $hasUpdater -and ($script:updAvailable -or $chkUpdForce.Checked) } })
function Save-UpdateSettingsFromUI {
    $updCfg.repo = $tbUpdRepo.Text.Trim()
    $updCfg.branch = if ($tbUpdBranch.Text.Trim()) { $tbUpdBranch.Text.Trim() } else { 'main' }
    $updCfg.token = $tbUpdTok.Text.Trim()
    $updCfg.mode = [string]$cbUpdMode.SelectedItem
    $updCfg.autoCheck = $chkUpdAuto.Checked
    Save-UpdateConfig $updCfg $Dir
    Refresh-UpdateView
}
$btUpdSave.Add_Click({
    try { Save-UpdateSettingsFromUI; $lUpdStatus.Text = 'Параметры обновления сохранены в Scripts\update.json.'; $lUpdStatus.ForeColor = $C_Success }
    catch { [Windows.Forms.MessageBox]::Show("Не удалось сохранить update.json: $_", 'Ошибка', 'OK', 'Error') | Out-Null }
})

$updTimer = New-Object Windows.Forms.Timer; $updTimer.Interval = 500
function Start-UpdaterAction([string]$action, [string[]]$extraArgs = @(), [switch]$Silent) {
    if (-not $hasUpdater -or $script:updProc) { return }
    if (-not $Silent) { try { Save-UpdateSettingsFromUI } catch {} }
    $script:updAction = $action; $script:updSilent = [bool]$Silent
    $script:updResFile = Join-Path ([IO.Path]::GetTempPath()) ("bm-upd-" + [guid]::NewGuid().ToString('N') + '.json')
    $argParts = @('-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', $updScript, "-$action", '-TargetDir', $Dir, '-ResultFile', $script:updResFile) + $extraArgs
    $psi = New-Object Diagnostics.ProcessStartInfo 'powershell.exe'
    $psi.Arguments = Format-ProcessArgs $argParts; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $script:updProc = [Diagnostics.Process]::Start($psi)
    Set-UpdateButtonsBusy $true
    $lUpdStatus.ForeColor = $C_Accent
    $lUpdStatus.Text = switch ($action) {
        'Check'    { 'Проверяю обновления на GitHub...' }
        'Apply'    { 'Скачиваю, проверяю синтаксис и устанавливаю обновление...' }
        'Rollback' { 'Выполняю откат к выбранному снимку...' }
        default    { 'Выполняется операция...' }
    }
    $updTimer.Start()
}
$updTimer.Add_Tick({
    if (-not $script:updProc -or -not $script:updProc.HasExited) { return }
    $updTimer.Stop()
    $exitCode = $script:updProc.ExitCode
    try { $script:updProc.Dispose() } catch {}
    $script:updProc = $null
    $res = $null
    if ($script:updResFile -and (Test-Path -LiteralPath $script:updResFile)) {
        try { $res = Get-Content -LiteralPath $script:updResFile -Raw -Encoding utf8 | ConvertFrom-Json } catch {}
        Remove-Item -LiteralPath $script:updResFile -Force -ErrorAction SilentlyContinue
    }
    $script:updResFile = ''
    if (-not $res) { $res = [pscustomobject]@{ ok = $false; message = "Процесс обновления завершился с кодом $exitCode без ответа." } }

    if ($script:updAction -eq 'Check') {
        if ($res.ok) {
            $script:updAvailable = [bool]$res.updateAvailable
            $script:navButtons['update'].Text = if ($script:updAvailable) { '🔄  Обновление  ●' } else { '🔄  Обновление' }
            $lUpdStatus.Text = $res.message
            $lUpdStatus.ForeColor = if ($script:updAvailable) { $C_Warn } else { $C_Success }
            $outLines = @(
                "Репозиторий: $($res.repo)  [ветка $($res.branch), режим $($res.mode)]",
                "Локально:    v$($res.localVersion)$(if ($res.localCommit) { " ($($res.localCommit))" })",
                "На GitHub:   v$($res.remoteVersion)$(if ($res.shortCommit) { " ($($res.shortCommit))" })$(if ($res.commitMessage) { " — $($res.commitMessage)" })"
            )
            if ($res.commits -and @($res.commits).Count -gt 0) { $outLines += ''; $outLines += 'Новые коммиты:'; $outLines += @($res.commits) }
            if ($res.changelog) { $outLines += ''; $outLines += '--- CHANGELOG.md ---'; $outLines += $res.changelog }
            $tbUpdLog.Text = ($outLines -join "`r`n")
        } else {
            $lUpdStatus.Text = "Проверка не удалась: $($res.message)"; $lUpdStatus.ForeColor = $C_Danger
            if (-not $script:updSilent) { $tbUpdLog.Text = $res.message }
        }
    } elseif ($script:updAction -eq 'Apply') {
        if ($res.ok) {
            $script:updAvailable = $false
            $script:navButtons['update'].Text = '🔄  Обновление'
            $lUpdStatus.Text = $res.message; $lUpdStatus.ForeColor = $C_Success
            $outLines = @($res.message)
            if ($res.changedFiles -and @($res.changedFiles).Count) { $outLines += ("Обновлены файлы: " + ($res.changedFiles -join ', ')) }
            if ($res.addedFiles -and @($res.addedFiles).Count) { $outLines += ("Добавлены файлы: " + ($res.addedFiles -join ', ')) }
            if ($res.vmHelperChanged) { $outLines += 'Внимание: обновился VM-Helper.ps1 — перезапустите Start-VMHelper.vbs или перезайдите в Windows.' }
            if ($res.tasksChanged) { $outLines += 'Внимание: обновились шаблоны tasks\*.xml — проверьте задачи в Планировщике.' }
            $tbUpdLog.Text = ($outLines -join "`r`n")
            Refresh-UpdateView
            if ($res.updated) {
                if ([Windows.Forms.MessageBox]::Show("$($res.message)`n`nПерезапустить окно настроек?", 'Обновление установлено', 'YesNo', 'Information') -eq 'Yes') {
                    Restart-BackupManagerUI
                    return
                }
            }
        } else {
            $lUpdStatus.Text = "Ошибка обновления: $($res.message)"; $lUpdStatus.ForeColor = $C_Danger; $tbUpdLog.Text = $res.message
            [Windows.Forms.MessageBox]::Show($res.message, 'Ошибка обновления', 'OK', 'Error') | Out-Null
        }
    } elseif ($script:updAction -eq 'Rollback') {
        if ($res.ok) {
            $lUpdStatus.Text = $res.message; $lUpdStatus.ForeColor = $C_Success; $tbUpdLog.Text = $res.message; Refresh-UpdateView
            if ([Windows.Forms.MessageBox]::Show("$($res.message)`n`nПерезапустить окно настроек?", 'Откат выполнен', 'YesNo', 'Information') -eq 'Yes') {
                Restart-BackupManagerUI
                return
            }
        } else {
            $lUpdStatus.Text = "Ошибка отката: $($res.message)"; $lUpdStatus.ForeColor = $C_Danger; $tbUpdLog.Text = $res.message
            [Windows.Forms.MessageBox]::Show($res.message, 'Ошибка отката', 'OK', 'Error') | Out-Null
        }
    }
    Set-UpdateButtonsBusy $false
})
$btUpdCheck.Add_Click({ Start-UpdaterAction 'Check' @() })
$btUpdApply.Add_Click({
    $msg = "Установить обновление из $($tbUpdRepo.Text.Trim()) (ветка $($tbUpdBranch.Text.Trim()))?`n`nПеред заменой будет создан снимок текущей версии в Scripts\_backups\. Пользовательские конфиги не изменяются."
    if ([Windows.Forms.MessageBox]::Show($msg, 'Обновление программы', 'YesNo', 'Question') -eq 'Yes') {
        $extra = if ($chkUpdForce.Checked) { @('-Force') } else { @() }
        Start-UpdaterAction 'Apply' $extra
    }
})
$btUpdRoll.Add_Click({
    $snap = [string]$cbUpdSnap.SelectedItem; if (-not $snap) { return }
    if ([Windows.Forms.MessageBox]::Show("Откатить скрипты к снимку $snap? Пользовательские конфиги не будут затронуты.", 'Откат версии', 'YesNo', 'Question') -eq 'Yes') {
        Start-UpdaterAction 'Rollback' @('-Snapshot', $snap)
    }
})

# ==============================================================================
# ГЛОБАЛЬНЫЕ КНОПКИ СОХРАНЕНИЯ И ЗАПУСК ТАЙМЕРОВ
# ==============================================================================
$btSave = New-FlatButton 'Сохранить всё' 'primary' 135 34 {
    try {
        $eff = Get-EffectiveTargetsFromUI
        if (-not $eff.vmDest) { throw 'На вкладке «Хранилище и NAS» укажите адрес/папку назначения для ВМ.' }
        if ($chkDock.Checked -and -not $eff.dockerDest) { throw 'На вкладке «Хранилище и NAS» укажите папку назначения для Docker.' }
        if ($chkDock.Checked -and -not $tbDockStage.Text.Trim()) { throw 'На вкладке «Хранилище и NAS» укажите локальный буфер (stage) для Docker.' }

        $oldNas = ([string]$b.nas).TrimEnd('\')
        $newNas = $eff.vmDest.TrimEnd('\')
        if ($chkSyncVmDests.Checked -and $oldNas -and ($oldNas -ne $newNas)) {
            foreach ($vmItem in $script:vmItems) {
                $curD = ([string]$vmItem.dest).TrimEnd('\')
                if ($curD -like "$oldNas\*") { $vmItem.dest = $newNas + $curD.Substring($oldNas.Length) }
                else { $vmItem.dest = Join-Path $newNas ($vmItem.name -replace '[\\/:*?"<>|]', '_') }
            }
        }
        $b.nas = $newNas
        $newStorage = [pscustomobject]@{
            targetType = $eff.type; nasHost = $tbNasHost.Text.Trim().Trim('\'); vmShare = $tbNasVmSh.Text.Trim().Trim('\')
            dockerShare = $tbNasDkSh.Text.Trim().Trim('\'); localVmDest = $tbLocVm.Text.Trim().TrimEnd('\')
            localDockerDest = $tbLocDk.Text.Trim().TrimEnd('\'); vmStage = $tbVmStage.Text.Trim().TrimEnd('\')
        }
        $b | Add-Member -NotePropertyName storage -NotePropertyValue $newStorage -Force
        $b | Add-Member -NotePropertyName preflight -NotePropertyValue ([pscustomobject]@{
            checkFreeSpace = $chkPfSpace.Checked; minFreeGB = [int]$numPfMin.Value
            writeManifest = $chkPfMan.Checked; verifyAfterBackup = $chkPfVer.Checked
        }) -Force
        $selSchedDays = @($dayDefs | ForEach-Object { if ($script:dayChecks[$_[0]].Checked) { $_[0] } })
        $tnSave = if ($tbScTask.Text.Trim()) { $tbScTask.Text.Trim() } else { 'BackupManager' }
        $b | Add-Member -NotePropertyName schedule -NotePropertyValue ([pscustomobject]@{
            taskName = $tnSave; days = $(if ($selSchedDays.Count) { $selSchedDays } else { @('Friday') })
            time = $(if ($tbScTime.Text.Trim() -match '^\d{2}:\d{2}$') { $tbScTime.Text.Trim() } else { '01:00' })
            quietHoursEnabled = $chkQuiet.Checked; quietStart = $tbQuietS.Text.Trim(); quietEnd = $tbQuietE.Text.Trim()
            blockBackupInWindow = $chkBlk.Checked; blockStart = $tbBlkS.Text.Trim(); blockEnd = $tbBlkE.Text.Trim()
        }) -Force
        $b | Add-Member -NotePropertyName encryption -NotePropertyValue ([pscustomobject]@{
            enabled = $chkEncEn.Checked; encryptDockerFiles = $chkEncDock.Checked; keyHint = $tbEncHint.Text.Trim()
        }) -Force
        if ($hasPortable -and $tbEncKey.Text) { Save-BackupEncryptionKey $tbEncKey.Text $tbEncHint.Text.Trim() $Dir }

        $b.docker.dest  = $eff.dockerDest.TrimEnd('\')
        $b.docker.stage = $tbDockStage.Text.Trim().TrimEnd('\')
        $b.docker | Add-Member -NotePropertyName keepCopies -NotePropertyValue ([int]$numDockKeep.Value) -Force
        $b.docker | Add-Member -NotePropertyName excludeDirs -NotePropertyValue @($tbDockExcl.Text -split ';' | ForEach-Object { $_.Trim().TrimEnd('\') } | Where-Object { $_ }) -Force
        $b.docker | Add-Member -NotePropertyName keepArchives -NotePropertyValue @($script:dockKeepArchives | Where-Object { $_ }) -Force
        if ($tbDockFiles.Text.Trim()) { $b.docker.files = $tbDockFiles.Text.Trim().TrimEnd('\') }

        $skipCredOverwrite = ($nasCredInit -and $nasCredInit.decryptError -and -not $tbNasPass.Text -and ($tbNasUser.Text.Trim() -eq $nasCredInit.username))
        if ($eff.type -eq 'nas' -and -not $skipCredOverwrite) {
            Save-NasCredentials $newStorage.nasHost $tbNasUser.Text.Trim() $tbNasPass.Text $Dir
        }

        for ($k = 0; $k -lt $script:vmItems.Count; $k++) {
            $script:vmItems[$k].enabled = $lbBackup.GetItemChecked($k)
        }
        $b.vms = @($script:vmItems)
        for ($k = 0; $k -lt $script:autoItems.Count; $k++) { $script:autoItems[$k].enabled = $lbAuto.GetItemChecked($k) }
        $a.vms = @($script:autoItems)
        $b.docker.enabled = $chkDock.Checked
        $savedVols = @(for ($k = 0; $k -lt $lbDock.Items.Count; $k++) { [pscustomobject]@{ name = [string]$lbDock.Items[$k]; enabled = $lbDock.GetItemChecked($k) } })
        $b.docker | Add-Member -NotePropertyName volumes -NotePropertyValue @($savedVols) -Force
        $watchCfg = [pscustomobject]@{
            enabled = $chkWatch.Checked; delayMinutes = [int]$watchDelay.Value
            vms = @(for ($k = 0; $k -lt $script:watchItems.Count; $k++) { [pscustomobject]@{ name = $script:watchItems[$k].name; vmx = $script:watchItems[$k].vmx; enabled = $lbWatch.GetItemChecked($k) } })
        }

        Save-WatchdogConfig $watchCfg $Dir
        if ($hasDw) { Save-DockerWatchdogConfig (Get-DockerWatchdogConfigFromUI) $Dir }
        Save-BackupConfig $b $bPath
        Save-AutostartConfig $a $aPath
        $tgCur = Get-TelegramConfigFromUI
        if ($tgCur.token -or $tgCur.recipients.Count -gt 0 -or (Test-Path -LiteralPath (Join-Path $Dir 'telegram.json'))) {
            Save-TelegramConfig $tgCur $Dir
        }
        if ($hasUps) { Save-UpsConfig (Get-UpsConfigFromUI) $Dir }
        if ($hasSvc) { Save-ServiceConfig (Get-ServiceConfigFromUI) $Dir }

        [Windows.Forms.MessageBox]::Show('Все настройки сохранены. Сторож и ИБП применят изменения в течение минуты, бэкап и автозапуск — при следующем запуске.', 'Сохранено', 'OK', 'Information') | Out-Null
        $form.Close()
    } catch { [Windows.Forms.MessageBox]::Show("Не удалось сохранить: $_", 'Ошибка', 'OK', 'Error') | Out-Null }
}
$btClose = New-FlatButton 'Закрыть' 'secondary' 105 34 { $form.Close() }
$btClose.Margin = New-Object Windows.Forms.Padding(8, 0, 0, 0)
$pFooterBtns.Controls.Add($btClose); $pFooterBtns.Controls.Add($btSave)
$form.AcceptButton = $btSave

$form.Controls.Add($pRight); $form.Controls.Add($pSide)

$timer = New-Object Windows.Forms.Timer; $timer.Interval = 2000; $timer.Add_Tick({ Refresh-Now }); $timer.Start()
$watchTimer = New-Object Windows.Forms.Timer; $watchTimer.Interval = 5000; $watchTimer.Add_Tick({ Refresh-Watchdog }); $watchTimer.Start()
Refresh-Now
Refresh-Watchdog
Refresh-UpdateView
Select-Page $(if ($WatchdogTab) { 'watchdog' } else { 'now' })

$script:bgSyncPs = $null; $script:bgSyncAsync = $null
$bgSyncTimer = New-Object Windows.Forms.Timer; $bgSyncTimer.Interval = 250
$bgSyncTimer.Add_Tick({
    if (-not $script:bgSyncAsync -or -not $script:bgSyncAsync.IsCompleted) { return }
    $bgSyncTimer.Stop()
    $res = $null
    try {
        $outCol = $script:bgSyncPs.EndInvoke($script:bgSyncAsync)
        if ($outCol -and $outCol.Count -gt 0) { $res = $outCol[$outCol.Count - 1] }
    } catch {}
    finally {
        try { $script:bgSyncPs.Dispose() } catch {}
        $script:bgSyncPs = $null; $script:bgSyncAsync = $null
    }
    if (-not $res) { return }

    if ($res.idleEstimate) { $script:idleEstimate = [string]$res.idleEstimate; Refresh-Now }
    $dockerUp = [bool]$res.dockerUp
    if ($dockerUp) { $lDock.Text = 'Тома копируются папками с сохранением прав (.docker-perms) и симлинков (.docker-symlinks).' }
    else { $lDock.Text = 'Docker сейчас не запущен — показан последний известный список томов (нажмите «Обновить тома» после запуска Docker).' }

    # Подгружаем обновлённые ВМ и тома, если синхронизация внесла изменения
    if ($res.msgs -and @($res.msgs).Count -gt 0) {
        try {
            $bNew = Get-Content $bPath -Raw -Encoding utf8 | ConvertFrom-Json
            $aNew = Get-Content $aPath -Raw -Encoding utf8 | ConvertFrom-Json
            foreach ($nv in @($bNew.vms | Where-Object { $_ })) {
                if (-not ($script:vmItems | Where-Object { $_.vmx -eq $nv.vmx })) {
                    $kc = if ($null -ne $nv.PSObject.Properties['keepCopies'] -and [int]$nv.keepCopies -ge 1) { [int]$nv.keepCopies } else { 1 }
                    [void]$script:vmItems.Add([pscustomobject]@{ name = [string]$nv.name; enabled = [bool]$nv.enabled; mode = $(if ($nv.mode -eq 'suspend') {'suspend'} else {'shutdown'}); keepCopies = $kc; manual = $false; vmx = [string]$nv.vmx; dest = [string]$nv.dest; extraFiles = @($nv.extraFiles | Where-Object { $_ }) })
                }
            }
            Rebuild-VmListBox $lbBackup.SelectedIndex
            foreach ($na in @($aNew.vms | Where-Object { $_ })) {
                if (-not ($script:autoItems | Where-Object { $_.vmx -eq $na.vmx })) {
                    [void]$script:autoItems.Add([pscustomobject]@{ name = [string]$na.name; enabled = [bool]$na.enabled; vmx = [string]$na.vmx })
                    $ai = $lbAuto.Items.Add(("{0}     ({1})" -f $na.name, $na.vmx)); $lbAuto.SetItemChecked($ai, [bool]$na.enabled)
                }
                if (-not ($script:watchItems | Where-Object { $_.vmx -eq $na.vmx })) {
                    [void]$script:watchItems.Add([pscustomobject]@{ name = [string]$na.name; enabled = $false; vmx = [string]$na.vmx })
                    $wi = $lbWatch.Items.Add(("{0}     ({1})" -f $na.name, $na.vmx)); $lbWatch.SetItemChecked($wi, $false)
                }
            }
            $curVols = @(for ($k = 0; $k -lt $lbDock.Items.Count; $k++) { [string]$lbDock.Items[$k] })
            foreach ($dv in @($bNew.docker.volumes | Where-Object { $_ })) {
                if ($curVols -notcontains [string]$dv.name) {
                    $di = $lbDock.Items.Add([string]$dv.name); $lbDock.SetItemChecked($di, [bool]$dv.enabled)
                }
            }
            $b.docker | Add-Member -NotePropertyName volumes -NotePropertyValue @($bNew.docker.volumes | Where-Object { $_ }) -Force
            Fill-RestoreObjects
        } catch {}
        $lFooterInfo.Text = "Списки обновлены: " + ((@($res.msgs) | Select-Object -First 2) -join ' · ')
        $lFooterInfo.ForeColor = $C_Success
    } else {
        $lFooterInfo.Text = 'Новые ВМ и тома Docker проверены — списки актуальны.'
        $lFooterInfo.ForeColor = $C_Muted
    }

    # Добавляем живые контейнеры в список Сторожа Docker
    if ($res.dockerContainers -and @($res.dockerContainers).Count -gt 0) {
        $existingDw = @(for ($k = 0; $k -lt $lbDw.Items.Count; $k++) { [string]$lbDw.Items[$k] })
        foreach ($cn in @($res.dockerContainers)) {
            if ($existingDw -notcontains [string]$cn) {
                $idx = $lbDw.Items.Add([string]$cn); $lbDw.SetItemChecked($idx, $false)
            }
        }
    }
})

$smokeTimer = $null
$form.Add_Shown({
    Close-SplashWindow
    Scroll-LogEnd
    $form.Activate()
    if ($SmokeTest) {
        $script:smokeTimer = New-Object Windows.Forms.Timer; $script:smokeTimer.Interval = 600
        $script:smokeTimer.Add_Tick({
            $script:smokeTimer.Stop()
            foreach ($pg in @('vms', 'docker', 'storage', 'sched', 'service', 'telegram', 'security', 'update', 'now')) {
                Select-Page $pg
            }
            $form.DialogResult = [Windows.Forms.DialogResult]::OK
            $form.Close()
        })
        $script:smokeTimer.Start()
        return
    }
    if (-not $WatchdogTab) {
        $lFooterInfo.Text = '⏳ Фоновая проверка ВМ, томов Docker и расчёт размера бэкапа...'
        $lFooterInfo.ForeColor = $C_Accent
        try {
            $psBg = [PowerShell]::Create()
            [void]$psBg.AddScript({
                param($WorkDir)
                . (Join-Path $WorkDir 'Telegram.ps1')
                . (Join-Path $WorkDir 'VM-Common.ps1')
                $msgs = @()
                try { $msgs += @(Sync-VMLists $WorkDir) } catch { $msgs += "ошибка сверки ВМ: $_" }
                $volsNow = $null
                try { $volsNow = Get-DockerVolumesNow } catch {}
                $dkUp = ($null -ne $volsNow)
                if ($dkUp) {
                    try { $msgs += @(Sync-DockerVolumes $WorkDir) } catch { $msgs += "ошибка сверки Docker: $_" }
                }
                $containers = @()
                if ($dkUp) {
                    try { $containers = @(& (Resolve-DockerExe) ps -a --format '{{.Names}}' 2>$null | Where-Object { $_ } | Sort-Object -Unique) } catch {}
                }
                $estTxt = ''
                try {
                    $cfg = Get-Content (Join-Path $WorkDir 'backup-vms.json') -Raw -Encoding utf8 | ConvertFrom-Json
                    $estBytes = 0.0; $estVMs = 0
                    foreach ($v in @($cfg.vms | Where-Object { $_.enabled })) {
                        $d = [IO.Path]::GetDirectoryName($v.vmx)
                        if ($d -and (Test-Path -LiteralPath $d)) {
                            $estBytes += [double](Get-ChildItem -LiteralPath $d -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notlike '*.lck*' } | Measure-Object Length -Sum).Sum
                        }
                        foreach ($x in @($v.extraFiles)) { if ($x -and (Test-Path -LiteralPath $x)) { $estBytes += (Get-Item -LiteralPath $x).Length } }
                        $estVMs++
                    }
                    if ($cfg.docker -and $cfg.docker.enabled -and $cfg.docker.stage -and (Test-Path -LiteralPath $cfg.docker.stage)) {
                        $estBytes += [math]::Max([double]300MB, [double](Get-ChildItem -LiteralPath $cfg.docker.stage -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum)
                    }
                    $sp = Get-LastSpeed; $es = $estBytes / $sp + 120 * $estVMs
                    $estTxt = "Полный бэкап (всё включённое, {0:N0} ГБ) займёт ~{1} ч {2:D2} мин при ~{3:N0} МБ/с" -f ($estBytes / 1GB), [int][Math]::Floor($es / 3600), [int][Math]::Floor(($es % 3600) / 60), ($sp / 1MB)
                } catch {}
                if ($msgs.Count -gt 0) {
                    try {
                        $esc = @($msgs | ForEach-Object { Escape-TelegramHtml $_ })
                        Send-Telegram ("🆕 <b>$(Escape-TelegramHtml $env:COMPUTERNAME): списки обновлены</b>`n" + ($esc -join "`n")) -Retries 1 -RetryDelaySeconds 0 -TimeoutSec 5 | Out-Null
                    } catch {}
                }
                return [pscustomobject]@{ msgs = @($msgs); dockerUp = $dkUp; dockerContainers = @($containers); idleEstimate = $estTxt }
            }).AddArgument($Dir)
            $script:bgSyncPs = $psBg
            $script:bgSyncAsync = $psBg.BeginInvoke()
            $bgSyncTimer.Start()
        } catch {}
    }
    if (-not $WatchdogTab -and $hasUpdater -and $updCfg.autoCheck) { Start-UpdaterAction 'Check' @() -Silent }
})
$form.Add_FormClosed({
    Close-SplashWindow
    $timer.Stop(); $timer.Dispose()
    $watchTimer.Stop(); $watchTimer.Dispose()
    if ($bgSyncTimer) { $bgSyncTimer.Stop(); $bgSyncTimer.Dispose() }
    if ($script:smokeTimer) { $script:smokeTimer.Stop(); $script:smokeTimer.Dispose() }
    if ($script:bgSyncPs) { try { $script:bgSyncPs.Dispose() } catch {} }
    if ($updTimer) { $updTimer.Stop(); $updTimer.Dispose() }
    if ($restTimer) { $restTimer.Stop(); $restTimer.Dispose() }
    if ($script:updProc) { try { $script:updProc.Dispose() } catch {} }
    if ($script:restProc) { try { $script:restProc.Dispose() } catch {} }
    if ($script:appIcon) { try { $script:appIcon.Dispose() } catch {} }
    if ($script:logoBmp) { try { $script:logoBmp.Dispose() } catch {} }
    if ($script:tgIconBmp) { try { $script:tgIconBmp.Dispose() } catch {} }
    foreach ($f in $script:managedFonts) { try { $f.Dispose() } catch {} }
})

# Закрываем локальную PowerShell-заставку прямо перед ShowDialog(), чтобы избежать конфликта модального фокуса;
# заставка BackupManager.exe закрывается по событию $SplashEvent в Add_Shown.
if ($script:psSplash) {
    try { $script:psSplash.Close(); $script:psSplash.Dispose() } catch {}
    $script:psSplash = $null
}
try { [void]$form.ShowDialog() } finally { Close-SplashWindow }
