# Xpro 1.7.2 · Матрица проверки

## 1.7.2 — Update & CLI Improvements

- Windows, Git Bash и Python. Синтаксис xpro.sh проверен командой `bash -n xpro.sh`. Из 23 тестов unittest прошли 22. Пропущен тест прав доступа Linux.
- `tests/test_menus.py` сверяет номера и ветви case в 12 меню. Для GeoIP проверены RU и EN до и после установки, обработка ошибочного ввода, сбой обновления базы и возврат. Службы и операции записи заменены имитациями.
- `tests/update_channels.py` прошёл на временных файлах. Проверены выбор источника, замена той же версии, переход между версиями, резервирование и отказ при ошибках проверки.
- До публикации оба источника GitHub вернули 1.7.1. Кандидат 1.7.2 определил понижение версии в обоих случаях. Полученные файлы не запускались.
- Установка на VPS, реальный откат и Linux-матрица для этой версии не выполнялись.

## Архив проверок 1.7.1

Проверки выполнены в изолированных QEMU x86-64 с временной корневой ФС в памяти, без сетевого адаптера. Использовались Debian rootfs и Ubuntu Base, общее ядро Debian, отдельные инструменты стенда (SQLite CLI из Debian, jq 1.8.1). Полноценный менеджер служб запускался только в Debian 12. Это компонентные проверки, без установки всего стека из Интернета.

| Среда | GNU Coreutils | Общий набор | Дополнительно |
|---|---|---|---|
| Debian 12 | 9.1 | Прошёл | systemd 252, Nginx, Dashboard, PTY, Xray |
| Debian 13 | 9.7 | Прошёл | Без systemd |
| Ubuntu 22.04.5 | 8.32 | Прошёл | Без systemd |
| Ubuntu 24.04.5 | 9.4 | Прошёл | Без systemd |
| Ubuntu 26.04.1 | 9.7 | Прошёл | Без systemd |

Общий набор включает bash -n, обе операции снимка с путём с пробелом, сверку прав, владельца, группы и mtime, восстановление файла и проверку install_xpro на временной команде. На каждом образе запускались бинарники 3x-ui 3.13.0 и Xray-core 26.12.22, минимальный Xray run -test и x-ui migrate с пустой БД. На копии полученной схемы проверены запись settings, два подключения, Hosts на порту 443, две записи TLS fallback, сохранение дополнительного Host и PRAGMA integrity_check. Проверка маршрута в этом SQL-тесте заменена заглушкой.

### Debian 12

- 21 из 21 Python unittest. Воспроизведено удержание старой блокировки через nohup. Прошли закрытие PTY, EOF, HUP, INT, TERM, KILL, конкуренция и блокировка на время EXIT при гибели родителя.
- Реальный HTTP Nginx с PROXY-преамбулой и тестовой MMDB проверил страну, доверенную сеть, подставные X-Real-IP и X-Forwarded-For, отказ постороннему адресу и доступность тестового пути подписки.
- Пройден Dashboard через Unix-сокеты, в том числе вход, logout, ограничение частоты и отказ API. Успешны проверки занятого и оставшегося сокетов, прав, start, reload, restart, SIGKILL и недоступности upstream через временную службу systemd.
- 17 из 17 конфигураций приняты Xray run -test. Для VLESS и Trojan проверены TCP TLS, TCP REALITY, gRPC и XHTTP с REALITY, WS, gRPC и XHTTP за Nginx. Для Shadowsocks проверены три транспорта за Nginx. Использованы временные ключи и тестовый сертификат. Установление клиентской сессии не проверялось.

### Отдельные проверки

- Git Bash и Python на Windows. Прошли RU/EN CLI, миграция, четыре режима ACL, ошибки записи state и reload, WAL и откат панели с заменой служб тестовыми функциями. Проверено отсутствие обращения к отсутствующему unit при первом запуске.
- Edge 360 и 1440 пикселей с тестовыми API-ответами. Проверены вход, графики, обновление, разблокировка и выход. Отсутствующий, повреждённый и корректный ECharts проверены отдельно.
- Проверены jq-фильтры, целая и обрезанная MMDB, архив amd64 и отказ при неверной архитектуре, дублях и недопустимых путях. Размер официального архива 59 244 435 байт. SHA-256 совпал с GitHub.
- ShellCheck 0.11.0 с -S warning вернул 0. Полный запуск вернул 1 с 63 замечаниями ниже уровня warning.

## Отдельно подтверждено владельцем проекта

На VPS Debian 12 после ручного исправления копирования в предыдущей сборке владелец подтвердил установку, вход в панель и Dashboard, графики, VPN и подписки, четыре режима административного доступа, whitelist, повторный запуск после закрытия SSH и работу служб после reboot. Эти наблюдения не относятся к финальной сборке.

## Остаётся проверить на одноразовых VPS

Чистая установка с репозиториями пакетов и DNS, обновление существующей установки с сопоставлением клиентов, ключей, статистики и лимитов, проверка Telegram и узлов при их наличии, клиентские сессии и подписки, Certbot HTTP-01 и восстановление порта 80, действующие UFW и Fail2ban, reboot с постоянным диском, удаление и повторная установка. Сверить пользовательские Hosts и маршрутизацию до и после миграции. Не выполнять на рабочем сервере.

## Повторение

```bash
python3 -B -m unittest discover -s tests
python3 -B tests/update_channels.py
```

Только на изолированной системе. linux_gateway и linux_socket_lifecycle требуют root, последний создаёт временную службу. Для panel_schema используйте свежую пустую БД от x-ui migrate. Тест работает с её копией. Для дополнительных проверок нужны Python jq, maxminddb, Playwright, Edge, [тестовая MMDB](https://github.com/maxmind/MaxMind-DB/blob/main/test-data/GeoIP2-Country-Test.mmdb) и [ECharts](https://raw.githubusercontent.com/apache/echarts/5.6.0/dist/echarts.min.js).

```bash
bash -n xpro.sh
shellcheck -S warning xpro.sh
shellcheck xpro.sh
bash tests/release.sh
python3 -B -m unittest discover -s tests
python3 -B tests/cli_smoke.py
python3 -B tests/migration_smoke.py
python3 -B tests/panel_update_smoke.py
python3 -B tests/transport_smoke.py
python3 -B tests/reliability.py
python3 -B tests/first_install.py echarts.min.js
python3 -B tests/browser_smoke.py echarts.min.js
python3 -B tests/archive.py x-ui-linux-amd64.tar.gz
python3 -B tests/mmdb.py GeoIP2-Country-Test.mmdb
python3 -B tests/lock_pty.py
python3 -B tests/nginx_geo.py GeoIP2-Country-Test.mmdb
python3 -B tests/linux_gateway.py
python3 -B tests/linux_socket_lifecycle.py
bash tests/panel_schema.sh /etc/x-ui/x-ui.db
bash tests/xray_config.sh /usr/local/x-ui/bin/xray-linux-amd64
```
