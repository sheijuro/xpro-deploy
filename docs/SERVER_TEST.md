# Приёмка xpro 1.7.0 RC

Для проверки 1.8.0-rc.1 начните с [матрицы транспорта и миграции](TRANSPORT_TESTS.md) и исходного `xpro.sh` из Assets релиза v1.7.0. Сценарий ниже с 1.6.0 относится к исторической миграции v1.7.0. Для кандидата также пройдите проверку блокировки сеанса.

Для Debian 13 в Proxmox используйте [пошаговый сценарий Home Lab](HOME_LAB_ACCEPTANCE.md).

Статус — сценарий для выполнения. Локальные тесты Windows не заменяют эти проверки. Работайте на одноразовых VPS с доступом к консоли провайдера и второй SSH-сессией. Не пересылайте содержимое БД, конфиги, nginx -T, HAR, реальные токены или URL. Примеры адресов заменяйте своими. Все команды ниже выполняет администратор на тестовом стенде.

## Блокирующая проверка · восстановление и reboot

Предыдущий RC прошёл первый сценарий VLESS + XHTTP + REALITY (одно измерение 618 мс), затем потерял Nginx на reboot. Администратор повторно проверил исправление на внешней тестовой VPS. Обновление прежнего 1.7.0 RC, восстановление без переустановки, перенос сокетов и обычный reboot прошли. После загрузки активны nginx, x-ui, fail2ban и xpro-dashboard, новых EADDRINUSE нет. Работали сайты, панель, Dashboard, подписки и VLESS + XHTTP + REALITY. Слушатели, UFW и запуск записи истории наблюдались на сервере. Ниже — процедура повторения на итоговом файле и оставшиеся интеграционные проверки.

1. На тестовой VPS используйте консоль провайдера и вторую SSH-сессию. Сохраните снимок VPS и подготовьте проверенную локальную копию текущего `xpro.sh`. Перенесите её на тестовую VPS и сравните `sha256sum` с локальным SHA-256.
2. Снимите локальный статус `systemctl status nginx`, `journalctl -b -u nginx`, `ss -xlpn` и `ss -Hltnp 'sport = :443'`. Наличие файла проверьте `stat`, наличие владельца — по `ss`. Сохраните данные диагностики у себя. Оставьте существующие файлы сокетов на месте.
3. Запустите `sudo bash ./xpro.sh` в интерактивном терминале. Миграция выполняется до меню, включая случай failed nginx.service. Если systemd сообщает `start-limit-hit`, после проверки конфигурации сбросьте счётчик через `sudo systemctl reset-failed nginx` и повторно запустите скрипт. При сообщении об ошибке проверьте журнал и каталоги `/root/.xpro-nginx-sockets.*`. При незавершённом откате восстановите согласованный снимок через консоль. Откат на ранний RC возвращает риск отказа при загрузке.
4. После миграции выполните проверки ниже. Из разрешённой сети откройте панель, обновите существующую подписку, войдите в Dashboard и передайте трафик через существующий VPN-профиль. Повторите проверку запрета админских маршрутов из неразрешённой сети. Для Local only используйте новый путь SSH-сокета.

```bash
sudo systemctl is-active nginx x-ui fail2ban xpro-dashboard
sudo nginx -t
sudo ss -Hltnp 'sport = :443'
sudo ss -xlpn | grep -E '/run/(xpro-nginx|xpro-dashboard)/'
sudo stat -c '%a %U:%G %n' /run/xpro-nginx{,/gateway,/ssh} /run/xpro-dashboard/api.sock
sudo curl --unix-socket /run/xpro-nginx/gateway/http.sock --max-time 5 -fsS -o /dev/null http://localhost/
```

