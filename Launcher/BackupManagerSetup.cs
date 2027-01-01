using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Runtime.InteropServices;
using System.ServiceProcess;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace BackupManagerSetup
{
    internal static class WinDpi
    {
        [DllImport("user32.dll")]
        private static extern bool SetProcessDPIAware();

        [DllImport("user32.dll")]
        private static extern bool SetProcessDpiAwarenessContext(IntPtr dpiContext);

        public static void Enable()
        {
            try { if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return; } catch { }
            try { SetProcessDPIAware(); } catch { }
        }
    }

    internal sealed class InstallInfo
    {
        public bool IsExisting;
        public bool IsFlatScriptsLayout;
        public string InstallDir;
        public string ScriptsDir;
        public string ExistingVersion;
        public string DetectedVia;
    }

    internal sealed class InstallResult
    {
        public bool Ok;
        public string Mode;
        public string ButtonText;
        public string ExistingVersion;
        public string TargetVersion;
        public string InstallDir;
        public string ScriptsDir;
        public string SnapshotDir;
        public int FilesWritten;
        public int FilesSkippedProtected;
        public List<string> Warnings;
        public string Error;

        public InstallResult()
        {
            Warnings = new List<string>();
        }
    }

    internal static class SetupEngine
    {
        public const string PayloadResourceName = "BackupManager.Payload.zip";
        public const string RegAppPath = @"Software\BackupManager";
        public const string RegUninstallPath = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\BackupManager";
        public const string ShortcutName = "Настройки бэкапа и автозапуска";

        private static readonly HashSet<string> ProtectedExact = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "backup-vms.json",
            "autostart-vms.json",
            "watchdog-vms.json",
            "telegram.json",
            "nas-credentials.json",
            "backup-encryption.json",
            "update.json",
            "update-state.json",
            "backup-retired.json",
            "backup-status.json",
            "backup-control.txt",
            "backup-speed.txt",
            "watchdog-health.json",
            "watchdog-state.json",
            "watchdog-paused.txt",
            "watchdog-ups-until.txt",
            "ups-config.json",
            "ups-state.json",
            "ups-status.json",
            "docker-watchdog.json",
            "docker-watchdog-state.json",
            "docker-watchdog-health.json",
            "docker-watchdog-paused.txt",
            "docker-restart-after-boot.txt",
            "service-config.json",
            "service-status.json",
            "service-state.json",
            "service-docker-state.json"
        };

        public static string GetTargetVersion()
        {
            try
            {
                Version v = Assembly.GetExecutingAssembly().GetName().Version;
                if (v != null)
                {
                    return v.Major + "." + v.Minor + "." + v.Build;
                }
            }
            catch { }
            return "2.2.0";
        }

        public static string GetDefaultInstallDir()
        {
            string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            if (!string.IsNullOrEmpty(localAppData))
            {
                return Path.Combine(localAppData, "BackupManager");
            }
            return @"C:\BackupManager";
        }

        public static bool IsProtectedScriptFile(string fileName)
        {
            string n = Path.GetFileName(fileName ?? "");
            if (string.IsNullOrEmpty(n)) return false;
            if (ProtectedExact.Contains(n)) return true;
            string low = n.ToLowerInvariant();
            if (low.EndsWith(".log") || low.EndsWith(".old") || low.EndsWith(".previous") || low.EndsWith(".tmp") || low.EndsWith(".bak")) return true;
            if (low.StartsWith("backup-docker-") && low.EndsWith("-errors.txt")) return true;
            return false;
        }

        public static int CompareSemVer(string a, string b)
        {
            string na = (a ?? "").Trim().TrimStart('v', 'V');
            string nb = (b ?? "").Trim().TrimStart('v', 'V');
            if (string.IsNullOrEmpty(na) && string.IsNullOrEmpty(nb)) return 0;
            if (string.IsNullOrEmpty(na)) return -1;
            if (string.IsNullOrEmpty(nb)) return 1;

            string[] pa = na.Split(new[] { '-' }, 2);
            string[] pb = nb.Split(new[] { '-' }, 2);
            string[] va = pa[0].Split('.');
            string[] vb = pb[0].Split('.');
            int max = Math.Max(va.Length, vb.Length);
            for (int i = 0; i < max; i++)
            {
                int ia = 0;
                int ib = 0;
                if (i < va.Length) int.TryParse(va[i], out ia);
                if (i < vb.Length) int.TryParse(vb[i], out ib);
                if (ia < ib) return -1;
                if (ia > ib) return 1;
            }
            return 0;
        }

        public static string ReadInstalledVersion(string installDir, string scriptsDir)
        {
            try
            {
                string vj = Path.Combine(scriptsDir, "version.json");
                if (File.Exists(vj))
                {
                    string raw = File.ReadAllText(vj, Encoding.UTF8);
                    Match m = Regex.Match(raw, "\"version\"\\s*:\\s*\"([^\"]+)\"");
                    if (m.Success && !string.IsNullOrEmpty(m.Groups[1].Value.Trim()))
                    {
                        return m.Groups[1].Value.Trim().TrimStart('v', 'V');
                    }
                }
            }
            catch { }

            try
            {
                string vf = Path.Combine(installDir, "VERSION");
                if (File.Exists(vf))
                {
                    string raw = File.ReadAllText(vf, Encoding.UTF8).Trim().TrimStart('v', 'V');
                    if (!string.IsNullOrEmpty(raw)) return raw;
                }
            }
            catch { }

            try
            {
                string exeP = Path.Combine(installDir, "BackupManager.exe");
                if (!File.Exists(exeP)) exeP = Path.Combine(scriptsDir, "BackupManager.exe");
                if (File.Exists(exeP))
                {
                    FileVersionInfo fvi = FileVersionInfo.GetVersionInfo(exeP);
                    if (!string.IsNullOrEmpty(fvi.FileVersion))
                    {
                        string[] parts = fvi.FileVersion.Split('.');
                        if (parts.Length >= 3) return parts[0] + "." + parts[1] + "." + parts[2];
                    }
                }
            }
            catch { }

            return "1.0.0";
        }

        public static InstallInfo InspectDirectory(string dirPath, string detectedVia)
        {
            string norm = (dirPath ?? "").Trim().Trim('"').TrimEnd('\\', '/');
            if (string.IsNullOrEmpty(norm)) norm = GetDefaultInstallDir();

            // 1. Стандартная структура: <dir>\Scripts\Backup-Settings.ps1
            string subScripts = Path.Combine(norm, "Scripts");
            if (File.Exists(Path.Combine(subScripts, "Backup-Settings.ps1")))
            {
                return new InstallInfo
                {
                    IsExisting = true,
                    IsFlatScriptsLayout = false,
                    InstallDir = norm,
                    ScriptsDir = subScripts,
                    ExistingVersion = ReadInstalledVersion(norm, subScripts),
                    DetectedVia = detectedVia
                };
            }

            // 2. Указана непосредственно папка Scripts (или плоская legacy-установка)
            if (File.Exists(Path.Combine(norm, "Backup-Settings.ps1")))
            {
                DirectoryInfo parent = null;
                try { parent = Directory.GetParent(norm); } catch { }
                bool parentIsProject = parent != null &&
                    string.Equals(Path.GetFileName(norm), "Scripts", StringComparison.OrdinalIgnoreCase) &&
                    (File.Exists(Path.Combine(parent.FullName, "BackupManager.exe")) ||
                     File.Exists(Path.Combine(parent.FullName, "VERSION")) ||
                     Directory.Exists(Path.Combine(parent.FullName, "Launcher")));

                if (parentIsProject)
                {
                    return new InstallInfo
                    {
                        IsExisting = true,
                        IsFlatScriptsLayout = false,
                        InstallDir = parent.FullName,
                        ScriptsDir = norm,
                        ExistingVersion = ReadInstalledVersion(parent.FullName, norm),
                        DetectedVia = detectedVia
                    };
                }

                return new InstallInfo
                {
                    IsExisting = true,
                    IsFlatScriptsLayout = true,
                    InstallDir = norm,
                    ScriptsDir = norm,
                    ExistingVersion = ReadInstalledVersion(norm, norm),
                    DetectedVia = detectedVia
                };
            }

            // 3. Также считаем существующей, если лежит BackupManager.exe + конфиг backup-vms.json
            if (File.Exists(Path.Combine(subScripts, "backup-vms.json")) || File.Exists(Path.Combine(norm, "backup-vms.json")))
            {
                bool flat = File.Exists(Path.Combine(norm, "backup-vms.json")) && !Directory.Exists(subScripts);
                string sDir = flat ? norm : subScripts;
                return new InstallInfo
                {
                    IsExisting = true,
                    IsFlatScriptsLayout = flat,
                    InstallDir = norm,
                    ScriptsDir = sDir,
                    ExistingVersion = ReadInstalledVersion(norm, sDir),
                    DetectedVia = detectedVia
                };
            }

            return new InstallInfo
            {
                IsExisting = false,
                IsFlatScriptsLayout = false,
                InstallDir = norm,
                ScriptsDir = subScripts,
                ExistingVersion = "",
                DetectedVia = ""
            };
        }

        private static string TryReadShortcutFolder(string lnkPath)
        {
            if (string.IsNullOrEmpty(lnkPath) || !File.Exists(lnkPath)) return "";
            try
            {
                Type t = Type.GetTypeFromProgID("WScript.Shell");
                if (t == null) return "";
                object shell = Activator.CreateInstance(t);
                object sc = t.InvokeMember("CreateShortcut", BindingFlags.InvokeMethod, null, shell, new object[] { lnkPath });
                string workDir = sc.GetType().InvokeMember("WorkingDirectory", BindingFlags.GetProperty, null, sc, null) as string;
                string target = sc.GetType().InvokeMember("TargetPath", BindingFlags.GetProperty, null, sc, null) as string;
                string args = sc.GetType().InvokeMember("Arguments", BindingFlags.GetProperty, null, sc, null) as string;

                if (!string.IsNullOrEmpty(args))
                {
                    Match m = Regex.Match(args, @"""([^""]+Backup-Settings\.ps1)""", RegexOptions.IgnoreCase);
                    if (m.Success)
                    {
                        string p = Path.GetDirectoryName(m.Groups[1].Value);
                        if (!string.IsNullOrEmpty(p) && Directory.Exists(p)) return p;
                    }
                }
                if (!string.IsNullOrEmpty(target) && target.EndsWith("BackupManager.exe", StringComparison.OrdinalIgnoreCase))
                {
                    string p = Path.GetDirectoryName(target);
                    if (!string.IsNullOrEmpty(p) && Directory.Exists(p)) return p;
                }
                if (!string.IsNullOrEmpty(workDir) && Directory.Exists(workDir)) return workDir;
            }
            catch { }
            return "";
        }

        public static InstallInfo AutoDetectInstallation()
        {
            var candidates = new List<KeyValuePair<string, string>>();

            // 1. Реестр HKCU / HKLM
            try
            {
                using (RegistryKey rk = Registry.CurrentUser.OpenSubKey(RegAppPath))
                {
                    if (rk != null)
                    {
                        string d = rk.GetValue("InstallDir") as string;
                        string s = rk.GetValue("ScriptsDir") as string;
                        if (!string.IsNullOrEmpty(d)) candidates.Add(new KeyValuePair<string, string>(d, "реестр Windows"));
                        if (!string.IsNullOrEmpty(s)) candidates.Add(new KeyValuePair<string, string>(s, "реестр Windows"));
                    }
                }
            }
            catch { }
            try
            {
                using (RegistryKey rk = Registry.LocalMachine.OpenSubKey(RegAppPath))
                {
                    if (rk != null)
                    {
                        string d = rk.GetValue("InstallDir") as string;
                        if (!string.IsNullOrEmpty(d)) candidates.Add(new KeyValuePair<string, string>(d, "реестр Windows (HKLM)"));
                    }
                }
            }
            catch { }

            // 2. Ярлык на рабочем столе и в меню «Пуск»
            try
            {
                string deskLnk = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory), ShortcutName + ".lnk");
                string fromDesk = TryReadShortcutFolder(deskLnk);
                if (!string.IsNullOrEmpty(fromDesk)) candidates.Add(new KeyValuePair<string, string>(fromDesk, "ярлык на рабочем столе"));
            }
            catch { }
            try
            {
                string startLnk = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), "Backup Manager.lnk");
                string fromStart = TryReadShortcutFolder(startLnk);
                if (!string.IsNullOrEmpty(fromStart)) candidates.Add(new KeyValuePair<string, string>(fromStart, "ярлык меню «Пуск»"));
            }
            catch { }

            // 3. Текущая папка рядом с Setup.exe
            string exeDir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
            if (!string.IsNullOrEmpty(exeDir)) candidates.Add(new KeyValuePair<string, string>(exeDir, "текущий каталог"));

            // 4. Стандартные пути
            string userProf = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            if (!string.IsNullOrEmpty(userProf))
            {
                candidates.Add(new KeyValuePair<string, string>(Path.Combine(userProf, "BackupManager"), "профиль пользователя"));
                candidates.Add(new KeyValuePair<string, string>(Path.Combine(userProf, "Scripts"), "каталог %USERPROFILE%\\Scripts"));
            }
            candidates.Add(new KeyValuePair<string, string>(GetDefaultInstallDir(), "папка по умолчанию"));
            candidates.Add(new KeyValuePair<string, string>(@"C:\BackupManager", @"C:\BackupManager"));

            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (KeyValuePair<string, string> pair in candidates)
            {
                string p = (pair.Key ?? "").Trim().TrimEnd('\\');
                if (string.IsNullOrEmpty(p) || !seen.Add(p)) continue;
                InstallInfo info = InspectDirectory(p, pair.Value);
                if (info.IsExisting) return info;
            }

            return InspectDirectory(GetDefaultInstallDir(), "");
        }

        private static string CreateBackupSnapshot(string scriptsDir, string oldVer)
        {
            if (!Directory.Exists(scriptsDir)) return "";
            string safeVer = Regex.Replace(oldVer ?? "unknown", @"[^0-9A-Za-z._-]", "_");
            string snapName = "setup-v" + safeVer + "-" + DateTime.Now.ToString("yyyyMMdd-HHmmss");
            string backupsRoot = Path.Combine(scriptsDir, "_backups");
            string snapDir = Path.Combine(backupsRoot, snapName);
            Directory.CreateDirectory(snapDir);

            int count = 0;
            foreach (string file in Directory.GetFiles(scriptsDir))
            {
                string fn = Path.GetFileName(file);
                if (IsProtectedScriptFile(fn)) continue;
                string low = fn.ToLowerInvariant();
                if (low == "version.json" || low.EndsWith(".ps1") || low.EndsWith(".vbs") || low.EndsWith(".cmd") ||
                    low.EndsWith(".ico") || low.EndsWith(".png") || low.EndsWith(".example.json"))
                {
                    try
                    {
                        File.Copy(file, Path.Combine(snapDir, fn), true);
                        count++;
                    }
                    catch { }
                }
            }

            try
            {
                string meta = "{\r\n  \"version\": \"" + EscapeJson(oldVer) + "\",\r\n  \"commit\": \"\",\r\n  \"createdAt\": \"" +
                    DateTime.Now.ToString("o") + "\",\r\n  \"fileCount\": " + count + ",\r\n  \"source\": \"BackupManager-Setup\"\r\n}\r\n";
                File.WriteAllText(Path.Combine(snapDir, "snapshot.json"), meta, new UTF8Encoding(false));
            }
            catch { }

            return snapDir;
        }

        public static void CreateShortcut(string lnkPath, string targetExe, string workDir, string description)
        {
            Type t = Type.GetTypeFromProgID("WScript.Shell");
            if (t == null) throw new InvalidOperationException("WScript.Shell COM недоступен.");
            string dir = Path.GetDirectoryName(lnkPath);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            object shell = Activator.CreateInstance(t);
            object sc = t.InvokeMember("CreateShortcut", BindingFlags.InvokeMethod, null, shell, new object[] { lnkPath });
            Type st = sc.GetType();
            st.InvokeMember("TargetPath", BindingFlags.SetProperty, null, sc, new object[] { targetExe });
            st.InvokeMember("WorkingDirectory", BindingFlags.SetProperty, null, sc, new object[] { workDir });
            st.InvokeMember("IconLocation", BindingFlags.SetProperty, null, sc, new object[] { targetExe + ",0" });
            st.InvokeMember("Description", BindingFlags.SetProperty, null, sc, new object[] { description });
            st.InvokeMember("Save", BindingFlags.InvokeMethod, null, sc, null);
        }

        private static void WriteRegistryInfo(string installDir, string scriptsDir, string version, bool flatLayout)
        {
            try
            {
                using (RegistryKey rk = Registry.CurrentUser.CreateSubKey(RegAppPath))
                {
                    if (rk != null)
                    {
                        rk.SetValue("InstallDir", installDir);
                        rk.SetValue("ScriptsDir", scriptsDir);
                        rk.SetValue("Version", version);
                        rk.SetValue("FlatLayout", flatLayout ? 1 : 0, RegistryValueKind.DWord);
                        rk.SetValue("InstalledAt", DateTime.Now.ToString("o"));
                    }
                }
            }
            catch { }

            try
            {
                string exePath = Path.Combine(installDir, "BackupManager.exe");
                using (RegistryKey rk = Registry.CurrentUser.CreateSubKey(RegUninstallPath))
                {
                    if (rk != null)
                    {
                        rk.SetValue("DisplayName", "Backup Manager (Docker & VMware)");
                        rk.SetValue("DisplayVersion", version);
                        rk.SetValue("Publisher", "Backup Manager (MIT)");
                        rk.SetValue("InstallLocation", installDir);
                        rk.SetValue("DisplayIcon", exePath + ",0");
                        rk.SetValue("NoModify", 1, RegistryValueKind.DWord);
                        rk.SetValue("NoRepair", 1, RegistryValueKind.DWord);
                    }
                }
            }
            catch { }
        }

        public static InstallResult RunInstallOrUpdate(
            InstallInfo info,
            bool createDesktopShortcut,
            bool createStartMenuShortcut,
            Action<int, string> onProgress)
        {
            string targetVer = GetTargetVersion();
            var res = new InstallResult
            {
                Ok = false,
                Mode = info.IsExisting ? "update" : "install",
                ButtonText = info.IsExisting ? "Обновить" : "Установить",
                ExistingVersion = info.ExistingVersion ?? "",
                TargetVersion = targetVer,
                InstallDir = info.InstallDir,
                ScriptsDir = info.ScriptsDir,
                SnapshotDir = ""
            };

            bool stoppedService = false;
            try
            {
                if (onProgress != null) onProgress(5, "Подготовка каталога установки...");
                Directory.CreateDirectory(info.InstallDir);
                Directory.CreateDirectory(info.ScriptsDir);

                if (info.IsExisting)
                {
                    if (onProgress != null) onProgress(12, "Создание резервного снимка текущей версии в Scripts\\_backups\\...");
                    res.SnapshotDir = CreateBackupSnapshot(info.ScriptsDir, info.ExistingVersion);

                    // Если служба Windows BackupManagerService запущена — пробуем аккуратно остановить на время обновления EXE
                    try
                    {
                        using (var sc = new ServiceController("BackupManagerService"))
                        {
                            if (sc.Status == ServiceControllerStatus.Running)
                            {
                                if (onProgress != null) onProgress(18, "Остановка службы BackupManagerService для обновления...");
                                sc.Stop();
                                sc.WaitForStatus(ServiceControllerStatus.Stopped, TimeSpan.FromSeconds(20));
                                stoppedService = true;
                            }
                        }
                    }
                    catch { }
                }

                Stream payloadStream = Assembly.GetExecutingAssembly().GetManifestResourceStream(PayloadResourceName);
                if (payloadStream == null)
                {
                    throw new InvalidOperationException("Внутри установщика отсутствует встроенный пакет файлов (" + PayloadResourceName + ").");
                }

                using (payloadStream)
                using (var archive = new ZipArchive(payloadStream, ZipArchiveMode.Read))
                {
                    int total = Math.Max(1, archive.Entries.Count);
                    int idx = 0;

                    foreach (ZipArchiveEntry entry in archive.Entries)
                    {
                        idx++;
                        string rel = entry.FullName.Replace('/', '\\').TrimStart('\\');
                        if (string.IsNullOrEmpty(rel) || rel.EndsWith("\\")) continue;
                        if (rel.IndexOf("..", StringComparison.Ordinal) >= 0) continue;

                        bool isScriptEntry = rel.StartsWith(@"Scripts\", StringComparison.OrdinalIgnoreCase);
                        string targetPath;
                        if (info.IsFlatScriptsLayout && isScriptEntry)
                        {
                            targetPath = Path.Combine(info.ScriptsDir, rel.Substring(8));
                        }
                        else
                        {
                            targetPath = Path.Combine(info.InstallDir, rel);
                        }

                        // Защита пользовательских конфигов: при обновлении (или если файл уже есть) никогда не перезаписываем
                        if (isScriptEntry)
                        {
                            string fn = Path.GetFileName(rel);
                            if (IsProtectedScriptFile(fn) && File.Exists(targetPath))
                            {
                                res.FilesSkippedProtected++;
                                continue;
                            }
                        }

                        string targetDir = Path.GetDirectoryName(targetPath);
                        if (!string.IsNullOrEmpty(targetDir)) Directory.CreateDirectory(targetDir);

                        int pct = 20 + (int)((idx * 68.0) / total);
                        if (onProgress != null && (idx % 4 == 0 || idx == total))
                        {
                            onProgress(pct, "Копирование: " + rel);
                        }

                        try
                        {
                            using (Stream src = entry.Open())
                            using (var dst = new FileStream(targetPath, FileMode.Create, FileAccess.Write, FileShare.None))
                            {
                                src.CopyTo(dst);
                            }
                            res.FilesWritten++;
                        }
                        catch (IOException ioEx)
                        {
                            string fn = Path.GetFileName(targetPath);
                            if (fn.Equals("BackupManager.exe", StringComparison.OrdinalIgnoreCase) ||
                                fn.Equals("BackupManagerService.exe", StringComparison.OrdinalIgnoreCase))
                            {
                                string altPath = targetPath + ".new";
                                using (Stream src = entry.Open())
                                using (var dst = new FileStream(altPath, FileMode.Create, FileAccess.Write, FileShare.None))
                                {
                                    src.CopyTo(dst);
                                }
                                res.Warnings.Add(fn + " занят работающей службой Windows — новый файл сохранён как " + fn + ".new (запустите установщик от имени администратора или остановите службу на время обновления).");
                            }
                            else
                            {
                                throw new IOException("Файл занят другой программой: " + targetPath + " (" + ioEx.Message + ")", ioEx);
                            }
                        }
                    }
                }

                // Если ранее копия BackupManager.exe лежала ещё и внутри Scripts\, обновляем её тоже
                if (!info.IsFlatScriptsLayout)
                {
                    string rootExe = Path.Combine(info.InstallDir, "BackupManager.exe");
                    string subExe = Path.Combine(info.ScriptsDir, "BackupManager.exe");
                    if (File.Exists(rootExe) && File.Exists(subExe))
                    {
                        try { File.Copy(rootExe, subExe, true); } catch { }
                    }
                }
                // Удаляем устаревший отдельный BackupManagerService.exe, если не занят старой службой
                foreach (string oldSvc in new[] { Path.Combine(info.InstallDir, "BackupManagerService.exe"), Path.Combine(info.ScriptsDir, "BackupManagerService.exe") })
                {
                    try { if (File.Exists(oldSvc)) File.Delete(oldSvc); } catch { }
                }

                // Также фиксируем update-state.json, чтобы вкладка «Обновление» знала актуальную версию
                try
                {
                    string statePath = Path.Combine(info.ScriptsDir, "update-state.json");
                    string stateJson = "{\r\n  \"version\": \"" + EscapeJson(targetVer) + "\",\r\n  \"updatedAt\": \"" +
                        DateTime.Now.ToString("o") + "\",\r\n  \"mode\": \"setup\"\r\n}\r\n";
                    File.WriteAllText(statePath, stateJson, new UTF8Encoding(false));
                }
                catch { }

                if (onProgress != null) onProgress(92, "Сохранение сведений об установке и создание ярлыков...");
                WriteRegistryInfo(info.InstallDir, info.ScriptsDir, targetVer, info.IsFlatScriptsLayout);

                string exePath = Path.Combine(info.InstallDir, "BackupManager.exe");
                if (createDesktopShortcut && File.Exists(exePath))
                {
                    try
                    {
                        string deskLnk = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory), ShortcutName + ".lnk");
                        CreateShortcut(deskLnk, exePath, info.InstallDir, "Backup Manager — бэкап Docker и VMware, автозапуск, сторож и ИБП");
                    }
                    catch (Exception ex) { res.Warnings.Add("Ярлык на рабочем столе: " + ex.Message); }
                }
                if (createStartMenuShortcut && File.Exists(exePath))
                {
                    try
                    {
                        string startLnk = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), "Backup Manager.lnk");
                        CreateShortcut(startLnk, exePath, info.InstallDir, "Backup Manager — бэкап Docker и VMware, автозапуск, сторож и ИБП");
                    }
                    catch (Exception ex) { res.Warnings.Add("Ярлык меню «Пуск»: " + ex.Message); }
                }

                if (stoppedService)
                {
                    try
                    {
                        if (onProgress != null) onProgress(96, "Запуск обновлённой службы BackupManagerService...");
                        using (var sc = new ServiceController("BackupManagerService"))
                        {
                            sc.Start();
                            sc.WaitForStatus(ServiceControllerStatus.Running, TimeSpan.FromSeconds(20));
                        }
                    }
                    catch (Exception ex) { res.Warnings.Add("Службу BackupManagerService не удалось запустить автоматически: " + ex.Message); }
                }

                if (onProgress != null) onProgress(100, info.IsExisting ? "Обновление успешно завершено." : "Установка успешно завершена.");
                res.Ok = true;
            }
            catch (Exception ex)
            {
                res.Ok = false;
                res.Error = ex.Message;
            }

            return res;
        }

        public static string EscapeJson(string s)
        {
            if (s == null) return "";
            return s.Replace("\\", "\\\\").Replace("\"", "\\\"").Replace("\r", "\\r").Replace("\n", "\\n").Replace("\t", "\\t");
        }

        public static string ToJson(InstallResult r)
        {
            var sb = new StringBuilder();
            sb.AppendLine("{");
            sb.AppendLine("  \"ok\": " + (r.Ok ? "true" : "false") + ",");
            sb.AppendLine("  \"mode\": \"" + EscapeJson(r.Mode) + "\",");
            sb.AppendLine("  \"buttonText\": \"" + EscapeJson(r.ButtonText) + "\",");
            sb.AppendLine("  \"existingVersion\": \"" + EscapeJson(r.ExistingVersion) + "\",");
            sb.AppendLine("  \"targetVersion\": \"" + EscapeJson(r.TargetVersion) + "\",");
            sb.AppendLine("  \"installDir\": \"" + EscapeJson(r.InstallDir) + "\",");
            sb.AppendLine("  \"scriptsDir\": \"" + EscapeJson(r.ScriptsDir) + "\",");
            sb.AppendLine("  \"snapshotDir\": \"" + EscapeJson(r.SnapshotDir) + "\",");
            sb.AppendLine("  \"filesWritten\": " + r.FilesWritten + ",");
            sb.AppendLine("  \"filesSkippedProtected\": " + r.FilesSkippedProtected + ",");
            sb.Append("  \"warnings\": [");
            for (int i = 0; i < r.Warnings.Count; i++)
            {
                if (i > 0) sb.Append(", ");
                sb.Append("\"" + EscapeJson(r.Warnings[i]) + "\"");
            }
            sb.AppendLine("],");
            sb.AppendLine("  \"error\": \"" + EscapeJson(r.Error) + "\"");
            sb.AppendLine("}");
            return sb.ToString();
        }
    }

    internal sealed class SetupForm : Form
    {
        private readonly Color C_Bg = Color.FromArgb(243, 246, 250);
        private readonly Color C_Card = Color.White;
        private readonly Color C_Border = Color.FromArgb(214, 223, 235);
        private readonly Color C_Text = Color.FromArgb(26, 36, 51);
        private readonly Color C_Muted = Color.FromArgb(96, 112, 134);
        private readonly Color C_Accent = Color.FromArgb(15, 108, 189);
        private readonly Color C_Success = Color.FromArgb(15, 123, 15);
        private readonly Color C_Warn = Color.FromArgb(165, 92, 0);

        private readonly Panel _pBanner;
        private readonly Label _lblModeTitle;
        private readonly Label _lblModeDesc;
        private readonly TextBox _tbDir;
        private readonly Button _btBrowse;
        private readonly CheckBox _chkDesktop;
        private readonly CheckBox _chkStartMenu;
        private readonly CheckBox _chkLaunch;
        private readonly ProgressBar _bar;
        private readonly Label _lblStatus;
        private readonly Button _btAction;
        private readonly Button _btCancel;

        private readonly string _targetVer;
        private readonly bool _uiSmoke;
        private readonly string _smokeOutFile;
        private InstallInfo _currentInfo;
        private bool _isBusy;
        private bool _isDone;

        public SetupForm(InstallInfo initialInfo, bool uiSmoke, string smokeOutFile)
        {
            _targetVer = SetupEngine.GetTargetVersion();
            _currentInfo = initialInfo;
            _uiSmoke = uiSmoke;
            _smokeOutFile = smokeOutFile;

            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            ClientSize = new Size(580, 412);
            BackColor = C_Bg;
            ForeColor = C_Text;
            Font = new Font("Segoe UI", 9.5f);
            AutoScaleMode = AutoScaleMode.Dpi;
            DoubleBuffered = true;

            Icon exeIcon = null;
            try
            {
                exeIcon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
                if (exeIcon != null) Icon = exeIcon;
            }
            catch { }

            // Шапка
            var pHead = new Panel
            {
                Dock = DockStyle.Top,
                Height = 74,
                BackColor = C_Card
            };
            pHead.Paint += delegate(object s, PaintEventArgs e)
            {
                using (var pen = new Pen(C_Border, 1)) e.Graphics.DrawLine(pen, 0, pHead.Height - 1, pHead.Width, pHead.Height - 1);
                using (var br = new SolidBrush(C_Accent)) e.Graphics.FillRectangle(br, 0, 0, pHead.Width, 4);
            };
            if (exeIcon != null)
            {
                try
                {
                    var pb = new PictureBox
                    {
                        Image = exeIcon.ToBitmap(),
                        SizeMode = PictureBoxSizeMode.Zoom,
                        Location = new Point(20, 17),
                        Size = new Size(40, 40)
                    };
                    pHead.Controls.Add(pb);
                }
                catch { }
            }
            var lblHeadTitle = new Label
            {
                Text = "Backup Manager  v" + _targetVer,
                Font = new Font("Segoe UI Semibold", 14f, FontStyle.Bold),
                ForeColor = C_Text,
                Location = new Point(72, 14),
                AutoSize = true
            };
            var lblHeadSub = new Label
            {
                Text = "Docker Desktop · VMware Workstation · USB ИБП · Служба Windows",
                Font = new Font("Segoe UI", 8.5f),
                ForeColor = C_Muted,
                Location = new Point(74, 42),
                AutoSize = true
            };
            pHead.Controls.Add(lblHeadTitle);
            pHead.Controls.Add(lblHeadSub);

            // Карточка определения версии (Установить / Обновить)
            _pBanner = new Panel
            {
                Location = new Point(20, 90),
                Size = new Size(540, 82),
                BackColor = C_Card
            };
            _pBanner.Paint += delegate(object s, PaintEventArgs e)
            {
                using (var pen = new Pen(C_Border, 1)) e.Graphics.DrawRectangle(pen, 0, 0, _pBanner.Width - 1, _pBanner.Height - 1);
                Color barClr = (_currentInfo != null && _currentInfo.IsExisting) ? C_Accent : C_Success;
                using (var br = new SolidBrush(barClr)) e.Graphics.FillRectangle(br, 0, 0, 4, _pBanner.Height);
            };
            _lblModeTitle = new Label
            {
                Font = new Font("Segoe UI Semibold", 10.5f, FontStyle.Bold),
                Location = new Point(16, 10),
                Size = new Size(512, 24)
            };
            _lblModeDesc = new Label
            {
                Font = new Font("Segoe UI", 8.5f),
                ForeColor = C_Muted,
                Location = new Point(16, 36),
                Size = new Size(512, 40)
            };
            _pBanner.Controls.Add(_lblModeTitle);
            _pBanner.Controls.Add(_lblModeDesc);

            // Папка установки
            var lblDir = new Label
            {
                Text = "Папка установки программы:",
                Font = new Font("Segoe UI Semibold", 9.5f, FontStyle.Bold),
                Location = new Point(20, 184),
                AutoSize = true
            };
            _tbDir = new TextBox
            {
                Location = new Point(20, 208),
                Size = new Size(444, 25),
                Text = initialInfo.InstallDir
            };
            _tbDir.TextChanged += delegate
            {
                if (!_isBusy && !_isDone)
                {
                    _currentInfo = SetupEngine.InspectDirectory(_tbDir.Text, "выбрано вручную");
                    RefreshModeUi();
                }
            };
            _btBrowse = new Button
            {
                Text = "Обзор...",
                Location = new Point(472, 207),
                Size = new Size(88, 27),
                FlatStyle = FlatStyle.Flat,
                BackColor = C_Card,
                ForeColor = C_Text,
                Cursor = Cursors.Hand
            };
            _btBrowse.FlatAppearance.BorderColor = C_Border;
            _btBrowse.Click += delegate
            {
                using (var dlg = new FolderBrowserDialog())
                {
                    dlg.Description = "Выберите папку для установки или обновления Backup Manager";
                    dlg.ShowNewFolderButton = true;
                    if (!string.IsNullOrEmpty(_tbDir.Text) && Directory.Exists(_tbDir.Text)) dlg.SelectedPath = _tbDir.Text;
                    if (dlg.ShowDialog(this) == DialogResult.OK)
                    {
                        _tbDir.Text = dlg.SelectedPath;
                    }
                }
            };

            // Опции
            _chkDesktop = new CheckBox
            {
                Text = "Создать / обновить ярлык на рабочем столе",
                Location = new Point(20, 246),
                AutoSize = true,
                Checked = true
            };
            _chkStartMenu = new CheckBox
            {
                Text = "Создать ярлык в меню «Пуск»",
                Location = new Point(20, 270),
                AutoSize = true,
                Checked = true
            };
            _chkLaunch = new CheckBox
            {
                Text = "Запустить Backup Manager сразу после завершения",
                Location = new Point(20, 294),
                AutoSize = true,
                Checked = true
            };

            // Прогресс
            _bar = new ProgressBar
            {
                Location = new Point(20, 326),
                Size = new Size(540, 14),
                Minimum = 0,
                Maximum = 100,
                Value = 0
            };
            _lblStatus = new Label
            {
                Text = "Готово к работе.",
                Font = new Font("Segoe UI", 8.5f),
                ForeColor = C_Muted,
                Location = new Point(20, 344),
                Size = new Size(540, 18)
            };

            // Нижняя панель кнопок
            var pFoot = new Panel
            {
                Dock = DockStyle.Bottom,
                Height = 48,
                BackColor = C_Card
            };
            pFoot.Paint += delegate(object s, PaintEventArgs e)
            {
                using (var pen = new Pen(C_Border, 1)) e.Graphics.DrawLine(pen, 0, 0, pFoot.Width, 0);
            };
            _btAction = new Button
            {
                Text = "Установить",
                Font = new Font("Segoe UI Semibold", 9.5f, FontStyle.Bold),
                Location = new Point(332, 9),
                Size = new Size(126, 30),
                FlatStyle = FlatStyle.Flat,
                BackColor = C_Accent,
                ForeColor = Color.White,
                Cursor = Cursors.Hand
            };
            _btAction.FlatAppearance.BorderSize = 0;
            _btAction.Click += OnActionClick;

            _btCancel = new Button
            {
                Text = "Отмена",
                Location = new Point(466, 9),
                Size = new Size(94, 30),
                FlatStyle = FlatStyle.Flat,
                BackColor = C_Card,
                ForeColor = C_Text,
                Cursor = Cursors.Hand
            };
            _btCancel.FlatAppearance.BorderColor = C_Border;
            _btCancel.Click += delegate { Close(); };

            pFoot.Controls.Add(_btAction);
            pFoot.Controls.Add(_btCancel);

            Controls.Add(pHead);
            Controls.Add(_pBanner);
            Controls.Add(lblDir);
            Controls.Add(_tbDir);
            Controls.Add(_btBrowse);
            Controls.Add(_chkDesktop);
            Controls.Add(_chkStartMenu);
            Controls.Add(_chkLaunch);
            Controls.Add(_bar);
            Controls.Add(_lblStatus);
            Controls.Add(pFoot);

            AcceptButton = _btAction;
            CancelButton = _btCancel;

            RefreshModeUi();

            Shown += delegate
            {
                if (_uiSmoke)
                {
                    var t = new System.Windows.Forms.Timer();
                    t.Interval = 350;
                    t.Tick += delegate
                    {
                        t.Stop();
                        t.Dispose();
                        if (!string.IsNullOrEmpty(_smokeOutFile))
                        {
                            try
                            {
                                string json = "{\r\n  \"ok\": true,\r\n  \"mode\": \"" + (_currentInfo.IsExisting ? "update" : "install") +
                                    "\",\r\n  \"buttonText\": \"" + SetupEngine.EscapeJson(_btAction.Text) +
                                    "\",\r\n  \"title\": \"" + SetupEngine.EscapeJson(Text) +
                                    "\",\r\n  \"existingVersion\": \"" + SetupEngine.EscapeJson(_currentInfo.ExistingVersion) +
                                    "\",\r\n  \"targetVersion\": \"" + SetupEngine.EscapeJson(_targetVer) + "\"\r\n}\r\n";
                                File.WriteAllText(_smokeOutFile, json, new UTF8Encoding(false));
                            }
                            catch { }
                        }
                        Close();
                    };
                    t.Start();
                }
            };
        }

        private void RefreshModeUi()
        {
            if (_currentInfo.IsExisting)
            {
                int cmp = SetupEngine.CompareSemVer(_targetVer, _currentInfo.ExistingVersion);
                Text = "Backup Manager v" + _targetVer + " — Обновление";
                _btAction.Text = "Обновить";
                _btAction.BackColor = C_Accent;

                if (cmp > 0)
                {
                    _lblModeTitle.Text = "Найдена старая версия v" + _currentInfo.ExistingVersion + "  →  Обновление до v" + _targetVer;
                    _lblModeTitle.ForeColor = C_Accent;
                }
                else if (cmp == 0)
                {
                    _lblModeTitle.Text = "Найдена установленная версия v" + _currentInfo.ExistingVersion + "  —  Обновление / восстановление";
                    _lblModeTitle.ForeColor = C_Accent;
                }
                else
                {
                    _lblModeTitle.Text = "Найдена версия v" + _currentInfo.ExistingVersion + "  →  Замена на v" + _targetVer;
                    _lblModeTitle.ForeColor = C_Warn;
                }

                string via = !string.IsNullOrEmpty(_currentInfo.DetectedVia) ? " (" + _currentInfo.DetectedVia + ")" : "";
                _lblModeDesc.Text = "Обнаружена существующая установка" + via + ". Все ваши настройки (ВМ, Docker, NAS, Telegram, ИБП, служба и расписание) сохранятся, а скрипты и EXE обновятся синхронно.";
            }
            else
            {
                Text = "Backup Manager v" + _targetVer + " — Установка";
                _btAction.Text = "Установить";
                _btAction.BackColor = C_Success;
                _lblModeTitle.Text = "Новая установка Backup Manager v" + _targetVer;
                _lblModeTitle.ForeColor = C_Success;
                _lblModeDesc.Text = "Старая версия в выбранной папке не найдена. Будут установлены единый BackupManager.exe (интерфейс + служба Windows), скрипты, шаблоны задач и документация.";
            }
            _pBanner.Invalidate();
        }

        private void OnActionClick(object sender, EventArgs e)
        {
            if (_isBusy) return;
            if (_isDone)
            {
                if (_chkLaunch.Checked) LaunchInstalledApp();
                Close();
                return;
            }

            string dir = _tbDir.Text.Trim();
            if (string.IsNullOrEmpty(dir))
            {
                MessageBox.Show(this, "Укажите папку установки.", "Backup Manager", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }

            _currentInfo = SetupEngine.InspectDirectory(dir, "выбрано вручную");
            _isBusy = true;
            _tbDir.Enabled = false;
            _btBrowse.Enabled = false;
            _chkDesktop.Enabled = false;
            _chkStartMenu.Enabled = false;
            _btAction.Enabled = false;
            _btCancel.Enabled = false;

            bool desk = _chkDesktop.Checked;
            bool start = _chkStartMenu.Checked;
            InstallInfo runInfo = _currentInfo;

            var worker = new Thread(delegate()
            {
                InstallResult res = SetupEngine.RunInstallOrUpdate(runInfo, desk, start, delegate(int pct, string msg)
                {
                    try
                    {
                        BeginInvoke((MethodInvoker)delegate
                        {
                            _bar.Value = Math.Max(0, Math.Min(100, pct));
                            _lblStatus.Text = msg;
                        });
                    }
                    catch { }
                });

                try
                {
                    BeginInvoke((MethodInvoker)delegate
                    {
                        _isBusy = false;
                        if (res.Ok)
                        {
                            _isDone = true;
                            _bar.Value = 100;
                            string verb = runInfo.IsExisting ? "Обновление" : "Установка";
                            _lblStatus.Text = verb + " завершено! Файлов: " + res.FilesWritten +
                                (res.FilesSkippedProtected > 0 ? ", сохранено конфигов: " + res.FilesSkippedProtected : "") + ".";
                            _lblStatus.ForeColor = C_Success;
                            _btAction.Text = "Готово";
                            _btAction.BackColor = C_Success;
                            _btAction.Enabled = true;
                            _btCancel.Text = "Закрыть";
                            _btCancel.Enabled = true;

                            if (res.Warnings.Count > 0)
                            {
                                MessageBox.Show(this,
                                    verb + " выполнено с примечаниями:\n\n" + string.Join("\n", res.Warnings.ToArray()),
                                    "Backup Manager", MessageBoxButtons.OK, MessageBoxIcon.Information);
                            }
                        }
                        else
                        {
                            _tbDir.Enabled = true;
                            _btBrowse.Enabled = true;
                            _chkDesktop.Enabled = true;
                            _chkStartMenu.Enabled = true;
                            _btAction.Enabled = true;
                            _btCancel.Enabled = true;
                            _lblStatus.Text = "Ошибка: " + res.Error;
                            _lblStatus.ForeColor = Color.FromArgb(196, 43, 28);
                            MessageBox.Show(this, "Не удалось выполнить операцию:\n\n" + res.Error, "Backup Manager — Ошибка", MessageBoxButtons.OK, MessageBoxIcon.Error);
                        }
                    });
                }
                catch { }
            });
            worker.IsBackground = true;
            worker.Start();
        }

        private void LaunchInstalledApp()
        {
            try
            {
                string exe = Path.Combine(_currentInfo.InstallDir, "BackupManager.exe");
                if (File.Exists(exe))
                {
                    var psi = new ProcessStartInfo
                    {
                        FileName = exe,
                        WorkingDirectory = _currentInfo.InstallDir,
                        UseShellExecute = true
                    };
                    Process.Start(psi);
                }
            }
            catch { }
        }
    }

    internal static class Program
    {
        [STAThread]
        private static int Main(string[] args)
        {
            WinDpi.Enable();
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);

            bool silent = false;
            bool detectOnly = false;
            bool uiSmoke = false;
            bool noShortcuts = false;
            bool noLaunch = false;
            string dirArg = "";
            string outFile = "";

            if (args != null)
            {
                for (int i = 0; i < args.Length; i++)
                {
                    string a = args[i] ?? "";
                    if (a.Equals("--silent", StringComparison.OrdinalIgnoreCase)) silent = true;
                    else if (a.Equals("--detect-only", StringComparison.OrdinalIgnoreCase)) detectOnly = true;
                    else if (a.Equals("--ui-smoke", StringComparison.OrdinalIgnoreCase)) uiSmoke = true;
                    else if (a.Equals("--no-shortcuts", StringComparison.OrdinalIgnoreCase)) noShortcuts = true;
                    else if (a.Equals("--no-launch", StringComparison.OrdinalIgnoreCase)) noLaunch = true;
                    else if (a.Equals("--dir", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length) { dirArg = args[++i]; }
                    else if (a.Equals("--out", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length) { outFile = args[++i]; }
                }
            }

            InstallInfo info = !string.IsNullOrEmpty(dirArg)
                ? SetupEngine.InspectDirectory(dirArg, "параметр --dir")
                : SetupEngine.AutoDetectInstallation();

            if (detectOnly)
            {
                var r = new InstallResult
                {
                    Ok = true,
                    Mode = info.IsExisting ? "update" : "install",
                    ButtonText = info.IsExisting ? "Обновить" : "Установить",
                    ExistingVersion = info.ExistingVersion ?? "",
                    TargetVersion = SetupEngine.GetTargetVersion(),
                    InstallDir = info.InstallDir,
                    ScriptsDir = info.ScriptsDir
                };
                string json = SetupEngine.ToJson(r);
                if (!string.IsNullOrEmpty(outFile)) File.WriteAllText(outFile, json, new UTF8Encoding(false));
                return 0;
            }

            if (silent)
            {
                InstallResult r = SetupEngine.RunInstallOrUpdate(info, !noShortcuts, !noShortcuts, null);
                string json = SetupEngine.ToJson(r);
                if (!string.IsNullOrEmpty(outFile)) File.WriteAllText(outFile, json, new UTF8Encoding(false));
                if (r.Ok && !noLaunch)
                {
                    string exe = Path.Combine(info.InstallDir, "BackupManager.exe");
                    if (File.Exists(exe))
                    {
                        try { Process.Start(new ProcessStartInfo { FileName = exe, WorkingDirectory = info.InstallDir, UseShellExecute = true }); } catch { }
                    }
                }
                return r.Ok ? 0 : 1;
            }

            using (var form = new SetupForm(info, uiSmoke, outFile))
            {
                Application.Run(form);
            }
            return 0;
        }
    }
}
