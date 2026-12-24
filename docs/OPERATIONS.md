# Эксплуатация · Operations

Сохрани снимок тестовой VPS и вторую SSH-сессию. Проверь доступ к консоли провайдера. Кандидат запускается из локального файла командой `sudo bash ./xpro.sh`. Установка с нуля и обновление скрипта через main не нужны для проверки на существующей установке. Сравни пользователей, действующие подключения, пути и сроки сертификатов до и после.

## [3] → [11]

### Режимы доступа · Access modes

- [1] GeoIP разрешает любую выбранную страну или доверенный адрес. Пример ввода — `RU KZ`. Сохраняются также исходные исключения для loopback и адресов сервера. Неизвестная страна сама по себе доступа не даёт.
- [2] Standard снимает фильтр адресов для панели и Dashboard. Авторизация сохраняется.
- [3] Whitelist only пропускает только явный список.
- [4] Local only использует Unix-сокет, созданный при переходе в этот режим.

### Управление · Management

- [5]/[6] добавляют и удаляют IPv4 или CIDR. `192.0.2.7/24` превращается в `192.0.2.0/24`. Сеть /0 охватывает весь IPv4. Удалять последнюю запись в Whitelist only нельзя. IP SSH может отличаться от адреса браузера.
- [7] обновляет DB-IP. Время статуса указано в UTC. Файл .bak рядом с MMDB хранит предыдущую проверенную копию. При штатном обновлении Nginx перечитывает базу в течение часа. Время сборки и время записи файла могут отличаться.
- [0] Назад в настройки сервера.

До [4] проверь разрешение SSH StreamLocalForwarding и права пользователя на каталог сокета. Оставь исходную сессию открытой. На клиенте подготовь туннель, затем проверь HTTPS с настоящим именем домена для SNI. Подставь свои адреса и секретный путь.

```sh
ssh -N -o ExitOnForwardFailure=yes -L 127.0.0.1:8443:/run/xpro-nginx/ssh/admin.sock user@server
curl --resolve panel.example:8443:127.0.0.1 https://panel.example:8443/PATH/
```

При потере доступа верни предыдущий режим из SSH. Standard расширяет доступ, учитывай это при восстановлении. Если откат не завершился, сохрани указанный каталог снимка и проверь `sudo nginx -t`, `sudo systemctl status nginx` и журнал. Не удаляй /run/xpro.lock. Команды `sudo lslocks` и `sudo ls -l /proc/PID/fd` помогают проверить владельца. Процесс предыдущей сборки может продолжать держать блокировку до своего завершения.

## English

Use a test VPS snapshot and keep a second SSH session open. Run the reviewed local file, avoid the clean install menu on an existing system. Confirm the browser address separately from the SSH peer. CIDRs are normalized and /0 covers all IPv4. Legacy Fail2ban exclusions are retained. The timestamp next to DB-IP is UTC, automatic MMDB reload may take an hour.

For Local only, prepare SSH forwarding as above, verify socket permissions and use the panel hostname for TLS. Keep the original SSH session open until verified. Restore the previous mode over SSH if needed. Standard removes the IP restriction. Preserve any reported recovery directory and check Nginx before retrying. Never unlink the lock to bypass a running transaction.


## Восстановление · Recovery

Перед изменениями сохраните за пределами VPS снимок диска, /etc/xpro, конфигурации служб и сертификаты в защищённом хранилище. Резерв SQLite создавайте в новой закрытой папке. Не копируйте только основной файл открытой БД при работающем WAL.

```bash
sudo -i
umask 077
dir=$(mktemp -d /root/xpro-backup.XXXXXXXX) || exit 1
sqlite3 -readonly -bail -cmd '.timeout 10000' /etc/x-ui/x-ui.db ".backup '$dir/panel.sqlite'" &&
sqlite3 -readonly -bail "$dir/panel.sqlite" 'PRAGMA integrity_check;'
```

Ожидается ok. Для восстановления сначала создайте копию текущего состояния, остановите x-ui и проверьте совместимость схемы. Используйте .restore из проверенной копии на тестовом клоне. Проверьте владельца БД, nginx -t, статусы служб и вход до возобновления трафика. Не подменяйте базу на работающей панели.

Use an off-host encrypted snapshot. The commands above create a separate WAL-aware SQLite backup and check integrity. Expect ok. Before restoring, snapshot the current state, stop x-ui and match the schema to the panel build. Test .restore on an isolated clone. Verify ownership, nginx -t, services and login before resuming traffic.
