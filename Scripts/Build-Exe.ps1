# Собирает нативные исполняемые файлы Windows:
#   1. BackupManager.exe       — единый бинарник: GUI-лаунчер окна настроек + служба Windows (--service)
#   2. BackupManager-Setup.exe — графический установщик / обновлятор (при передаче -PayloadZip)
# Использует встроенный в Windows компилятор .NET Framework 4.x (csc.exe) — Visual Studio не требуется.
#   .\Scripts\Build-Exe.ps1
#   .\Scripts\Build-Exe.ps1 -OutFile .\dist\BackupManager.exe
#   .\Scripts\Build-Exe.ps1 -SetupOnly -PayloadZip .\dist\BackupManager-v2.2.0.zip -SetupOutFile .\dist\BackupManager-Setup.exe

param(
    [string]$OutFile = '',
    [string]$ServiceOutFile = '',
    [string]$SetupOutFile = '',
    [string]$PayloadZip = '',
    [switch]$GuiOnly,
    [switch]$ServiceOnly,
    [switch]$SetupOnly
)

$ErrorActionPreference = 'Stop'
$scriptsDir = $PSScriptRoot
$repoRoot   = Split-Path -Path $scriptsDir -Parent
$launcherDir = @(
    (Join-Path $repoRoot 'Launcher'),
    (Join-Path $scriptsDir 'Launcher')
) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
if (-not $launcherDir) { $launcherDir = Join-Path $repoRoot 'Launcher' }
$launcherCs = Join-Path $launcherDir 'BackupManagerLauncher.cs'
$serviceCs  = Join-Path $launcherDir 'BackupManagerService.cs'
$setupCs    = Join-Path $launcherDir 'BackupManagerSetup.cs'
$iconPath   = Join-Path $scriptsDir 'BackupManager.ico'
$verFile    = @(
    (Join-Path $repoRoot 'VERSION'),
    (Join-Path $scriptsDir 'VERSION')
) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
if (-not $verFile) { $verFile = Join-Path $repoRoot 'VERSION' }

$ver = '2.2.0'
if (Test-Path -LiteralPath $verFile) {
    $vRaw = ((Get-Content -LiteralPath $verFile -Raw -Encoding utf8) + '').Trim()
    if ($vRaw -match '^(\d+\.\d+\.\d+)') { $ver = $Matches[1] }
}
$asmVer = "$ver.0"

if (-not $OutFile)      { $OutFile      = if ($ServiceOnly -and $ServiceOutFile) { $ServiceOutFile } else { Join-Path (Join-Path $repoRoot 'dist') 'BackupManager.exe' } }
if (-not $SetupOutFile) { $SetupOutFile = Join-Path (Join-Path $repoRoot 'dist') 'BackupManager-Setup.exe' }

$csc = @(
    'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe',
    'C:\Windows\Microsoft.NET\Framework\v4.0.30319\csc.exe'
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $csc) { throw 'Не найден компилятор .NET Framework csc.exe (ожидается Windows 10/11).' }

function Invoke-CscBuild([string[]]$SrcFiles, [string]$TargetExe, [string]$TargetType, [string]$Title, [string]$Desc, [string[]]$Refs, [string[]]$ExtraArgs = @()) {
    foreach ($sf in $SrcFiles) {
        if (-not (Test-Path -LiteralPath $sf)) { throw "Не найден исходник: $sf" }
    }
    $outDir = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($TargetExe))
    New-Item -ItemType Directory -Force $outDir | Out-Null

    $asmInfoPath = Join-Path ([IO.Path]::GetTempPath()) ("BackupManagerAsmInfo-" + [guid]::NewGuid().ToString('N') + '.cs')
    $asmInfo = @"
using System.Reflection;
[assembly: AssemblyTitle("$Title")]
[assembly: AssemblyDescription("$Desc")]
[assembly: AssemblyProduct("Backup Manager")]
[assembly: AssemblyVersion("$asmVer")]
[assembly: AssemblyFileVersion("$asmVer")]
"@
    try {
        [IO.File]::WriteAllText($asmInfoPath, $asmInfo, (New-Object Text.UTF8Encoding $true))
        $cscArgs = @('/nologo', '/codepage:65001', "/target:$TargetType", '/optimize+', '/platform:anycpu')
        foreach ($r in $Refs) { $cscArgs += "/r:$r" }
        foreach ($ea in $ExtraArgs) { if ($ea) { $cscArgs += $ea } }
        $cscArgs += "/out:$TargetExe"
        if (Test-Path -LiteralPath $iconPath) { $cscArgs += "/win32icon:$iconPath" }
        $cscArgs += $SrcFiles
        $cscArgs += $asmInfoPath

        $out = & $csc @cscArgs 2>&1
        if ($LASTEXITCODE -ne 0) { throw ("Ошибка компиляции csc.exe ($Title):`n" + ($out -join "`n")) }
        Write-Host "Собран файл: $TargetExe (v$ver)" -ForegroundColor Green
    } finally {
        if (Test-Path -LiteralPath $asmInfoPath) { Remove-Item -LiteralPath $asmInfoPath -Force -ErrorAction SilentlyContinue }
    }
}

if (-not $SetupOnly) {
    Invoke-CscBuild @($launcherCs, $serviceCs) $OutFile 'winexe' 'Backup Manager' 'Backup Manager for Docker Desktop, VMware Workstation & Windows Service' `
        @('System.Windows.Forms.dll', 'System.Drawing.dll', 'System.ServiceProcess.dll', 'System.Web.Extensions.dll')
}
if ($SetupOnly -or $PayloadZip) {
    if (-not $PayloadZip -or -not (Test-Path -LiteralPath $PayloadZip)) {
        throw "Для сборки установщика укажите существующий архив -PayloadZip."
    }
    $zipFull = [IO.Path]::GetFullPath($PayloadZip)
    Invoke-CscBuild @($setupCs) $SetupOutFile 'winexe' 'Backup Manager Setup' 'Backup Manager Installer and Updater' `
        @('System.Windows.Forms.dll', 'System.Drawing.dll', 'System.IO.Compression.dll', 'System.IO.Compression.FileSystem.dll', 'System.ServiceProcess.dll') `
        @("/resource:$zipFull,BackupManager.Payload.zip")
}
