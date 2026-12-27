# SFTP Tools

Небольшое macOS-приложение (SwiftUI, SwiftPM, без Xcode-проекта) с двумя вкладками: SFTP-клиент и SFTP-сервер.
Ничего не запускается само — все действия (проверка состояния, соединение, запуск sshd, проброс порта) только по нажатию.

## Вкладка «Клиент»

- Адрес сервера, порт (по умолчанию 22), пользователь.
- Аутентификация: **пароль** или **ключ** (файл закрытого ключа).
- Кнопка «Подключиться» / «Отключиться», статус, окно логов.
- Дроп-зона: перетащите один или несколько файлов (или нажмите «Выбрать файл…») — они загрузятся по очереди в указанную «Удалённую папку», в подсказке виден прогресс «Загрузка 2 из 5».

Реализация без внешних зависимостей: используется системный `/usr/bin/sftp`.
Пароль передаётся через `SSH_ASKPASS` (`SSH_ASKPASS_REQUIRE=force`), поэтому ключ и пароль работают одинаково неинтерактивно.
Ключи хостов сохраняются в `~/Library/Application Support/SFTP Tools/known_hosts` (`StrictHostKeyChecking=accept-new`).
Приложение помнит последнее подключение: адрес, порт, пользователь, режим, путь к ключу, удалённая папка и пароль сохраняются автоматически и подставляются при следующем запуске. Пароль лежит в `~/Library/Application Support/SFTP Tools/credentials.json` с правами 0600 (не в Keychain, чтобы неподписанная сборка не запрашивала доступ при каждом обновлении бинарника).

## Вкладка «Сервер»

### Системный SSH (Remote Login)
По кнопке «Проверить состояние»:
- установлен ли `/usr/sbin/sshd`;
- включена ли служба Remote Login (`launchctl print system/com.openssh.sshd`);
- какие порты слушает sshd (`netstat`);
- публичный IP (api.ipify.org), WAN-адрес роутера (UPnP `GetExternalIPAddress`), локальный IP;
- **доступен ли порт снаружи** — TCP-проверка с внешних узлов через check-host.net.

Если sshd работает и доступен снаружи — показывается статус «Онлайн, порт 22» и готовая строка подключения `sftp user@IP -P 22`.
Если WAN роутера отличается от публичного IP — выводится предупреждение о двойном NAT (ONT/провайдер).

### Свой SSH-сервер
Когда системный sshd не установлен или Remote Login выключен, приложение поднимает **свой sshd** на указанном порту (≥1024, без root):
- генерирует ключ хоста в `~/Library/Application Support/SFTP Tools/sshd/`;
- пишет конфиг `sshd_config` с `AuthorizedKeysFile ~/.ssh/authorized_keys`, `PasswordAuthentication no` (у sshd без root парольная аутентификация недоступна);
- `Subsystem sftp internal-sftp -d <папка для сохранения>` — папка для сохранения задаётся в интерфейсе;
- логи пишутся через `sshd -E` и потоком показываются в разделе «Логи подключений клиентов» (входящие соединения, успешные/неуспешные входы).
- Кнопка «Добавить ключ…» дописывает выбранный `.pub` в `~/.ssh/authorized_keys`.
- sshd останавливается при закрытии приложения.

Ограничение: sshd, запущенный от обычного пользователя, не может делать chroot — «папка для сохранения» это стартовый каталог SFTP.

### Доступ снаружи — проброс порта (UPnP)
Если порт наружу недоступен, приложение открывает его на роутере само через **UPnP IGD**:
- SSDP-поиск IGD → описание устройства → `WANIPConnection` → SOAP `AddPortMapping` (внешний порт → локальный IP:порт sshd) и `DeletePortMapping`.
- «Пробросить на»: системный sshd (22) или свой sshd (указанный порт).
- После успешного проброса автоматически перепроверяется доступность снаружи.

Проброс работает на роутерах с включённым UPnP (проверено на Keenetic, MiniUPnPd). Если UPnP выключен — приложение сообщит об этом, настройте проброс вручную.

## Сборка

```sh
make app        # собрать dist/SFTP Tools.app
make run        # собрать и открыть
make icon       # перегенерировать иконку (Tools/generate_icon.swift → AppIcon.icns)
make selftest   # сквозной headless-тест: свой sshd + подключение клиента + загрузка файла
make snapshot   # отрендерить скриншоты UI через ImageRenderer в .build/
```

Требования: macOS 14+, Swift 5.9+ (Xcode или Command Line Tools). Внешних зависимостей нет.

## Структура

```
Sources/SftpTools/
  main.swift            # CLI-режимы (--snapshot, --selftest) + запуск приложения
  App.swift             # App, AppModel, AppDelegate
  Models/               # ClientModel (sftp), ServerModel (sshd/UPnP)
  Services/             # SSHDProbe, OwnSSHD (свой sshd + логи), NetworkInfo, UPnP
  Support/              # Shell/StreamingProcess, LogStore, AppPaths, Snapshot, SelfTest
  Views/                # RootView (TabView), ClientView, ServerView, Components (LogView, DropZone)
Tools/generate_icon.swift
```

## Диагностика

Лог приложения: `~/Library/Application Support/SFTP Tools/debug.log`, лог своего sshd: `.../sshd/sshd.log`.
