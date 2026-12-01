# Источники проверок

Один источник = один `type` в блоке `sources` компании. Все параметры — в том же объекте.
Общие поля у всех типов:

| Поле | Тип | По умолчанию | Описание |
|---|---|---|---|
| `id` | строка | = `type` | Уникальный идентификатор внутри компании |
| `type` | строка | — | Тип источника (см. таблицу ниже) |
| `enabled` | bool | `true` | Включён ли источник |
| `intervalMinutes` | int | `scheduler.defaultIntervalMinutes` | Период проверки |
| `jobName` | строка | = `id` | Имя задания в интерфейсе и Zabbix |

---

## Хранилища и файлы

### `file-age` — свежесть файлов

```json
{ "id": "1c", "type": "file-age", "jobName": "1С · бэкап",
  "paths": ["D:\\Backup\\1C\\*.dt"], "maxAgeHours": 26 }
```

| Поле | Описание |
|---|---|
| `paths` | Массив путей/масок. Можно и одиночный `path` |
| `maxAgeHours` | Допустимый возраст самого свежего файла (по умолчанию — политика компании) |

Проверяет самый свежий файл из найденных. Если файлов нет — `FAIL`.

### `zip` — целостность архива

```json
{ "id": "nightly", "type": "zip", "path": "D:\\Backup\\latest.zip", "maxAgeHours": 26 }
```

Читает центральный каталог ZIP и проверяет CRC. Битый архив — `FAIL` с указанием записи.

### `veeam-files` — репозиторий Veeam без API

```json
{ "id": "vbk", "type": "veeam-files", "paths": ["E:\\Veeam\\*.vbk"], "maxAgeHours": 26 }
```

Работает по файлам `.vbk`/`.vib`, когда REST API недоступен.

### `veeam-rest` — Veeam B&R REST API

```json
{ "id": "veeam", "type": "veeam-rest",
  "url": "https://veeam.local:9419", "username": "monitor",
  "passwordSecret": "veeam-monitor", "ignoreCertErrors": true,
  "apiVersion": "1.1-rev1" }
```

| Поле | Описание |
|---|---|
| `url` | Адрес REST API (порт 9419 по умолчанию) |
| `username` / `password` | Учётные данные (или `passwordSecret`) |
| `passwordSecret` | Ключ в `config/secrets.json` |
| `ignoreCertErrors` | Не проверять сертификат (самоподписанные) |
| `apiVersion` | Версия API, по умолчанию `1.1-rev1` |
| `jobs` | Имена заданий; пусто — все задания сервера |
| `sessionTypes` | Типы сессий, которые считать (`Backup`, `Replica`, …) |

Как проверить подключение, не дожидаясь прогона: в форме источника есть
кнопка «Проверить подключение» (`POST /api/veeam/test`). Ответ показывает
сервер, версию и список заданий — если пароль или адрес неверны, видно сразу.

Результат последней сессии переносится так:

| Сессия Veeam | Что видит мониторинг |
|---|---|
| `Success` | `OK`, время сессии становится «последним успехом» |
| `Warning` | `WARN`: копия создана, но с замечаниями — текст замечания в сообщении |
| `Failed` | `FAIL` с текстом ошибки из Veeam |
| `Working` | `OK`, «выполняется сейчас»; без единого успеха — «первый запуск ещё идёт» |

**Порог свежести берётся из расписания задания в Veeam**, а не из политики
компании. Коллектор читает `GET /api/v1/jobs/{id}` и считает ожидаемый
интервал:

| Расписание в Veeam | Порог |
|---|---|
| ежедневно (`Everyday`) | 26 ч |
| по будням (`Weekdays`) | 76 ч (пятница → понедельник) |
| выбранные дни (2 из 7) | 100 ч |
| раз в неделю | 172 ч |
| раз в месяц | 768 ч |
| периодически, каждые N минут | 2 × N + 2 ч |
| только вручную (`runManually`) | свежесть не проверяется |

Если расписание получить не удалось (старая версия API, урезанные права),
порог выводится из истории запусков: медианный интервал между сессиями × 1.5.
В деталях задания видно, откуда он взялся — `details.freshnessFromSchedule`.

Так недельное задание с копией двухдневной давности больше не падает в FAIL,
а настоящее опоздание ежедневного задания по-прежнему видно.