5. Повторите проверки после `systemctl reload nginx`, `systemctl restart nginx` и цикла stop/start Nginx. Ожидаются 0750 root:www-data для gateway, 0700 root:root для ssh и 0660 root:www-data для API. Внешний доступ должен вернуться после запуска. Для контрольного сбоя API остановите `xpro-dashboard`, проверьте ошибку API Dashboard и рабочие VPN, панель и подписку, затем запустите backend и проверьте новый вход.
6. Сделайте обычный reboot из консоли одноразовой VPS. После загрузки проверьте `journalctl -b -u nginx`, фактическое состояние служб, порт 443, сокеты, права и все клиентские маршруты из шага 4. Повторите на отдельном восстанавливаемом клоне после аварийного выключения через консоль провайдера. Проверки с SIGKILL, искусственным конфликтом runtime-пути и повреждением прав проводите на изолированном клоне. Проверьте отсутствие unlink активного чужого сокета и отказ при недоступном backend без открытия админских маршрутов.
7. Повторите на чистой установке, обновлении с предыдущего RC и с 1.6.0. Сверьте пользователей, домены, сертификаты, режимы, пароли и подписки до и после. На восстанавливаемом клоне проверьте откат после ошибки запуска. `nginx -t` — проверка конфигурации. Результат приёмки определяется реальным слушателем и прохождением клиентского трафика.

Для диагностики TLS target с самой VPS используйте `openssl s_client -connect 127.0.0.1:9443 -servername REALITY_DOMAIN -verify_hostname REALITY_DOMAIN -verify_return_error` с фактическим именем. Параллельно проверьте Xray-подключение и сопоставьте время ошибок клиента и журналов Nginx. Единичное сообщение TLS не устанавливает причину отказа запуска.

На Linux дополнительно запустите, остановите и просмотрите историю Xray, проверьте разрыв SSH, повторный запуск и удаление с подтверждением. Для LLMNR сравните `systemd-analyze cat-config systemd/resolved.conf`, `resolvectl status`, `getent ahostsv4 github.com`, `ufw status verbose` и `ss -lntup`. Проверяйте опцию с дефолтным «нет», с явным согласием и с пользовательским drop-in. После удаления xpro сверяйте сохранность пользовательского файла и прежнее состояние DNS. Для памяти на проблемном сервере сравнивайте PSS, anonymous, FD и TCP по времени, включая нагрузку и простой.

## 1. Стенды

Проверить как минимум Debian 12/13 и Ubuntu 22.04/24.04, отдельно Ubuntu 26.04, если заявляется поддержка. Один стенд с 1 ГБ RAM. Подготовить DNS A-записи основного и дополнительных доменов, собственный HTTPS-узел для проверки трафика, тестового пользователя и два адреса клиента. Нужны открытые SSH, 443 и доступ для HTTP-01. Создать снимок VPS.

Передать проверенную локальную папку с кандидатом и тестами, не скачивать main вместо RC. Сравнить SHA-256 с локальной копией. Из корня проекта выполнить

```bash
sha256sum xpro.sh
bash -n xpro.sh
python3 -B -m unittest discover -s tests
python3 -B tests/migration_smoke.py
sudo bash ./xpro.sh
```

- **Чистая установка.** На пустом стенде выбрать установку, два домена, Fail2ban с dashboard и Standard. Сохранить выданный пароль при показе. Проверить повторный запуск из меню.
- **Обновление.** На втором стенде сначала установить проверенную 1.6.0. Создать тестовых пользователей VLESS и Trojan, XHTTP, собственные hosts и знакомый сайт-заглушку. Проверить подписки. Включить GeoIP, добавить свой IPv4. Сделать снимок и выполнить блок сравнения ниже. Запустить `sudo bash ./xpro.sh` из корня проверенной копии кандидата, дождаться меню и выйти. НЕ выбирать переустановку. Затем повторить запуск, сверить отпечатки. Повторить миграцию на клоне без GeoIP. Для старой схемы без hosts проверить externalProxy.

Сравнение до и после обновления выполнять в одном закрытом root-терминале при остановленной клиентской нагрузке. Отпечатки только локальные. Архивы и вывод хранить приватно.

