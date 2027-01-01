' Скрытый запуск сторожа контейнеров Docker (Watchdog-Docker.ps1) без окна консоли.
Option Explicit
Dim shell, fso, scriptDir, code
Set fso = CreateObject("Scripting.FileSystemObject")
scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
Set shell = CreateObject("WScript.Shell")
code = shell.Run("""C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"" -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File """ & scriptDir & "\Watchdog-Docker.ps1""", 0, True)
WScript.Quit code
