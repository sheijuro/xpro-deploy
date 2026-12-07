# Эксплуатация · Operations

[Русский README](../README.md) · [English README](../README.en.md) · [Проверки на VPS](SERVER_TEST.md) · [Аудит](AUDIT.md)

## Доступ и маршруты · Access and routing

| Режим | Доступ к панели 3x-ui и Dashboard |
| --- | --- |
| Standard | Основной HTTPS-домен и заданный путь. Для входа нужны учётные данные |
| GeoIP + whitelist | Клиенты из выбранной страны или доверенные IPv4/CIDR |
| Whitelist only | Только доверенные IPv4/CIDR |
| Local only | Локальный TLS-сокет `/run/xpro-nginx/ssh/admin.sock`, например через SSH forwarding |

Режим выбирается в `[3] → [11]` и не ограничивает VPN и подписки. Перед изменением оставь рабочую SSH-сессию и доступ к консоли провайдера. У подписок собственные секретные пути, их следует хранить как учётные данные. Для схемы TLS-сокета, проверки туннеля и восстановления доступа см. [серверную приёмку](SERVER_TEST.md).

Choose the mode under `[3] → [11]`. It covers the panel and Dashboard. VPN and subscriptions keep their own routes, and subscription URLs are credentials. Keep SSH and provider console access during changes. See [server acceptance](SERVER_TEST.md) for SSH forwarding and recovery checks.

В этом меню [1] включает GeoIP, [2] возвращает Standard, [3] выбирает Whitelist only и [4] выбирает Local only. Пункты [5] и [6] редактируют whitelist, [7] обновляет базу GeoIP, [0] возвращает к настройкам сервера.

In this menu, [1] enables GeoIP, [2] restores Standard, [3] selects Whitelist only, and [4] selects Local only. Use [5] and [6] to edit the whitelist, [7] to update the GeoIP database, and [0] to return to server settings.

