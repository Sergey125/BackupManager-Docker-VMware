# Общие функции управления службой Windows «BackupManagerService»:
#   - чтение и сохранение service-config.json (без пароля — пароль хранится только в Windows SCM / LSA Secrets);
#   - выдача права SeServiceLogonRight (Log on as a service) выбранному пользователю через Win32 LSA API;
#   - чтение состояния службы Windows (SCM + heartbeat service-status.json);
#   - автопоиск установленных дистрибутивов WSL2.

$script:ServiceName = 'BackupManagerService'

function Get-ServiceConfig([string]$dir = $PSScriptRoot) {
    $cfg = [pscustomobject]@{
        runAsMode             = 'user'
        runAsUser             = ''
        startType             = 'delayed'
        bootDelaySec          = 15
        dockerMode            = 'docker-desktop'
        dockerDesktopPath     = ''
        wslDistro             = ''
        dockerStartTimeoutSec = 240
        autoStartContainers   = @()
        sendDockerBootReport  = $true
        autostartVMs          = $true
        vmSessionMode         = 'auto'
        runUpsMonitor         = $true
        runVmWatchdog         = $true
        runDockerWatchdog     = $true
        runScheduledBackup    = $true
    }
    foreach ($fn in @('service-config.example.json', 'service-config.json')) {
        $p = Join-Path $dir $fn
        if (-not (Test-Path -LiteralPath $p)) { continue }
        try {
            $raw = Get-Content -LiteralPath $p -Raw -Encoding utf8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            if ($raw.runAsMode -in 'user', 'localsystem') { $cfg.runAsMode = [string]$raw.runAsMode }
            if ($null -ne $raw.PSObject.Properties['runAsUser']) { $cfg.runAsUser = ([string]$raw.runAsUser).Trim() }
            if ($raw.startType -in 'delayed', 'auto', 'manual') { $cfg.startType = [string]$raw.startType }
            if ($null -ne $raw.PSObject.Properties['bootDelaySec']) { $cfg.bootDelaySec = [Math]::Max(0, [Math]::Min(300, [int]$raw.bootDelaySec)) }
            if ($raw.dockerMode -in 'docker-desktop', 'wsl-docker', 'off') { $cfg.dockerMode = [string]$raw.dockerMode }
            if ($null -ne $raw.PSObject.Properties['dockerDesktopPath']) { $cfg.dockerDesktopPath = ([string]$raw.dockerDesktopPath).Trim() }
            if ($null -ne $raw.PSObject.Properties['wslDistro']) { $cfg.wslDistro = ([string]$raw.wslDistro).Trim() }
            if ($null -ne $raw.PSObject.Properties['dockerStartTimeoutSec']) { $cfg.dockerStartTimeoutSec = [Math]::Max(30, [Math]::Min(600, [int]$raw.dockerStartTimeoutSec)) }
            if ($null -ne $raw.PSObject.Properties['autoStartContainers']) { $cfg.autoStartContainers = @($raw.autoStartContainers | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ }) }
            if ($null -ne $raw.PSObject.Properties['sendDockerBootReport']) { $cfg.sendDockerBootReport = [bool]$raw.sendDockerBootReport }
            if ($null -ne $raw.PSObject.Properties['autostartVMs']) { $cfg.autostartVMs = [bool]$raw.autostartVMs }
            if ($raw.vmSessionMode -in 'auto', 'headless', 'interactive-only') { $cfg.vmSessionMode = [string]$raw.vmSessionMode }
            if ($null -ne $raw.PSObject.Properties['runUpsMonitor']) { $cfg.runUpsMonitor = [bool]$raw.runUpsMonitor }
            if ($null -ne $raw.PSObject.Properties['runVmWatchdog']) { $cfg.runVmWatchdog = [bool]$raw.runVmWatchdog }
            if ($null -ne $raw.PSObject.Properties['runDockerWatchdog']) { $cfg.runDockerWatchdog = [bool]$raw.runDockerWatchdog }
            if ($null -ne $raw.PSObject.Properties['runScheduledBackup']) { $cfg.runScheduledBackup = [bool]$raw.runScheduledBackup }
        } catch {}
    }
    return $cfg
}

