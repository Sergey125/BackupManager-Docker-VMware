using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Security.Principal;
using System.ServiceProcess;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;

namespace BackupManagerService
{
    public sealed class ServiceConfig
    {
        public string runAsMode;
        public string runAsUser;
        public string startType;
        public int bootDelaySec;
        public string dockerMode;
        public string dockerDesktopPath;
        public string wslDistro;
        public int dockerStartTimeoutSec;
        public string[] autoStartContainers;
        public bool sendDockerBootReport;
        public bool autostartVMs;
        public string vmSessionMode;
        public bool runUpsMonitor;
        public bool runVmWatchdog;
        public bool runDockerWatchdog;
        public bool runScheduledBackup;

        public ServiceConfig()
        {
            runAsMode = "user";
            runAsUser = "";
            startType = "delayed";
            bootDelaySec = 15;
            dockerMode = "docker-desktop";
            dockerDesktopPath = "";
            wslDistro = "";
            dockerStartTimeoutSec = 240;
            autoStartContainers = new string[0];
            sendDockerBootReport = true;
            autostartVMs = true;
            vmSessionMode = "auto";
            runUpsMonitor = true;
            runVmWatchdog = true;
            runDockerWatchdog = true;
            runScheduledBackup = true;
        }
    }

    internal sealed class BackupManagerSvc : ServiceBase
    {
        private readonly string _scriptsDir;
        private readonly ManualResetEvent _stopEvent = new ManualResetEvent(false);
        private Thread _workerThread;
        private Process _wslKeepAlive;
        private readonly object _wslLock = new object();
        private DateTime _startedAtUtc;
        private string _dockerState = "idle";
        private string _lastMessage = "";
        private string _lastScheduledRunDate = "";

        public BackupManagerSvc(string scriptsDir)
        {
            ServiceName = "BackupManagerService";
            CanStop = true;
            CanShutdown = true;
            AutoLog = false;
            _scriptsDir = scriptsDir;
        }

        public void StartConsole()
        {
            OnStart(new string[0]);
            Console.WriteLine("BackupManagerService running in console mode (Scripts: " + _scriptsDir + "). Press Enter to stop.");
            Console.ReadLine();
            OnStop();
        }

        protected override void OnStart(string[] args)
        {
            _startedAtUtc = DateTime.UtcNow;
            _stopEvent.Reset();
            WriteLog("Service starting (user=" + GetCurrentUserName() + ", session=" + Process.GetCurrentProcess().SessionId + ", pid=" + Process.GetCurrentProcess().Id + ", dir=" + _scriptsDir + ")");
            WriteStatus("starting", "Инициализация службы Backup Manager...");
            _workerThread = new Thread(WorkerLoop);
            _workerThread.IsBackground = true;
            _workerThread.Start();
        }

        protected override void OnStop()
        {
            WriteLog("Service stopping...");
            _stopEvent.Set();
            StopWslKeepAlive();
            if (_workerThread != null && _workerThread.IsAlive)
            {
                _workerThread.Join(10000);
            }
            WriteStatus("stopped", "Служба остановлена");
            WriteLog("Service stopped.");
        }

        protected override void OnShutdown()
        {
            OnStop();
        }