```bash
sudo -i
umask 077
fingerprint() {
  python3 - <<'PY'
import hashlib,json,sqlite3
db=sqlite3.connect('file:/etc/x-ui/x-ui.db?mode=ro',uri=True)
assert db.execute('pragma integrity_check').fetchone()[0]=='ok'
for table in ('inbounds','hosts','clients','client_traffics','users'):
    cols=[r[1] for r in db.execute('pragma table_info('+table+')')]
    if not cols: continue
    keep=[c for c in cols if c in ('id','inbound_id','email','uuid','password','sub_id','protocol','port','listen','tag','settings','stream_settings','username') or table=='hosts']
    if not keep: continue
    values=sorted(json.dumps(row,default=str) for row in db.execute('select '+','.join('"'+c+'"' for c in keep)+' from '+table))
    print(table,len(values),hashlib.sha256(json.dumps(values).encode()).hexdigest())
PY
  for f in /etc/xpro/state.env /etc/xpro/whitelist.txt /etc/nginx/.htpasswd-f2b /etc/ufw/user.rules /etc/ufw/user6.rules; do
    if test -f "$f"; then sha256sum "$f"; fi
  done
}
fingerprint > /root/before.rc
# После миграции, до изменения пароля или настроек
fingerprint > /root/after.rc
diff -u /root/before.rc /root/after.rc
```

Ожидаются неизменные данные и рабочие прежние URL. Дополнительно сравнить локально домены и сроки сертификатов, контрольные суммы страниц заглушек, ignoreip, правила UFW и cron. В `/root/xpro-summary.txt` не должно остаться паролей dashboard в распознанных блоках. Пароль панели и сторонние копии остаются. Старая вкладка должна потребовать повторный вход.

## 2. Nginx, systemd и привилегии

```bash
sudo nginx -t
sudo systemd-analyze verify /etc/systemd/system/xpro-dashboard.service
sudo systemctl is-active nginx x-ui fail2ban xpro-dashboard
sudo systemctl show xpro-dashboard -p MainPID -p TasksCurrent -p NoNewPrivileges -p ProtectSystem
sudo ss -lntup
sudo ss -lxnp | grep -E 'xpro-(gateway|dashboard|ssh)'
sudo namei -l /run/xpro-nginx/gateway/http.sock /run/xpro-dashboard/api.sock
sudo stat -c '%a %U:%G' /usr/local/lib/xpro-dashboard/key.env /etc/nginx/.htpasswd-f2b
p=$(systemctl show -p MainPID --value xpro-dashboard)
ps -o pid,ppid,user,group,nlwp,comm -p "$p" --ppid "$p"
sudo curl --unix-socket /run/xpro-dashboard/api.sock -sS -o /dev/null -w '%{http_code}\n' http://localhost/api/summary
sudo -u nobody curl --unix-socket /run/xpro-nginx/gateway/http.sock --max-time 3 http://localhost/
sudo -u xpro-dash test ! -r /usr/local/lib/xpro-dashboard/key.env
sudo -u xpro-dash test ! -w /run/fail2ban/fail2ban.sock
sudo fail2ban-client ping
sudo ufw status
sudo certbot certificates
sudo certbot renew --dry-run
```

Ожидаются конфигурация без ошибок, активные службы, root-брокер и дочерний xpro-dash без дополнительных групп. У дочернего процесса CapEff=0 и NoNewPrivs=1 в /proc/PID/status. Каталог шлюза root:www-data 0750, API-сокет root:www-data 0660, key.env root 0600, htpasswd root:www-data 0640. Прямой запрос без ключа получает 403, nobody не соединяется. Проверить реальные пути сокета Fail2ban. Снаружи порты 63034, 63035, 7443, 9443, внутренние порты панели, подписки и inbound недоступны. После перезагрузки повторить проверки.

На одноразовом Linux runner с nginx, apache2-utils, Python и curl выполнить `sudo python3 -B tests/linux_gateway.py`. Тест поднимает отдельный Nginx, использует nobody и тестовую БД без реального разбана. Это не тест защищённого systemd unit.

## 3. Режимы доступа

Настройки [3] → [11]. Каждый раз повторять вход в оба интерфейса, проверку подписки и HTTPS через VPN. Проверить варианты с завершающим слэшем и без него. У разрешённого клиента проверить заголовки командой ниже. На запрещённом адресе повторить с поддельными X-Real-IP и X-Forwarded-For. Подмена не должна открыть форму. Не оставлять реальные пути в истории shell.

