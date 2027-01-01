# Журнал изменений (Changelog)

Формат основан на [Keep a Changelog](https://keepachangelog.com/ru/1.1.0/), проект использует [Semantic Versioning](https://semver.org/lang/ru/).

## [2.2.0] - 2027-01-01

### Добавлено
- **Единый графический установщик `BackupManager-Setup.exe` (`Launcher/BackupManagerSetup.cs`):**
  - Один самодостаточный `.exe` со всеми файлами релиза внутри — без ручной распаковки архивов и риска рассинхронизации `.exe` и `.ps1`.
  - **Автоматический режим «Обновить» / «Установить»:** сам ищет существующую установку (реестр Windows `HKCU\Software\BackupManager`, ярлык рабочего стола, `%USERPROFILE%\Scripts`, `C:\BackupManager`, `%LOCALAPPDATA%\BackupManager`). Если находит старую версию — показывает текущую и новую версию, сохраняет все пользовательские конфиги/пароли/расписание, создаёт снимок `Scripts\_backups\` и меняет кнопку на **«Обновить»**; если программы нет — предлагает папку установки и кнопку **«Установить»** (переключается в реальном времени при смене папки через «Обзор...»).
  - Поддержка как стандартной структуры (`<Папка>\Scripts\`), так и плоской legacy-папки (`%USERPROFILE%\Scripts\`), создание ярлыков на рабочем столе и в меню «Пуск», а также корректная остановка/перезапуск службы Windows на время обновления.
- **Автотесты установщика (`tests/Test-Setup.ps1`):** сквозная проверка режимов «Установить», «Обновить» (с байт-в-байт проверкой сохранности пользовательских конфигов и снимка), плоской legacy-папки и запуска установленного `BackupManager.exe -SmokeTest` в GitHub Actions на `windows-latest`.

### Изменено и исправлено
- **Один универсальный `BackupManager.exe` (вместо двух `.exe`):** служба Windows объединена с GUI-лаунчером (`BackupManager.exe` открывает интерфейс при обычном запуске и работает как служба Windows при запуске с `--service`). Отдельный `BackupManagerService.exe` больше не нужен и автоматически убирается при обновлении.
- **Автосинхронизация `BackupManager.exe` при обновлении из программы (`Scripts/Update-BackupManager.ps1`):** нажатие «Обновить программу» в GUI теперь автоматически пересобирает `BackupManager.exe` после обновления скриптов, исключая рассинхронизацию версий EXE и `.ps1`.
- **Фирменный значок Telegram в боковом меню (`Scripts/Backup-Settings.ps1`):** вместо символа самолёта `✈` отображается чёткий векторный синий значок Telegram с белым бумажным самолётиком.
- **Усиленная диагностика запуска (`Launcher/BackupManagerLauncher.cs`, `Scripts/Backup-Settings.ps1`, `Scripts/Build-Exe.ps1`):**
  - Лаунчер перехватывает ранний выход PowerShell 5.1 даже с кодом возврата `0` (особенность `-File` в PS 5.1), игнорирует временную PS-заставку по заголовку окна и всегда показывает понятное сообщение + лог `BackupManager-launcher.log`.
  - В `Backup-Settings.ps1` добавлен обработчик `Application.ThreadException` и защита `try/catch` в `Refresh-Now`, `Ago`, `Get-LogTail`, `Fill-Retired`.
  - В `Build-Exe.ps1` добавлен флаг `/codepage:65001` для `csc.exe` (гарантированно корректная кириллица на любой локали Windows).

## [2.1.2] - 2027-01-01

### Исправлено (аудит стабильности запуска и совместимости)
- **Launcher/BackupManagerLauncher.cs (критично):** убрана передача `-SplashEvent` аргументом командной строки (вызывавшая падение старых версий `Backup-Settings.ps1` и молчаливое закрытие заставки). Теперь событие передаётся через переменную окружения `BM_SPLASH_EVENT` (100% обратная совместимость + определение `MainWindowHandle`), а `stderr` PowerShell перехватывается с выводом `MessageBox` и записью `BackupManager-launcher.log` при любой ошибке.
- **Scripts/Backup-Settings.ps1:**
  - Добавлен глобальный перехватчик ошибок `trap` с записью стека в `Scripts\Backup-Settings-error.log` и `MessageBox` — окно больше никогда не пропадает молча.
  - Добавлена защита `Clamp-Int` для всех `NumericUpDown` и безопасные значения по умолчанию при отсутствии секций `docker`/`vms` в устаревших JSON-конфигах.
  - Локальная PS-заставка закрывается строго перед `$form.ShowDialog()` (без конфликта модального фокуса); добавлен режим `-SmokeTest`.
- **Scripts/Update-BackupManager.ps1:** `Copy-ProgramFiles` теперь копирует также `Launcher\*.cs`, чтобы `Build-Exe.ps1` / `Install-Service.ps1` после обновления всегда собирали актуальный `BackupManagerService.exe`.
- **Scripts/Config-Portable.ps1:** добавлен `service-config.json` в экспорт, резервирование и импорт профиля `.bmbundle`.
- **Scripts/Backup-VMs.ps1:** корректный чистый выход при пустой очереди (нет включённых ВМ и Docker выключен).
- **Все модули сохранения JSON (`Config-Portable`, `Telegram`, `UPS-Common`, `Update-BackupManager`, `VM-Common`, `Watchdog-Common`, `Watchdog-Docker`):** добавлен fallback `[IO.File]::Copy` вокруг `[IO.File]::Replace` на случай блокировок антивирусом/Defender или SMB.
- **tests/Test-GuiSmoke.ps1 + CI (`windows-latest`):** добавлен реальный сквозной запуск `Backup-Settings.ps1 -SmokeTest` (на обычном и legacy v1.0 конфиге) и `BackupManager.exe -SmokeTest` при каждой сборке.

## [2.1.1] - 2027-01-01

### Добавлено и ускорено
- **Мгновенная заставка при запуске (Splash Screen):** `BackupManager.exe` (`Launcher/BackupManagerLauncher.cs`) показывает фирменное окно загрузки за < 0.15 с до инициализации PowerShell и автоматически закрывает его по системному событию `EventWaitHandle` в момент появления главного окна; при прямом запуске `Backup-Settings.ps1` также выводится лёгкая заставка.
- **Ускорение запуска интерфейса в 5–10 раз (`Scripts/Backup-Settings.ps1` + `Scripts/VM-Common.ps1`):**
  - `Get-DockerVolumesNow` теперь вызывает `docker inspect` **одним пакетным вызовом** для всех контейнеров вместо цикла по каждому контейнеру.
  - Синхронизация ВМ (`Sync-VMLists`), томов и контейнеров Docker, подсчёт размера полного бэкапа (`Get-ChildItem -Recurse`) и уведомление Telegram вынесены в **асинхронный фоновый поток (`[PowerShell]::Create()`)** уже после мгновенного отображения окна; опрос дистрибутивов WSL2 выполняется лениво при открытии раздела «Служба Windows».

### Исправлено
- **Искажённый квадратик вместо логотипа в сайдбаре (баг GDI+ `.NET Framework`):** `Scripts/BackupManager.ico` пересобран по стандарту Windows (32-бит BGRA DIB для 16–128 px + PNG для 256 px), добавлен чёткий `Scripts/BackupManager.png` (128×128), загружаемый через `MemoryStream` (без блокировки файлов при обновлении).
- **Старое окно не закрывалось при перезапуске после обновления/отката/импорта:** добавлен `Restart-BackupManagerUI` (остановка таймеров, запуск `BackupManager.exe` с заставкой, скрытие/закрытие модального окна и гарантированное завершение старого процесса `[Environment]::Exit(0)`).

## [2.1.0] - 2027-01-01

### Исправлено (критический баг Windows PowerShell 5.1)
- **Watchdog-VMs.ps1, Watchdog-Docker.ps1, VM-Common.ps1, Verify-Backups.ps1, UPS-Monitor.ps1:** исправлена ошибка перезаписи существующих JSON-отчётов (`watchdog-health.json`, `watchdog-state.json`, `docker-watchdog-health.json`, `backup-status.json`, `.backup-manifest.json`, `ups-status.json`) на Windows PowerShell 5.1 — передача `$null` в `[IO.File]::Replace($tmp, $path, $null)` приводилась PowerShell 5.1 к пустой строке `""` и вызывала `ArgumentException`. Заменено на `[NullString]::Value` с безопасным fallback на `[IO.File]::Copy`. Добавлен регрессионный автотест повторной перезаписи в `tests/Test-Updater.ps1`.

### Добавлено
- **Нативная служба Windows (`BackupManagerService.exe` — запуск при старте ПК до входа в систему):**
  - Новый C#-сервис `Launcher/BackupManagerService.cs` (собирается автоматически через `Scripts/Build-Exe.ps1` и публикуется в GitHub Release вместе с `BackupManager.exe`).
  - Безопасная установка от указанного пользователя Windows (`Scripts/Install-Service.ps1`, `Scripts/Service-Common.ps1`): пароль запрашивается нативным `Get-Credential` и передаётся напрямую в Win32 `CreateServiceW`/`ChangeServiceConfigW` (**хранится только в Windows SCM / LSA Secrets**, никогда в файлах или аргументах); автоматически выдаётся право `SeServiceLogonRight` и автоперезапуск службы при сбое.
  - **Запуск Docker при старте ПК (`Scripts/Service-DockerBoot.ps1`):** поддержка режимов **Docker Desktop** (в профиле указанного пользователя службы) и **Docker CE в WSL2** (с постоянным keep-alive процессом `wsl.exe` для 100% надёжной headless-работы без входа), автоподъём контейнеров с учётом `container:vpn` и отчёт в Telegram.
  - **Headless / Session 0 поддержка ВМ и ИБП:** в `Start-VMs.ps1` и `VM-Common.ps1` добавлен настраиваемый режим `vmSessionMode` (`auto` / `headless` / `interactive-only`), а `UPS-PreShutdown.ps1` умеет штатно выключать ВМ и Docker напрямую, если `VM-Helper` не запущен (до входа пользователя).
  - Новый раздел **«⚙ Служба Windows»** в `Scripts/Backup-Settings.ps1` + опциональный помощник автоблокировки экрана `Scripts/Install-AutoLock.ps1` (для связки с Microsoft Sysinternals Autologon).

## [2.0.0] - 2027-01-01

### Добавлено
- **Восстановление из бэкапа прямо из GUI (`Scripts/Restore-Backup.ps1` + раздел «Восстановление»):**
  - Восстановление ВМ VMware (с автоостановкой, проверкой места, возвратом внешних `.vmdk` из `_external` и автозапуском), томов Docker (с `.docker-perms` и `.docker-symlinks`) и файлов проектов Docker (включая расшифровку `files.zip.enc`), в исходную или альтернативную папку.
- **Хранение N копий (Retention) отдельно для каждой ВМ и для Docker:**
  - Параметр `keepCopies` (1–30) для каждой ВМ и для Docker в `backup-vms.json` и в интерфейсе.
  - Архивация предыдущих копий в `_versions\yyyy-MM-dd_HH-mm` с автоматической ротацией и поддержкой закрепления «вечных» копий (`.pinned`).
- **Проверка свободного места до старта бэкапа (`GetDiskFreeSpaceExW`):**
  - Работает и для локальных дисков, и для сетевых SMB/UNC-путей NAS. При нехватке места (с учётом задаваемого запаса `minFreeGB`) бэкап останавливается **до** выключения ВМ и Docker.
- **Проверка целостности (`Scripts/Verify-Backups.ps1`):**
  - Автоматическая запись `.backup-manifest.json` (SHA256 для файлов ≤ 256 МБ и быстрый композитный head+mid+tail+size SHA256 для многогигабайтных VMDK), ручная проверка выбранной копии или всех бэкапов с отчётом в Telegram, а также опциональная автопроверка после бэкапа.
- **Расписание и тихие часы (`Scripts/Schedule-Common.ps1`, `Scripts/Apply-BackupSchedule.ps1` + раздел «Расписание»):**
  - Настройка имени, дней недели и времени запуска задачи Планировщика (`BackupManager`) и создание/переустановка задачи прямо из интерфейса.
  - **Тихие часы Telegram** (в т.ч. через полночь `23:00–08:00`): штатные отчёты `✅ OK` доставляются без звука (`disable_notification=true`), а ошибки `❌` и тревоги ИБП `⚡` всегда со звуком.
  - Опциональное окно запрета запуска плановых автобэкапов в дневные/рабочие часы.
- **Опциональное AES-256 шифрование и экспорт/импорт профиля (`Scripts/Config-Portable.ps1` + раздел «Профиль и защита»):**
  - Потоковое шифрование AES-256-CBC + PBKDF2-SHA256 (100 000 итераций) + HMAC-SHA256 (только встроенный .NET 4.x).
  - Экспорт/импорт всей конфигурации (включая пароли NAS и Telegram с автоматическим перешифрованием под DPAPI нового ПК) в единый защищённый файл `.bmbundle`.
  - Опциональное шифрование папки проектов Docker (`files.zip.enc`) с хранением мастер-ключа в DPAPI (`backup-encryption.json`).
- **Сторож контейнеров Docker (`Scripts/Watchdog-Docker.ps1`, `Start-DockerWatchdog.vbs`, `Install-DockerWatchdog.ps1`, `tasks/Docker Container Watchdog.xml` + раздел «Сторож Docker»):**
  - Автоперезапуск упавших отмеченных контейнеров с учётом `container:vpn`, алерты в Telegram при `Restarting` / `Unhealthy` (с антиспамом 30 мин) и автоматическая пауза на время бэкапа и ИБП.
- **Полная настройка из GUI и установщики всех системных задач (`Install-VMWatchdog.ps1`, `Install-DockerReport.ps1`, `Install-VMHelper.ps1`):**
  - Ручное добавление/удаление ВМ (`.vmx`), редактирование папок бэкапа ВМ и внешних `.vmdk`-дисков (`extraFiles`), редактирование исключений Docker (`excludeDirs`) и «вечных» архивов томов (`keepArchives`), кнопка живого обновления списка томов и кнопки установки всех задач Планировщика и автозапуска `VM-Helper` прямо из окна.
- Оформлена открытая лицензия **MIT** (`LICENSE`), включённая в релизный архив и документацию.
- Расширены автотесты `tests/Test-Updater.ps1`: проверка AST всех 28 скриптов, 6 UTF-16LE XML, `GetDiskFreeSpaceExW`, ротации и `.pinned`, SHA256-манифеста и порчи файла, тихих часов через полночь, AES-256/HMAC + `.bmbundle` и конфига сторожа Docker.

## [1.3.0] - 2027-01-01

### Добавлено
- **Рекомендуемые настройки в интерфейсе:** inline-подсказки оптимальных значений и кнопки **«★ Рекомендуемые»** в разделах «ИБП (UPS)» и «Сторож ВМ», а также рекомендации в разделах «Бэкап ВМ» и «Хранилище и NAS».
- **Подробная документация и скриншоты интерфейса:** полностью обновлённый `README.md` с пошаговой инструкцией установки/настройки, таблицей рекомендуемых параметров и 5 превью-скриншотами экранов (`assets/screenshots/`).
- В тест `tests/Test-Updater.ps1` добавлена проверка валидности всех XML-файлов Планировщика (`tasks/*.xml`).

### Исправлено (третий проход аудита)
- **Update-BackupManager.ps1 / update.example.json:** исправлен владелец репозитория по умолчанию на `Sergey125/BackupManager-Docker-VMware`; запись журнала `Write-UpdateLog` теперь использует переданный `$dir`, чтобы тесты не оставляли лог в рабочем каталоге `Scripts\`.
- **Backup-Settings.ps1:** увеличены высоты карточек на экранах «Бэкап сейчас», «Сторож ВМ», «Telegram» и «Обновление» для комфортного отображения без подрезания текста.
- **Backup-Docker.ps1 и VM-Common.ps1:** убраны хардкоды локальных путей пользователя из генерируемой инструкции `КАК ВОССТАНОВИТЬ.txt` и Telegram-предупреждения `Start-VMRobust`; добавлен `-ErrorAction SilentlyContinue` и приведение `[double]` при подсчёте размера томов.
- **VM-Helper.ps1:** добавлен `-Depth 4` в `ConvertTo-Json` для `stopall.done`.
- **Launcher/BackupManagerLauncher.cs:** исправлено экранирование множественных обратных слэшей перед кавычками в `JoinArgs` через регулярное выражение.

## [1.2.0] - 2027-01-01

### Добавлено
- **Автоопределение USB ИБП (UPS) и встроенный мониторинг:**
  - Новый модуль `Scripts/UPS-Common.ps1`: автоматически определяет подключённый по USB ИБП через Windows HID Battery (`Win32_Battery` — статус 220В/батарея, заряд `%`, оставшееся время), USB/HID/COM устройства по VID/PID (APC, CyberPower, Eaton, Ippon/Voltronic/Winpower, Powercom, MegaTec, Tripp Lite, Liebert и др.) и установленные службы ПО ИБП (Winpower, PowerChute, PowerPanel, NUT).
  - Встроенный монитор `Scripts/UPS-Monitor.ps1` + скрытый запуск `Scripts/Start-UPSMonitor.vbs` + установщик `Scripts/Install-UPSMonitor.ps1` + шаблон `tasks/UPS USB Monitor.xml`: шлёт уведомления в Telegram при пропадании и восстановлении 220В, а при достижении порога заряда `%` или лимита минут на батарее запускает `UPS-PreShutdown.ps1` и выключает Windows.
  - Вкладка **«ИБП (UPS)»** в `Scripts/Backup-Settings.ps1`: автоопределение USB ИБП при открытии раздела, выбор режима (`auto` / `usb-builtin` / `external`), настройка порога `%`, времени на батарее, галочек остановки ВМ/Docker/Windows, тест связи без выключения и установка задачи мониторинга.
  - Гибкая конфигурация в `Scripts/ups-config.json` (вне Git; образец — `Scripts/ups-config.example.json`) и поддержка выборочной остановки ВМ/Docker в `UPS-PreShutdown.ps1` и `VM-Helper.ps1`.
- **Современный интерфейс по стандарту Windows 11 (Fluent Design):**
  - Полная переработка `Scripts/Backup-Settings.ps1`: Per-Monitor DPI Awareness (чёткое отображение на 125–200% масштабировании), боковая навигационная панель по группам вместо перегруженных верхних вкладок, белые карточки с тонкой рамкой, плоские акцентные кнопки, брендированная шапка со значком и версией, кнопка создания ярлыка прямо из меню.

### Исправлено (второй проход аудита)
- **Переносимость и автопоиск бинарников:** убраны жёсткие пути и учётные записи пользователя из `UPS-PreShutdown.cmd` (`%~dp0`), `Start-VMHelper.vbs`, `Start-VMWatchdog.vbs`, `Install-VMAutostart.ps1` и `Install-VMBackup.ps1` (последний теперь умеет создавать задачу с нуля, если её ещё нет); добавлен автопоиск `vmrun.exe` и `docker.exe` (`Resolve-VMRunExe`, `Resolve-DockerExe`) во всех скриптах.
- **Ротация журналов:** добавлена автоматическая ротация при превышении 2 МБ (`.log` → `.log.old`) во всех скриптах (`Backup-VMs`, `Backup-Docker`, `VM-Helper`, `Start-VMs`, `Docker-Report`, `UPS-PreShutdown`).
- **Защита монитора ИБП (`UPS-Monitor.ps1`):** повторная проверка через 5 секунд отсекает ложные срабатывания при микропросадке напряжения; сброс устаревшего `onBatterySince` старше `LastBootUpTime` предотвращает мгновенное ложное выключение после перезагрузки.
- **Backup-Docker.ps1:** автоматическое создание целевой папки на локальном/внешнем диске, если она ещё не существует; защита `Save-AutostartConfig` при пустом списке ВМ.

## [1.1.0] - 2027-01-01

### Добавлено
- **Контроль версий и обновление из программы:**
  - Файлы `VERSION`, `Scripts/version.json`, `CHANGELOG.md` и теги Git (`vX.Y.Z`).
  - Скрипт `Scripts/Update-BackupManager.ps1` и вкладка **«Обновление»** в `Scripts/Backup-Settings.ps1`: проверка обновлений, просмотр изменений, безопасная установка из приватного GitHub-репозитория (режим `git` с системными учётными данными или `github-api` с PAT из `Scripts/update.json`), AST-валидация всех `.ps1` до замены, защита пользовательских конфигов и откат в один клик по локальным снимкам `Scripts/_backups/`.
- **Настройки хранилища, NAS и локального буфера (stage):**
  - Вкладка **«Хранилище и NAS»** в `Scripts/Backup-Settings.ps1`: выбор между **NAS (SMB)** (IP, шары ВМ/Docker, логин и пароль) и **локальным/внешним диском**, настройка локальной папки Docker (stage), опционального локального буфера ВМ (`storage.vmStage`) и кнопка проверки доступа + свободного места.
  - Шифрованное хранение пароля NAS через Windows DPAPI в `Scripts/nas-credentials.json` (вне Git; образец — `Scripts/nas-credentials.example.json`) и автоматическое SMB-подключение через Win32 API (`WNetAddConnection2W`) в `Backup-VMs.ps1`, `Backup-Docker.ps1` и `Restore-DockerVolume.ps1`.
  - Режим локального буфера для ВМ: быстрое копирование на локальный диск, немедленный запуск ВМ обратно и отправка на NAS без простоя ВМ.
- **Настройки Telegram API и несколько Chat ID:**
  - Вкладка **«Telegram»** в `Scripts/Backup-Settings.ps1`: настройка Bot API Token, API URL, добавление/удаление и выборочное включение нескольких `chat_id` (личные чаты, группы `-100...`, каналы), кнопка тестовой отправки с детальным статусом доставки по каждому получателю.
  - Поддержка нескольких получателей, обрезки сообщений >4000 символов, HTML-экранирования (`Escape-TelegramHtml`) и автоматического fallback на обычный текст при HTTP 400 в `Scripts/Telegram.ps1`.
- **Фирменный значок и автоматическая сборка `BackupManager.exe` в релизах:**
  - Многоразмерный значок `Scripts/BackupManager.ico` (16–256 px) и `assets/icon.png`; подключён в заголовок и панель задач окна `Backup-Settings.ps1`, добавлен установщик ярлыка `Scripts/Install-Shortcut.ps1`.
  - Нативный C#-лаунчер `Launcher/BackupManagerLauncher.cs`, локальный скрипт сборки `Scripts/Build-Exe.ps1` (встроенный `csc.exe`, без Visual Studio) и GitHub Actions workflow `.github/workflows/release.yml` на `windows-latest`: при каждом пуше тега `v*` прогоняет оба теста PowerShell 5.1, собирает `BackupManager.exe` (со встроенным значком и версией) + `BackupManager-vX.Y.Z.zip` + `SHA256SUMS.txt` и публикует GitHub Release.
- Автотест `tests/Test-Updater.ps1` и файл `.gitattributes`.

### Исправлено (по результатам аудита)
- **UPS-PreShutdown.ps1:** запись `watchdog-ups-until.txt` и `stopall.cmd` теперь выполняется **до** отправки в Telegram; уведомления ИБП используют 1 попытку с таймаутом 5 с, чтобы отсутствие интернета при отключении электричества не срывало штатное выключение ВМ и Docker.
- **Backup-Docker.ps1 и Restore-DockerVolume.ps1:**
  - Устранено маскирование кода выхода `cp -a` точкой с запятой — при ошибке копирования или нехватке места предыдущая рабочая копия тома не удаляется; переключение копии выполняется через временное переименование `.old`.
  - Имя тома передаётся в `sh -c` позиционным аргументом `$1`, а в `Restore-DockerVolume.ps1` добавлена проверка имени от path traversal и проверка `$LASTEXITCODE` после `docker stop`.
  - Добавлено сохранение и восстановление Linux-симлинков (`.docker-symlinks`, критично для `letsencrypt`), `read -r` для `.docker-perms`, проверка целостности `.tar.gz` до очистки тома и зависимый запуск контейнеров (`Start-DockerContainersOrdered`).
- **tasks/BackupManager.xml:** выставлено `StopIfGoingOnBatteries=false`, чтобы кратковременный переход ИБП на батарею не убивал активный бэкап с обходом `finally`.
- **Watchdog-Common.ps1 и Backup-VMs.ps1:** добавлен межпроцессный `Global\BackupManager-VMBackup` Mutex, устраняющий ошибку `Access is denied` у неадминистративного сторожа при работе с повышенной задачей Планировщика и защищающий от параллельного запуска двух бэкапов и повторного использования PID.
- **VM-Common.ps1:**
  - `Sync-VMLists` больше не удаляет ВМ из конфигов и не планирует удаление их бэкапов на NAS при временно недоступном диске, пока ВМ есть в `inventory.vmls`.
  - Нормализация относительных путей `.\disk.vmdk` в `Get-ExternalDisks`.
  - Исключение строк `*EXTRA` из подсчёта скопированных байт в `Invoke-RobocopyWatched`, освобождение `$p.Dispose()`, атомарная запись JSON и переход на `$PSScriptRoot` / `$env:APPDATA`.
- **Backup-VMs.ps1:** исправлены пауза/стоп во время этапа Docker, индексация пустой очереди ВМ, уникальность логов для внешних дисков и форматирование строки `function GB`.
- **Docker-Report.ps1:** контейнеры из `docker-restart-after-boot.txt` после ИБП запускаются с учётом сетевых зависимостей и независимо от 20-минутного окна после загрузки.
- **VM-Helper.ps1, Watchdog-VMs.ps1, Start-VMs.ps1:** обработка `AbandonedMutexException`, защита цикла `.req` через `try/catch` и 30-минутный TTL запросов, атомарные записи состояния, учёт паузы ИБП в `Start-VMs.ps1`.
- **Backup-Settings.ps1:** безопасная передача аргументов в `Backup-VMs.ps1`, защита от двойного клика, сохранение несохранённого режима ВМ перед ручным запуском, сохранение ВМ из `watchdog-vms.json`, динамический `$Dir` и быстрый таймаут Telegram при запуске.
- Расширен `.gitignore` на все служебные и секретные файлы.

## [1.0.0] - 2027-01-01

### Добавлено
- Базовый выпуск проекта Backup Manager (Docker Desktop + VMware Workstation) для Windows.
