using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace BackupManagerLauncher
{
    internal sealed class SplashForm : Form
    {
        private readonly EventWaitHandle _readyEvent;
        private readonly Process _childProc;
        private readonly System.Windows.Forms.Timer _pollTimer;
        private readonly DateTime _startedUtc;
        private readonly Label _lblSub;
        private int _tickCount;

        public bool ChildExitedEarly { get; private set; }
        public int ChildExitCode { get; private set; }
        public bool ReadySignaled { get; private set; }

        public SplashForm(EventWaitHandle readyEvent, Process childProc)
        {
            _readyEvent = readyEvent;
            _childProc = childProc;
            _startedUtc = DateTime.UtcNow;
            ChildExitedEarly = false;
            ChildExitCode = 0;
            ReadySignaled = false;

            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.CenterScreen;
            ShowInTaskbar = true;
            TopMost = true;
            Text = "Backup Manager — Запуск...";
            ClientSize = new Size(420, 154);
            BackColor = Color.White;
            DoubleBuffered = true;

            try
            {
                Icon exeIcon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
                if (exeIcon != null) Icon = exeIcon;
                Image logoImg = LoadSplashLogo();
                if (logoImg == null && exeIcon != null) logoImg = exeIcon.ToBitmap();
                if (logoImg != null)
                {
                    var pb = new PictureBox
                    {
                        Image = logoImg,
                        SizeMode = PictureBoxSizeMode.Zoom,
                        Location = new Point(22, 26),
                        Size = new Size(48, 48)
                    };
                    Controls.Add(pb);
                }
            }
            catch { }

            var lblTitle = new Label
            {
                Text = "Backup Manager",
                Font = new Font("Segoe UI Semibold", 14.5f, FontStyle.Bold),
                ForeColor = Color.FromArgb(26, 36, 51),
                Location = new Point(84, 24),
                AutoSize = true
            };
            _lblSub = new Label
            {
                Text = "Запуск интерфейса и загрузка модулей...",
                Font = new Font("Segoe UI", 9.5f),
                ForeColor = Color.FromArgb(96, 112, 134),
                Location = new Point(86, 56),
                Size = new Size(312, 22)
            };

            var bar = new ProgressBar
            {
                Style = ProgressBarStyle.Marquee,
                MarqueeAnimationSpeed = 28,
                Location = new Point(24, 98),
                Size = new Size(372, 12)
            };

            var lblHint = new Label
            {
                Text = "Docker Desktop · VMware Workstation · USB ИБП",
                Font = new Font("Segoe UI", 8.2f),
                ForeColor = Color.FromArgb(130, 146, 168),
                Location = new Point(24, 120),
                AutoSize = true
            };

            Controls.Add(lblTitle);
            Controls.Add(_lblSub);
            Controls.Add(bar);
            Controls.Add(lblHint);

            Paint += delegate(object s, PaintEventArgs e)
            {
                using (var pen = new Pen(Color.FromArgb(180, 198, 220), 1))
                {
                    e.Graphics.DrawRectangle(pen, 0, 0, ClientSize.Width - 1, ClientSize.Height - 1);
                }
                using (var brush = new SolidBrush(Color.FromArgb(15, 108, 189)))
                {
                    e.Graphics.FillRectangle(brush, 0, 0, ClientSize.Width, 4);
                }
            };

            _pollTimer = new System.Windows.Forms.Timer();
            _pollTimer.Interval = 80;
            _pollTimer.Tick += OnPollTick;
            _pollTimer.Start();
        }

        private static Image LoadSplashLogo()
        {
            try
            {
                string exeDir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
                DirectoryInfo parentDir = Directory.GetParent(exeDir);
                string[] cands = new[]
                {
                    Path.Combine(exeDir, "BackupManager.png"),
                    Path.Combine(exeDir, "Scripts", "BackupManager.png"),
                    Path.Combine(exeDir, "assets", "icon.png"),
                    parentDir != null ? Path.Combine(parentDir.FullName, "assets", "icon.png") : ""
                };
                foreach (string p in cands)
                {
                    if (!string.IsNullOrEmpty(p) && File.Exists(p))
                    {
                        byte[] data = File.ReadAllBytes(p);
                        using (var ms = new MemoryStream(data))
                        using (var img = Image.FromStream(ms))
                        {
                            return new Bitmap(img);
                        }
                    }
                }
            }
            catch { }
            return null;
        }

        private void OnPollTick(object sender, EventArgs e)
        {
            _tickCount++;
            if (_tickCount == 15) _lblSub.Text = "Инициализация PowerShell и настроек...";
            else if (_tickCount == 45) _lblSub.Text = "Подготовка главного окна...";

            bool done = false;
            try
            {
                if (_readyEvent != null && _readyEvent.WaitOne(0))
                {
                    ReadySignaled = true;
                    done = true;
                }
            }
            catch { }

            if (!done && _childProc != null)
            {
                try
                {
                    _childProc.Refresh();
                    if (_childProc.HasExited)
                    {
                        ChildExitedEarly = true;
                        ChildExitCode = _childProc.ExitCode;
                        done = true;
                    }
                    else if (_childProc.MainWindowHandle != IntPtr.Zero)
                    {
                        // Совместимость со старыми версиями Backup-Settings.ps1 (без BM_SPLASH_EVENT),
                        // но игнорируем временную PS-заставку «Backup Manager — Запуск...»
                        string title = _childProc.MainWindowTitle ?? "";
                        if (title.IndexOf("Запуск", StringComparison.OrdinalIgnoreCase) < 0)
                        {
                            ReadySignaled = true;
                            done = true;
                        }
                    }
                }
                catch { done = true; }
            }

            if (!done && (DateTime.UtcNow - _startedUtc).TotalSeconds > 35)
            {
                done = true;
            }

            if (done)
            {
                _pollTimer.Stop();
                Close();
            }
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing && _pollTimer != null)
            {
                _pollTimer.Stop();
                _pollTimer.Dispose();
            }
            base.Dispose(disposing);
        }
    }

    internal static class Program
    {
        [STAThread]
        private static int Main(string[] args)
        {
            // Режим службы Windows (единый BackupManager.exe для GUI и службы)
            if (args != null)
            {
                foreach (string a in args)
                {
                    if (string.Equals(a, "--service", StringComparison.OrdinalIgnoreCase) ||
                        string.Equals(a, "--console", StringComparison.OrdinalIgnoreCase) ||
                        string.Equals(a, "--test-config", StringComparison.OrdinalIgnoreCase))
                    {
                        return BackupManagerService.BackupManagerSvc.Run(args);
                    }
                }
            }

            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);

            bool smokeMode = false;
            if (args != null)
            {
                foreach (string a in args)
                {
                    if (string.Equals(a, "-SmokeTest", StringComparison.OrdinalIgnoreCase)) smokeMode = true;
                }
            }

            try
            {
                string exeDir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
                DirectoryInfo parentDir = Directory.GetParent(exeDir);
                string regScripts = "";
                string regInstall = "";
                try
                {
                    using (RegistryKey rk = Registry.CurrentUser.OpenSubKey(@"Software\BackupManager"))
                    {
                        if (rk != null)
                        {
                            regScripts = rk.GetValue("ScriptsDir") as string ?? "";
                            regInstall = rk.GetValue("InstallDir") as string ?? "";
                        }
                    }
                }
                catch { }
                string[] candidates = new[]
                {
                    Path.Combine(exeDir, "Backup-Settings.ps1"),
                    Path.Combine(exeDir, "Scripts", "Backup-Settings.ps1"),
                    parentDir != null ? Path.Combine(parentDir.FullName, "Scripts", "Backup-Settings.ps1") : "",
                    !string.IsNullOrEmpty(regScripts) ? Path.Combine(regScripts, "Backup-Settings.ps1") : "",
                    !string.IsNullOrEmpty(regInstall) ? Path.Combine(regInstall, "Scripts", "Backup-Settings.ps1") : "",
                    Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Scripts", "Backup-Settings.ps1")
                };

                string scriptPath = null;
                foreach (string c in candidates)
                {
                    if (!string.IsNullOrEmpty(c) && File.Exists(c))
                    {
                        scriptPath = c;
                        break;
                    }
                }

                if (scriptPath == null)
                {
                    if (!smokeMode)
                    {
                        MessageBox.Show(
                            "Не найден файл Backup-Settings.ps1.\n\nПоместите BackupManager.exe в папку проекта или в каталог Scripts.",
                            "Backup Manager",
                            MessageBoxButtons.OK,
                            MessageBoxIcon.Error
                        );
                    }
                    return 1;
                }

                string psExe = Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.System),
                    @"WindowsPowerShell\v1.0\powershell.exe"
                );
                if (!File.Exists(psExe)) psExe = "powershell.exe";

                string eventName = "Local\\BackupManager-Splash-" + Guid.NewGuid().ToString("N");
                using (var readyEvent = new EventWaitHandle(false, EventResetMode.ManualReset, eventName))
                {
                    // Передаём BM_SPLASH_EVENT через переменную окружения (100% совместимо с любыми версиями Backup-Settings.ps1!)
                    var argList = new List<string>
                    {
                        "-NoProfile",
                        "-STA",
                        "-WindowStyle", "Hidden",
                        "-ExecutionPolicy", "Bypass",
                        "-File", scriptPath
                    };
                    if (args != null && args.Length > 0)
                    {
                        argList.AddRange(args);
                    }

                    var psi = new ProcessStartInfo
                    {
                        FileName = psExe,
                        Arguments = JoinArgs(argList),
                        WorkingDirectory = Path.GetDirectoryName(scriptPath),
                        UseShellExecute = false,
                        CreateNoWindow = true,
                        WindowStyle = ProcessWindowStyle.Hidden,
                        RedirectStandardError = true,
                        RedirectStandardOutput = true,
                        StandardErrorEncoding = Encoding.UTF8,
                        StandardOutputEncoding = Encoding.UTF8
                    };
                    psi.EnvironmentVariables["BM_SPLASH_EVENT"] = eventName;

                    var errBuf = new StringBuilder();
                    var outBuf = new StringBuilder();
                    using (Process proc = new Process())
                    {
                        proc.StartInfo = psi;
                        proc.ErrorDataReceived += delegate(object s, DataReceivedEventArgs ev)
                        {
                            if (!string.IsNullOrEmpty(ev.Data))
                            {
                                lock (errBuf)
                                {
                                    if (errBuf.Length < 4000) errBuf.AppendLine(ev.Data);
                                }
                            }
                        };
                        proc.OutputDataReceived += delegate(object s, DataReceivedEventArgs ev)
                        {
                            if (!string.IsNullOrEmpty(ev.Data))
                            {
                                lock (outBuf)
                                {
                                    if (outBuf.Length < 2000) outBuf.AppendLine(ev.Data);
                                }
                            }
                        };
                        proc.Start();
                        proc.BeginErrorReadLine();
                        proc.BeginOutputReadLine();

                        bool earlyExit = false;
                        bool readySig = false;
                        int exitCode = 0;
                        using (var splash = new SplashForm(readyEvent, proc))
                        {
                            Application.Run(splash);
                            earlyExit = splash.ChildExitedEarly;
                            readySig = splash.ReadySignaled;
                            exitCode = splash.ChildExitCode;
                        }

                        if (smokeMode)
                        {
                            proc.WaitForExit(20000);
                            if (!proc.HasExited)
                            {
                                try { proc.Kill(); } catch { }
                                return 2;
                            }
                            return proc.ExitCode;
                        }

                        // В PowerShell 5.1 параметр -File часто возвращает ExitCode = 0 даже при необработанном исключении,
                        // поэтому реагируем на любой ранний выход процесса до появления главного окна!
                        if (earlyExit && !readySig)
                        {
                            try { proc.WaitForExit(500); } catch { }
                            string errTxt;
                            string outTxt;
                            lock (errBuf) { errTxt = errBuf.ToString().Trim(); }
                            lock (outBuf) { outTxt = outBuf.ToString().Trim(); }
                            string combined = !string.IsNullOrEmpty(errTxt) ? errTxt : outTxt;
                            string scriptDir = Path.GetDirectoryName(scriptPath);
                            string logPath = Path.Combine(scriptDir, "BackupManager-launcher.log");
                            string psErrLog = Path.Combine(scriptDir, "Backup-Settings-error.log");
                            try
                            {
                                File.AppendAllText(
                                    logPath,
                                    DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  Script=" + scriptPath + "  ExitCode=" + exitCode + Environment.NewLine + combined + Environment.NewLine,
                                    new UTF8Encoding(false)
                                );
                            }
                            catch { }

                            // Если Backup-Settings.ps1 уже сам показал MessageBox (и записал свежий error.log), не дублируем окно
                            bool psAlreadyShowed = false;
                            try
                            {
                                if (exitCode != 0 && File.Exists(psErrLog) && (DateTime.Now - File.GetLastWriteTime(psErrLog)).TotalSeconds < 10)
                                {
                                    psAlreadyShowed = true;
                                }
                            }
                            catch { }

                            if (!psAlreadyShowed)
                            {
                                string msg = "Не удалось открыть окно Backup Manager (код " + exitCode + ").";
                                if (!string.IsNullOrEmpty(combined))
                                {
                                    msg += "\n\n" + combined;
                                }
                                else
                                {
                                    msg += "\n\nПроцесс PowerShell завершился до появления главного окна. Если вы обновлялись вручную, запустите BackupManager-Setup.exe для полного обновления всех файлов.";
                                }
                                msg += "\n\nСкрипт: " + scriptPath + "\nЖурнал: " + logPath;
                                MessageBox.Show(msg, "Backup Manager — Ошибка запуска", MessageBoxButtons.OK, MessageBoxIcon.Error);
                            }
                            return exitCode != 0 ? exitCode : 1;
                        }

                        try { proc.CancelErrorRead(); } catch { }
                        try { proc.CancelOutputRead(); } catch { }
                    }
                }
                return 0;
            }
            catch (Exception ex)
            {
                if (!smokeMode)
                {
                    MessageBox.Show(
                        "Не удалось запустить Backup Manager:\n" + ex.Message,
                        "Backup Manager — Ошибка",
                        MessageBoxButtons.OK,
                        MessageBoxIcon.Error
                    );
                }
                return 1;
            }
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
    }
}