        private void WorkerLoop()
        {
            try
            {
                ServiceConfig cfg = LoadConfig(_scriptsDir);
                LoadLastScheduleState();

                int delay = Math.Max(0, Math.Min(300, cfg.bootDelaySec));
                if (delay > 0)
                {
                    WriteLog("Waiting bootDelaySec=" + delay + "s...");
                    WriteStatus("starting", "Задержка после запуска ПК (" + delay + " с)...");
                    if (_stopEvent.WaitOne(delay * 1000)) return;
                }

                WriteStatus("running", "Запуск стартовых модулей...");

                // 1. Docker boot (Docker Desktop or WSL2 Docker CE)
                if (string.Equals(cfg.dockerMode, "wsl-docker", StringComparison.OrdinalIgnoreCase))
                {
                    EnsureWslKeepAlive(cfg);
                    StartScriptAsync("Service-DockerBoot.ps1", new string[0], "DockerBoot");
                }
                else if (string.Equals(cfg.dockerMode, "docker-desktop", StringComparison.OrdinalIgnoreCase))
                {
                    StartScriptAsync("Service-DockerBoot.ps1", new string[0], "DockerBoot");
                }
                else
                {
                    _dockerState = "disabled";
                }

                // 2. VM Autostart
                if (cfg.autostartVMs)
                {
                    StartScriptAsync("Start-VMs.ps1", new string[0], "Start-VMs");
                }

                // 3. Periodic 60-second supervised loop
                while (!_stopEvent.WaitOne(0))
                {
                    cfg = LoadConfig(_scriptsDir);
                    ReadDockerBootState();

                    if (string.Equals(cfg.dockerMode, "wsl-docker", StringComparison.OrdinalIgnoreCase))
                    {
                        EnsureWslKeepAlive(cfg);
                    }
                    else
                    {
                        StopWslKeepAlive();
                    }

                    if (cfg.runUpsMonitor && !_stopEvent.WaitOne(0))
                    {
                        RunScriptSync("UPS-Monitor.ps1", new string[0], 180000);
                    }
                    if (cfg.runVmWatchdog && !_stopEvent.WaitOne(0))
                    {
                        RunScriptSync("Watchdog-VMs.ps1", new string[0], 120000);
                    }
                    if (cfg.runDockerWatchdog && !_stopEvent.WaitOne(0))
                    {
                        RunScriptSync("Watchdog-Docker.ps1", new string[0], 120000);
                    }
                    if (cfg.runScheduledBackup && !_stopEvent.WaitOne(0))
                    {
                        CheckAndTriggerScheduledBackup();
                    }

                    WriteStatus("running", _lastMessage);

                    if (_stopEvent.WaitOne(60000)) break;
                }
            }
            catch (Exception ex)
            {
                WriteLog("FATAL WorkerLoop error: " + ex.Message);
                WriteStatus("error", ex.Message);
            }
        }

        private void EnsureWslKeepAlive(ServiceConfig cfg)
        {
            lock (_wslLock)
            {
                if (_wslKeepAlive != null)
                {
                    try
                    {
                        if (!_wslKeepAlive.HasExited) return;
                    }
                    catch { }
                    try { _wslKeepAlive.Dispose(); } catch { }
                    _wslKeepAlive = null;
                }

                string wslExe = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "wsl.exe");
                if (!File.Exists(wslExe)) wslExe = "wsl.exe";

                var argList = new List<string>();
                if (!string.IsNullOrEmpty(cfg.wslDistro))
                {
                    argList.Add("-d");
                    argList.Add(cfg.wslDistro.Trim());
                }
                argList.Add("-u");
                argList.Add("root");
                argList.Add("sleep");
                argList.Add("infinity");

                try
                {
                    var psi = new ProcessStartInfo
                    {
                        FileName = wslExe,
                        Arguments = JoinArgs(argList),
                        UseShellExecute = false,
                        CreateNoWindow = true,
                        WindowStyle = ProcessWindowStyle.Hidden
                    };
                    _wslKeepAlive = Process.Start(psi);
                    WriteLog("Started WSL2 keep-alive: " + wslExe + " " + psi.Arguments + " (pid=" + (_wslKeepAlive != null ? _wslKeepAlive.Id.ToString() : "?") + ")");
                }
                catch (Exception ex)
                {
                    WriteLog("Failed to start WSL2 keep-alive: " + ex.Message);
                }
            }
        }

        private void StopWslKeepAlive()
        {
            lock (_wslLock)
            {
                if (_wslKeepAlive != null)
                {
                    try
                    {
                        if (!_wslKeepAlive.HasExited) _wslKeepAlive.Kill();
                    }
                    catch { }
                    try { _wslKeepAlive.Dispose(); } catch { }
                    _wslKeepAlive = null;
                    WriteLog("Stopped WSL2 keep-alive process.");
                }
            }
        }

