# SFTP Tools

[![Build](https://github.com/evgenykon/macos-sftp-tools/actions/workflows/build.yml/badge.svg)](https://github.com/evgenykon/macos-sftp-tools/actions/workflows/build.yml)

Небольшое macOS-приложение (SwiftUI, SwiftPM, без Xcode-проекта и внешних зависимостей) с двумя вкладками: SFTP-клиент и SFTP-сервер.
Ничего не запускается само — все действия (проверка состояния, соединение, запуск sshd, открытие порта) только по нажатию кнопки.

## Вкладка «Клиент»

- Адрес сервера, порт (по умолчанию 22), пользователь, удалённая папка.
- Аутентификация: **пароль** или **ключ** (файл закрытого ключа, выбор через диалог).
- Кнопка «Подключиться» / «Отключиться», статус-бейдж, окно логов с очисткой.
- Дроп-зона внизу: перетащите **один или несколько файлов** (или «Выбрать файл…» с мультивыбором) — они загружаются по очереди в «Удалённую папку». В подсказке виден прогресс «Загрузка 2 из 5: name.txt, в очереди ещё 3», в логе — «Загрузка завершена: N файл(ов)». Файлы, брошенные во время загрузки, встают в очередь. Папки не поддерживаются — предупреждение в логе.

Как устроено:
- используется системный `/usr/bin/sftp`, пароль передаётся через `SSH_ASKPASS` (`SSH_ASKPASS_REQUIRE=force`, скрипт-помощник в `~/Library/Application Support/SFTP Tools/askpass.sh`), поэтому пароль и ключ работают одинаково неинтерактивно;
- ключи хостов пишутся в `~/Library/Application Support/SFTP Tools/known_hosts` (`StrictHostKeyChecking=accept-new`);
- успешная загрузка проверяется по коду возврата и строкам ошибок (`No such file`, `Permission denied`, …).

### Память последнего подключения
Адрес, порт, пользователь, режим аутентификации, путь к ключу, удалённая папка и пароль сохраняются **сразу при вводе** и подставляются при следующем запуске.
Пароль лежит в `~/Library/Application Support/SFTP Tools/credentials.json` с правами `0600` (не в Keychain — чтобы неподписанная сборка не запрашивала доступ после каждой пересборки бинарника).
Загрузка настроек при старте не перезаписывает сохранённое (проверяется в `--selftest`); при старте в `debug.log` пишется строка `[client] init: host=… port=… user=… auth=… pw=есть/нет dir=…`.

## Вкладка «Сервер»

### Системный SSH (Remote Login)
По кнопке «Проверить состояние»:
- установлен ли `/usr/sbin/sshd`;
- включена ли служба Remote Login (`launchctl print system/com.openssh.sshd`);
- какие порты слушает sshd (`netstat`, без root);
- публичный IP (`api.ipify.org` / `ifconfig.me`), WAN-адрес шлюза (UPnP `GetExternalIPAddress`), локальный IP;
- **доступен ли порт снаружи** — TCP-проверка с внешних узлов через `check-host.net` (3 узла, повтор при троттлинге).

Статусы: «Онлайн, порт 22» (зелёный) с готовой строкой `sftp user@IP -P 22` и отметкой «доступен снаружи» — или «Не запущен» / «Недоступен снаружи (…причина)».
Если WAN шлюза отличается от публичного IP — предупреждение о двойном NAT (перед роутером ещё ONT/провайдер).

### Свой SSH-сервер
Когда системный sshd не установлен или Remote Login выключен, приложение поднимает **свой sshd** на указанном порту (1024–65535, от текущего пользователя, без root):
- ключ хоста генерируется один раз в `~/Library/Application Support/SFTP Tools/sshd/`;
- конфиг `sshd_config`: `AuthorizedKeysFile ~/.ssh/authorized_keys`, `PasswordAuthentication no` (sshd без root не может проверять пароль), `StrictModes no`, `UsePAM no`, `LogLevel VERBOSE`;
- `Subsystem sftp internal-sftp -d <папка для сохранения>` — папка задаётся в интерфейсе кнопкой «Выбрать…» и сохраняется между запусками;
- логи `sshd -E` читаются потоком и показываются в «Логи подключений клиентов»: входящие соединения, `Подключение: user@IP:port (publickey)`, неуспешные попытки, код выхода;
- «Добавить ключ…» дописывает выбранный `.pub` в `~/.ssh/authorized_keys` (права 600/700);
- порт проверяется на занятость, конфиг прогоняется через `sshd -t` до запуска;
- sshd останавливается при закрытии приложения и при нажатии «Остановить сервер».

Ограничение: sshd, запущенный от обычного пользователя, не может делать chroot — «папка для сохранения» это стартовый каталог SFTP.

### Доступ снаружи — проброс порта (UPnP)
Если порт наружу недоступен, приложение открывает его на шлюзе само через **UPnP IGD** (стандарт, поддерживается большинством домашних роутеров):
- SSDP M-SEARCH → описание устройства → сервис `WANIPConnection`/`WANPPPConnection` → SOAP `AddPortMapping` (внешний порт → локальный IP:порт sshd) и `DeletePortMapping`;
- «Пробросить на»: системный sshd (22) или свой sshd (указанный порт);
- понятные ошибки для кодов UPnP (718 порт занят другим устройством, 725 только постоянные правила, 728 нет слотов и т.д.);
- после успешного проброса доступность снаружи перепроверяется автоматически; «Проверить снаружи» можно нажать и вручную.

Если UPnP на шлюзе выключен — приложение сообщит об этом, проброс нужно сделать вручную в веб-интерфейсе роутера.

## Сборка

```sh
make app        # собрать dist/SFTP Tools.app (release)
make run        # собрать и открыть
make icon       # перегенерировать иконку (Tools/generate_icon.swift → .build/AppIcon.icns)
make selftest   # сквозной headless-тест (см. ниже)
make snapshot   # отрендерить скриншоты UI через ImageRenderer в .build/
make clean
```

Требования: macOS 14+, Swift 5.9+ (Xcode или Command Line Tools).

### Что проверяет `--selftest`
1. askpass-помощник отдаёт пароль из окружения;
2. настройки и пароль переживают перезапуск: «холодная» загрузка читает все поля как есть и не затирает сохранённое, `credentials.json` — `0600`;
3. пробы системы (sshd / Remote Login / порты), публичный и локальный IP;
4. поиск UPnP IGD и чтение WAN-адреса (только чтение, ничего не меняет);
5. внешняя TCP-проверка (`1.1.1.1:443` → открыт);
6. сквозной сценарий: свой sshd на 2299 → подключение клиента по ключу → загрузка файла → загрузка **двух файлов одним дропом** → запись подключения в лог → остановка sshd и освобождение порта.

## CI

`.github/workflows/build.yml` (GitHub Actions, `macos-15`): `swift build -c release` → `make app` → zip `dist/SFTP Tools.app` в артефакт `SFTP-Tools-macOS`.
На теге `v*` создаётся GitHub Release с этим архивом.

## Структура

```
Sources/SftpTools/
  main.swift            # CLI-режимы (--snapshot, --selftest) + запуск приложения
  App.swift             # App, AppModel, AppDelegate
  Models/               # ClientModel (sftp + очередь загрузок), ServerModel (sshd/UPnP)
  Services/             # SSHDProbe, OwnSSHD (свой sshd + логи), NetworkInfo, UPnP
  Support/              # Shell/StreamingProcess, LogStore, AppPaths, Snapshot, SelfTest
  Views/                # RootView (TabView), ClientView, ServerView, Components (LogView, DropZone)
Tools/generate_icon.swift
```

## Диагностика

- лог приложения: `~/Library/Application Support/SFTP Tools/debug.log`;
- лог своего sshd: `~/Library/Application Support/SFTP Tools/sshd/sshd.log`;
- сгенерированный конфиг sshd: `~/Library/Application Support/SFTP Tools/sshd/sshd_config`;
- `known_hosts` клиента: `~/Library/Application Support/SFTP Tools/known_hosts`.
