# 🚀 xpro — Secure VPN Deploy

**Твой сервер. Твоя инфраструктура. Твои правила.**

**Русский** · [English](README.en.md)

[![v1.7.0](https://img.shields.io/badge/version-v1.7.0-2f6f44?style=flat-square)](https://github.com/sheijuro/xpro-deploy/releases/tag/v1.7.0)
![Debian and Ubuntu](https://img.shields.io/badge/Linux-Debian%20%7C%20Ubuntu-424950?style=flat-square)
[![GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-424950?style=flat-square)](LICENSE)

xpro развёртывает, защищает и помогает обслуживать собственную VPN/proxy-инфраструктуру на Debian и Ubuntu. Один скрипт и одно меню для подключений, пользователей, сертификатов и диагностики.

## ⚡ Быстрый старт

Скачай стабильный `xpro.sh` из [Assets релиза v1.7.0](https://github.com/sheijuro/xpro-deploy/releases/tag/v1.7.0). В архиве исходников этого тега лежит скрипт 1.6.0.

```bash
curl -4fL --proto '=https' --proto-redir '=https' \
  -o xpro.sh https://github.com/sheijuro/xpro-deploy/releases/download/v1.7.0/xpro.sh
```

Просмотри файл перед запуском. Установка требует root и меняет Nginx, правила UFW и системные настройки. Для действующего сервера сначала сделай снимок VPS.

```bash
less xpro.sh
bash -n xpro.sh && sudo bash xpro.sh
```

Выбери язык, затем `[1]` для чистой установки. Чтобы снова открыть меню, выполни `sudo xpro`.

## ✨ Основные возможности

- 🌐 **Один вход через 443.** VPN, панель 3x-ui и подписки используют общий вход TCP. Подключениями и клиентами можно управлять из терминала.
- 🔒 **Nginx и HTTPS.** xpro согласует маршруты с подключениями, выпускает сертификаты Let’s Encrypt и настраивает продление.
- 🎭 **Сайты-заглушки.** Выбери встроенную страницу для домена или добавь свой HTML.
- 🛡️ **Четыре режима админского доступа.** Открой панель и Dashboard по HTTPS, ограничь их по стране или адресам либо оставь доступ только через локальный сокет.
- 📊 **Dashboard и диагностика.** Смотри баны Fail2ban, проверяй службы и собирай историю памяти Xray.
- 🔄 **Обновление с резервной копией.** Обновляй 3x-ui из меню с копией SQLite и откатом при обработанной ошибке.

CLI доступен на русском и английском языках.

## 🔌 Поддерживаемые подключения

| Протоколы | Транспорт | Защита | Домен |
| --- | --- | --- | --- |
| VLESS, Trojan | TCP, gRPC, XHTTP | REALITY в Xray | Отдельный SNI на подключение |
| VLESS, Trojan | TCP | TLS в Xray | Отдельный домен и сертификат |
| VLESS, Trojan, Shadowsocks 2022 | WebSocket, gRPC, XHTTP | TLS на Nginx | Основной домен, отдельный путь или имя сервиса |

XHTTP — транспорт. Совместимость зависит от версии Xray-core, клиента, настроек и сети.

## 🛡️ Безопасность

- **Сеть.** UFW ограничивает входящие порты, Fail2ban защищает SSH и HTTP на порту 80. Внутренние службы используют loopback и Unix-сокеты.
- **Админский доступ.** Standard, GeoIP + whitelist, Whitelist only и Local only действуют на панель и Dashboard. VPN и подписки сохраняют свои маршруты.
- **Dashboard.** Новые пароли хешируются bcrypt. Серверные сессии ограничены по времени, вход — по частоте. HTTP-процесс работает без root, привилегированный обработчик выполняет только операции Fail2ban, предусмотренные API.
- **Обновления.** xpro проверяет архивы 3x-ui и сохраняет локальный снимок для отката. Резервный снимок VPS нужен для восстановления всей системы.

Границы защиты описаны в [аудите](AUDIT.md). Для приватного сообщения об уязвимости см. [SECURITY.md](SECURITY.md).

## 📊 Fail2ban Dashboard

Опциональная OLED-панель показывает активные баны, статистику и историю. Можно отфильтровать список и снять бан. На телефоне записи отображаются карточками. Пароль меняется через `[3] → [10] → [2]`.

## 🩺 Диагностика Xray

Открой `[4] Статус служб → [2] Диагностика Xray и памяти`. Здесь доступны RSS, PSS, anonymous memory, swap, дескрипторы, TCP/UDP-сокеты, выборка OOM и обзор маршрутизации. Сводку можно сохранить в обезличенный JSON.

Запись истории делает замер каждые **5 минут**, до **288 замеров** за запуск и **4 МиБ** на диске. `Ctrl+C` останавливает запись с сохранением данных. Высокий RSS сам по себе не доказывает утечку памяти.

## 🏗️ Архитектура

```mermaid
flowchart TD
    CLIENT["Клиенты и администраторы"] -->|TCP 443| STREAM["Nginx Stream · SNI"]
    STREAM -->|REALITY / TCP + TLS| XRAY["Xray · loopback"]
    STREAM -->|Основной домен / по умолчанию| HTTPS["Nginx · HTTPS"]
    HTTPS -->|WebSocket / gRPC / XHTTP| XRAY
    HTTPS -->|loopback| PANEL["3x-ui и подписки"]
    HTTPS -->|Unix socket| DASH["Fail2ban Dashboard"]
    HTTPS --> SITE["Сайты-заглушки"]
    XRAY -. REALITY target / TLS fallback .-> SITE
```

Nginx направляет соединения по SNI. REALITY и TCP + TLS обрабатывает Xray. Для маршрутов основного домена TLS завершает Nginx, затем проксирует запросы по пути.

## 🖥️ Системные требования

- **Debian 12/13** или **Ubuntu 22.04/24.04/26.04** с systemd. Фактическое покрытие приведено в [матрице приёмки](SERVER_TEST.md).
- Выделенная VPS, root, интерактивный терминал и рабочий IPv4-SSH. Установка отключает IPv6 на хосте и сбрасывает правила UFW.
- Два домена с A-записями на VPS. Для выдачи и продления сертификатов по HTTP-01 нужен входящий TCP 80, даже если в остальное время порт закрыт.

## 🔄 Обновление

В `[5] Обновления` пункт `[1]` проверяет опубликованный `main`, а `[3]` обновляет 3x-ui. Для обновления из стабильного релиза скачай и просмотри файл из Assets, затем запусти его на существующей установке. Перед изменениями сохрани доступ к консоли провайдера и снимок VPS.

Для тестирования текущей ветки есть [скрипт из main](https://raw.githubusercontent.com/sheijuro/xpro-deploy/main/xpro.sh). Откат и восстановление описаны в [руководстве по эксплуатации](docs/OPERATIONS.md).

## 📚 Документация

- [Эксплуатация и разбор ошибок](docs/OPERATIONS.md) · [Аудит и схема защиты Dashboard](AUDIT.md#путь-запроса-в-fail2ban-dashboard)
- [Серверные проверки](SERVER_TEST.md) · [История изменений](CHANGELOG.md) · [Релизы](https://github.com/sheijuro/xpro-deploy/releases)
- [Участие в разработке](CONTRIBUTING.md) · [Планы](ROADMAP.md) · [Галерея: список кадров](docs/screenshots/README.md)

## ❤️ Используемые проекты

[3x-ui](https://github.com/MHSanaei/3x-ui) · [Xray-core](https://github.com/XTLS/Xray-core) · [Nginx](https://nginx.org/) · [Fail2ban](https://github.com/fail2ban/fail2ban) · [Certbot](https://certbot.eff.org/) · [Let’s Encrypt](https://letsencrypt.org/) · [Apache ECharts](https://echarts.apache.org/) · [DB-IP Country Lite](https://db-ip.com/db/download/ip-to-country-lite) (CC BY 4.0).

## 📄 Лицензия

[GNU General Public License v3.0](LICENSE).

Если xpro оказался полезен, [поставь проекту звезду](https://github.com/sheijuro/xpro-deploy).