function Save-ServiceConfig($cfg, [string]$dir = $PSScriptRoot) {
    $path = Join-Path $dir 'service-config.json'
    $clean = [ordered]@{
        runAsMode             = $(if ($cfg.runAsMode -eq 'localsystem') { 'localsystem' } else { 'user' })
        runAsUser             = ([string]$cfg.runAsUser).Trim()
        startType             = $(if ($cfg.startType -in 'delayed', 'auto', 'manual') { [string]$cfg.startType } else { 'delayed' })
        bootDelaySec          = [Math]::Max(0, [Math]::Min(300, [int]$cfg.bootDelaySec))
        dockerMode            = $(if ($cfg.dockerMode -in 'docker-desktop', 'wsl-docker', 'off') { [string]$cfg.dockerMode } else { 'docker-desktop' })
        dockerDesktopPath     = ([string]$cfg.dockerDesktopPath).Trim()
        wslDistro             = ([string]$cfg.wslDistro).Trim()
        dockerStartTimeoutSec = [Math]::Max(30, [Math]::Min(600, [int]$cfg.dockerStartTimeoutSec))
        autoStartContainers   = @($cfg.autoStartContainers | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
        sendDockerBootReport  = [bool]$cfg.sendDockerBootReport
        autostartVMs          = [bool]$cfg.autostartVMs
        vmSessionMode         = $(if ($cfg.vmSessionMode -in 'auto', 'headless', 'interactive-only') { [string]$cfg.vmSessionMode } else { 'auto' })
        runUpsMonitor         = [bool]$cfg.runUpsMonitor
        runVmWatchdog         = [bool]$cfg.runVmWatchdog
        runDockerWatchdog     = [bool]$cfg.runDockerWatchdog
        runScheduledBackup    = [bool]$cfg.runScheduledBackup
    }
    $tmp = "$path.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp, ($clean | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding $false))
        if (Test-Path -LiteralPath $path) {
            try { [IO.File]::Replace($tmp, $path, "$path.previous") }
            catch { [IO.File]::Copy($tmp, $path, $true) }
        } else { [IO.File]::Move($tmp, $path) }
    } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } }
}

function Resolve-ServiceExePath([string]$dir = $PSScriptRoot) {
    $parent = Split-Path -Path $dir -Parent
    foreach ($cand in @(
        (Join-Path $parent 'BackupManager.exe'),
        (Join-Path $dir 'BackupManager.exe'),
        (Join-Path (Join-Path $parent 'dist') 'BackupManager.exe'),
        (Join-Path $parent 'BackupManagerService.exe'),
        (Join-Path $dir 'BackupManagerService.exe')
    )) {
        if ($cand -and (Test-Path -LiteralPath $cand)) { return $cand }
    }
    return ''
}

function Get-InstalledWslDistros {
    $wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
    if (-not (Test-Path -LiteralPath $wsl)) { return @() }
    try {
        $psi = New-Object Diagnostics.ProcessStartInfo $wsl
        $psi.Arguments = '-l -q'
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.StandardOutputEncoding = [Text.Encoding]::Unicode
        $p = [Diagnostics.Process]::Start($psi)
        $out = $p.StandardOutput.ReadToEnd()
        $null = $p.WaitForExit(5000)
        $p.Dispose()
        $list = @($out -replace "`0", '' -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notlike 'docker-desktop*' })
        return @($list | Select-Object -Unique)
    } catch { return @() }
}

function Get-BackupManagerServiceStatus([string]$dir = $PSScriptRoot) {
    $res = [pscustomobject]@{
        installed   = $false
        status      = 'Не установлена'
        startMode   = ''
        account     = ''
        pathName    = ''
        pid         = 0
        dockerState = ''
        lastTick    = ''
        message     = ''
        exePath     = (Resolve-ServiceExePath $dir)
    }
    try {
        $svc = Get-Service -Name $script:ServiceName -ErrorAction SilentlyContinue
        if ($svc) {
            $res.installed = $true
            $res.status = [string]$svc.Status
            try {
                $wmi = Get-CimInstance Win32_Service -Filter "Name='$($script:ServiceName)'" -ErrorAction SilentlyContinue
                if ($wmi) {
                    $res.startMode = [string]$wmi.StartMode
                    $res.account   = [string]$wmi.StartName
                    $res.pathName  = [string]$wmi.PathName
                    $res.pid       = [int]$wmi.ProcessId
                }
            } catch {}
        }
    } catch {}

    $stFile = Join-Path $dir 'service-status.json'
    if (Test-Path -LiteralPath $stFile) {
        try {
            $hb = Get-Content -LiteralPath $stFile -Raw -Encoding utf8 | ConvertFrom-Json
            if ($hb.dockerState) { $res.dockerState = [string]$hb.dockerState }
            if ($hb.lastTick)    { $res.lastTick = [string]$hb.lastTick }
            if ($hb.message)     { $res.message = [string]$hb.message }
        } catch {}
    }
    return $res
}