```bash
read -rp 'Domain: ' DOMAIN
read -rsp 'Dashboard path without slashes: ' DASH; echo
curl -sS -D - -o /dev/null "https://$DOMAIN/$DASH/"
curl -sS -o /dev/null -w '%{http_code}\n' -H 'X-Real-IP: 127.0.0.1' -H 'X-Forwarded-For: 127.0.0.1' "https://$DOMAIN/$DASH/api/summary"
```

| Режим | Ожидаемый результат |
|---|---|
| [2] Standard | 200 на форме с обеих сетей. API без сессии 403 |
| [1] GeoIP | Разрешённая страна и whitelist получают форму, прочие соединения закрываются |
| [3] Whitelist only | После добавления IP через [5] только он получает форму. Удаление последней записи через [6] не открывает доступ всем |
| [4] Local only | Оба публичных административных пути закрыты даже для whitelist. При 444 curl может показать 000 и empty reply |
| [7] Обновить базу GeoIP | После обновления повторно проверить выбранный режим и доступ подписок |

### SSH

На клиенте с правом SSH-доступа к удалённому Unix-сокету запустить

```bash
ssh -NT -o ExitOnForwardFailure=yes -L 127.0.0.1:8443:/run/xpro-nginx/ssh/admin.sock admin@VPS
```

Каталог на сервере по умолчанию доступен root. При входе непривилегированным администратором с sudo можно временно дать только ему право прохода через каталог, если доступен setfacl. Команды на VPS от имени этого администратора

```bash
sudo setfacl -m "u:$(id -un):--x" /run/xpro-nginx/ssh
# После теста
sudo setfacl -x "u:$(id -un)" /run/xpro-nginx/ssh
```

После restart или reboot временный ACL нужно выдать снова при необходимости. Снять ACL после проверки. Не включать парольный root SSH. Сервер SSH должен разрешать stream-local forwarding. В другом терминале клиента

```bash
curl --resolve "$DOMAIN:8443:127.0.0.1" -sS -o /dev/null -w '%{http_code}\n' "https://$DOMAIN:8443/$DASH/"
```

Для браузера временно направить основной домен на 127.0.0.1 только в тестовом профиле клиента, открыть https://домен:8443/путь/ и проверить сертификат, вход, обновление и выход. Восстановить DNS клиента. При ошибке вернуться по SSH в `sudo xpro` → [3] → [11] → [2]. Не отключать firewall.

## 4. Аутентификация и нагрузка

1. Проверить в DevTools CSP, DENY, no-referrer, nosniff, Permissions-Policy, X-Robots-Tag и no-store для HTML/API. Форма не загружает графики до входа. Отсутствуют запросы на CDN. Убедиться, что iframe заблокирован.
2. Проверить неправильный пароль, затем шесть быстрых попыток с одного IP. Ожидать 403 и затем 429. После паузы войти с правильным паролем. Basic используется только при входе. Проверить старый APR1 при наличии и смену на bcrypt. Не передавать реальные секреты через команды, скриншоты или HAR.
3. В локальном редакторе запросов браузера проверить повтор summary после logout, смены пароля, рестарта API и через 31 минуту. Каждый раз ожидается 403. POST с чужим Origin, отсутствующим X-Requested-With и неверным типом unban отклоняется. Для несуществующего jail и некорректного IPv4 ожидать 400, для debug, посторонних файлов и traversal не должно быть выдачи привилегированных данных. Повторить с поддельными X-Xpro-User и X-Xpro-Gateway.
4. Для работающего тестового jail выполнить `sudo fail2ban-client set sshd banip 192.0.2.5`, убедиться в наличии записи через `sudo fail2ban-client status sshd`. Проверить поиск, страницу, отмену и подтверждение разбана. Проверить исчезновение в CLI. При необходимости убрать тестовый бан командой `sudo fail2ban-client set sshd unbanip 192.0.2.5`. Никогда не блокировать адрес администратора.
5. Открыть несколько вкладок. Сравнить TasksCurrent, нагрузку, паузы при входе и поведение при недоступном Fail2ban. Допускается отказ при перегрузке, бесконтрольного роста потоков быть не должно. Проверить прекращение автоопроса скрытой вкладки, reduced motion, клавиатуру и реальный телефон. Проверить `sudo journalctl -t xpro_security --since '10 minutes ago'`. Ожидаются типы событий и статусы без секретов. Проверить лимиты хранения journald и возможное дублирование в rsyslog.