`Warning` намеренно не даёт `FAIL`: задание отработало и копия есть, а ложная
тревога каждую ночь обесценивает уведомления.

Проверить без настоящего Veeam можно мини-сервисом `tools/veeam-mock.ps1`:
тот же порт 9419, те же пути, сценарии `ok`, `failed`, `warning`, `working`,
`empty`.

```powershell
powershell -ExecutionPolicy Bypass -File tools\veeam-mock.ps1 -Port 9419 -Scenario failed
```

### `iperius-ftp` — архивы на FTP

```json
{ "id": "ftp", "type": "iperius-ftp", "jobName": "Iperius · FTP",
  "ftp": { "host": "ftp.example.org", "port": 21, "username": "backup",
           "passwordSecret": "ftp-backup", "remotePath": "/nightly",
           "pattern": "*.zip", "useTls": true, "maxFileAgeHours": 26 } }
```

Параметры лежат в подобъекте `ftp.*` (так их читает коллектор).

---

## Доступность

### `http` — HTTP(S)

```json
{ "id": "portal", "type": "http", "url": "https://portal/health",
  "method": "GET", "expectedStatus": [200], "keyword": "ok",
  "keywordMode": "must", "timeoutSeconds": 10, "ignoreCertErrors": false }
```

| Поле | Описание |
|---|---|
| `expectedStatus` | Массив допустимых кодов (по умолчанию `200`) |
| `keyword` | Подстрока или регулярка в теле |
| `keywordMode` | `must` — должна быть, `must-not` — не должна |
| `keywordRegex` | Трактовать `keyword` как регулярное выражение |
| `method`, `body`, `contentType` | Метод и тело запроса |
| `userAgent` | Переопределение User-Agent |

### `tcp` — порт

```json
{ "id": "rdp", "type": "tcp", "host": "10.0.0.10", "port": 3389, "timeoutSeconds": 5 }
```

### `ping` — ICMP

```json
{ "id": "gw", "type": "ping", "host": "10.0.0.1", "attempts": 3, "timeoutMs": 3000 }
```

### `dns` — разрешение имени

```json
{ "id": "dns", "type": "dns", "name": "portal.example.org",
  "recordType": "A", "expect": "10.0.0.5", "timeoutSeconds": 5 }
```

### `push` — heartbeat от сервиса

```json
{ "id": "push", "type": "push", "jobName": "Агент 1С", "staleMinutes": 15 }
```

Сервис сам шлёт `POST /api/push/<ключ>`; если молчит дольше `staleMinutes` — `FAIL`.
URL для отправки показывается в карточке компании.

---

## Железо

### `smart` — диски

```json
{ "id": "smart", "type": "smart", "jobName": "SMART",
  "maxTempC": 55, "warnTempC": 45, "minLifePercent": 20, "checkSmartctl": true }
```

Читает SMART через WMI; если установлен `smartctl` — использует его для деталей.

### `raid` — контроллеры

```json
{ "id": "raid", "type": "raid", "jobName": "RAID" }
```

Опрашивает Storage Spaces, MegaRAID (через `storcli`/`MegaCli`), HP Smart Array (HPSSACLI).

### `hardware` — температуры и вентиляторы

```json
{ "id": "hw", "type": "hardware", "jobName": "Железо",
  "useIpmi": true, "bmcHost": "10.0.0.20", "bmcUser": "monitor",
  "passwordSecret": "bmc-monitor", "bmcTransport": "ipmi",
  "cpuTempWarn": 75, "cpuTempFail": 90, "fanMinRpm": 600,
  "psuFailIsCritical": true }
```

Источники данных: IPMI (`ipmitool`), WMI ACPI, LibreHardwareMonitor (если запущен).

---

## Система

### `inventory` — инвентаризация

```json
{ "id": "inv", "type": "inventory", "jobName": "Сервер",
  "checkVolumes": true, "volumeMinFreePercent": 10,
  "collectSoftware": true, "softwareMaxItems": 60,
  "checkHotfixes": false, "hotfixMaxAgeDays": 60,
  "services": ["Spooler", "1C:Enterprise 8.3 Server"] }
```

ОС, тома, службы, установленный софт, обновления, время работы.

### `vss` — теневые копии

```json
{ "id": "vss", "type": "vss", "jobName": "VSS" }
```

