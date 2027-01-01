using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Text.RegularExpressions;
using System.Windows.Forms;

namespace BackupManagerLauncher
{
    internal static class Program
    {
        [STAThread]
        private static int Main(string[] args)
        {
            try
            {
                string exeDir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
                DirectoryInfo parentDir = Directory.GetParent(exeDir);
                string[] candidates = new[]
                {
                    Path.Combine(exeDir, "Backup-Settings.ps1"),
                    Path.Combine(exeDir, "Scripts", "Backup-Settings.ps1"),
                    parentDir != null ? Path.Combine(parentDir.FullName, "Scripts", "Backup-Settings.ps1") : "",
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
                    MessageBox.Show(
                        "Не найден файл Backup-Settings.ps1.\n\nПоместите BackupManager.exe в папку проекта или в каталог Scripts.",
                        "Backup Manager",
                        MessageBoxButtons.OK,
                        MessageBoxIcon.Error
                    );
                    return 1;
                }

                string psExe = Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.System),
                    @"WindowsPowerShell\v1.0\powershell.exe"
                );
                if (!File.Exists(psExe)) psExe = "powershell.exe";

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
                    WindowStyle = ProcessWindowStyle.Hidden
                };

                using (Process.Start(psi)) { }
                return 0;
            }
            catch (Exception ex)
            {
                MessageBox.Show(
                    "Не удалось запустить Backup Manager:\n" + ex.Message,
                    "Backup Manager — Ошибка",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Error
                );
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
