# Серверная приёмка xpro 1.8.0-rc.1 на Proxmox и Debian 13

Исполняемый файл кандидата зафиксирован в коммите `f758ef50bc1de0a360a8edb878a80aa8daebdd64` ветки `develop/1.8.0`. SHA-256 `xpro.sh` — `5868a16aa855d2e6a436e0194650af852ba5b3add2ed15b105f9e43eca33a230`. Для тестов используйте актуальный коммит этой ветки с тем же SHA-256 скрипта. [Матрица транспортов](TRANSPORT_TESTS.md) · [Инструкция для iPhone](IOS_TROUBLESHOOTING.md)

| Испытание | Кто выполняет | Что считать успехом |
| --- | --- | --- |
| Bash, ShellCheck, Python, jq, CLI, Linux gateway и Unix-сокеты | GitHub Actions, при необходимости повтор на отдельной VM | Зелёный запуск для точного коммита кандидата |
| Проверка доступных конфигураций и состояния служб | Команды оператора на Home Lab | Обе конфигурации валидны, правильные слушатели и сокеты, все выбранные службы активны |
| Чистая установка, миграция, SSH, reboot и откат | Оператор на двух тестовых VM | Подключения и данные сохранены, повторный вход и восстановление проходят |
| Клиенты, доступ и трафик | Оператор с отдельной клиентской машины и iPhone | Реальные запросы и передача, проверка правил доступа и импортированных параметров |

В протоколе отмечайте `PASS`, `FAIL` или `BLOCKED` по каждому сценарию. Запишите UTC, ID тестовой VM, версию ОС, коммит, SHA-256, 3x-ui, Xray, Nginx и версию/ядро клиента. Пароли, ключи REALITY, UUID, приватные URL и снимки базы остаются на стенде.

## 1. Стенд и снимки Proxmox

Подготовьте две Debian 13 VM с разными ID. `xpro-clean` — для установки кандидата, `xpro-upgrade` — для установки официального 1.7.0 и обновления. Используйте отдельную сеть или последовательный запуск, если обе VM используют один внешний IP. При одновременном запуске разведите публичные адреса и DNS. Один прогон выполните на 1 ГБ RAM; по возможности повторите на 2 ГБ. Откройте веб-консоль Proxmox заранее.

На каждой VM убедитесь, что SSH доступен по фактическому порту, имя и адрес относятся к Home Lab, сеть и время исправны. Для установки нужны выделенные тестовые имена DNS A, публично достижимый TCP 80 для Let’s Encrypt HTTP-01 и TCP 443 для клиентов. Для каждого профиля REALITY и TCP+TLS, который требует отдельный SNI, подготовьте собственное имя. Если домашний WAN находится за CGNAT или провайдер блокирует TCP 80, отметьте установку как `BLOCKED`. Рабочие VPS и их DNS в этот прогон не входят.

На **хосте Proxmox**, для каждой тестовой VM отдельно:

~~~bash
read -rp 'ID тестовой VM: ' VMID
qm status "$VMID"
qm config "$VMID" | sed -n '/^name:/p; /^memory:/p; /^net/p'
# После сверки ID, имени VM и поддержки снимков хранилищем:
qm snapshot "$VMID" before-xpro --description 'Debian 13 before xpro acceptance'
qm listsnapshot "$VMID"
~~~