На 443 Nginx Stream читает SNI и пересылает PROXY protocol. REALITY направляется в Xray, а его target — Nginx HTTPS на `127.0.0.1:9443`. TCP + TLS завершает Xray, его fallback идёт в Nginx на `7080` для HTTP/1.1 или `7081` для h2c. Основной HTTPS reverse proxy находится на `127.0.0.1:7443`. Для WebSocket используется HTTP/1.1 Upgrade, для gRPC и XHTTP — `grpc_pass` на loopback. У Dashboard отдельные сокеты шлюза и API, см. [схему защиты](AUDIT.md#путь-запроса-в-fail2ban-dashboard).

Nginx Stream reads SNI on 443 and forwards PROXY protocol. Xray handles REALITY and direct TCP + TLS. REALITY targets the local Nginx TLS site on `127.0.0.1:9443`. TCP + TLS can fall back to Nginx on `7080` (HTTP/1.1) or `7081` (h2c). The main HTTPS reverse proxy on `127.0.0.1:7443` uses HTTP/1.1 Upgrade for WebSocket and `grpc_pass` for gRPC and XHTTP on loopback. The [Dashboard trust-boundary diagram](AUDIT.md#путь-запроса-в-fail2ban-dashboard) shows its two sockets.

## Службы и Xray · Services and Xray

- `[4] → [1]` — статусы служб, сертификаты, TCP/UDP-слушатели, правила UFW и проверки доступности. Внешнюю доступность проверяй из клиентской сети.
- `[4] → [2] → [1]` — снимок текущего состояния Xray с необязательным JSON-экспортом. Он исключает сырые конфиги и журналы. Перед публикацией проверь версии, время и другие детали окружения.
- `[4] → [2] → [2]` — запись истории в `/root/xpro-memory.jsonl`. Сбор идёт в текущем сеансе. Пункт `[3]` показывает сводки по сериям, график последней серии и 12 последних строк. Пункт `[4]` удаляет историю с подтверждением.
- `[4] → [3]` — диагностика выбранного подключения. DNS проверяет резолвер VPS. Локальный TLS проходит через входной порт 443 с SNI и обычной проверкой сертификата. При REALITY он проверяет сайт target. Клиентский импорт, авторизацию и передачу трафика проверяйте по [матрице](TRANSPORT_TESTS.md).

In `[4]`, choose `[1]` for service and endpoint checks or `[2]` for Xray diagnostics. Inside Xray diagnostics, `[1]` offers a sanitized snapshot, `[2]` records foreground history to `/root/xpro-memory.jsonl`, `[3]` shows per-series statistics, a chart for the latest series, and 12 recent rows, and `[4]` deletes history after confirmation. Choose `[4] → [3]` to diagnose an inbound. DNS uses the VPS resolver, and TLS uses loopback port 443 with SNI and certificate verification. For REALITY this checks the target website. See [acceptance tests](TRANSPORT_TESTS.md) for client import, authentication and traffic.

## Обновление и резервирование · Updates and recovery

**Примечание к v1.7.0.** В автоматически созданном архиве исходников тега `v1.7.0` находится скрипт 1.6.0. Файл `xpro.sh` из [Assets релиза v1.7.0](https://github.com/sheijuro/xpro-deploy/releases/tag/v1.7.0) содержит 1.7.0.

**v1.7.0 release note.** The generated source archive for tag `v1.7.0` contains the 1.6.0 script. The `xpro.sh` file in the [v1.7.0 release Assets](https://github.com/sheijuro/xpro-deploy/releases/tag/v1.7.0) contains 1.7.0.

`[5] → [1]` сравнивает установленный скрипт с опубликованным `main`. Сверяй версию и происхождение перед заменой. SHA-256 сравнивает содержимое. Для подтверждения происхождения нужен отдельный доверенный источник. `[5] → [3]` готовит релиз 3x-ui, проверяет архив, резервирует SQLite, запускает миграцию и сверяет готовность после перезапуска. Планируй краткий перерыв.

`[5] → [1]` checks the published `main` branch against the installed script. Review the version and origin before replacing it. SHA-256 compares contents. Author authentication requires a separate trust mechanism. `[5] → [3]` verifies and stages 3x-ui, backs up SQLite, runs the database migration, and checks readiness after restart. Allow for a brief interruption.

Штатная последняя копия SQLite — `/root/.xpro-rollback/last.sqlite`. Переустановка и незавершённое восстановление могут оставить дополнительные каталоги. Локальный снимок охватывает выбранные файлы и SQLite. Снимок VPS нужен для восстановления всей системы. Базы и конфиги содержат секреты.

Routine operations keep the latest SQLite backup at `/root/.xpro-rollback/last.sqlite`. Reinstallation and incomplete recovery can leave additional directories. Local snapshots cover selected files and SQLite. Take a VPS snapshot for whole-system recovery. Treat config and database files as secrets.

## Первые проверки · First checks

| Симптом / Symptom | Команды и действия / Checks |
| --- | --- |
| Нет 443 после загрузки / Missing 443 after boot | `sudo systemctl status nginx` · `sudo journalctl -b -u nginx` · `sudo ss -lntp`. Подтверди запуск по слушателю и клиентскому трафику / Confirm the listener and client traffic |
| Панель недоступна / Panel unreachable | Проверь основной домен, путь, режим доступа и права SSH-сокета / Check domain, path, access mode, and SSH socket permissions |
| Сертификат не выдаётся / Certificate issuance fails | Сверь A-запись, часы VPS, входящий TCP 80 и правила провайдера / Check the A record, server time, TCP 80, and provider firewall |
| XHTTP без latency / Missing XHTTP latency | Проверь передачу трафика отдельно, зафиксируй версии клиента и Xray / Test actual traffic separately and record client and core versions |
| Рост памяти / Memory growth | Сравни PSS, anonymous memory, FD и сокеты под нагрузкой и после простоя / Compare PSS, anonymous memory, descriptors, and sockets under load and after idle |
| Другой экземпляр xpro / Another xpro session | Сверьте PID, время старта и TTY по выведенной команде `ps`. Если PID не подтверждён, выполните `sudo fuser -v /run/xpro.lock`. Дождитесь окончания операции или отката. Файл остаётся на месте / Check the PID, start time, and TTY with the displayed `ps` command. If the PID is unverified, run `sudo fuser -v /run/xpro.lock`. Wait for the operation or rollback to finish and leave the file in place |

Подробный сценарий восстановления после reboot, проверка Fail2ban, DoT/LLMNR и испытание отката приведены в [SERVER_TEST.md](SERVER_TEST.md). Для локальных тестов и Linux CI см. [workflow](../.github/workflows/checks.yml). Публикуй только обезличенные данные.

See [SERVER_TEST.md](SERVER_TEST.md) for reboot recovery, Fail2ban, DoT/LLMNR, and rollback acceptance. See the [workflow](../.github/workflows/checks.yml) for local and Linux CI checks. Share sanitized data only.