Проверяет писателей VSS и наличие теневых копий. Именно здесь чаще всего
ломаются бэкапы Windows — «писатель в состоянии failed».

### `eventlog` — журнал событий

```json
{ "id": "evt", "type": "eventlog", "jobName": "События",
  "hours": 24, "failCount": 30, "warnCount": 5, "includeWarnings": false,
  "maxEvents": 500 }
```

Считает ошибки и предупреждения за период. Шум (DCOM, Perflib) игнорируется
по встроенному списку.

### `netconfig` — сеть

```json
{ "id": "net", "type": "netconfig", "jobName": "Сеть",
  "checkGateway": true, "checkDns": true, "minLinkSpeedMbps": 0 }
```

Следит за сменой IP, доступностью шлюза, DNS и скоростью линка.

### `tasks` — планировщик задач

```json
{ "id": "tasks", "type": "tasks", "jobName": "Задачи",
  "depth": 3, "includeAutostart": true, "maxLastRunAgeHours": 0 }
```

Для бэкапов по расписанию: задача существует, включена, когда отработала,
с каким кодом вернулась.

---

## Виртуализация и сеть

### `hyperv` — виртуальные машины Hyper-V

```json
{ "id": "hv", "type": "hyperv", "jobName": "ВМ",
  "checkHeartbeat": true, "checkDiskFree": true,
  "diskFreeWarnPercent": 10, "uptimeWarnMinutes": 10 }
```

Состояние ВМ, heartbeat, снимки, свободное место на дисках ВМ.

Чтобы следить за **отдельным сервером** Hyper-V (а не той машиной, где стоит
агент), укажите `host` и учётные данные:

```json
{ "id": "hv-node-01", "type": "hyperv", "jobName": "HV node-01",
  "host": "hv-node-01", "username": "DOMAIN\\svc-monitor",
  "passwordSecret": "hyperv.srv01", "timeoutSeconds": 40,
  "checkHeartbeat": true, "checkDiskFree": true }
```

| Поле | Значение |
|---|---|
| `host` | Имя или IP сервера с Hyper-V. Пусто — эта машина |
| `username` | Учётная запись. Без домена («admin») считается локальной для сервера: подставляется `.\admin`. С доменом — `DOMAIN\admin`; UPN тоже понимается |
| `passwordSecret` | Ключ в `config/secrets.json` (или `password` открытым текстом) |
| `timeoutSeconds` | Таймаут WMI, по умолчанию 40: по сети запрос медленнее |

Что нужно на целевом сервере: служба WinRM не требуется, но нужен DCOM —
порт 135 и правила группы «Windows Management Instrumentation (WMI-In)».
Проверка свободного места на удалённом хосте спрашивается через
`Win32_LogicalDisk` у того же сервера, а не локально.

Кластеры пока не поддерживаются отдельным типом: укажите адрес узла или
VIP-адрес кластера, и мониторинг увидит ВМ, которые на нём работают.

### `esxi` — VMware ESXi

```json
{ "id": "esxi", "type": "esxi", "host": "10.0.0.30",
  "username": "monitor", "passwordSecret": "esxi-monitor",
  "checkSnapshots": true, "snapshotMaxAgeDays": 7,
  "checkDatastores": true, "datastoreWarnPercent": 15, "datastoreFailPercent": 5,
  "checkSmart": false, "sshUser": "root", "sshPasswordSecret": "esxi-ssh" }
```

Работает по SOAP (`/sdk`). Снимки старше `snapshotMaxAgeDays` — предупреждение.

### `mikrotik` — RouterOS

```json
{ "id": "mt", "type": "mikrotik", "host": "10.0.0.1",
  "transport": "auto", "username": "monitor", "passwordSecret": "mt-monitor",
  "cpuWarnPercent": 80, "tempWarnC": 70, "uptimeWarnMinutes": 60,
  "minVersion": "7.10" }
```

`transport`: `auto` (API → REST → SSH → SNMP), либо явно `api`, `rest`, `ssh`, `snmp`.

---

## Как добавить свой источник

1. Класс в `src/BackupDotNet.Core`, реализующий `ICollector`.
2. Регистрация в статическом конструкторе `Collectors`.
3. Описание в `SOURCE_TYPES` (`public/js/app.js`) — чтобы появился в форме.
4. Строка в этом документе.

Планировщик, хранилище и политики трогать не нужно — они работают с `CollectResult`.