        private void CheckAndTriggerScheduledBackup()
        {
            try
            {
                string bPath = Path.Combine(_scriptsDir, "backup-vms.json");
                if (!File.Exists(bPath)) return;

                string raw = File.ReadAllText(bPath, Encoding.UTF8).TrimStart('\uFEFF');
                var ser = new JavaScriptSerializer();
                var root = ser.DeserializeObject(raw) as Dictionary<string, object>;
                if (root == null || !root.ContainsKey("schedule")) return;
                var sc = root["schedule"] as Dictionary<string, object>;
                if (sc == null) return;

                string timeStr = sc.ContainsKey("time") && sc["time"] != null ? sc["time"].ToString().Trim() : "01:00";
                DateTime now = DateTime.Now;
                string todayKey = now.ToString("yyyy-MM-dd");
                if (_lastScheduledRunDate == todayKey) return;

                string nowDay = now.DayOfWeek.ToString();
                bool dayMatch = false;
                if (sc.ContainsKey("days") && sc["days"] is object[])
                {
                    foreach (object d in (object[])sc["days"])
                    {
                        if (d != null && string.Equals(d.ToString().Trim(), nowDay, StringComparison.OrdinalIgnoreCase))
                        {
                            dayMatch = true;
                            break;
                        }
                    }
                }
                if (!dayMatch) return;

                string[] hm = timeStr.Split(':');
                int hh, mm;
                if (hm.Length != 2 || !int.TryParse(hm[0], out hh) || !int.TryParse(hm[1], out mm)) return;

                // Trigger if current minute matches scheduled HH:mm (or within 2-minute window after HH:mm)
                int schedMin = hh * 60 + mm;
                int curMin = now.Hour * 60 + now.Minute;
                if (curMin >= schedMin && curMin <= schedMin + 2)
                {
                    _lastScheduledRunDate = todayKey;
                    SaveLastScheduleState();
                    WriteLog("Triggering scheduled backup (" + nowDay + " " + timeStr + ")...");
                    _lastMessage = "Запущен плановый бэкап (" + timeStr + ")";
                    StartScriptAsync("Backup-VMs.ps1", new string[0], "ScheduledBackup");
                }
            }
            catch (Exception ex)
            {
                WriteLog("Schedule check error: " + ex.Message);
            }
        }

        private void LoadLastScheduleState()
        {
            try
            {
                string stPath = Path.Combine(_scriptsDir, "service-state.json");
                if (!File.Exists(stPath)) return;
                var ser = new JavaScriptSerializer();
                var d = ser.DeserializeObject(File.ReadAllText(stPath, Encoding.UTF8).TrimStart('\uFEFF')) as Dictionary<string, object>;
                if (d != null && d.ContainsKey("lastScheduledRunDate") && d["lastScheduledRunDate"] != null)
                {
                    _lastScheduledRunDate = d["lastScheduledRunDate"].ToString();
                }
            }
            catch { }
        }

        private void SaveLastScheduleState()
        {
            try
            {
                string stPath = Path.Combine(_scriptsDir, "service-state.json");
                var ser = new JavaScriptSerializer();
                var d = new Dictionary<string, object>();
                d["lastScheduledRunDate"] = _lastScheduledRunDate;
                WriteAtomicUtf8(stPath, ser.Serialize(d));
            }
            catch { }
        }

        private void ReadDockerBootState()
        {
            try
            {
                string dp = Path.Combine(_scriptsDir, "service-docker-state.json");
                if (!File.Exists(dp)) return;
                var ser = new JavaScriptSerializer();
                var d = ser.DeserializeObject(File.ReadAllText(dp, Encoding.UTF8).TrimStart('\uFEFF')) as Dictionary<string, object>;
                if (d != null && d.ContainsKey("state") && d["state"] != null)
                {
                    _dockerState = d["state"].ToString();
                    if (d.ContainsKey("message") && d["message"] != null && string.IsNullOrEmpty(_lastMessage))
                    {
                        _lastMessage = d["message"].ToString();
                    }
                }
            }
            catch { }
        }

