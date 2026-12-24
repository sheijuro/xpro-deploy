# 🚀 xpro — Secure VPN Deploy

**Твой сервер. Твоя инфраструктура. Твои правила.**

**Русский** · [English](README.en.md)

[![xpro v1.7.2](https://img.shields.io/badge/xpro-v1.7.2-238636?style=flat-square&logo=github)](https://github.com/sheijuro/xpro-deploy/releases/tag/v1.7.2)
[![Debian 12 / 13](https://img.shields.io/badge/Debian-12%20%7C%2013-A81D33?style=flat-square&logo=debian)](https://www.debian.org/releases/)
[![Ubuntu LTS](https://img.shields.io/badge/Ubuntu-LTS-E95420?style=flat-square&logo=ubuntu&logoColor=white)](https://ubuntu.com/server)
[![3x-ui v3.13.0](https://img.shields.io/badge/3x--ui-v3.13.0-0969DA?style=flat-square)](https://github.com/MHSanaei/3x-ui/releases/tag/v3.13.0)
[![Xray-core v26.12.22](https://img.shields.io/badge/Xray--core-v26.12.22-7253B6?style=flat-square)](https://github.com/XTLS/Xray-core/releases/tag/v26.12.22)
[![GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-475569?style=flat-square)](LICENSE)

**xpro** разворачивает 3x-ui и Xray за Nginx на Debian и Ubuntu. Через одно меню в SSH можно добавить подключение, выдать клиенту подписку, ограничить доступ к панели и проверить состояние сервера.

## ⚡ Быстрый старт

> [!IMPORTANT]
> Используй выделенную VPS с рабочим SSH по IPv4. Установка меняет настройки сети и **отключает IPv6 на сервере**. Подготовь [домены и порты](#requirements) и сохрани снимок VPS.

**Выбери один вариант установки.** Если ты уже под `root`, опусти `sudo`.

**Последний опубликованный релиз · рекомендуется**

```bash
wget -4 -O xpro.sh https://github.com/sheijuro/xpro-deploy/releases/latest/download/xpro.sh && bash -n xpro.sh && sudo bash xpro.sh
```

**Актуальная версия из репозитория · Main**

```bash
wget -4 -O xpro.sh https://raw.githubusercontent.com/sheijuro/xpro-deploy/main/xpro.sh && bash -n xpro.sh && sudo bash xpro.sh
```

Перед запуском желательно прочитать скрипт. `bash -n` проверяет только синтаксис. Обе команды перезаписывают локальный файл `xpro.sh`.

<details>
<summary>Предварительный просмотр, curl и конкретный релиз</summary>

Чтобы сначала изучить файл, скачай его отдельно. Нажми `q` для выхода из просмотра.

```bash
curl -4fsSL https://github.com/sheijuro/xpro-deploy/releases/latest/download/xpro.sh -o xpro.sh && less xpro.sh
```

Для версии **v1.7.2** используй вместо этого

```bash
wget -4 -O xpro.sh https://github.com/sheijuro/xpro-deploy/releases/download/v1.7.2/xpro.sh && less xpro.sh
```

После успешной загрузки и просмотра запусти

```bash
bash -n xpro.sh && sudo bash xpro.sh
```

</details>

**На новой VPS** выбери язык, затем **[1] 🚀 Установить 3x-ui с нуля (Nginx, SSL, UFW, БД)**. Следуй подсказкам и сохрани выданные пароли. После установки открывай меню командой

```bash
xpro
```

## ✨ Основные возможности

- 🚀 **Установка по шагам.** Выбери домены и типы подключений. xpro установит зависимости, настроит панель и создаст маршруты Nginx.
- 🌐 **Один вход через TCP 443.** VPN, панель, подписки и сайты-заглушки используют общий порт. Nginx распределяет запросы по имени домена и пути.
- 👥 **Подключения и клиенты.** Добавляй и редактируй подключения, управляй пользователями и получай ссылки на подписки из терминала.
- 🔐 **Сертификаты и сайты.** Выпускай сертификаты Let’s Encrypt с автоматическим продлением через Certbot и выбирай заглушки для доменов.
- 🛡️ **Доступ и блокировки.** Ограничивай вход в панель через GeoIP и whitelist, следи за блокировками Fail2ban.
- 🩺 **Диагностика и восстановление.** Смотри состояние служб и историю памяти Xray. Перед изменениями панели xpro создаёт резервную копию SQLite с учётом WAL.

## 🔌 Поддерживаемые протоколы

| Протокол | Транспорт | Защита | Маршрут |
|---|---|---|---|
| VLESS, Trojan | TCP, gRPC, XHTTP | REALITY | Отдельный SNI → Xray |
| VLESS, Trojan | TCP | TLS | Свой домен и сертификат → Xray |
| VLESS, Trojan, Shadowsocks 2022 | WebSocket, gRPC, XHTTP | TLS | Основной домен → Nginx → Xray |

> [!TIP]
> Для REALITY нужен клиент с поддержкой **X25519MLKEM768**. Обнови несовместимый клиент. После смены транспорта обнови подписку.

## 🛡️ Безопасность

- **UFW** сохраняет существующие правила. Перед включением xpro проверяет порты SSH. Проверь также порядок правил и сетевой экран провайдера.
- **Fail2ban** защищает SSH и HTTP на порту 80. Правила xpro не блокируют VPN на 443.
- **Nginx** передаёт адрес клиента через PROXY protocol. Панель и подписки слушают loopback, Dashboard и его API используют отдельные Unix-сокеты.
- **SHA-256** проверяется для архива 3x-ui и библиотеки ECharts. Перед установкой панели также проверяются размер архива, архитектура и версии бинарников.

## 🌍 GeoIP и whitelist

**[3] Настройки сервера → [11] GeoIP и whitelist**

| Режим | Кто может открыть панель и Dashboard |
|---|---|
| **[1] GeoIP + Whitelist** | Выбранные страны, доверенные сети, localhost и адреса сервера. |
| **[2] Standard** | Любой IP. Авторизация остаётся обязательной. |
| **[3] Whitelist only** | Только явно добавленные IPv4-адреса и подсети CIDR. |
| **[4] Local only** | Только через [SSH-туннель](docs/OPERATIONS.md) к локальному Unix-сокету. |

**Управление** · [5] Добавить IP · [6] Удалить IP · [7] Обновить базу GeoIP · [0] Назад

Введи одну или несколько стран, например `RU, KZ`. Для прежних установок без списка используется `RU`. Держи вторую SSH-сессию открытой, пока не проверишь вход из браузера.

**VPN и подписки остаются вне этих ограничений.** Административный whitelist и исключения Fail2ban управляются отдельно.

## 📊 Fail2ban Dashboard

**[3] → [10]** · Тёмный OLED-интерфейс с переключением RU/EN и отдельным входом. Графики показывают историю банов за 24 часа, 7 или 30 дней и распределение по джейлам. В списке активных блокировок можно найти IP и снять бан после подтверждения.

## 🩺 Диагностика Xray

**[4] Статус служб** показывает состояние Nginx, 3x-ui и Fail2ban. В **[4] → [2]** можно проверить память и сетевые сокеты Xray, запустить запись замеров в терминале, посмотреть историю и экспортировать обезличенный снимок в JSON.

## 🏗️ Архитектура

```mermaid
flowchart TD
    C["Клиент"] -->|TCP 443| S{"Nginx Stream · SNI"}
    S -->|REALITY / TCP TLS| X["Xray"]
    S -->|PROXY protocol| H["Nginx HTTPS · 7443"]
    H -->|WebSocket / gRPC / XHTTP| X
    H --> P["Панель 3x-ui"]
    H --> U["Подписки и JSON"]
    H -->|Unix socket| D["Fail2ban Dashboard"]
    H --> W["Сайты-заглушки"]
    X -.->|REALITY target| T["Nginx HTTPS · 9443"]
    T --> W
    classDef router fill:#143353,stroke:#539bf5,color:#fff
    classDef service fill:#124637,stroke:#3fb950,color:#fff
    class S,H,T router
    class X,P,U,D,W service
```

<a id="requirements"></a>

## 🖥️ Системные требования

| ОС | Поддерживаемые версии |
|---|---|
| Debian | 12 · 13 |
| Ubuntu LTS | 22.04 · 24.04 · 26.04 |

- **Сервер** — выделенная VPS с systemd, публичным IPv4, интерактивным SSH и правами root. Используется SQLite. Установка отключает IPv6 на всём хосте.
- **DNS** — основной и резервный домены с A-записями на IPv4 сервера. Для отдельных SNI подготовь дополнительные имена.
- **Порты** — оставь доступным SSH, выдели TCP 443 для Nginx и разреши входящий TCP 80 на время выдачи и продления сертификатов по HTTP-01.

## 🔄 Обновление

**xpro** · В **[5] → [1]** выбери источник для этой проверки.

- **[1] Latest Release** · Enter выбирает последний стабильный выпуск. Проверяются размер и SHA-256 файла из Assets.
- **[2] Main** · код из основной ветки. Проверяются размер и идентификатор Git blob.

Перед заменой xpro проверяет синтаксис Bash и показывает SHA-256. Файл той же версии с другим содержимым может заменить локальные исправления. Предыдущая команда сохраняется в `/usr/local/bin/xpro.bak`.

Если установленная версия выше опубликованной, выбери **Latest Release** и введи `yes` для перехода на стабильную версию. При несовместимом состоянии или ошибке резервирования замена отменяется. Путь к копии в `/root/xpro-downgrade.*` появится в терминале. Версия панели при этом не меняется.

**3x-ui и Xray** · Пункт **[5] → [3]** устанавливает связку **3x-ui v3.13.0 + Xray-core v26.12.22**. Запланируй перерыв в работе VPN на время обновления панели.

> [!WARNING]
> Чистая переустановка удаляет существующую БД вместе с клиентами и подключениями. Перед обновлением сделай снимок VPS и [резервную копию SQLite](docs/OPERATIONS.md).

## 🧪 Тестирование

**v1.7.2** · Проверены меню и обновление. [Результаты и ограничения](docs/SERVER_TEST.md)

| Проверка v1.7.1 | Результат |
|---|---|
| Python unittest · Debian 12 | **21/21** |
| Xray `run -test` | **17/17** конфигураций |
| Компонентные проверки в QEMU | **5/5** окружений Debian и Ubuntu |

Проверка конфигурации Xray не устанавливает клиентскую VPN-сессию. Объём испытаний различается по ОС. Подробности — в [матрице проверок](docs/SERVER_TEST.md).

## 📚 Документация

- [Эксплуатация и восстановление](docs/OPERATIONS.md) · [Аудит](docs/AUDIT.md) · [Серверные проверки](docs/SERVER_TEST.md)
- [История изменений](CHANGELOG.md) · [Планы развития](ROADMAP.md) · [Безопасность](SECURITY.md) · [Участие в разработке](CONTRIBUTING.md)

## ❤️ Используемые проекты

[3x-ui](https://github.com/MHSanaei/3x-ui) · [Xray-core](https://github.com/XTLS/Xray-core) · [Nginx](https://nginx.org/) · [SQLite](https://sqlite.org/) · [Fail2ban](https://github.com/fail2ban/fail2ban) · [Certbot](https://certbot.eff.org/) · [Let’s Encrypt](https://letsencrypt.org/) · [Apache ECharts](https://echarts.apache.org/) · [DB-IP Country Lite](https://db-ip.com/db/download/ip-to-country-lite) (CC BY 4.0)

## 📄 Лицензия

[GNU General Public License v3.0](LICENSE)

Если xpro оказался полезен, [поставь проекту звезду на GitHub ⭐](https://github.com/sheijuro/xpro-deploy).
