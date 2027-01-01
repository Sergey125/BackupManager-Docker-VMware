@echo off
rem Winpower: запуск перед завершением работы — штатное выключение ВМ и Docker
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0UPS-PreShutdown.ps1"
