# Собирает нативные исполняемые файлы Windows:
#   1. BackupManager.exe        — GUI-лаунчер окна настроек (без консоли, со встроенным BackupManager.ico)
#   2. BackupManagerService.exe — нативная служба Windows (автозапуск при старте ПК до входа в систему)
# Использует встроенный в Windows компилятор .NET Framework 4.x (csc.exe) — Visual Studio не требуется.
#   .\Scripts\Build-Exe.ps1
#   .\Scripts\Build-Exe.ps1 -OutFile .\dist\BackupManager.exe -ServiceOutFile .\dist\BackupManagerService.exe

param(
    [string]$OutFile = '',
    [string]$ServiceOutFile = '',
    [switch]$GuiOnly,
    [switch]$ServiceOnly
)

$ErrorActionPreference = 'Stop'
$scriptsDir = $PSScriptRoot
$repoRoot   = Split-Path -Path $scriptsDir -Parent
$launcherCs = Join-Path (Join-Path $repoRoot 'Launcher') 'BackupManagerLauncher.cs'
$serviceCs  = Join-Path (Join-Path $repoRoot 'Launcher') 'BackupManagerService.cs'
$iconPath   = Join-Path $scriptsDir 'BackupManager.ico'
$verFile    = Join-Path $repoRoot 'VERSION'

$ver = '2.1.0'
if (Test-Path -LiteralPath $verFile) {
    $vRaw = ((Get-Content -LiteralPath $verFile -Raw -Encoding utf8) + '').Trim()
    if ($vRaw -match '^(\d+\.\d+\.\d+)') { $ver = $Matches[1] }
}
$asmVer = "$ver.0"

if (-not $OutFile)        { $OutFile        = Join-Path (Join-Path $repoRoot 'dist') 'BackupManager.exe' }
if (-not $ServiceOutFile) { $ServiceOutFile = Join-Path (Join-Path $repoRoot 'dist') 'BackupManagerService.exe' }

$csc = @(
    'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe',
    'C:\Windows\Microsoft.NET\Framework\v4.0.30319\csc.exe'
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $csc) { throw 'Не найден компилятор .NET Framework csc.exe (ожидается Windows 10/11).' }

function Invoke-CscBuild([string]$SrcFile, [string]$TargetExe, [string]$TargetType, [string]$Title, [string]$Desc, [string[]]$Refs) {
    if (-not (Test-Path -LiteralPath $SrcFile)) { throw "Не найден исходник: $SrcFile" }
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
        $cscArgs = @('/nologo', "/target:$TargetType", '/optimize+', '/platform:anycpu')
        foreach ($r in $Refs) { $cscArgs += "/r:$r" }
        $cscArgs += "/out:$TargetExe"
        if (Test-Path -LiteralPath $iconPath) { $cscArgs += "/win32icon:$iconPath" }
        $cscArgs += @($SrcFile, $asmInfoPath)

        $out = & $csc @cscArgs 2>&1
        if ($LASTEXITCODE -ne 0) { throw ("Ошибка компиляции csc.exe ($Title):`n" + ($out -join "`n")) }
        Write-Host "Собран файл: $TargetExe (v$ver)" -ForegroundColor Green
    } finally {
        if (Test-Path -LiteralPath $asmInfoPath) { Remove-Item -LiteralPath $asmInfoPath -Force -ErrorAction SilentlyContinue }
    }
}

if (-not $ServiceOnly) {
    Invoke-CscBuild $launcherCs $OutFile 'winexe' 'Backup Manager' 'Backup Manager for Docker Desktop and VMware Workstation' @('System.Windows.Forms.dll', 'System.Drawing.dll')
}
if (-not $GuiOnly) {
    Invoke-CscBuild $serviceCs $ServiceOutFile 'exe' 'Backup Manager Service' 'Windows Service for Backup Manager (Docker, VMware & UPS)' @('System.ServiceProcess.dll', 'System.Web.Extensions.dll')
}
