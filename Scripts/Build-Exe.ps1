# Собирает нативный Windows-лаунчер BackupManager.exe (без консоли, со встроенным BackupManager.ico и версией из VERSION).
# Использует встроенный в Windows компилятор .NET Framework 4.x (csc.exe) — Visual Studio не требуется.
#   .\Scripts\Build-Exe.ps1
#   .\Scripts\Build-Exe.ps1 -OutFile .\dist\BackupManager.exe

param(
    [string]$OutFile = ''
)

$ErrorActionPreference = 'Stop'
$scriptsDir = $PSScriptRoot
$repoRoot   = Split-Path -Path $scriptsDir -Parent
$srcCs      = Join-Path (Join-Path $repoRoot 'Launcher') 'BackupManagerLauncher.cs'
$iconPath   = Join-Path $scriptsDir 'BackupManager.ico'
$verFile    = Join-Path $repoRoot 'VERSION'

if (-not (Test-Path -LiteralPath $srcCs)) { throw "Не найден исходник лаунчера: $srcCs" }

$ver = '1.0.0'
if (Test-Path -LiteralPath $verFile) {
    $vRaw = ((Get-Content -LiteralPath $verFile -Raw -Encoding utf8) + '').Trim()
    if ($vRaw -match '^(\d+\.\d+\.\d+)') { $ver = $Matches[1] }
}
$asmVer = "$ver.0"

if (-not $OutFile) { $OutFile = Join-Path (Join-Path $repoRoot 'dist') 'BackupManager.exe' }
$outDir = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($OutFile))
New-Item -ItemType Directory -Force $outDir | Out-Null

$csc = @(
    'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe',
    'C:\Windows\Microsoft.NET\Framework\v4.0.30319\csc.exe'
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $csc) { throw 'Не найден компилятор .NET Framework csc.exe (ожидается Windows 10/11).' }

$asmInfoPath = Join-Path ([IO.Path]::GetTempPath()) ("BackupManagerAsmInfo-" + [guid]::NewGuid().ToString('N') + '.cs')
$asmInfo = @"
using System.Reflection;
[assembly: AssemblyTitle("Backup Manager")]
[assembly: AssemblyDescription("Backup Manager for Docker Desktop and VMware Workstation")]
[assembly: AssemblyProduct("Backup Manager")]
[assembly: AssemblyVersion("$asmVer")]
[assembly: AssemblyFileVersion("$asmVer")]
"@

try {
    [IO.File]::WriteAllText($asmInfoPath, $asmInfo, (New-Object Text.UTF8Encoding $true))
    $cscArgs = @(
        '/nologo',
        '/target:winexe',
        '/optimize+',
        '/platform:anycpu',
        '/r:System.Windows.Forms.dll',
        "/out:$OutFile"
    )
    if (Test-Path -LiteralPath $iconPath) { $cscArgs += "/win32icon:$iconPath" }
    $cscArgs += @($srcCs, $asmInfoPath)

    $out = & $csc @cscArgs 2>&1
    if ($LASTEXITCODE -ne 0) { throw ("Ошибка компиляции csc.exe:`n" + ($out -join "`n")) }
    Write-Host "Собран файл: $OutFile (v$ver)" -ForegroundColor Green
} finally {
    if (Test-Path -LiteralPath $asmInfoPath) { Remove-Item -LiteralPath $asmInfoPath -Force -ErrorAction SilentlyContinue }
}