## 5. Сетевая матрица и XHTTP

Создать по одному свежему inbound для VLESS и Trojan с XHTTP Reality, затем для VLESS, Trojan и Shadowsocks с XHTTP TLS. Контрольные варианты TCP Reality/TLS, WS TLS и gRPC Reality/TLS. Указать версии клиента, его ядра, панели, Nginx и активного Xray. Сначала проверить новое подключение, затем повторное сохранение, изменение защиты, удаление и повторное создание на тестовых записях.

```bash
openssl s_client -connect "$DOMAIN:443" -servername "$DOMAIN" -alpn h2,http/1.1 </dev/null 2>/dev/null | grep -E 'ALPN protocol|Verify return code'
sudo sqlite3 -readonly /etc/x-ui/x-ui.db "SELECT protocol,json_extract(stream_settings,'$.network'),json_extract(stream_settings,'$.security'),json_extract(stream_settings,'$.xhttpSettings.mode'),count(*) FROM inbounds GROUP BY 1,2,3,4;"
```

Для основного домена ожидаются h2 и действительный сертификат. Это не тест Reality. Сопоставить локально БД, фактический config.json, URI и JSON-подписку после импорта. Сверить внешний :443, path, host, mode, TLS/SNI, Reality public key и shortId, отсутствие серверного privateKey и acceptProxyProtocol на клиенте. Проверить старые externalProxy и overrides hosts. Для Reality нужен PROXY на серверном сокете. Для TLS Nginx передаёт h2c без PROXY. Исключить лишний flow, несовместимый импорт SS и незаметный direct fallback.

На клиенте с выбранным outbound отключить обход прокси. Указать реальный локальный SOCKS-порт.

```bash
proxy=socks5h://127.0.0.1:1080
read -rp 'Controlled HTTPS test URL: ' URL
curl --noproxy '' --proxy "$proxy" --max-time 30 -fsS -o /dev/null -w '%{http_code} %{time_starttransfer} %{size_download}\n' "$URL"
```

Проверить счётчики именно этого inbound, адрес выхода на своём HTTPS-узле, передачу файла в обе стороны и его SHA-256. Повторить для точного URL измерителя клиента и второго импортера. Отдельно проверить длинный поток и packet-up HTTP/1.1 при поддержке. Пустой индикатор при рабочем трафике ещё не локализует ошибку UI.

**Изоляция.** На тестовой VPS запустить из пустого каталога `python3 -m http.server 18081 --bind 127.0.0.1`. Убедиться локально, что он отвечает. Через клиентский SOCKS выполнить `curl --noproxy '' --proxy "$proxy" --max-time 5 http://127.0.0.1:18081/`. Ожидается отсутствие запроса в журнале сервера. Повторить с подконтрольным DNS-именем, резолвящимся в loopback, и контролируемым адресом собственной тестовой приватной сети. Не обращаться к реальным metadata и чужим подсетям. Link-local и metadata проверять через имитатор в изолированной лаборатории. Любой доступ к непредусмотренной внутренней службе блокирует выпуск. Остановить тестовый HTTP-сервер.

## 6. Память и откат

```bash
p=$(pgrep -o -x 'xray-linux-.*')
sudo grep -E 'VmRSS|RssAnon|Threads|VmSwap' "/proc/$p/status"
sudo grep -E '^(Pss|Anonymous|Swap):' "/proc/$p/smaps_rollup"
sudo ls -1 "/proc/$p/fd" | wc -l
sudo ss -Hntup | grep -F "pid=$p," | wc -l
free -k
sudo journalctl -kb --grep='oom-kill|Out of memory|Killed process'
```