function Ensure-ServiceWin32Helper {
    if (-not ('BMWinSvc.Native' -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Security.Principal;

namespace BMWinSvc {
    [StructLayout(LayoutKind.Sequential)]
    public struct LSA_UNICODE_STRING {
        public ushort Length;
        public ushort MaximumLength;
        public IntPtr Buffer;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct LSA_OBJECT_ATTRIBUTES {
        public int Length;
        public IntPtr RootDirectory;
        public LSA_UNICODE_STRING ObjectName;
        public uint Attributes;
        public IntPtr SecurityDescriptor;
        public IntPtr SecurityQualityOfService;
    }

    public static class Native {
        [DllImport("advapi32.dll", SetLastError = true, PreserveSig = true)]
        private static extern uint LsaOpenPolicy(ref LSA_UNICODE_STRING SystemName, ref LSA_OBJECT_ATTRIBUTES ObjectAttributes, int DesiredAccess, out IntPtr PolicyHandle);

        [DllImport("advapi32.dll", SetLastError = true, PreserveSig = true)]
        private static extern uint LsaAddAccountRights(IntPtr PolicyHandle, byte[] AccountSid, LSA_UNICODE_STRING[] UserRights, int CountOfRights);

        [DllImport("advapi32.dll")]
        private static extern uint LsaClose(IntPtr ObjectHandle);

        [DllImport("advapi32.dll")]
        private static extern int LsaNtStatusToWinError(uint status);

        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr OpenSCManagerW(string lpMachineName, string lpDatabaseName, uint dwDesiredAccess);

        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr OpenServiceW(IntPtr hSCManager, string lpServiceName, uint dwDesiredAccess);

        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr CreateServiceW(
            IntPtr hSCManager, string lpServiceName, string lpDisplayName, uint dwDesiredAccess,
            uint dwServiceType, uint dwStartType, uint dwErrorControl, string lpBinaryPathName,
            string lpLoadOrderGroup, IntPtr lpdwTagId, string lpDependencies, string lpServiceStartName, string lpPassword);

        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool ChangeServiceConfigW(
            IntPtr hService, uint dwServiceType, uint dwStartType, uint dwErrorControl,
            string lpBinaryPathName, string lpLoadOrderGroup, IntPtr lpdwTagId, string lpDependencies,
            string lpServiceStartName, string lpPassword, string lpDisplayName);

        [DllImport("advapi32.dll", SetLastError = true)]
        private static extern bool CloseServiceHandle(IntPtr hSCObject);

        public static int GrantServiceLogonRight(string accountName) {
            NTAccount acct = new NTAccount(accountName);
            SecurityIdentifier sid = (SecurityIdentifier)acct.Translate(typeof(SecurityIdentifier));
            byte[] sidBytes = new byte[sid.BinaryLength];
            sid.GetBinaryForm(sidBytes, 0);

            LSA_UNICODE_STRING sysName = new LSA_UNICODE_STRING();
            LSA_OBJECT_ATTRIBUTES attrs = new LSA_OBJECT_ATTRIBUTES();
            attrs.Length = Marshal.SizeOf(typeof(LSA_OBJECT_ATTRIBUTES));
            IntPtr policyHandle;
            uint st = LsaOpenPolicy(ref sysName, ref attrs, 0x00000810, out policyHandle);
            if (st != 0) return LsaNtStatusToWinError(st);

            IntPtr rightBuf = IntPtr.Zero;
            try {
                string right = "SeServiceLogonRight";
                rightBuf = Marshal.StringToHGlobalUni(right);
                LSA_UNICODE_STRING[] rights = new LSA_UNICODE_STRING[1];
                rights[0].Buffer = rightBuf;
                rights[0].Length = (ushort)(right.Length * 2);
                rights[0].MaximumLength = (ushort)((right.Length + 1) * 2);
                uint addSt = LsaAddAccountRights(policyHandle, sidBytes, rights, 1);
                return addSt == 0 ? 0 : LsaNtStatusToWinError(addSt);
            } finally {
                if (rightBuf != IntPtr.Zero) Marshal.FreeHGlobal(rightBuf);
                LsaClose(policyHandle);
            }
        }

        public static int CreateOrUpdateService(string serviceName, string displayName, string binaryPath, uint startType, string accountName, string password) {
            if (string.IsNullOrEmpty(accountName) || string.Equals(accountName, "LocalSystem", StringComparison.OrdinalIgnoreCase)) {
                accountName = null;
                password = null;
            }
            IntPtr scm = OpenSCManagerW(null, null, 0x000F003F);
            if (scm == IntPtr.Zero) return Marshal.GetLastWin32Error();
            try {
                IntPtr svc = OpenServiceW(scm, serviceName, 0x000F01FF);
                if (svc != IntPtr.Zero) {
                    try {
                        bool ok = ChangeServiceConfigW(svc, 0x00000010, startType, 1, binaryPath, null, IntPtr.Zero, null, accountName, password, displayName);
                        return ok ? 0 : Marshal.GetLastWin32Error();
                    } finally {
                        CloseServiceHandle(svc);
                    }
                } else {
                    IntPtr created = CreateServiceW(scm, serviceName, displayName, 0x000F01FF, 0x00000010, startType, 1, binaryPath, null, IntPtr.Zero, null, accountName, password);
                    if (created == IntPtr.Zero) return Marshal.GetLastWin32Error();
                    CloseServiceHandle(created);
                    return 0;
                }
            } finally {
                CloseServiceHandle(scm);
            }
        }
    }
}
"@ -ErrorAction Stop
    }
}

function Grant-ServiceLogonRight([string]$AccountName) {
    Ensure-ServiceWin32Helper
    $rc = [BMWinSvc.Native]::GrantServiceLogonRight($AccountName)
    if ($rc -ne 0) { throw "Не удалось выдать право SeServiceLogonRight для $AccountName (код Win32: $rc)" }
}