        private void StartScriptAsync(string scriptName, string[] extraArgs, string label)
        {
            string fullPath = Path.Combine(_scriptsDir, scriptName);
            if (!File.Exists(fullPath))
            {
                WriteLog("Skip missing script (" + label + "): " + fullPath);
                return;
            }
            var t = new Thread(delegate()
            {
                WriteLog("Starting async script [" + label + "]: " + scriptName);
                int rc = RunScriptSync(scriptName, extraArgs, 600000);
                WriteLog("Finished async script [" + label + "]: " + scriptName + " (exit=" + rc + ")");
            });
            t.IsBackground = true;
            t.Start();
        }

        private int RunScriptSync(string scriptName, string[] extraArgs, int timeoutMs)
        {
            string fullPath = Path.Combine(_scriptsDir, scriptName);
            if (!File.Exists(fullPath)) return -1;

            string psExe = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.System),
                @"WindowsPowerShell\v1.0\powershell.exe"
            );
            if (!File.Exists(psExe)) psExe = "powershell.exe";

            var args = new List<string>
            {
                "-NoProfile",
                "-NonInteractive",
                "-WindowStyle", "Hidden",
                "-ExecutionPolicy", "Bypass",
                "-File", fullPath
            };
            if (extraArgs != null) args.AddRange(extraArgs);

            try
            {
                var psi = new ProcessStartInfo
                {
                    FileName = psExe,
                    Arguments = JoinArgs(args),
                    WorkingDirectory = _scriptsDir,
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    WindowStyle = ProcessWindowStyle.Hidden
                };
                using (Process p = Process.Start(psi))
                {
                    if (p == null) return -1;
                    int waited = 0;
                    while (!p.WaitForExit(1000))
                    {
                        waited += 1000;
                        if (_stopEvent.WaitOne(0) || waited >= timeoutMs)
                        {
                            try { if (!p.HasExited) p.Kill(); } catch { }
                            return -2;
                        }
                    }
                    return p.ExitCode;
                }
            }
            catch (Exception ex)
            {
                WriteLog("Error running " + scriptName + ": " + ex.Message);
                return -3;
            }
        }

        private void WriteStatus(string state, string message)
        {
            try
            {
                var ser = new JavaScriptSerializer();
                var d = new Dictionary<string, object>();
                d["state"] = state;
                d["user"] = GetCurrentUserName();
                d["sessionId"] = Process.GetCurrentProcess().SessionId;
                d["pid"] = Process.GetCurrentProcess().Id;
                d["startedAt"] = _startedAtUtc.ToString("o");
                d["lastTick"] = DateTime.UtcNow.ToString("o");
                d["dockerState"] = _dockerState;
                d["message"] = message ?? "";
                string outPath = Path.Combine(_scriptsDir, "service-status.json");
                WriteAtomicUtf8(outPath, ser.Serialize(d));
            }
            catch { }
        }

        private void WriteLog(string msg)
        {
            try
            {
                string logPath = Path.Combine(_scriptsDir, "BackupManagerService.log");
                if (File.Exists(logPath) && new FileInfo(logPath).Length > 2 * 1024 * 1024)
                {
                    string oldPath = logPath + ".old";
                    if (File.Exists(oldPath)) File.Delete(oldPath);
                    File.Move(logPath, oldPath);
                }
                string line = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + msg + Environment.NewLine;
                File.AppendAllText(logPath, line, new UTF8Encoding(false));
            }
            catch { }
        }

        private static void WriteAtomicUtf8(string path, string content)
        {
            string tmp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                File.WriteAllText(tmp, content, new UTF8Encoding(false));
                if (File.Exists(path))
                {
                    try { File.Replace(tmp, path, null); }
                    catch { File.Copy(tmp, path, true); }
                }
                else
                {
                    File.Move(tmp, path);
                }
            }
            finally
            {
                if (File.Exists(tmp))
                {
                    try { File.Delete(tmp); } catch { }
                }
            }
        }

        private static string GetCurrentUserName()
        {
            try
            {
                WindowsIdentity id = WindowsIdentity.GetCurrent();
                if (id != null && !string.IsNullOrEmpty(id.Name)) return id.Name;
            }
            catch { }
            return Environment.UserDomainName + "\\" + Environment.UserName;
        }

        public static ServiceConfig LoadConfig(string scriptsDir)
        {
            var cfg = new ServiceConfig();
            string[] names = new[] { "service-config.example.json", "service-config.json" };
            var ser = new JavaScriptSerializer();
            foreach (string fn in names)
            {
                string p = Path.Combine(scriptsDir, fn);
                if (!File.Exists(p)) continue;
                try
                {
                    string raw = File.ReadAllText(p, Encoding.UTF8).TrimStart('\uFEFF');
                    var d = ser.DeserializeObject(raw) as Dictionary<string, object>;
                    if (d == null) continue;
                    if (d.ContainsKey("runAsMode") && d["runAsMode"] != null) cfg.runAsMode = d["runAsMode"].ToString();
                    if (d.ContainsKey("runAsUser") && d["runAsUser"] != null) cfg.runAsUser = d["runAsUser"].ToString();
                    if (d.ContainsKey("startType") && d["startType"] != null) cfg.startType = d["startType"].ToString();
                    if (d.ContainsKey("bootDelaySec") && d["bootDelaySec"] != null) cfg.bootDelaySec = Convert.ToInt32(d["bootDelaySec"]);
                    if (d.ContainsKey("dockerMode") && d["dockerMode"] != null) cfg.dockerMode = d["dockerMode"].ToString();
                    if (d.ContainsKey("dockerDesktopPath") && d["dockerDesktopPath"] != null) cfg.dockerDesktopPath = d["dockerDesktopPath"].ToString();
                    if (d.ContainsKey("wslDistro") && d["wslDistro"] != null) cfg.wslDistro = d["wslDistro"].ToString();
                    if (d.ContainsKey("dockerStartTimeoutSec") && d["dockerStartTimeoutSec"] != null) cfg.dockerStartTimeoutSec = Convert.ToInt32(d["dockerStartTimeoutSec"]);
                    if (d.ContainsKey("sendDockerBootReport") && d["sendDockerBootReport"] != null) cfg.sendDockerBootReport = Convert.ToBoolean(d["sendDockerBootReport"]);
                    if (d.ContainsKey("autostartVMs") && d["autostartVMs"] != null) cfg.autostartVMs = Convert.ToBoolean(d["autostartVMs"]);
                    if (d.ContainsKey("vmSessionMode") && d["vmSessionMode"] != null) cfg.vmSessionMode = d["vmSessionMode"].ToString();
                    if (d.ContainsKey("runUpsMonitor") && d["runUpsMonitor"] != null) cfg.runUpsMonitor = Convert.ToBoolean(d["runUpsMonitor"]);
                    if (d.ContainsKey("runVmWatchdog") && d["runVmWatchdog"] != null) cfg.runVmWatchdog = Convert.ToBoolean(d["runVmWatchdog"]);
                    if (d.ContainsKey("runDockerWatchdog") && d["runDockerWatchdog"] != null) cfg.runDockerWatchdog = Convert.ToBoolean(d["runDockerWatchdog"]);
                    if (d.ContainsKey("runScheduledBackup") && d["runScheduledBackup"] != null) cfg.runScheduledBackup = Convert.ToBoolean(d["runScheduledBackup"]);
                    if (d.ContainsKey("autoStartContainers") && d["autoStartContainers"] is object[])
                    {
                        var list = new List<string>();
                        foreach (object item in (object[])d["autoStartContainers"])
                        {
                            if (item != null && !string.IsNullOrEmpty(item.ToString().Trim()))
                            {
                                list.Add(item.ToString().Trim());
                            }
                        }
                        cfg.autoStartContainers = list.ToArray();
                    }
                }
                catch { }
            }
            return cfg;
        }

        public static string ResolveScriptsDir(string overrideDir)
        {
            if (!string.IsNullOrEmpty(overrideDir) && Directory.Exists(overrideDir))
            {
                return Path.GetFullPath(overrideDir);
            }
            string exeDir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
            DirectoryInfo parentDir = Directory.GetParent(exeDir);
            string[] cands = new[]
            {
                Path.Combine(exeDir, "Scripts"),
                exeDir,
                parentDir != null ? Path.Combine(parentDir.FullName, "Scripts") : ""
            };
            foreach (string c in cands)
            {
                if (!string.IsNullOrEmpty(c) && File.Exists(Path.Combine(c, "VM-Common.ps1")))
                {
                    return c;
                }
            }
            return exeDir;
        }

        private static string JoinArgs(IEnumerable<string> items)
        {
            var quoted = new List<string>();
            foreach (string item in items)
            {
                if (string.IsNullOrEmpty(item))
                {
                    quoted.Add("\"\"");
                }
                else if (item.IndexOfAny(new[] { ' ', '\t', '"' }) >= 0)
                {
                    string escaped = Regex.Replace(item, @"(\\*)" + "\"", "$1$1\\\"");
                    escaped = Regex.Replace(escaped, @"(\\+)$", "$1$1");
                    quoted.Add("\"" + escaped + "\"");
                }
                else
                {
                    quoted.Add(item);
                }
            }
            return string.Join(" ", quoted.ToArray());
        }

        public static int Run(string[] args)
        {
            bool consoleMode = false;
            bool testConfig = false;
            bool serviceMode = false;
            string customDir = "";
            string outFile = "";

            if (args != null)
            {
                for (int i = 0; i < args.Length; i++)
                {
                    string a = args[i];
                    if (string.Equals(a, "--console", StringComparison.OrdinalIgnoreCase)) consoleMode = true;
                    else if (string.Equals(a, "--test-config", StringComparison.OrdinalIgnoreCase)) testConfig = true;
                    else if (string.Equals(a, "--service", StringComparison.OrdinalIgnoreCase)) serviceMode = true;
                    else if (string.Equals(a, "--scripts-dir", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                    {
                        customDir = args[++i];
                    }
                    else if (string.Equals(a, "--out", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                    {
                        outFile = args[++i];
                    }
                }
            }

            string scriptsDir = ResolveScriptsDir(customDir);
            if (testConfig)
            {
                ServiceConfig cfg = LoadConfig(scriptsDir);
                var ser = new JavaScriptSerializer();
                var outObj = new Dictionary<string, object>();
                outObj["ok"] = true;
                outObj["scriptsDir"] = scriptsDir;
                outObj["dockerMode"] = cfg.dockerMode;
                outObj["vmSessionMode"] = cfg.vmSessionMode;
                outObj["bootDelaySec"] = cfg.bootDelaySec;
                outObj["runUpsMonitor"] = cfg.runUpsMonitor;
                outObj["runVmWatchdog"] = cfg.runVmWatchdog;
                outObj["runDockerWatchdog"] = cfg.runDockerWatchdog;
                outObj["runScheduledBackup"] = cfg.runScheduledBackup;
                string json = ser.Serialize(outObj);
                if (!string.IsNullOrEmpty(outFile))
                {
                    File.WriteAllText(outFile, json, new UTF8Encoding(false));
                }
                Console.WriteLine(json);
                return 0;
            }

            var svc = new BackupManagerSvc(scriptsDir);
            if (consoleMode || (!serviceMode && Environment.UserInteractive))
            {
                svc.StartConsole();
                return 0;
            }

            ServiceBase.Run(svc);
            return 0;
        }
    }
}