**Ожидается.** В списке есть `before-xpro`, имя VM тестовое. Для второго диска или passthrough проверьте, что снимок действительно покрывает все данные, которые будут меняться. Если хранилище не поддерживает снимки, используйте офлайн-резервирование из раздела 7. [Proxmox VE Administration Guide](https://pve.proxmox.com/pve-docs/pve-admin-guide.pdf)

## 2. Подготовить точные файлы

В **тестовой Debian VM**, под обычным администратором:

~~~bash
hostnamectl --static
. /etc/os-release
printf '%s %s\n' "$ID" "$VERSION_ID"
timedatectl show -p NTPSynchronized --value
sudo ss -lntp
sudo apt-get update
sudo apt-get install -y git curl ca-certificates

mkdir -p "$HOME/xpro-acceptance"
cd "$HOME/xpro-acceptance" || exit 1
git clone --branch develop/1.8.0 --single-branch https://github.com/sheijuro/xpro-deploy.git candidate
git -C candidate merge-base --is-ancestor f758ef50bc1de0a360a8edb878a80aa8daebdd64 HEAD
git -C candidate rev-parse HEAD
printf '%s  %s\n' 5868a16aa855d2e6a436e0194650af852ba5b3add2ed15b105f9e43eca33a230 candidate/xpro.sh | sha256sum -c

curl --proto '=https' --proto-redir '=https' -fL \
  https://github.com/sheijuro/xpro-deploy/releases/download/v1.7.0/xpro.sh \
  -o xpro-1.7.0-asset.sh
printf '%s  %s\n' b19b46ece63e7353e3f0c8126d9c907219ad75a82b15cf17063d0ed7576991b0 xpro-1.7.0-asset.sh | sha256sum -c
grep -E '^XPRO_(DISPLAY_)?VERSION=' candidate/xpro.sh xpro-1.7.0-asset.sh
~~~

**Ожидается.** Debian `13`, оба SHA-256 дают `OK`, `merge-base --is-ancestor` завершается с кодом 0, HEAD соответствует выбранному запуску CI, Asset сообщает `1.7.0`. При расхождении остановите прогон. Автоматический Source archive тега `v1.7.0` содержит другой скрипт и для миграции не используется. [Опубликованный Asset 1.7.0](https://github.com/sheijuro/xpro-deploy/releases/tag/v1.7.0)

Перед установкой на VM и с внешней клиентской машины проверьте тестовое имя. Подставьте **свой** домен Home Lab:

~~~bash
read -rp 'Основной публичный домен Home Lab: ' LAB_DOMAIN
getent ahostsv4 "$LAB_DOMAIN"
~~~

Сопоставьте A-запись с выделенным WAN-адресом. Настройте проброс на правильную VM. Доступность HTTP-01 подтвердит выпуск сертификата. На пустой VM отсутствие слушателя на 443 ожидаемо.

## 3. Автоматические проверки

Первичный результат — GitHub Actions `xpro checks` для ветки и коммита кандидата. Сохраните ссылку и итог запуска. Для локального повтора используйте **отдельный одноразовый Debian-клон**. Установка тестовых пакетов может запустить Nginx и меняет базовое состояние VM чистой установки. На x86-64 команда ниже использует тот же ShellCheck 0.11.0, что и CI, с проверкой SHA-256. [ShellCheck 0.11.0](https://github.com/koalaman/shellcheck/releases/tag/v0.11.0)

~~~bash
sudo apt-get update
sudo apt-get install -y nginx apache2-utils sqlite3 jq python3 curl util-linux xz-utils
(
  set -e
  cd "$HOME/xpro-acceptance/candidate"
  tools="$HOME/xpro-acceptance/tools"
  mkdir -p "$tools"
  archive="$tools/shellcheck-v0.11.0.tar.xz"
  curl --proto '=https' --proto-redir '=https' -fsSL --max-time 60 \
    https://github.com/koalaman/shellcheck/releases/download/v0.11.0/shellcheck-v0.11.0.linux.x86_64.tar.xz \
    -o "$archive"
  printf '%s  %s\n' 8c3be12b05d5c177a04c29e3c78ce89ac86f1595681cab149b65b97c4e227198 "$archive" | sha256sum -c
  tar -xJf "$archive" -C "$tools" shellcheck-v0.11.0/shellcheck
  bash -n xpro.sh
  "$tools/shellcheck-v0.11.0/shellcheck" --severity=warning xpro.sh
  python3 -B -m unittest discover -v -s tests
  python3 -B tests/transport_smoke.py
  python3 -B tests/cli_smoke.py
  python3 -B tests/menu_smoke.py
  python3 -B tests/migration_smoke.py
  python3 -B tests/panel_update_smoke.py
  sudo python3 -B tests/linux_gateway.py
  sudo python3 -B tests/linux_socket_lifecycle.py
)
~~~

**Ожидается.** Все команды завершаются с кодом 0. На Linux тесты `test_session_lock` проверяют EOF, SIGHUP, SIGTERM, SIGINT, удержание локальной блокировки во время тестового отката и недоверие к устаревшим метаданным. Отдельно проверяйте реальный SSH и systemd в разделе 5. Остановивший список тест локализуйте по последней команде, сохраните вывод без секретов.

## 4. Чистая установка и обновление

**VM xpro-clean.** Из интерактивного SSH или консоли:

~~~bash
cd "$HOME/xpro-acceptance" || exit 1
sudo bash ./candidate/xpro.sh
~~~

Выберите установку [1], тестовые имена, Dashboard и Fail2ban. Зафиксируйте режим порта 80 и административного доступа. Проверьте разделы 5 и 6. Ожидается выпуск валидных сертификатов, рабочая команда `sudo xpro`, доступ в панель и Dashboard, рабочая подписка и реальная передача через профиль.

**VM xpro-upgrade.** Установите Asset отдельно. Создайте тестовых VLESS/Trojan пользователей, несколько профилей, явно заданный ACL/whitelist, тестовый сайт и подписки. Добавьте хотя бы один ранее существовавший пользовательский override (`hosts` либо `externalProxy` для старой схемы). Импортируйте подписки и передайте тестовый файл до обновления.

~~~bash
cd "$HOME/xpro-acceptance" || exit 1
sudo bash ./xpro-1.7.0-asset.sh
~~~

После успешной базовой проверки сделайте согласованную резервную копию (раздел 7) и снимок `before-upgrade` с отключённой VM:

~~~bash
# Proxmox: в shell хоста, после сверки VMID и остановки именно xpro-upgrade
read -rp 'ID тестовой VM xpro-upgrade: ' VMID
qm config "$VMID" | sed -n '/^name:/p'
qm status "$VMID" | grep -qx 'status: stopped' &&
  qm snapshot "$VMID" before-upgrade --description 'Official xpro 1.7.0 asset with working test clients' &&
  qm start "$VMID"
~~~

Откройте новую SSH-сессию и запустите кандидат **поверх текущей установки**:

~~~bash
cd "$HOME/xpro-acceptance" || exit 1
sudo bash ./candidate/xpro.sh
~~~

Дождитесь главного меню и выйдите [0]. Пункт переустановки не нужен. Повторно откройте `sudo xpro`. В панели и на клиентах сверьте пользователей, UUID, подписки, домены, сертификаты, REALITY-ключи, fingerprint, overrides, сайт и выбранный режим доступа локально. Используйте прежние подписки до любого повторного импорта. Ожидается прежний трафик и прежние ACL; изменять настройки для получения `PASS` нельзя. Если ожидаемая миграция затронула формат данных, запишите причину и отдельно проверьте функциональную эквивалентность.

## 5. SSH, блокировка, Nginx, сокеты, reboot и защита

### 5.1. SSH и блокировка экземпляров

Держите консоль Proxmox и два отдельных SSH-сеанса A и B. В A откройте `sudo xpro`. В B исполните:

~~~bash
sudo xpro
printf 'exit=%s\n' "$?"
sudo stat -c '%i %a %U:%G' /run/xpro.lock
sudo fuser -v /run/xpro.lock
~~~

**Ожидается.** B получает отказ с ненулевым кодом, проверенным PID и временем UTC. Команда из подсказки `sudo ps -p … -o pid,ppid,tty,stat,lstart,comm` указывает на сеанс A. Запишите inode. В A оборвите именно соединение: в клиенте OpenSSH нажмите Enter, затем `~.`. При наличии только браузерной консоли используйте отдельное клиентское SSH-подключение. В B повторите `sudo xpro`: меню снова открывается, inode прежний. Оставьте `/run/xpro.lock` на месте.

Повторите в режиме записи памяти [4] → [2] → [2]. Отдельно нажмите Ctrl+C и Enter: запись завершается, строки остаются, меню A продолжает держать блокировку, B получает отказ. Повторите запись и оборвите SSH. B должен открыть меню и суметь начать запись. Для проверки SIGHUP/SIGTERM/SIGINT можно вручную отправить сигналы из B **только подтверждённому PID собственного простоящего тестового сеанса A**. Для каждого сигнала откройте новый A:

~~~bash
read -rp 'Подтверждённый PID собственного ожидающего сеанса A: ' XPRO_PID
sudo ps -p "$XPRO_PID" -o pid,ppid,tty,stat,lstart,comm
# Выберите одну команду после сопоставления PID и TTY с A:
sudo kill -s HUP "$XPRO_PID"
# Для двух отдельных повторов замените HUP на TERM или INT.
~~~

Сигналы активной операции руками не отправляйте. Для проверки обрыва при изменениях используйте отдельный снимок и согласованную одноразовую операцию, например добавление тестового подключения. Оборвите транспорт A, когда операция уже началась. Пока операция или откат реально выполняется, B должен получать отказ. После завершения сверьте Nginx, Xray, SQLite и клиентский трафик. Если действие успело завершиться до обрыва, этот сценарий не засчитывается. Для проверки удержания в управляемом окне используйте Linux unittest из раздела 3.

### 5.2. Службы и конфигурации

Выполните на обеих VM сразу после установки/обновления и повторите после reload, restart и reboot:

~~~bash
for unit in nginx x-ui fail2ban xpro-dashboard; do
  printf '%s: ' "$unit"
  sudo systemctl is-active "$unit"
done
sudo nginx -t
sudo ss -Hltnp 'sport = :443'
sudo ss -lntup
sudo ss -lxnp | grep -E '/run/(xpro-nginx|xpro-dashboard)/'
sudo stat -c '%a %U:%G %n' /run/xpro-nginx /run/xpro-nginx/gateway /run/xpro-nginx/ssh /run/xpro-dashboard/api.sock
sudo ufw status numbered
sudo fail2ban-client ping
sudo fail2ban-client status
sudo bash -c 'cd /usr/local/x-ui/bin || exit; shopt -s nullglob; bins=(./xray-linux-*); test -x "${bins[0]:-}" || exit 1; "${bins[0]}" run -test -config config.json'
~~~

**Ожидается.** Четыре выбранные службы `active`, Nginx и Xray принимают конфигурацию, публичный 443/TCP слушает Nginx. Xray inbounds, панель и подписки остаются на loopback. У Dashboard нет сетевого слушателя. В `/run/xpro-nginx/gateway` есть `http.sock`, `/run/xpro-dashboard/api.sock` существует. `/run/xpro-nginx/ssh/admin.sock` появляется в режиме Local only. Сверьте права и владельцев с [базовым чек-листом](SERVER_TEST.md#2-nginx-systemd-и-привилегии). UFW разрешает рабочий SSH-порт, 443 и только ожидаемое правило 80. Для порта 80 учтите выбранную политику Certbot. Fail2ban отвечает `pong`.

Проверка TLS и Dashboard с VM. Приведённый HTTPS URL относится к основному сайту, приватный путь в команды не подставляется.

~~~bash
curl --resolve "$LAB_DOMAIN:443:127.0.0.1" --max-time 10 -fsS -o /dev/null \
  -w 'status=%{http_code} HTTP=%{http_version}\n' "https://$LAB_DOMAIN/"
sudo curl --unix-socket /run/xpro-nginx/gateway/http.sock --max-time 5 -fsS -o /dev/null http://localhost/
sudo curl --unix-socket /run/xpro-dashboard/api.sock --max-time 5 -sS -o /dev/null \
  -w 'api=%{http_code}\n' http://localhost/api/summary
sudo -u nobody curl --unix-socket /run/xpro-nginx/gateway/http.sock --max-time 3 -sS -o /dev/null http://localhost/
~~~

**Ожидается.** Основной TLS проходит штатную валидацию и возвращает 200. Gateway отдаёт страницу. Прямой запрос к API без доверенного контекста получает 403. `nobody` не может открыть Unix-сокет gateway. Для проверки Dashboard войдите через браузер, проверьте сводку и выход. Повтор старой сессии после выхода должен быть отклонён. Убедитесь, что режимы [3] → [11] выбираются по новой нумерации. Для Whitelist only и Local only используйте второй адрес/клиент и консоль восстановления. [Проверка режимов и SSH forwarding](SERVER_TEST.md#3-режимы-доступа)

Для теста Fail2ban используйте только адрес из TEST-NET, отсутствующий в вашей сети:

~~~bash
sudo fail2ban-client status sshd
sudo fail2ban-client set sshd banip 192.0.2.5
sudo fail2ban-client status sshd
# Уберите тестовый адрес через Dashboard, затем проверьте CLI:
sudo fail2ban-client status sshd
# Если Dashboard не снял тестовый бан:
sudo fail2ban-client set sshd unbanip 192.0.2.5
~~~

Ожидаются отображение записи, отмена без изменений и подтверждённый разбан. С отдельной клиентской машины проверьте публичный TLS и локальные порты. Возьмите актуальные номера из `ss -lntup` на VM и убедитесь, что выбранное имя принадлежит Home Lab:

~~~bash
curl -4 --max-time 10 -fsS -o /dev/null -w 'public HTTPS=%{http_code}\n' "https://$LAB_DOMAIN/"
read -rp 'Локальные порты панели, подписок и inbound через пробел: ' -a LAB_LOCAL_PORTS
for port in "${LAB_LOCAL_PORTS[@]}"; do
  nc -4 -vz -w 3 "$LAB_DOMAIN" "$port"
done
~~~

Публичный HTTPS должен пройти, каждый локальный порт должен быть недоступен. Команда `nc` выполняется с внешнего тестового клиента, у которого установлен netcat. Если устанавливался Dashboard, временно остановите **только на lab VM** его API и проверьте отказ API при рабочем Nginx и клиентах, затем сразу верните службу:

~~~bash
sudo systemctl stop xpro-dashboard
# Проверить состояние Dashboard в браузере и передачу через VPN.
sudo systemctl start xpro-dashboard
sudo systemctl is-active xpro-dashboard
~~~

Для жизненного цикла отдельно выполните:

~~~bash
sudo nginx -t && sudo systemctl reload nginx
sudo systemctl restart nginx
sudo systemctl is-active nginx
sudo systemctl reboot
~~~

Переподключитесь через SSH, повторите команды раздела 5.2, вход в панель, Dashboard и клиентский тест. `journalctl -b -u nginx --no-pager` проверьте локально: новых ошибок bind, `EADDRINUSE` или стартового отказа быть не должно. Для испытания аварийного выключения используйте отдельный восстанавливаемый клон. Нормальный reboot и аварийный сценарий отмечайте отдельно.

## 6. Подключения и наблюдаемость

В [3] → [1] создайте необходимые стандартные и расширенные профили, сверяясь с [полной матрицей](TRANSPORT_TESTS.md). Минимум — шесть VLESS (TCP/gRPC/XHTTP × REALITY/TLS), WebSocket TLS, затем прежние комбинации Trojan и Shadowsocks. Для XHTTP REALITY проверьте все предлагаемые режимы. Создайте тестового клиента в [2] с нужными inbound. Проверьте URI и JSON в приложениях, которые поддерживают соответствующий формат. Сравните SNI, fingerprint и режим с фактически импортированными настройками.

На отдельном клиенте для каждого профиля включите туннель. Возьмите HTTPS URL **собственного тестового endpoint с небольшим файлом**, доступного через публичный интернет, и повторите:

~~~bash
read -rp 'Публичный HTTPS URL тестового файла: ' TEST_URL
curl --max-time 30 --retry 0 -fSs -o xpro-received.bin \
  -w 'http=%{http_code} connect=%{time_connect} total=%{time_total} bytes=%{size_download}\n' "$TEST_URL"
sha256sum xpro-received.bin
~~~

**Ожидается.** HTTP 200, совпадающий с исходником SHA-256, запрос на тестовом endpoint и рост счётчика выбранного inbound. Для выгрузки используйте тот же endpoint только если он рассчитан на приём тестовых данных. Повторите после reload, restart, reboot, обновления, периода простоя и краткого обрыва клиентской сети. Для iPhone пройдите [ручной сценарий](IOS_TROUBLESHOOTING.md), включая смену Wi‑Fi/LTE и проверку реального трафика. Если отдельный клиент, режим, ОС или сетевой профиль недоступен, отметьте эту ячейку как `BLOCKED`.

В `sudo xpro` выполните [4] → [3] для TCP, gRPC и XHTTP, затем [4] → [2]. Ожидаются статусы DNS/TLS/ALPN и совпадение маршрута SQLite/Xray для активного inbound. REALITY-проба из CLI проверяет target, а авторизацию и передачу фиксирует клиент. Запустите историю, дождитесь второго замера, остановите Ctrl+C, проверьте сводку и график. На копии проверьте, что временная остановка x-ui отображается как отказ. Затем снова запустите службу. История должна быть доступна только root, а вывод не должен содержать UUID, ключей и приватных путей.

~~~bash
sudo stat -c '%a %s %n' /root/xpro-memory.jsonl
~~~

Ожидаются права 600, размер до 4 МиБ, отдельные серии после смены PID. Для длительного теста ведите запись под нагрузкой и после простоя. Изменения RSS сопоставляйте с PSS, FD, сокетами и OOM.

## 7. Резервное копирование и откат

**Основной путь — согласованный образ всей тестовой VM.** На Proxmox остановите тестовую VM штатно через гостя или консоль. Проверьте статус и резервное хранилище, затем создайте отдельный архив. Остановленная VM устраняет рассогласование между SQLite, конфигурацией, сертификатами и файлами панели. Храните архив в закрытом хранилище.

~~~bash
# Хост Proxmox, после сверки VMID и имени тестовой VM.
qm status "$VMID"                    # Должно быть stopped
read -rp 'Имя резервного хранилища Proxmox: ' BACKUP_STORAGE
pvesm status
vzdump "$VMID" --mode stop --storage "$BACKUP_STORAGE" --compress zstd
pvesm list "$BACKUP_STORAGE" --vmid "$VMID"
~~~

**Дополнительная логическая копия перед обновлением.** Снимайте, когда администратор закончил изменения и активного сеанса xpro нет. Она удобна для диагностики и сверки. Храните её вместе с полным образом.

~~~bash
sudo bash <<'LAB_BACKUP'
set -eu
umask 077
backup=$(mktemp -d /root/xpro-lab-before-upgrade.XXXXXXXX)
sqlite3 -readonly -bail -cmd '.timeout 10000' /etc/x-ui/x-ui.db ".backup '$backup/x-ui.db'"
test "$(sqlite3 -readonly "$backup/x-ui.db" 'PRAGMA integrity_check;')" = ok
paths=()
for path in etc/xpro etc/xpro-lang etc/nginx etc/letsencrypt etc/ufw etc/fail2ban \
            etc/systemd/system usr/local/bin/xpro usr/local/x-ui usr/local/lib/xpro-dashboard; do
    if test -e "/$path"; then paths+=("$path"); fi
done
tar --acls --xattrs -C / -cpf "$backup/settings.tar" "${paths[@]}"
(cd "$backup" && sha256sum x-ui.db settings.tar > SHA256SUMS && sha256sum -c SHA256SUMS)
printf 'Root-only backup: %s\n' "$backup"
LAB_BACKUP
~~~

**Ожидается.** Контрольные суммы `OK`, SQLite `ok`. Копии содержат учётные данные. Не оставляйте их в Git, общей папке или пользовательском отчёте. Логическая копия создаётся без изменения рабочей БД; восстановление отдельных файлов поверх другой версии не используется как штатный откат.

**Репетиция отката.** Отключите тестовую VM от публичного клиентского трафика. Зафиксируйте результат неудачной операции и при необходимости сделайте отдельный снимок для расследования. Сначала предпочтительно восстановить архив посредством `qmrestore` на **новый тестовый ID** и с изолированной сетью. Запуск двух копий с одинаковыми IP и данными допустим только в изоляции.

~~~bash
# Хост Proxmox. Оригинальная VM сохраняется. Клон пока не запускать.
read -erp 'Путь к архиву vzdump: ' BACKUP_ARCHIVE
read -rp 'Новый свободный VMID: ' RESTORE_VMID
read -rp 'Хранилище дисков клона: ' RESTORE_STORAGE
qmrestore "$BACKUP_ARCHIVE" "$RESTORE_VMID" --storage "$RESTORE_STORAGE" --unique 1
qm config "$RESTORE_VMID"
# В UI Proxmox отключить/перенести сетевой адаптер в лабораторный сегмент.
~~~

Для отката **самой одноразовой VM xpro-upgrade** используйте `qm rollback` только после проверки ID, имени и снимка. Откат заменяет текущее состояние дисков. Сначала остановите VM. Выполните блок в подоболочке, чтобы при неверном подтверждении не завершать SSH-сеанс:

~~~bash
(
  set -e
  qm status "$VMID"
  qm config "$VMID" | sed -n '/^name:/p'
  qm listsnapshot "$VMID"
  qm status "$VMID" | grep -qx 'status: stopped'
  read -rp "Чтобы заменить состояние VM $VMID, введите rollback-$VMID: " CONFIRM
  test "$CONFIRM" = "rollback-$VMID"
  qm rollback "$VMID" before-upgrade
  qm start "$VMID"
)
~~~

После загрузки проверьте отображение 1.7.0 в меню, прежние сертификаты, учётные записи, доступ, подписки, HTTPS и трафик. На VM повторите проверки раздела 5.2 и `sudo sqlite3 -readonly /etc/x-ui/x-ui.db 'PRAGMA integrity_check;'` — ожидается `ok`. Если откат не возвращает работоспособность, зафиксируйте `FAIL` и продолжайте расследование на клоне.

## 8. Что передать для решения о Stable

- Ссылку и статус GitHub Actions, HEAD и SHA-256 реально проверенного файла.
- Результаты для clean и upgrade с ключевыми показателями и отмеченными ручными шагами, включая SSH, reboot, Nginx, UFW, Fail2ban, откат и iPhone.
- Для `FAIL` или `BLOCKED` — команду, ожидаемый и наблюдаемый результаты, версии компонентов и обезличенный вывод.

Приёмка закрывается после обязательных `PASS`. При наличии `FAIL` или `BLOCKED` остаётся кандидат. После приёмки Stable оформляется без функциональных изменений, с совпадающими SHA-256 скрипта в теге и скачанном release Asset.