При нескольких ядрах взять PID из [4] → [2] → [1]. Сверить метрики в один момент. ss без -a не показывает все слушатели. Повторить три цикла нагрузки и 15–30 минут простоя на сервере без XHTTP. Сравнить PID, PSS, RssAnon, swap, FD и TCP. В [4] → [2] → [2] собрать длительную серию. Убедиться, что таймер движется в одной строке, следующий замер появляется через пять минут, а Ctrl+C сохраняет замеры и возвращает к меню через Enter. Проверить `sudo stat -c '%a %s' /root/xpro-memory.jsonl` (600, максимум 4194304 байта). Просмотреть через [3], затем удалить через [4]. Исключить сырые строки журналов и данные клиентов.

**Сбой миграции только на восстанавливаемом клоне.** Сохранить снимок 1.6.0. В отдельной копии RC перед строкой `dash_revision > /usr/local/lib/xpro-dashboard/revision` вставить `return 1` в dash_publish. Запустить копию и проверить предупреждение, прежние файлы, unit, включённость службы, nginx -t, вход старым паролем и клиентский трафик. Восстановить снимок перед проверкой оригинала RC. При неудачном rollback оставить каталог восстановления закрытым для root. Для возврата восстанавливать весь согласованный снимок, включая SQLite, Nginx, unit, API и веб-ресурсы.

**Критерий выпуска.** По каждой ОС сохранить версии, результаты и исключения без секретов. Блокирующие условия — потеря доступа или данных, обход ACL/авторизации, незапланированная внутренняя связность, сбой отката, несовместимый импорт или фактический отказ передачи. Без измерений не закрывать вопросы latency и памяти.

## Блокировка сеанса

1. Откройте xpro по SSH и из второго сеанса попробуйте запустить ещё один экземпляр. У второго должны быть видны PID, время запуска в UTC и подсказка `ps`. Сверьте PID и TTY первого экземпляра.
2. Оборвите первый SSH-сеанс на меню. Повторный запуск должен открыться с тем же файлом `/run/xpro.lock`. Повторите при записи истории памяти, затем убедитесь, что запись из нового сеанса можно запустить. Отдельно проверьте, что `Ctrl+C` останавливает историю и оставляет меню активным.
3. В одноразовом стенде прервите SSH во время изменения конфигурации, пока операция или откат ещё выполняется. Второй запуск должен быть заблокирован. После завершения сверьте Nginx, 3x-ui и результат последней операции. Для старых сеансов без подтверждённых метаданных воспользуйтесь `sudo fuser -v /run/xpro.lock`. Оставьте файл на месте.

## Проверка итогового файла перед публикацией

- На Linux прогнать CI и проверить чистые установки Debian и Ubuntu. Для выпуска 1.8.0 проверить обновление официального asset v1.7.0. Сверить состояние после обычного и аварийного reboot, остановки API, перезапусков и контролируемого отката.
- Повторить транспортную матрицу на клиентах, включая TCP, WebSocket, gRPC и сценарии XHTTP. Сравнить реальный трафик со значением latency в клиенте.
- В обоих языках открыть [4] → [1], проверить возврат по Enter и отсутствие вопроса о диагностике. Открыть [4] → [2], пройти все четыре действия и возвраты [0]. Для [1] проверить JSON с правами 0600. Для [2] проверить Ctrl+C, разрыв SSH и повторный запуск после разрыва. Для [4] проверить оба ответа на подтверждение.
- Сверить политику админского доступа, сессии Dashboard и права Unix-сокетов после каждого обновления. Подготовить длительную серию Xray в нагрузке и простое на машине с наблюдавшимся ростом памяти.
- После приёмки убедиться, что стабильный тег указывает на проверенный коммит. Сверить байты из `git cat-file blob v1.8.0:xpro.sh` со скриптом, предназначенным для Assets. SHA-256 исходника из тега, локального файла поставки и скачанного Assets должен совпадать. Сверить отображаемую версию во всех трёх экземплярах.
