#!/bin/bash
###############################################################################
# xpro.sh — 3x-ui (MHSanaei) за Nginx stream/SNI на Debian, с CLI-меню
#
# Архитектура (весь внешний трафик — только 443/tcp, только IPv4):
#   Интернет ──443──> nginx stream (ssl_preread, SNI-роутинг, proxy_protocol)
#       ├─ SNI = домен Reality-inbound'а ──> 127.0.0.1:<порт>   (Xray, Reality)
#       └─ всё остальное ──> 127.0.0.1:7443 (nginx https, основной домен):
#             /<секрет>/         → панель 3x-ui          (127.0.0.1)
#             /<секрет>/         → подписка / JSON        (127.0.0.1)
#             /<секрет>/         → дашборд Fail2ban       (Unix socket)
#             /<путь inbound'а>  → gRPC/XHTTP inbounds    (127.0.0.1, TLS снимает nginx)
#             /                  → сайт-заглушка
#   Reality target (свой же сайт) ─> 127.0.0.1:9443 (nginx https без proxy_protocol)
#
#   Конфигурация nginx всегда пересобирается из базы x-ui.db, поэтому остаётся
#   согласованной с панелью после добавления/изменения подключений.
#
# Запуск:  sudo bash xpro.sh
###############################################################################

# Запуск без прав root не ошибка: скрипт сам перезапускает себя через sudo,
# система штатно спросит пароль пользователя и пустит в меню.
if [[ $EUID -ne 0 ]]; then
    if command -v sudo >/dev/null 2>&1; then
        exec sudo bash "$(readlink -f "$0" 2>/dev/null || echo "$0")" "$@"
    fi
    echo "Run as root / Запустите от root: su -c 'bash $0'"
    exit 1
fi

# UTF-8 локаль нужна для кириллицы в case-шаблонах и для эмодзи (C.UTF-8 есть в Debian всегда)
export LC_ALL=C.UTF-8
set -uo pipefail

# ─── Константы ───────────────────────────────────────────────────────────────
XPRO_VERSION="1.8.0"
XPRO_DISPLAY_VERSION="${XPRO_VERSION}-rc.1"
XUIDB="/etc/x-ui/x-ui.db"
XUI_DIR="/usr/local/x-ui"
STATE_DIR="/etc/xpro"
STATE_FILE="${STATE_DIR}/state.env"
SUMMARY_FILE="/root/xpro-summary.txt"
WWW_PORT=7443            # nginx https c proxy_protocol (приём из stream)
TARGET_PORT=9443         # nginx https без proxy_protocol (Reality target)
FB_H1_PORT=7080          # nginx http без TLS: fallback для подключений TCP+TLS (HTTP/1.1)
FB_H2_PORT=7081          # то же для HTTP/2 без шифрования (h2c)

# Порт 80: open — открыт всегда (редирект на HTTPS, как у обычного сайта);
#          closed — закрыт, открывается только на время выпуска и продления сертификатов.
PORT80_MODE="open"

# Шифрованный DNS для самой системы (DNS over TLS через systemd-resolved)
DOT_CONF="/etc/systemd/resolved.conf.d/xpro-dot.conf"
LLMNR_CONF="/etc/systemd/resolved.conf.d/99-xpro-llmnr.conf"
PUBLISH_PANEL=y          # панель всегда публикуется через nginx по секретному пути
FINGERPRINT="firefox"    # uTLS-отпечаток во всех Reality-настройках

# Fail2ban и дашборд статистики (дашборд слушает только loopback, наружу — через nginx на 443)
DASH_PORT=63034
DASH_ROOT="/var/www/f2b"
DASH_NGINX_CONF="/etc/nginx/conf.d/f2b-dash.conf"
DASH_HTPASSWD="/etc/nginx/.htpasswd-f2b"
DASH_GEN="/usr/local/bin/f2b-dash.sh"
DASH_CRON="/etc/cron.d/f2b-dash"
F2B_JAIL_LOCAL="/etc/fail2ban/jail.local"

# GeoIP-защита админ-панелей (панель 3x-ui и дашборд; VPN и подписки не затрагиваются)
GEOIP_ALLOW_COUNTRY="RU"
GEOIP_DB="/usr/share/GeoIP/dbip-country-lite.mmdb"
GEOIP_CONF="/etc/nginx/conf.d/xpro-geoip.conf"
GEOIP_UPDATER="/usr/local/bin/xpro-geoip-update.sh"
GEOIP_CRON="/etc/cron.d/xpro-geoip"
WHITELIST_FILE="${STATE_DIR}/whitelist.txt"

# Значения по умолчанию; реальные приходят из state.env
F2B_PATH=""              # секретный путь дашборда (пусто = дашборд не установлен)
GEOIP_ENABLED="n"
ADMIN_MODE=standard
DASH_SOCKET=/run/xpro-nginx/gateway/http.sock
NGINX_RUNTIME_UNIT=/etc/systemd/system/nginx.service.d/60-xpro-runtime.conf
release_stage=""

# Сайты-заглушки встроены в скрипт (см. site_template): из интернета ничего не скачивается
SITE_COUNT=25
# У каждого домена своя заглушка: основной домен — в /var/www/html, остальные — в отдельных папках.
SITES_ROOT="/var/www/xpro-sites"
SITES_MAP="${STATE_DIR}/sites.map"      # строки вида «домен<TAB>номер страницы» (или custom)

# ─── Вывод ───────────────────────────────────────────────────────────────────
# Язык интерфейса: ru | en. Выбор сохраняется в файле и переживает переустановку.
XLANG="ru"
ESC=$'\e'
LANG_FILE="/etc/xpro-lang"

# L "русский" "english" — строка на текущем языке (если перевода нет, остаётся русский)
L() { if [[ $XLANG == en && -n "${2:-}" ]]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }

# say "русский" "english" — echo -e на текущем языке
# Номера пунктов во всех меню и подменю («[1]», «[a]», «1)») и заголовки «── … ──» красятся
# в зелёный автоматически — так оформление одинаковое везде, и ни один пункт не выпадает.
# Строки, у которых цвет уже задан явно (например, красные пункты удаления), не трогаются.
say() {
    local s re_item='^([[:space:]]*)(\[[0-9]+\]|\[[a-zA-Z]\]|[0-9]+\))(.*)$' re_head='^([[:space:]]*)(──.*──)[[:space:]]*$'
    s=$(L "$@")
    if [[ $s =~ $re_item ]]; then
        s="${BASH_REMATCH[1]}${ESC}[1;32m${BASH_REMATCH[2]}${ESC}[0m${BASH_REMATCH[3]}"
    elif [[ $s =~ $re_head ]]; then
        s="${BASH_REMATCH[1]}${ESC}[1;32m${BASH_REMATCH[2]}${ESC}[0m"
    fi
    printf '%s\n' "$s"
}

# Все сообщения принимают два аргумента: русский текст и английский
msg_ok()  { printf '%s\n' "${ESC}[1;32m[OK]${ESC}[0m $(L "$@")"; }
msg_inf() { printf '%s\n' "${ESC}[1;34m[..]${ESC}[0m $(L "$@")"; }
msg_wrn() { printf '%s\n' "${ESC}[1;33m[!!]${ESC}[0m $(L "$@")"; }
die()     { printf '%s\n' "${ESC}[1;31m[$(L "ОШИБКА" "ERROR")]${ESC}[0m $(L "$@")" >&2; exit 1; }

load_lang() {
    [[ -f "$LANG_FILE" ]] || return 1
    XLANG=$(LC_ALL=C tr -dc '[:lower:]' < "$LANG_FILE")
    [[ "$XLANG" == en ]] || XLANG="ru"
}

choose_lang() {
    local c
    echo
    echo "  Язык / Language:"
    say "    1) Русский"
    say "    2) English"
    [[ ${1:-} == back ]] && say "    [0] Назад" "    [0] Back"
    while true; do
        read -rp "  [1]: " c || input_closed
        case "${c//[[:space:]]/}" in
            1|"") XLANG=ru; break ;;
            2) XLANG=en; break ;;
            0) [[ ${1:-} == back ]] && return 0 ;;
            *) msg_wrn "Выберите номер из списка." "Choose a number from the list." ;;
        esac
    done
    if [[ -f "$DASH_NGINX_CONF" && -f "$DASH_ROOT/index.html" ]]; then dash_localize || return 1; fi
    printf '%s\n' "$XLANG" > "$LANG_FILE"
}

# ─── Ввод ────────────────────────────────────────────────────────────────────
# ask VAR "вопрос" ["значение по умолчанию"]
decimal_input() {
    local value="$1"
    if [[ "$value" =~ ^0+([0-9]+)$ ]]; then value="${BASH_REMATCH[1]}"; fi
    printf '%s' "$value"
}

input_closed() {
    printf '\n%s\n' "$(L "Ввод закрыт. Операция отменена." "Input closed. Operation cancelled.")" >&2
    exit 130
}

ask() {
    local __var="$1" __prompt="$2" __def="${3:-}" __ans
    if [[ -n "$__def" ]]; then
        read -rp "$__prompt [$__def]: " __ans || input_closed
    else
        read -rp "$__prompt: " __ans || input_closed
    fi
    __ans="${__ans:-$__def}"
    __ans="${__ans//[[:cntrl:]]/}"                  # стрелки и прочие управляющие символы — мусор, а не ответ
    __ans="${__ans#"${__ans%%[![:space:]]*}"}"      # обрезаем пробелы по краям
    __ans="${__ans%"${__ans##*[![:space:]]}"}"
    printf -v "$__var" '%s' "$__ans"
}

# confirm "вопрос" [y|n] — возвращает 0 при "да"
# Принимается только внятный ответ: опечатка не считается ни согласием, ни отказом — вопрос повторяется.
confirm() {
    local ans def="${2:-n}"
    while true; do
        read -rp "$1 (y/n) [$def]: " ans || { echo; return 1; }     # ввод закрыт → «нет»
        ans="${ans:-$def}"
        case "$ans" in
            [Yy]|[Yy][Ee][Ss]|[Дд]|[Дд][Аа])  return 0 ;;
            [Nn]|[Nn][Oo]|[Нн]|[Нн][Ее][Тт])  return 1 ;;
        esac
        msg_wrn "Ответьте y (да) или n (нет)." "Answer y (yes) or n (no)."
    done
}

# confirm_danger "рус" "eng" — для необратимых действий: нужно набрать слово yes целиком,
# случайное нажатие Enter или «y» ничего не удалит.
confirm_danger() {
    local ans
    msg_wrn "$1" "$2"
    read -rp "$(L "Чтобы подтвердить, введите слово yes (Enter — отмена): " "To confirm, type the word yes (Enter — cancel): ")" ans || { echo; return 1; }
    [[ "$ans" == [Yy][Ee][Ss] ]] && return 0
    msg_inf "Отменено." "Cancelled."
    return 1
}

# has_table ИМЯ — есть ли таблица в базе панели (набор таблиц зависит от версии 3x-ui)
has_table() { grep -Fxq -- "$1" <<< "$DB_TABLES"; }

# Двуязычные варианты: askl VAR "рус" "eng" [по умолчанию], confirml "рус" "eng" [y|n]
askl()     { ask "$1" "$(L "$2" "$3")" "${4:-}"; }
confirml() { confirm "$(L "$1" "$2")" "${3:-n}"; }

pause() { echo; read -rp "$(L "Нажмите Enter для возврата в меню..." "Press Enter to return to the menu...")" _; }

# sq "строка" — экранирование одинарных кавычек для SQL
sq() { printf '%s' "${1//\'/\'\'}"; }

# ─── Генераторы ──────────────────────────────────────────────────────────────
gen_random_string() { head -c 4096 /dev/urandom | tr -dc 'a-zA-Z0-9' | head -c "$1"; }
gen_group_id()      { head -c 4096 /dev/urandom | tr -dc 'a-z0-9'    | head -c 16; }

# ─── Состояние установки (домены, пути, порты) ───────────────────────────────
STATE_VARS=(MAIN_DOMAIN REALITY_DOMAIN PANEL_PORT PANEL_PATH SUB_PORT SUB_PATH JSON_PATH PROJECT_NAME F2B_PATH GEOIP_ENABLED PORT80_MODE ADMIN_MODE)

save_state() (
    local v tmp
    umask 077
    mkdir -p "$STATE_DIR" || return 1
    tmp=$(mktemp "$STATE_DIR/.state.XXXXXXXX") || return 1
    trap 'rm -f -- "$tmp"' EXIT
    for v in "${STATE_VARS[@]}"; do printf '%s=%q\n' "$v" "${!v}" || return 1; done > "$tmp" &&
        mv -fT -- "$tmp" "$STATE_FILE"
)

load_state() {
    [[ -f "$STATE_FILE" ]] || return 1
    ADMIN_MODE=standard
    # state.env is a root-owned, dynamically located file containing printf %q assignments.
    local owner_mode
    owner_mode=$(stat -c '%u:%a' -- "$STATE_FILE") || return 1
    [[ ! -L "$STATE_FILE" && "$owner_mode" =~ ^0:[0-7][0145][0145]$ ]] || return 1
    # shellcheck disable=SC1090
    . "$STATE_FILE" || return 1
    if [[ $GEOIP_ENABLED == y ]]; then ADMIN_MODE=geo; fi
    case "$ADMIN_MODE:$GEOIP_ENABLED" in standard:n|geo:y|local:n|whitelist:n) ;; *) return 1;; esac
}

# Пункты меню 2 и 3 работают только с установкой, сделанной этим скриптом
require_install() {
    if ! load_state || [[ ! -f "$XUIDB" ]]; then
        msg_wrn "Установка этого скрипта не найдена (${STATE_FILE}). Сначала выполните пункт [1]." \
                "No installation made by this script was found (${STATE_FILE}). Run item [1] first."
        return 1
    fi
    detect_schema
    init_used || return 1
    return 0
}

# ─── Чтение inbounds из базы ─────────────────────────────────────────────────
# Все подключения на 127.0.0.1 в виде JSON-массива (sqlite3 -json на пустой выборке молчит)
inbounds_json() {
    local out
    out=$(sqlite3 -readonly -cmd '.timeout 5000' -json "$XUIDB" \
        "SELECT id, enable, remark, port, protocol, settings, stream_settings FROM inbounds WHERE listen='127.0.0.1' ORDER BY id;") || return 1
    echo "${out:-[]}"
}

# Все подключения из базы, включая созданные вручную в веб-панели (для показа и выбора)
all_inbounds_json() {
    local out
    out=$(sqlite3 -readonly -bail -cmd '.timeout 10000' -json "$XUIDB" \
        "SELECT id, remark, listen, port, protocol, stream_settings FROM inbounds ORDER BY id;") || return 1
    echo "${out:-[]}"
}

# Строки: тип<TAB>порт<TAB>значение.
#   reality — подключение, которое nginx stream находит по SNI (Reality или собственный TLS), значение = SNI;
#   ws / grpc / xhttp — подключение за nginx http на основном домене, значение = путь.
inbound_routes() {
    python3 - "$XUIDB" "${1:-0}" "${2:-}" <<'PY'
import json, sqlite3, sys
from pathlib import Path
database, skip, candidate = sys.argv[1:]
db = sqlite3.connect(Path(database).resolve().as_uri() + '?mode=ro', uri=True, timeout=10)
rows = list(db.execute("SELECT port,stream_settings FROM inbounds WHERE listen='127.0.0.1' AND enable=1 AND id<>? ORDER BY id", (int(skip),)))
if candidate:
    rows.append((1, candidate))
for port, raw in rows:
    stream = json.loads(raw)
    security, net = stream.get('security'), stream.get('network')
    if security == 'reality':
        names = stream['realitySettings']['serverNames']
        if not isinstance(names, list) or not names:
            sys.exit('Invalid Reality serverNames')
        kind, values = 'reality', dict.fromkeys(name.lower() for name in names)
    elif security == 'tls':
        kind, values = 'reality', [stream['tlsSettings']['serverName'].lower()]
    elif net in ('ws', 'grpc', 'xhttp'):
        key = 'serviceName' if net == 'grpc' else 'path'
        kind, values = net, [stream[net + 'Settings'][key]]
    else:
        continue
    for value in values:
        if not isinstance(value, str) or not value or any(ord(char) < 32 for char in value):
            sys.exit('Invalid route')
        print(kind, port, value, sep='\t')
PY
}

# padr ТЕКСТ ШИРИНА — текст, дополненный пробелами до ширины в СИМВОЛАХ.
# printf %-Ns считает байты, поэтому кириллица в колонках разъезжалась.
padr() {
    local s="$1" n=$(( $2 - ${#1} ))
    (( n < 1 )) && n=1
    printf '%s%*s' "$s" "$n" ''
}

# Список подключений. Слева — порядковый номер 1, 2, 3…, а не ID из базы: после удаления
# подключения ID в базе идут с пропусками (1, 2, 4), а номер всегда сплошной.
# Соответствие «номер → ID в базе» хранится в INB_IDS, им пользуется pick_inbound.
INB_IDS=()
list_inbounds() {
    local n=0 id remark port proto net sec column="№" width=4
    INB_IDS=()
    if [[ ${1:-} == ids ]]; then column="ID"; width=8; fi
    echo "  $(padr "$column" "$width")$(padr "$(L "Название" "Name")" 22)$(padr "$(L "Порт" "Port")" 8)$(padr "$(L "Протокол" "Protocol")" 13)$(padr "$(L "Сеть" "Net")" 7)$(L "Защита" "Security")"
    # Флаги стран в названии превращаются в буквы кода (🇫🇮 → FI): многие терминалы флаги
    # не рисуют, и из-за них таблица разъезжалась.
    # Подключение, созданное в панели не на 127.0.0.1, через Nginx не идёт и снаружи закрыто фаерволом —
    # оно помечается, чтобы было видно, почему оно не работает.
    while IFS=$'\t' read -r id remark port proto net sec; do
        [[ -n "$id" ]] || continue
        n=$((n + 1)); INB_IDS+=("$id")
        column="$n"
        [[ ${1:-} == ids ]] && column="$id"
        echo "  $(padr "$column" "$width")$(padr "$remark" 22)$(padr "$port" 8)$(padr "$proto" 13)$(padr "$net" 7)${sec}"
    done < <(all_inbounds_json | jq -r --arg via "$(L "TLS через nginx" "TLS via nginx")" \
        --arg ext "$(L "[не на 127.0.0.1 — снаружи недоступно]" "[not on 127.0.0.1 — unreachable from outside]")" '.[]
        | ((.stream_settings | fromjson?) // {}) as $s
        | [.id,
           (.remark | explode | map(if . >= 127462 and . <= 127487 then . - 127397 else . end) | implode),
           .port, .protocol, ($s.network // "?"),
           (if   $s.security == "reality" then "Reality, SNI " + (($s.realitySettings.serverNames // ["?"]) | join(", "))
            elif $s.security == "tls"     then "TLS, SNI " + ($s.tlsSettings.serverName // "?")
            else $via end) + (if .listen != "127.0.0.1" then " " + $ext else "" end)]
        | @tsv')
    (( n == 0 )) && say "  (подключений нет)" "  (no connections)"
    return 0
}

# pick_inbound VAR «вопрос рус» «вопрос eng» — выбор подключения по номеру из list_inbounds.
# В VAR кладётся настоящий ID из базы. Пустой ввод — отмена (код возврата 1).
pick_inbound() {
    local __v="$1" __n
    while true; do
        askl __n "$2" "$3"
        [[ -z "$__n" ]] && { msg_inf "Отменено." "Cancelled."; return 1; }
        __n=$(decimal_input "$__n")
        if [[ "$__n" =~ ^[0-9]{1,9}$ ]] && (( __n >= 1 && __n <= ${#INB_IDS[@]} )); then
            printf -v "$__v" '%s' "${INB_IDS[$((__n - 1))]}"
            return 0
        fi
        msg_wrn "Введите номер из первой колонки списка (1–${#INB_IDS[@]})." \
                "Enter a number from the first column of the list (1–${#INB_IDS[@]})."
    done
}

# ─── Занятые порты и SNI ─────────────────────────────────────────────────────
USED_PORTS=(); USED_SNI=()

init_used() {
    USED_PORTS=(22 80 443 "$WWW_PORT" "$TARGET_PORT" "$DASH_PORT" 63035 "$FB_H1_PORT" "$FB_H2_PORT")
    USED_SNI=()
    [[ -n "${PANEL_PORT:-}" ]] && USED_PORTS+=("$PANEL_PORT")
    [[ -n "${SUB_PORT:-}"   ]] && USED_PORTS+=("$SUB_PORT")
    [[ -f "$XUIDB" ]] || return 0
    local kind port val routes
    routes=$(inbound_routes) || return 1
    local ports
    ports=$(sqlite3 -readonly -bail -cmd '.timeout 10000' "$XUIDB" 'SELECT port FROM inbounds') || return 1
    while read -r port; do [[ -z "$port" ]] || USED_PORTS+=("$port"); done <<< "$ports"
    while IFS=$'\t' read -r kind port val; do
        [[ -n "$port" ]] && USED_PORTS+=("$port")
        [[ "$kind" == reality && -n "$val" ]] && USED_SNI+=("$val")
    done <<< "$routes"
    # Явный успех: без этой строки функция возвращала результат последней проверки в цикле.
    # Если последним в базе шло подключение через nginx (не Reality), она «проваливалась»,
    # и пункты меню «добавить / изменить / удалить подключение» молча ничего не делали.
    return 0
}

# Здесь и ниже вместо "grep -q" стоит "grep ... >/dev/null": grep -q выходит на первом совпадении,
# команда слева получает SIGPIPE, и при включённом pipefail весь конвейер считается неудачным.
port_is_listening() { ss -Hltn 2>/dev/null | awk '{print $4}' | grep -E "[:.]$1\$" >/dev/null; }

port_is_free() {
    local p
    for p in "${USED_PORTS[@]}"; do [[ "$p" == "$1" ]] && return 1; done
    port_is_listening "$1" && return 1
    return 0
}

gen_free_port() {
    local p
    while true; do
        p=$(( (RANDOM << 15 | RANDOM) % 50000 + 10000 ))
        port_is_free "$p" && { echo "$p"; return; }
    done
}

# ask_port VAR "вопрос" — ручной ввод или пустая строка = случайный порт
ask_port() {
    local __var="$1" __p
    while true; do
        read -rp "$2 $(L "(Enter = случайный)" "(Enter = random)"): " __p || input_closed
        [[ -z "$__p" ]] && __p=$(gen_free_port)
        __p=$(decimal_input "$__p")
        if [[ ! "$__p" =~ ^[0-9]{1,5}$ ]] || (( __p < 1 || __p > 65535 )); then
            msg_wrn "Порт должен быть числом 1-65535." "The port must be a number 1-65535."; continue
        fi
        if ! port_is_free "$__p"; then
            msg_wrn "Порт $__p занят или зарезервирован, выберите другой." \
                    "Port $__p is busy or reserved, choose another one."; continue
        fi
        USED_PORTS+=("$__p")
        printf -v "$__var" '%s' "$__p"
        return
    done
}

# ─── Домены ──────────────────────────────────────────────────────────────────
DOMAIN_RE='^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,}$'

ask_domain() {
    local __var="$1" __d
    while true; do
        ask __d "$2" "${3:-}"
        __d="${__d,,}"
        [[ "$__d" =~ $DOMAIN_RE ]] && { printf -v "$__var" '%s' "$__d"; return; }
        msg_wrn "Некорректное доменное имя." "Invalid domain name."
    done
}

sni_in_use() {
    local s
    [[ "$1" == "$MAIN_DOMAIN" ]] && return 0
    for s in "${USED_SNI[@]}"; do [[ "$s" == "$1" ]] && return 0; done
    return 1
}

# ask_sni VAR — уникальный SNI-домен для Reality-подключения
ask_sni() {
    local __v="$1" __s __def=""
    sni_in_use "$REALITY_DOMAIN" || __def="$REALITY_DOMAIN"
    while true; do
        ask_domain __s "$(L "  SNI-домен этого подключения (свой поддомен, A-запись на этот сервер)" \
                             "  SNI domain for this connection (its own subdomain, A record to this server)")" "$__def"
        sni_in_use "$__s" || break
        msg_wrn "Домен $__s уже занят (основным доменом или другим подключением)." \
                "Domain $__s is already in use (by the main domain or another connection)."
    done
    USED_SNI+=("$__s")
    printf -v "$__v" '%s' "$__s"
}

# ─── Страна → флаг ───────────────────────────────────────────────────────────
# Флаг — два "regional indicator" символа (U+1F1E6..U+1F1FF), в UTF-8: F0 9F 87 A6..BF.
flag_from_iso() {
    local code="${1^^}" i n b out=""
    for i in 0 1; do
        n=$(printf '%d' "'${code:i:1}")
        b=$(printf '%02X' $(( n - 65 + 0xA6 )))
        out+=$(printf '%b' "\\xF0\\x9F\\x87\\x$b")
    done
    printf '%s' "$out"
}

# resolve_country "ввод" → COUNTRY_CODE, COUNTRY_NAME
resolve_country() {
    COUNTRY_CODE=""; COUNTRY_NAME="$1"
    case "$1" in
        [Ff][Ii]|[Фф]инляндия|[Ff]inland)                 COUNTRY_CODE=FI; COUNTRY_NAME="Финляндия" ;;
        [Dd][Ee]|[Гг]ермания|[Gg]ermany)                  COUNTRY_CODE=DE; COUNTRY_NAME="Германия" ;;
        [Nn][Ll]|[Нн]идерланды|[Гг]олландия|[Nn]etherlands) COUNTRY_CODE=NL; COUNTRY_NAME="Нидерланды" ;;
        [Ff][Rr]|[Фф]ранция|[Ff]rance)                    COUNTRY_CODE=FR; COUNTRY_NAME="Франция" ;;
        [Gg][Bb]|[Uu][Kk]|[Вв]еликобритания|[Аа]нглия|[Bb]ritain) COUNTRY_CODE=GB; COUNTRY_NAME="Великобритания" ;;
        [Uu][Ss]|США|[Сс]ша|[Аа]мерика|[Uu][Ss][Aa])      COUNTRY_CODE=US; COUNTRY_NAME="США" ;;
        [Cc][Aa]|[Кк]анада|[Cc]anada)                     COUNTRY_CODE=CA; COUNTRY_NAME="Канада" ;;
        [Ss][Ee]|[Шш]веция|[Ss]weden)                     COUNTRY_CODE=SE; COUNTRY_NAME="Швеция" ;;
        [Nn][Oo]|[Нн]орвегия|[Nn]orway)                   COUNTRY_CODE=NO; COUNTRY_NAME="Норвегия" ;;
        [Dd][Kk]|[Дд]ания|[Dd]enmark)                     COUNTRY_CODE=DK; COUNTRY_NAME="Дания" ;;
        [Ee][Ee]|[Ээ]стония|[Ee]stonia)                   COUNTRY_CODE=EE; COUNTRY_NAME="Эстония" ;;
        [Ll][Vv]|[Лл]атвия|[Ll]atvia)                     COUNTRY_CODE=LV; COUNTRY_NAME="Латвия" ;;
        [Ll][Tt]|[Лл]итва|[Ll]ithuania)                   COUNTRY_CODE=LT; COUNTRY_NAME="Литва" ;;
        [Pp][Ll]|[Пп]ольша|[Pp]oland)                     COUNTRY_CODE=PL; COUNTRY_NAME="Польша" ;;
        [Cc][Zz]|[Чч]ехия|[Cc]zechia)                     COUNTRY_CODE=CZ; COUNTRY_NAME="Чехия" ;;
        [Aa][Tt]|[Аа]встрия|[Aa]ustria)                   COUNTRY_CODE=AT; COUNTRY_NAME="Австрия" ;;
        [Cc][Hh]|[Шш]вейцария|[Ss]witzerland)             COUNTRY_CODE=CH; COUNTRY_NAME="Швейцария" ;;
        [Ii][Tt]|[Ии]талия|[Ii]taly)                      COUNTRY_CODE=IT; COUNTRY_NAME="Италия" ;;
        [Ee][Ss]|[Ии]спания|[Ss]pain)                     COUNTRY_CODE=ES; COUNTRY_NAME="Испания" ;;
        [Pp][Tt]|[Пп]ортугалия|[Pp]ortugal)               COUNTRY_CODE=PT; COUNTRY_NAME="Португалия" ;;
        [Ii][Ee]|[Ии]рландия|[Ii]reland)                  COUNTRY_CODE=IE; COUNTRY_NAME="Ирландия" ;;
        [Bb][Ee]|[Бб]ельгия|[Bb]elgium)                   COUNTRY_CODE=BE; COUNTRY_NAME="Бельгия" ;;
        [Rr][Oo]|[Рр]умыния|[Rr]omania)                   COUNTRY_CODE=RO; COUNTRY_NAME="Румыния" ;;
        [Bb][Gg]|[Бб]олгария|[Bb]ulgaria)                 COUNTRY_CODE=BG; COUNTRY_NAME="Болгария" ;;
        [Mm][Dd]|[Мм]олдова|[Mm]oldova)                   COUNTRY_CODE=MD; COUNTRY_NAME="Молдова" ;;
        [Rr][Ss]|[Сс]ербия|[Ss]erbia)                     COUNTRY_CODE=RS; COUNTRY_NAME="Сербия" ;;
        [Tt][Rr]|[Тт]урция|[Tt]urkey)                     COUNTRY_CODE=TR; COUNTRY_NAME="Турция" ;;
        [Aa][Ee]|ОАЭ|[Ээ]мираты|[Uu][Aa][Ee])             COUNTRY_CODE=AE; COUNTRY_NAME="ОАЭ" ;;
        [Kk][Zz]|[Кк]азахстан|[Kk]azakhstan)              COUNTRY_CODE=KZ; COUNTRY_NAME="Казахстан" ;;
        [Aa][Mm]|[Аа]рмения|[Aa]rmenia)                   COUNTRY_CODE=AM; COUNTRY_NAME="Армения" ;;
        [Gg][Ee]|[Гг]рузия|[Gg]eorgia)                    COUNTRY_CODE=GE; COUNTRY_NAME="Грузия" ;;
        [Rr][Uu]|[Рр]оссия|[Rr]ussia)                     COUNTRY_CODE=RU; COUNTRY_NAME="Россия" ;;
        [Jj][Pp]|[Яя]пония|[Jj]apan)                      COUNTRY_CODE=JP; COUNTRY_NAME="Япония" ;;
        [Kk][Rr]|[Кк]орея|[Kk]orea)                       COUNTRY_CODE=KR; COUNTRY_NAME="Южная Корея" ;;
        [Ss][Gg]|[Сс]ингапур|[Ss]ingapore)                COUNTRY_CODE=SG; COUNTRY_NAME="Сингапур" ;;
        [Hh][Kk]|[Гг]онконг|[Hh]ong[Kk]ong)               COUNTRY_CODE=HK; COUNTRY_NAME="Гонконг" ;;
        [Ii][Nn]|[Ии]ндия|[Ii]ndia)                       COUNTRY_CODE=IN; COUNTRY_NAME="Индия" ;;
        [Aa][Uu]|[Аа]встралия|[Aa]ustralia)               COUNTRY_CODE=AU; COUNTRY_NAME="Австралия" ;;
        [Ii][Ll]|[Ии]зраиль|[Ii]srael)                    COUNTRY_CODE=IL; COUNTRY_NAME="Израиль" ;;
        [A-Za-z][A-Za-z])                                 COUNTRY_CODE="${1^^}"; COUNTRY_NAME="${1^^}" ;;  # любой ISO-код
    esac
}

# make_remark "ввод страны" → "🇫🇮 Финляндия" (только флаг и страна, без суффиксов)
# Английское название страны по ISO-коду (для интерфейса на английском)
country_en() {
    case "$1" in
        FI) echo "Finland" ;;      DE) echo "Germany" ;;       NL) echo "Netherlands" ;;  FR) echo "France" ;;
        GB) echo "United Kingdom" ;; US) echo "USA" ;;         CA) echo "Canada" ;;       SE) echo "Sweden" ;;
        NO) echo "Norway" ;;       DK) echo "Denmark" ;;       EE) echo "Estonia" ;;      LV) echo "Latvia" ;;
        LT) echo "Lithuania" ;;    PL) echo "Poland" ;;        CZ) echo "Czechia" ;;      AT) echo "Austria" ;;
        CH) echo "Switzerland" ;;  IT) echo "Italy" ;;         ES) echo "Spain" ;;        PT) echo "Portugal" ;;
        IE) echo "Ireland" ;;      BE) echo "Belgium" ;;       RO) echo "Romania" ;;      BG) echo "Bulgaria" ;;
        MD) echo "Moldova" ;;      RS) echo "Serbia" ;;        TR) echo "Turkey" ;;       AE) echo "UAE" ;;
        KZ) echo "Kazakhstan" ;;   AM) echo "Armenia" ;;       GE) echo "Georgia" ;;      RU) echo "Russia" ;;
        JP) echo "Japan" ;;        KR) echo "South Korea" ;;   SG) echo "Singapore" ;;    HK) echo "Hong Kong" ;;
        IN) echo "India" ;;        AU) echo "Australia" ;;     IL) echo "Israel" ;;       *)  echo "$1" ;;
    esac
}

make_remark() {
    resolve_country "$1"
    [[ $XLANG == en && -n "$COUNTRY_CODE" ]] && COUNTRY_NAME=$(country_en "$COUNTRY_CODE")
    if [[ -n "$COUNTRY_CODE" ]]; then
        printf '%s %s' "$(flag_from_iso "$COUNTRY_CODE")" "$COUNTRY_NAME"
    else
        printf '🌐 %s' "$COUNTRY_NAME"
    fi
}

###############################################################################
# КОНСТРУКТОР ПОДКЛЮЧЕНИЙ
###############################################################################
# Три класса подключений (V_SEC):
#   reality — nginx stream отдаёт TLS как есть в Xray по SNI, Xray маскируется под свой же сайт;
#   tls     — то же, но Xray сам снимает TLS сертификатом своего домена (классический TCP+TLS);
#   nginx   — TLS снимает nginx на основном домене и проксирует по пути (WebSocket/gRPC/XHTTP).
# Классам reality и tls нужен отдельный домен на каждое подключение, классу nginx — нет.
# Shadowsocks не умеет Reality в панели, а "голый" TCP нельзя развести по SNI на 443,
# поэтому для него доступны только варианты через nginx.

# needs_sni SEC — нужен ли подключению собственный домен (маршрутизация по SNI)
needs_sni() { [[ "$1" == reality || "$1" == tls ]]; }

choose_variant() {
    local profile protection
    while true; do
        section "🔌 Профили подключений" "🔌 Connection profiles"
        say "    [1] VLESS + TCP"
        say "    [2] VLESS + gRPC"
        say "    [3] VLESS + XHTTP"
        say "    [4] Расширенный режим" "    [4] Advanced mode"
        say "    [0] Назад" "    [0] Back"
        askl profile "  Выбор" "  Choice" 1
        case "$profile" in
            1) V_NET=tcp ;;
            2) V_NET=grpc ;;
            3) V_NET=xhttp ;;
            4) if choose_advanced_variant "${1:-}"; then return 0; fi; continue ;;
            0) return 1 ;;
            *) msg_wrn "Выберите номер из списка." "Choose a number from the list."; continue ;;
        esac

        while true; do
            say "    [1] REALITY"
            if [[ $V_NET == tcp ]]; then
                say "    [2] TLS (свой домен и сертификат)" "    [2] TLS (dedicated domain and certificate)"
            else
                say "    [2] TLS (через Nginx, основной домен)" "    [2] TLS (via Nginx, main domain)"
            fi
            say "    [0] Назад" "    [0] Back"
            askl protection "  Защита" "  Security" 1
            case "$protection" in
                1) V_SEC=reality ;;
                2) if [[ $V_NET == tcp ]]; then V_SEC=tls; else V_SEC=nginx; fi ;;
                0) break ;;
                *) msg_wrn "Выберите номер из списка." "Choose a number from the list."; continue ;;
            esac
            V_PROTO=vless
            if choose_profile_settings "${1:-}"; then return 0; fi
        done
    done
}

valid_fingerprint() {
    case "$1:${2}" in
        chrome:reality|firefox:reality|chrome:tls|firefox:tls|safari:tls|ios:tls|android:tls|edge:tls) return 0 ;;
        *) return 1 ;;
    esac
}

valid_xhttp_mode() {
    case "$1:$2:$3" in
        auto:xhttp:reality|packet-up:xhttp:reality|stream-up:xhttp:reality|stream-one:xhttp:reality) return 0 ;;
        *) return 1 ;;
    esac
}

# Nginx-terminated profiles use host/externalProxy subscription overrides.
choose_profile_settings() {
    local old_stream="${1:-}" choice current
    V_FP=""; V_XHTTP_MODE=""
    needs_sni "$V_SEC" || return 0
    if [[ -n "$old_stream" ]]; then
        current=$(jq -r --arg sec "$V_SEC" '
            if .security == $sec then .[$sec + "Settings"].settings.fingerprint // empty
            else empty end | select(type=="string")' <<<"$old_stream") || return 1
        if valid_fingerprint "$current" "$V_SEC"; then
            say "  Fingerprint подключения: ${current}" "  Inbound fingerprint: ${current}"
        else
            say "  Стандарт для новой записи: ${FINGERPRINT}. Сохранённое значение доступно в панели." \
                "  New inbound default: ${FINGERPRINT}. Check the panel for any existing value."
        fi
    fi
    while true; do
        V_FP=""; V_XHTTP_MODE=""
        say "    [1] Стандартные настройки" "    [1] Standard settings"
        say "    [2] Расширенные настройки" "    [2] Advanced settings"
        say "    [0] Назад" "    [0] Back"
        askl choice "  Настройки" "  Settings" 1
        case "$choice" in
            1) return 0 ;;
            2) if choose_advanced_settings "$old_stream"; then return 0; fi ;;
            0) return 1 ;;
            *) msg_wrn "Выберите номер из списка." "Choose a number from the list." ;;
        esac
    done
}

choose_advanced_settings() {
    local old_stream="$1" choice mode
    say "  Клиентский TLS fingerprint. Настройки адресов могут задать свой отпечаток." \
        "  Client TLS fingerprint. Address overrides may specify their own fingerprint."
    say "  chrome (Chromium), firefox (Firefox)"
    if [[ $V_SEC == tls ]]; then
        say "  safari (Safari), ios (iOS), android (OkHttp), edge (Edge)"
    fi
    say "  default — ${FINGERPRINT}. Enter — сохранить. 0 — назад." \
        "  default — ${FINGERPRINT}. Enter — keep current. 0 — back."
    while true; do
        askl choice "  Fingerprint" "  Fingerprint"
        case "$choice" in
            "") break ;;
            0) return 1 ;;
            default) choice="$FINGERPRINT" ;;
        esac
        if valid_fingerprint "$choice" "$V_SEC"; then
            V_FP="$choice"
            break
        fi
        msg_wrn "Выберите указанный fingerprint." "Choose a listed fingerprint."
    done
    valid_xhttp_mode auto "$V_NET" "$V_SEC" || return 0
    if [[ -n "$old_stream" ]]; then
        mode=$(jq -r 'select(.network=="xhttp" and .security=="reality")
            | .xhttpSettings.mode // "auto"' <<<"$old_stream") || return 1
        if valid_xhttp_mode "$mode" "$V_NET" "$V_SEC"; then
            say "  Режим XHTTP: ${mode}" "  XHTTP mode: ${mode}"
        fi
    fi
    say "  auto (стандарт), packet-up, stream-up, stream-one" \
        "  auto (default), packet-up, stream-up, stream-one"
    say "  Enter — сохранить. 0 — назад." "  Enter — keep current. 0 — back."
    while true; do
        askl mode "  Режим XHTTP" "  XHTTP mode"
        case "$mode" in
            "") return 0 ;;
            0) return 1 ;;
        esac
        if valid_xhttp_mode "$mode" "$V_NET" "$V_SEC"; then
            V_XHTTP_MODE="$mode"
            return 0
        fi
        msg_wrn "Выберите указанный режим XHTTP." "Choose a listed XHTTP mode."
    done
}

# The advanced menu retains the protocol and transport combinations from 1.7.0.
choose_advanced_variant() {
    local p
    while true; do
        say "  Протокол:" "  Protocol:"
        say "    [1] VLESS"
        say "    [2] Trojan"
        say "    [3] Shadowsocks (2022-blake3-aes-256-gcm)"
        say "    [0] Назад" "    [0] Back"
        askl p "  Выбор" "  Choice" "1"
        case "$p" in
            1) V_PROTO=vless ;;
            2) V_PROTO=trojan ;;
            3) V_PROTO=shadowsocks ;;
            0) return 1 ;;
            *) msg_wrn "Выберите номер из списка." "Choose a number from the list."; continue ;;
        esac
        while choose_advanced_transport; do
            if choose_profile_settings "$1"; then return 0; fi
        done
    done
}

choose_advanced_transport() {
    local t via own
    via=$(L "через Nginx, основной домен" "via Nginx, main domain")
    own=$(L "свой домен и сертификат" "dedicated domain and certificate")
    say "  Транспорт и защита:" "  Transport and security:"
    if [[ $V_PROTO == shadowsocks ]]; then
        say "    [1] WebSocket + TLS (${via})"
        say "    [2] gRPC      + TLS (${via})"
        say "    [3] XHTTP     + TLS (${via})"
        say "    [0] Назад" "    [0] Back"
        while true; do
            askl t "  Выбор" "  Choice" "1"
            [[ "$t" == 0 ]] && return 1
            [[ "$t" =~ ^[123]$ ]] && break
            msg_wrn "Введите 1, 2 или 3." "Enter 1, 2 or 3."
        done
        V_SEC=nginx
        case "$t" in 1) V_NET=ws ;; 2) V_NET=grpc ;; 3) V_NET=xhttp ;; esac
    else
        say "    [1] TCP       + REALITY"
        say "    [2] gRPC      + REALITY"
        say "    [3] XHTTP     + REALITY"
        say "    [4] TCP       + TLS (${own})"
        say "    [5] WebSocket + TLS (${via})"
        say "    [6] gRPC      + TLS (${via})"
        say "    [7] XHTTP     + TLS (${via})"
        say "    [0] Назад" "    [0] Back"
        while true; do
            askl t "  Выбор" "  Choice" "1"
            [[ "$t" == 0 ]] && return 1
            [[ "$t" =~ ^[1-7]$ ]] && break
            msg_wrn "Введите число 1-7." "Enter a number 1-7."
        done
        case "$t" in
            1) V_NET=tcp;   V_SEC=reality ;;
            2) V_NET=grpc;  V_SEC=reality ;;
            3) V_NET=xhttp; V_SEC=reality ;;
            4) V_NET=tcp;   V_SEC=tls ;;
            5) V_NET=ws;    V_SEC=nginx ;;
            6) V_NET=grpc;  V_SEC=nginx ;;
            7) V_NET=xhttp; V_SEC=nginx ;;
        esac
    fi
}

# build_settings PROTO → JSON поля settings (клиентов добавляют в панели)
build_settings() {
    case "$1" in
        vless)       echo '{"clients":[],"decryption":"none","fallbacks":[]}' ;;
        trojan)      echo '{"clients":[],"fallbacks":[]}' ;;
        shadowsocks) jq -cn --arg pw "$(openssl rand -base64 32)" \
                        '{method:"2022-blake3-aes-256-gcm", password:$pw, network:"tcp,udp", clients:[], ivCheck:false}' ;;
    esac
}

find_xray() {
    local candidate
    XRAY_BIN=""
    for candidate in "$XUI_DIR"/bin/xray-linux-*; do
        if [[ -f "$candidate" && -x "$candidate" ]]; then XRAY_BIN="$candidate"; break; fi
    done
    [[ -x "$XRAY_BIN" ]] || die "Не найден бинарник xray в $XUI_DIR/bin" "xray binary not found in $XUI_DIR/bin"
}

# gen_reality SNI [fingerprint] → JSON realitySettings с новыми ключами x25519 и shortIds
gen_reality() {
    local keys priv pub sids
    # Формат вывода `xray x25519` менялся ("Private key:/Public key:" → "PrivateKey:/Password:")
    keys=$("$XRAY_BIN" x25519) || die "xray x25519 завершился с ошибкой" "xray x25519 failed"
    priv=$(awk '/^Private ?[Kk]ey/{print $NF; exit}'           <<<"$keys")
    pub=$(awk  '/^(Password|Public ?[Kk]ey)/{print $NF; exit}' <<<"$keys")
    [[ -n "$priv" && -n "$pub" ]] || die "Не удалось разобрать ключи x25519" "Failed to parse x25519 keys"
    sids=$(jq -cn '$ARGS.positional' --args \
        "$(openssl rand -hex 8)" "$(openssl rand -hex 8)" "$(openssl rand -hex 4)" "$(openssl rand -hex 2)")

    # Reality "ворует" TLS у собственного nginx (127.0.0.1:9443) с настоящим сертификатом домена
    jq -cn --arg sni "$1" --arg priv "$priv" --arg pub "$pub" --arg fp "${2:-$FINGERPRINT}" \
        --arg target "127.0.0.1:${TARGET_PORT}" --argjson sids "$sids" '{
            show:false, xver:0, target:$target, serverNames:[$sni], privateKey:$priv,
            minClient:"", maxClient:"", maxTimediff:0, shortIds:$sids,
            settings:{publicKey:$pub, fingerprint:$fp, serverName:"", spiderX:"/"}}'
}

# build_stream NET SEC SNI [старый realitySettings] [fingerprint] [XHTTP mode] → STREAM_JSON
build_stream() {
    local net="$1" sec="$2" sni="$3" r="${4:-}" pp=false secname=none tls=null path
    local fp="${5:-}" mode="${6:-}"
    [[ -z "$fp" ]] || valid_fingerprint "$fp" "$sec" || return 1
    [[ -z "$mode" ]] || valid_xhttp_mode "$mode" "$net" "$sec" || return 1
    path=$(gen_random_string 12)
    if [[ $sec == reality ]]; then
        if [[ -n "$r" ]]; then
            # Сохраняем прежние ключи, чтобы у клиентов менялся только транспорт
            if [[ -n "$fp" ]]; then
                r=$(jq -ce --arg fp "$fp" '.settings.fingerprint=$fp' <<<"$r") || return 1
            fi
        else
            r=$(gen_reality "$sni" "$fp") || return 1
        fi
        pp=true; secname=reality      # nginx stream шлёт PROXY protocol → inbound обязан его принимать
    elif [[ $sec == tls ]]; then
        # Xray сам снимает TLS сертификатом Let's Encrypt своего домена (файлы он перечитывает сам)
        r=null; pp=true; secname=tls
        tls=$(jq -cn --arg sni "$sni" --arg fp "${fp:-$FINGERPRINT}" '{
            serverName:$sni, minVersion:"1.2", maxVersion:"1.3", cipherSuites:"",
            rejectUnknownSni:false, disableSystemRoot:false, enableSessionResumption:false,
            certificates:[{certificateFile:("/etc/letsencrypt/live/"+$sni+"/fullchain.pem"),
                           keyFile:("/etc/letsencrypt/live/"+$sni+"/privkey.pem"),
                           ocspStapling:3600, oneTimeLoading:false, usage:"encipherment", buildChain:false}],
            alpn:["h2","http/1.1"],
            settings:{allowInsecure:false, fingerprint:$fp, echConfigList:""}}')
    else
        r=null                        # трафик приходит от nginx http, PROXY protocol не используется
    fi

    STREAM_JSON=$(jq -cn --arg net "$net" --arg sec "$secname" --argjson r "$r" --argjson tls "$tls" \
        --argjson pp "$pp" --arg path "$path" --arg mode "${mode:-auto}" --arg host "$MAIN_DOMAIN" '
        {network:$net, security:$sec}
        + (if $sec == "reality" then {realitySettings:$r} elif $sec == "tls" then {tlsSettings:$tls} else {} end)
        + (if   $net == "tcp"  then {tcpSettings:{acceptProxyProtocol:$pp, header:{type:"none"}}}
           elif $net == "ws"   then {wsSettings:{acceptProxyProtocol:false, path:("/"+$path), host:$host, headers:{}}}
           elif $net == "grpc" then {grpcSettings:{serviceName:$path, authority:(if $sec=="reality" then "" else $host end), multiMode:false}}
           elif $net == "xhttp" then {xhttpSettings:{path:("/"+$path), host:(if $sec=="reality" then "" else $host end), mode:$mode}} else error("Unsupported network") end)
        + (if $pp and $net != "tcp" then {sockopt:{acceptProxyProtocol:true}} else {} end)')
    jq -e . <<<"$STREAM_JSON" >/dev/null || die "Сформирован некорректный JSON stream_settings" "Generated stream_settings JSON is invalid"
}

# Структура БД зависит от версии панели — проверяем фактическую схему
detect_schema() {
    local tables columns
    tables=$(sqlite3 -readonly -bail -cmd '.timeout 10000' "$XUIDB" "SELECT name FROM sqlite_master WHERE type='table';") ||
        die "Ошибка чтения схемы." "Failed to read database schema."
    HAS_HOSTS=n; HAS_GROUP_ID=n
    if grep -Fxq hosts <<< "$tables"; then
        HAS_HOSTS=y
        columns=$(sqlite3 -readonly -bail -cmd '.timeout 10000' "$XUIDB" "SELECT name FROM pragma_table_info('hosts');") ||
            die "Ошибка чтения hosts." "Failed to inspect hosts."
        grep -Fxq group_id <<< "$columns" && HAS_GROUP_ID=y
    fi
    DB_TABLES="$tables"
    return 0
}

# Внешний адрес для ссылок/подписки: всегда <домен>:443, а не 127.0.0.1:<порт>.
# Старые панели (без таблицы hosts) берут его из externalProxy в stream_settings.
add_external_proxy() {    # SEC SNI
    [[ $HAS_HOSTS == y ]] && return 0
    local dest="$MAIN_DOMAIN" force="tls"
    needs_sni "$1" && { dest="$2"; force="same"; }
    STREAM_JSON=$(jq -c --arg d "$dest" --arg f "$force" \
        '. + {externalProxy:[{forceTls:$f, dest:$d, port:443, remark:""}]}' <<<"$STREAM_JSON")
}

# Новые панели: запись в таблице hosts
set_host() {              # INBOUND_ID SEC SNI NET
    [[ $HAS_HOSTS == y ]] || return 0
    local id="$1" addr="$MAIN_DOMAIN" sec="tls" fp="$FINGERPRINT" alpn='["h2"]' gid_col="" gid_val=""
    needs_sni "$2" && { addr="$3"; sec="same"; fp=""; alpn='[]'; }
    if [[ "$2" == nginx ]]; then
        # WebSocket работает только по HTTP/1.1: если клиент предложит h2, nginx выберет его
        # и рукопожатие WebSocket не состоится. gRPC и XHTTP идут по h2.
        if [[ "${4:-}" == ws ]]; then alpn='["http/1.1"]'; else alpn='["h2","http/1.1"]'; fi
    fi
    [[ $HAS_GROUP_ID == y ]] && { gid_col='group_id,'; gid_val="'$(gen_group_id)',"; }
    printf '%s\n' "DELETE FROM hosts WHERE inbound_id=${id};
        INSERT INTO hosts (inbound_id, ${gid_col} sort_order, remark, address, port, security, fingerprint, alpn)
        VALUES (${id}, ${gid_val} 0, '', '$(sq "$addr")', 443, '${sec}', '$(sq "$fp")', '${alpn}');"
}

# ─── Fallback для подключений с собственным TLS (TCP + TLS, в том числе Vision) ───
# Если на такое подключение приходит не клиент, а обычный браузер или сканер, Xray не обрывает
# соединение, а отдаёт его nginx: тот показывает сайт-заглушку. Снаружи сервер неотличим от сайта.
# Старые версии 3x-ui хранят список fallback в настройках подключения, новые — в отдельной
# таблице inbound_fallbacks. Записываем в оба места: лишняя запись ни одной версии не мешает.

# settings_with_fallbacks SETTINGS SEC OLD_SEC → settings с нужным списком fallback
settings_with_fallbacks() {
    if [[ "$2" == tls ]]; then
        jq -c --arg h2 "127.0.0.1:${FB_H2_PORT}" --arg h1 "127.0.0.1:${FB_H1_PORT}" \
            '.fallbacks = [{alpn:"h2", dest:$h2, xver:0}, {dest:$h1, xver:0}]' <<<"$1"
    elif [[ "${3:-}" == tls ]]; then
        # Подключение перестало быть TLS-подключением — наши fallback ему больше не нужны
        jq -c 'if has("fallbacks") then .fallbacks = [] else . end' <<<"$1"
    else
        printf '%s' "$1"
    fi
}

# set_fallback_rows INBOUND_ID SEC OLD_SEC — то же для таблицы inbound_fallbacks
set_fallback_rows() {
    has_table inbound_fallbacks || return 0
    [[ "$2" == tls || "${3:-}" == tls ]] || return 0
    printf '%s\n' "DELETE FROM inbound_fallbacks WHERE master_id=$1 AND dest IN ('127.0.0.1:${FB_H1_PORT}','127.0.0.1:${FB_H2_PORT}');"
    [[ "$2" == tls ]] || return 0
    printf '%s\n' "INSERT INTO inbound_fallbacks (master_id, child_id, name, alpn, path, dest, xver, sort_order)
        VALUES ($1, 0, '', 'h2', '', '127.0.0.1:${FB_H2_PORT}', 0, 0),
               ($1, 0, '', '',   '', '127.0.0.1:${FB_H1_PORT}', 0, 1);"
}

# db_add_inbound REMARK PORT PROTO NET SEC SNI [fingerprint] [XHTTP mode]
validate_route_paths() {
    local rows="$1" kind port path old
    local reserved=("$PANEL_PATH/" "$SUB_PATH/" "$JSON_PATH/") seen=()
    [[ -z "${F2B_PATH:-}" ]] || reserved+=("$F2B_PATH/")
    while IFS=$'\t' read -r kind port path; do
        case "$kind" in ws|grpc|xhttp) reserved+=("${path#/}");; esac
    done <<< "$rows"
    for path in "${reserved[@]}"; do
        [[ "$path" != / && "$path" =~ ^[a-zA-Z0-9/_-]+$ && "$path" != *//* ]] || return 1
        for old in "${seen[@]}"; do
            if [[ "$old" == "$path"* || "$path" == "$old"* ]]; then
                msg_wrn "Пересечение путей /$old и /$path" "Overlapping paths /$old and /$path" >&2
                return 1
            fi
        done
        seen+=("$path")
    done
    return 0
}

validate_candidate() {
    local routes
    routes=$(inbound_routes "$1" "$STREAM_JSON") && validate_route_paths "$routes"
}

db_tx() {
    sqlite3 -bail -cmd '.timeout 10000' "$XUIDB" "BEGIN IMMEDIATE; $1 COMMIT;"
}

db_add_inbound() {
    local remark="$1" port="$2" proto="$3" net="$4" sec="$5" sni="$6"
    local settings sniffing tag id
    settings=$(settings_with_fallbacks "$(build_settings "$proto")" "$sec" "")
    build_stream "$net" "$sec" "$sni" "" "${7:-}" "${8:-}" || return 1
    add_external_proxy "$sec" "$sni"
    sniffing='{"enabled":true,"destOverride":["http","tls","quic"],"metadataOnly":false,"routeOnly":false}'
    # Метка в том же виде, что ставит сама панель при создании подключения: in-<порт>-tcp.
    # По ней подключение видно в маршрутизации Xray (правила «входящий → исходящий»).
    tag="in-${port}-tcp"

    # listen = 127.0.0.1 — inbound недоступен извне даже при выключенном фаерволе
    validate_candidate 0 || die "Конфликт маршрутов." "Route conflict."
    local hosts fallbacks
    id="(SELECT id FROM inbounds WHERE tag='${tag}')"
    hosts=$(set_host "$id" "$sec" "$sni" "$net") && fallbacks=$(set_fallback_rows "$id" "$sec" "") ||
        die "Ошибка подготовки SQL." "Failed to prepare SQL."
    db_tx "INSERT INTO inbounds
        (user_id, up, down, total, remark, enable, expiry_time, listen, port, protocol,
         settings, stream_settings, tag, sniffing)
        VALUES (1, 0, 0, 0, '$(sq "$remark")', 1, 0, '127.0.0.1', ${port}, '${proto}',
         '$(sq "$settings")', '$(sq "$STREAM_JSON")', '${tag}', '${sniffing}'); $hosts $fallbacks" \
        || die "Ошибка добавления подключения на порт ${port}" "Failed to add the connection on port ${port}"

    msg_ok "Подключение: ${remark} → 127.0.0.1:${port} (${proto}, ${net}, ${sec})" \
           "Connection: ${remark} → 127.0.0.1:${port} (${proto}, ${net}, ${sec})"
}

# ─── Интерактивный сбор параметров одного подключения ────────────────────────
P_REMARK=(); P_PORT=(); P_PROTO=(); P_NET=(); P_SEC=(); P_SNI=(); P_FP=(); P_XHTTP_MODE=()

collect_one_inbound() {
    local country remark port sni=""
    choose_variant || return 1
    askl country "  Страна (название или ISO-код: Финляндия, Germany, NL ...)" \
                 "  Country (name or ISO code: Finland, Germany, NL ...)"
    [[ -z "$country" ]] && country="XX"
    remark=$(make_remark "$country")

    ask_port port "$(L "  Локальный порт подключения, напр. 440, 444, 445" "  Local port of the connection, e.g. 440, 444, 445")"
    if needs_sni "$V_SEC"; then
        say "  Nginx различает такие подключения на 443 только по SNI — нужен отдельный (под)домен." \
            "  Nginx tells such connections apart on 443 only by SNI — a separate (sub)domain is required."
        ask_sni sni
    fi

    P_REMARK+=("$remark"); P_PORT+=("$port"); P_PROTO+=("$V_PROTO")
    P_NET+=("$V_NET"); P_SEC+=("$V_SEC"); P_SNI+=("$sni")
    P_FP+=("$V_FP"); P_XHTTP_MODE+=("$V_XHTTP_MODE")
    msg_ok "Принято: ${remark} | 127.0.0.1:${port} | ${V_PROTO} ${V_NET} ${V_SEC}${sni:+ | SNI ${sni}}" \
           "Accepted: ${remark} | 127.0.0.1:${port} | ${V_PROTO} ${V_NET} ${V_SEC}${sni:+ | SNI ${sni}}"
}

collect_inbounds_loop() {
    P_REMARK=(); P_PORT=(); P_PROTO=(); P_NET=(); P_SEC=(); P_SNI=(); P_FP=(); P_XHTTP_MODE=()
    while confirml "Хотите добавить ноду/подключение?" "Add a node/connection?" y; do
        collect_one_inbound || break
    done
}

###############################################################################
# СЕРТИФИКАТЫ
###############################################################################
# Сертификаты выпускаются в режиме standalone: на несколько секунд нужен свободный порт 80,
# поэтому nginx останавливается (его запускает apply_nginx / вызывающий код).
cert_usable() {
    local d="$1" dir="/etc/letsencrypt/live/$1" a b
    [[ -s "$dir/fullchain.pem" && -r "$dir/privkey.pem" ]] || return 1
    openssl x509 -in "$dir/fullchain.pem" -noout -checkend 1814400 >/dev/null || return 1
    openssl verify -purpose sslserver -verify_hostname "$d" -untrusted "$dir/chain.pem" "$dir/cert.pem" >/dev/null || return 1
    openssl x509 -in "$dir/fullchain.pem" -outform DER | cmp -s - <(openssl x509 -in "$dir/cert.pem" -outform DER) || return 1
    a=$(openssl x509 -in "$dir/fullchain.pem" -pubkey -noout | openssl pkey -pubin -outform DER | sha256sum) || return 1
    b=$(openssl pkey -in "$dir/privkey.pem" -passin pass: -pubout -outform DER | sha256sum) || return 1
    [[ "$a" == "$b" ]]
}

issue_cert() {
    local d="$1" hook=/usr/local/libexec/xpro-acme
    [[ "$d" =~ $DOMAIN_RE ]] || return 1
    setup_renewal_hooks || return 1
    migrate_acme_lineage "$d" || return 1
    cert_usable "$d" && return 0
    local args=(--non-interactive --agree-tos --register-unsafely-without-email --cert-name "$d" -d "$d"
        --webroot -w /var/lib/xpro-acme --pre-hook "$hook pre" --post-hook "$hook post")
    if [[ -f "/etc/letsencrypt/renewal/$d.conf" ]]; then
        local san
        san=$(openssl x509 -in "/etc/letsencrypt/live/$d/cert.pem" -noout -ext subjectAltName 2>/dev/null |
            sed '1d;s/^[[:space:]]*//') || return 1
        [[ "$san" == "DNS:$d" ]] || { msg_wrn "Проверьте SAN сертификата $d." "Check certificate SANs for $d."; return 1; }
        args+=(--force-renewal)
    fi
    certbot certonly "${args[@]}" && cert_usable "$d"
}

# Certbot использует webroot и временный HTTP-vhost в обоих режимах.
setup_renewal_hooks() (
    local hook=/usr/local/libexec/xpro-acme hooks=/etc/letsencrypt/renewal-hooks
    local tmp
    install -d -m 755 /usr/local/libexec "$hooks/deploy" /var/lib/xpro-acme || return 1
    tmp=$(mktemp -d /usr/local/libexec/.xpro-acme.XXXXXXXX) || return 1
    trap 'rm -rf -- "$tmp"' EXIT
    cat > "$tmp/helper" <<'ACME'
#!/bin/bash
set -uo pipefail
export LC_ALL=C
run=/run/xpro-acme
conf=/run/xpro-acme/window.conf
rule=(-p tcp --dport 80 -m comment --comment xpro-acme-http01 -j ACCEPT)
close_window() {
    if [[ -f "$run/firewall" ]]; then
        if iptables -w 10 -C INPUT "${rule[@]}" 2>/dev/null; then
            iptables -w 10 -D INPUT "${rule[@]}" || return 1
        else
            iptables -w 10 -S INPUT >/dev/null || return 1
        fi
        rm -f "$run/firewall" || return 1
    fi
    if [[ -f "$run/config" ]]; then
        rm -f "$conf" || return 1
        if [[ -f "$run/started" ]]; then
            systemctl stop nginx || return 1
        elif systemctl is-active --quiet nginx; then
            nginx -t && systemctl reload nginx || return 1
        fi
        rm -f "$run/config" "$run/started" || return 1
    fi
}
open_window() {
    install -d -m 755 /var/lib/xpro-acme/.well-known/acme-challenge || return 1
    [[ ! -e "$conf" ]] || return 1
    local mode listeners
    read -r mode < /etc/xpro/acme-port80 || return 1
    [[ "$mode" == open || "$mode" == closed ]] || return 1
    listeners=$(ss -Hltnp 'sport = :80') || return 1
    if [[ -n "$listeners" ]]; then
        systemctl is-active --quiet nginx && awk '!/"nginx"/{bad=1} END{exit bad}' <<< "$listeners" || return 1
    fi
    local ticket
    ticket=$(cat /proc/sys/kernel/random/uuid) || return 1
    printf '%s\n' "$ticket" > "$run/ticket" || return 1
    systemd-run --quiet --collect --unit="xpro-acme-$ticket" --on-active=30m \
        /usr/local/libexec/xpro-acme recover "$ticket" || return 1
    touch "$run/config" || return 1
    cat > "$conf" <<'NGX' || return 1
server {
    listen 80;
    server_name ~^.+$;
    location ^~ /.well-known/acme-challenge/ { root /var/lib/xpro-acme; try_files $uri =404; }
NGX
    if [[ "$mode" == open ]]; then echo '    location / { return 301 https://$host$request_uri; }'
    else echo '    location / { return 444; }'; fi >> "$conf" || return 1
    echo '}' >> "$conf" || return 1
    nginx -t || return 1
    if systemctl is-active --quiet nginx; then systemctl reload nginx || return 1
    else touch "$run/started" && systemctl start nginx || return 1; fi
    local probe="/var/lib/xpro-acme/.well-known/acme-challenge/$ticket" answer attempt
    printf '%s' "$ticket" > "$probe" && chmod 644 "$probe" || return 1
    answer=""
    for attempt in 1 2 3 4 5; do
        answer=$(curl --noproxy '*' -fsS --max-time 2 -H 'Host: xpro-acme.invalid' \
            "http://127.0.0.1/.well-known/acme-challenge/$ticket" 2>/dev/null) || :
        [[ "$answer" != "$ticket" ]] || break
        sleep 1
    done
    rm -f -- "$probe"
    [[ "$answer" == "$ticket" ]] || return 1
    if [[ "$mode" == closed ]]; then
        # Временное правило имеет собственную метку и никогда не удаляет постоянное правило UFW.
        touch "$run/firewall" && iptables -w 10 -I INPUT 1 "${rule[@]}" || return 1
    fi
}
install -d -m 700 "$run" || exit 1
exec 8>"$run/lock"
flock -w 30 8 || exit 1
case "${1:-}" in
    pre)
        close_window || exit 1
        trap 'close_window; exit 1' HUP INT TERM
        open_window || { close_window; exit 1; }
        ;;
    post) close_window && rm -f "$run/ticket" ;;
    recover)
        [[ -s "$run/ticket" && "$(cat "$run/ticket")" == "${2:-}" ]] || exit 0
        close_window && rm -f "$run/ticket" ;;

    *) exit 2 ;;
esac
ACME
    chmod 755 "$tmp/helper" && mv -fT "$tmp/helper" "$hook" || return 1
    mkdir -p -- "$STATE_DIR" || return 1
    local modefile deploy include
    include=$(mktemp /etc/nginx/conf.d/.xpro-acme.XXXXXXXX) || return 1
    printf '%s\n' 'include /run/xpro-acme/*.conf;' > "$include" &&
        chmod 644 "$include" && mv -fT "$include" /etc/nginx/conf.d/xpro-acme.conf || return 1
    modefile=$(mktemp "$STATE_DIR/.acme-mode.XXXXXXXX") || return 1
    printf '%s\n' "$PORT80_MODE" > "$modefile" && mv -fT "$modefile" "$STATE_DIR/acme-port80" || return 1
    deploy=$(mktemp "$hooks/deploy/.xpro.XXXXXXXX") || return 1
    printf '%s\n' '#!/bin/sh' 'systemctl is-active --quiet nginx || exit 0' 'nginx -t && systemctl reload nginx' > "$deploy" &&
        chmod 755 "$deploy" && mv -fT "$deploy" "$hooks/deploy/xpro-reload-nginx" || return 1
    # В старой установке глобальные hooks останавливают nginx или удаляют правило UFW.
    # Мигрируем только standalone-lineage доменов xpro, сохраняя исходный файл.
    local domains="" d
    if [[ -f "$XUIDB" && -n "${MAIN_DOMAIN:-}" ]]; then domains=$(site_domains) || return 1; fi
    for d in "$MAIN_DOMAIN" "$REALITY_DOMAIN" $domains; do
        [[ "$d" =~ $DOMAIN_RE ]] || return 1
        migrate_acme_lineage "$d" || return 1
    done
    local legacy
    for legacy in "$hooks/pre/stop-nginx.sh" "$hooks/post/start-nginx.sh"; do
        [[ -f "$legacy" ]] || continue
        if grep -Eq '^systemctl (stop|start) nginx$|^ufw (allow|delete allow) 80/tcp >/dev/null 2>&1$' "$legacy"; then
            rm -f -- "$legacy" || return 1
        fi
    done
    touch "$STATE_DIR/acme-wave2-ready"
)

migrate_acme_lineage() {
    local file="/etc/letsencrypt/renewal/$1.conf"
    [[ -f "$file" ]] || return 0
    if ! grep -Eq '^[[:space:]]*authenticator[[:space:]]*=[[:space:]]*standalone[[:space:]]*$' "$file"; then
        [[ -r "$file" ]]; return $?
    fi
    /usr/bin/python3 - "$file" <<'PY'
import os, shutil, sys, tempfile, fcntl
from configobj import ConfigObj
path = sys.argv[1]
# Certbot берёт POSIX-lock на каталог конфигурации.
with open('/etc/letsencrypt/.certbot.lock', 'a') as lock:
    fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    cfg = ConfigObj(path, encoding='utf-8', file_error=True)
    params = cfg['renewalparams']
    if params.get('authenticator') != 'standalone':
        sys.exit(0)
    if params.get('pre_hook') or params.get('post_hook'):
        sys.exit('xpro: existing custom Certbot hooks in ' + path)
    backup = path + '.xpro-standalone.bak'
    if not os.path.exists(backup):
        shutil.copy2(path, backup)
    params.update(dict(authenticator='webroot', webroot_path=['/var/lib/xpro-acme'],
                       pre_hook='/usr/local/libexec/xpro-acme pre',
                       post_hook='/usr/local/libexec/xpro-acme post'))
    with tempfile.NamedTemporaryFile(dir=os.path.dirname(path), delete=False) as out:
        try:
            cfg.write(out)
            out.flush()
            os.fsync(out.fileno())
            os.replace(out.name, path)
        finally:
            if os.path.exists(out.name):
                os.unlink(out.name)
PY
}

# Вопрос о режиме порта 80 (при установке и из меню)
ask_port80_mode() {
    local c
    say "  Порт 80 (обычный HTTP):" "  Port 80 (plain HTTP):"
    say "    1) Держать открытым: на нём только переадресация на HTTPS, как у обычного сайта" \
        "    1) Keep it open: it only redirects to HTTPS, like an ordinary website"
    say "    2) Держать закрытым: открывать лишь на минуту при выпуске и продлении сертификатов" \
        "    2) Keep it closed: open it only for a minute when certificates are issued or renewed"
    [[ ${1:-} == back ]] && say "    [0] Назад" "    [0] Back"
    while true; do
        askl c "  Выбор" "  Choice" "$([[ $PORT80_MODE == closed ]] && echo 2 || echo 1)"
        [[ "$c" == 0 && ${1:-} == back ]] && return 1
        [[ "$c" =~ ^[12]$ ]] && break
        msg_wrn "Введите 1 или 2." "Enter 1 or 2."
    done
    if [[ "$c" == 2 ]]; then PORT80_MODE="closed"; else PORT80_MODE="open"; fi
}

# Смена режима порта 80 на работающем сервере
action_port80() {
    load_state 2>/dev/null || { msg_wrn "Установка не найдена." "Installation not found."; return; }
    local before="$PORT80_MODE"
    section "Порт 80" "Port 80"
    if [[ $PORT80_MODE == closed ]]; then
        say "  Сейчас: ${ESC}[1;33mзакрыт${ESC}[0m, открывается только на время продления сертификатов" \
            "  Now: ${ESC}[1;33mclosed${ESC}[0m, opened only while certificates are renewed"
    else
        say "  Сейчас: ${ESC}[1;32mоткрыт${ESC}[0m, переадресует на HTTPS" "  Now: ${ESC}[1;32mopen${ESC}[0m, redirects to HTTPS"
    fi
    ask_port80_mode back || return 2
    [[ "$PORT80_MODE" == "$before" ]] && { msg_inf "Режим не изменился." "The mode was not changed."; return; }

    local failed=n
    if [[ $PORT80_MODE == closed ]]; then ufw delete allow 80/tcp || return 1
    else ufw allow 80/tcp || return 1; fi
    ( setup_renewal_hooks && apply_nginx && save_state ) || failed=y
    if [[ $failed == y ]]; then
        PORT80_MODE="$before"
        if [[ $before == open ]]; then ufw allow 80/tcp || return 1
        else ufw delete allow 80/tcp || return 1; fi
        setup_renewal_hooks && apply_nginx && save_state || return 1
        msg_wrn "Прежний режим 80 восстановлен." "Previous port 80 mode restored."
        return 1
    fi
    if [[ $PORT80_MODE == closed ]]; then
        msg_ok "Порт 80 закрыт. Сертификаты продлеваются сами: порт открывается на время проверки и закрывается обратно." \
               "Port 80 is closed. Certificates still renew automatically: the port is opened for the check and closed again."
    else
        msg_ok "Порт 80 открыт и переадресует на HTTPS." "Port 80 is open and redirects to HTTPS."
    fi
}

###############################################################################
# NGINX
###############################################################################
# Длинные доменные имена не помещаются в хеш nginx по умолчанию (32/64 байта).
# Директиву нельзя задавать дважды: правим существующую, а если её нет — добавляем свою.
fix_http_hash_size() {
    local files
    files=$(grep -rlsE '^\s*server_names_hash_bucket_size' /etc/nginx/nginx.conf /etc/nginx/conf.d/ 2>/dev/null)
    if [[ -n "$files" ]]; then
        # shellcheck disable=SC2086
        sed -i -E 's/^(\s*)server_names_hash_bucket_size.*/\1server_names_hash_bucket_size 128;/' $files
    else
        echo 'server_names_hash_bucket_size 128;' > /etc/nginx/conf.d/xpro-hash.conf
    fi
}

# Разовая подготовка nginx.conf (блок stream, модуль, хеши)
# Наши сайты лежат в /etc/nginx/sites-enabled, дашборд и служебные настройки — в /etc/nginx/conf.d.
# Стандартный nginx.conf из Debian/Ubuntu подключает обе папки. Но на части серверов nginx.conf
# нестандартный (образ хостинга, сборка с nginx.org, остатки другой установки): тогда наши файлы
# молча не загружаются, nginx -t проходит, а снаружи ничего не открывается. В этом случае
# nginx.conf заменяется на стандартный, прежний сохраняется рядом.
ensure_nginx_includes() {
    local f=/etc/nginx/nginx.conf bak
    if [[ -f "$f" ]] && grep -Eq '^[[:space:]]*include[[:space:]]+/etc/nginx/sites-enabled/' "$f" \
                     && grep -Eq '^[[:space:]]*include[[:space:]]+/etc/nginx/conf\.d/' "$f"; then
        return 0
    fi
    bak="${f}.xpro-bak.$(date +%s)"
    [[ -f "$f" ]] && cp -a "$f" "$bak"
    msg_wrn "nginx.conf не подключает папки сайтов — заменяю его стандартным (прежний: ${bak})." \
            "nginx.conf does not include the site folders — replacing it with a standard one (previous: ${bak})."
    mkdir -p /etc/nginx/conf.d /etc/nginx/sites-enabled /etc/nginx/stream-enabled /etc/nginx/modules-enabled
    cat > "$f" <<'EOF'
# Создано xpro.sh: стандартный nginx.conf. Прежний файл сохранён рядом как nginx.conf.xpro-bak.*
user www-data;
worker_processes auto;
pid /run/nginx.pid;
error_log /var/log/nginx/error.log;
include /etc/nginx/modules-enabled/*.conf;
worker_rlimit_nofile 65535;

events {
    worker_connections 4096;
}

http {
    sendfile on;
    tcp_nopush on;
    types_hash_max_size 2048;
    server_tokens off;

    include /etc/nginx/mime.types;
    default_type application/octet-stream;

    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_prefer_server_ciphers off;

    access_log /var/log/nginx/access.log;
    gzip on;

    include /etc/nginx/conf.d/*.conf;
    include /etc/nginx/sites-enabled/*;
}

stream {
    include /etc/nginx/stream-enabled/*.conf;
}
EOF
}

setup_nginx_base() {
    ensure_nginx_includes || return 1
    mkdir -p /etc/nginx/stream-enabled /etc/nginx/conf.d || return 1
    grep -q 'stream-enabled' /etc/nginx/nginx.conf \
        || printf '\nstream {\n    include /etc/nginx/stream-enabled/*.conf;\n}\n' >> /etc/nginx/nginx.conf || return 1
    if ! ls /etc/nginx/modules-enabled/*stream* &>/dev/null \
       && ! grep -q 'ngx_stream_module' /etc/nginx/nginx.conf \
       && [[ -f /usr/lib/nginx/modules/ngx_stream_module.so ]]; then
        sed -i '1i load_module /usr/lib/nginx/modules/ngx_stream_module.so;' /etc/nginx/nginx.conf || return 1
    fi
    fix_http_hash_size || return 1
    rm -f /etc/nginx/sites-enabled/default
}

# Блок location для gRPC/XHTTP-подключения за nginx (h2c к Xray на loopback)
h2_location() {           # PATH PORT
    cat <<EOF

    location /$1 {
        grpc_pass grpc://127.0.0.1:$2;
        grpc_set_header Host            \$host;
        grpc_set_header X-Real-IP       \$remote_addr;
        grpc_set_header X-Forwarded-For \$remote_addr;
        grpc_socket_keepalive on;
        grpc_read_timeout     1h;
        grpc_send_timeout     1h;
        client_body_timeout   1h;
        client_max_body_size  0;
    }
EOF
}

# Блок location для WebSocket-подключения за nginx (HTTP/1.1 Upgrade к Xray на loopback)
ws_location() {           # PATH PORT
    cat <<EOF

    location /$1 {
        proxy_pass http://127.0.0.1:$2;
        proxy_http_version 1.1;
        proxy_set_header Upgrade         \$http_upgrade;
        proxy_set_header Connection      "upgrade";
        proxy_set_header Host            \$host;
        proxy_set_header X-Real-IP       \$remote_addr;
        proxy_set_header X-Forwarded-For \$remote_addr;
        proxy_read_timeout 1h;
        proxy_send_timeout 1h;
        proxy_buffering    off;
    }
EOF
}

# write_vhost DOMAIN DEFAULT_SUFFIX EXTRA_LOCATIONS — дописывает server{} в $NGX_CONF
write_vhost() {
    local dir listeners
    dir=$(site_dir "$1") || return 1
    if [[ $4 == public ]]; then
        listeners="listen 127.0.0.1:${WWW_PORT} ssl${H2_LISTEN} proxy_protocol$2;"
        if [[ "$1" == "$MAIN_DOMAIN" && "$ADMIN_MODE" == local ]]; then
            listeners+="
    listen unix:/run/xpro-nginx/ssh/admin.sock ssl${H2_LISTEN};"
        fi
    else
        [[ -z $3 ]] || return 1
        listeners="listen 127.0.0.1:${TARGET_PORT} ssl${H2_LISTEN}$2;
    listen 127.0.0.1:${FB_H1_PORT}$2;
    listen 127.0.0.1:${FB_H2_PORT}${H2_LISTEN}$2;"
    fi
    cat >> "$NGX_CONF" <<EOF

server {
    $listeners
    ${H2_ON}
    server_name $1;
    server_tokens off;

    ssl_certificate     /etc/letsencrypt/live/$1/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$1/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;

    # Реальный IP клиента из PROXY protocol
    set_real_ip_from 127.0.0.1;
    real_ip_header   proxy_protocol;
    # Слушаем 7443/9443, а снаружи 443 — редиректы без порта
    absolute_redirect off;

    root  $dir;
    index index.html;
$3
    location / { try_files \$uri \$uri/ =404; }
}
EOF
}

# Nginx owns both listeners. The dashboard API has a separate RuntimeDirectory.
nginx_runtime_unit() {
    cat <<'UNIT'
[Service]
RuntimeDirectory=xpro-nginx
RuntimeDirectoryMode=0755
# Prepare socket directories before the Debian/Ubuntu package preflight.
ExecStartPre=
ExecStartPre=/usr/bin/install -d -m 0750 -o root -g www-data /run/xpro-nginx/gateway
ExecStartPre=/usr/bin/install -d -m 0700 -o root -g root /run/xpro-nginx/ssh
ExecStartPre=/usr/sbin/nginx -t -q -g 'daemon on; master_process on;'
UNIT
}

nginx_runtime() (
    local dir="${NGINX_RUNTIME_UNIT%/*}" temp path
    for path in /run/xpro-nginx /run/xpro-nginx/gateway /run/xpro-nginx/ssh "$dir" "$NGINX_RUNTIME_UNIT"; do
        [[ ! -L "$path" ]] || return 1
    done
    install -d -m 755 "$dir" || return 1
    temp=$(mktemp "$dir/.xpro-runtime.XXXXXXXX") || return 1
    trap 'rm -f -- "$temp"' EXIT
    nginx_runtime_unit > "$temp" || return 1
    if ! cmp -s -- "$temp" "$NGINX_RUNTIME_UNIT"; then
        chmod 644 "$temp" && mv -fT -- "$temp" "$NGINX_RUNTIME_UNIT" || return 1
        systemctl daemon-reload || return 1
    fi
    # nginx -t and reload also need the directories before the first managed start.
    install -d -m 0755 -o root -g root /run/xpro-nginx &&
        install -d -m 0750 -o root -g www-data /run/xpro-nginx/gateway &&
        install -d -m 0700 -o root -g root /run/xpro-nginx/ssh
)

nginx_socket_migrate() (
    local site=/etc/nginx/sites-available/xpro.conf snapshot path active=n
    local web=n ssh=n attempt
    local old_web=/var/lib/xpro-gateway/http.sock old_ssh=/var/lib/xpro-ssh/admin.sock
    if grep -Fq "listen unix:$old_web;" "$DASH_NGINX_CONF" 2>/dev/null; then
        grep -Fq "proxy_pass http://unix:$old_web:/;" "$site" || return 1
        web=y
    elif grep -Fq "proxy_pass http://unix:$old_web:/;" "$site" 2>/dev/null; then
        return 1
    fi
    if grep -Fq "listen unix:$old_ssh " "$site" 2>/dev/null; then ssh=y; fi
    [[ $web == y || $ssh == y ]] || return 0
    # Inspect old listeners for recovery context. The migration never unlinks these paths.
    local listeners
    if listeners=$(ss -Hxl); then
        if awk -v web="$old_web" -v ssh="$old_ssh" '
            { for (i=1; i<=NF; i++) if ($i==web || $i==ssh) found=1 }
            END { exit !found }
        ' <<<"$listeners"; then
            msg_inf "На старом пути есть активный Unix-слушатель. Его файл xpro не удалит." \
                    "An active Unix listener uses a legacy path. xpro will leave its file alone."
        fi
    fi
    local files=("$site" "$NGINX_RUNTIME_UNIT")
    if [[ $web == y ]]; then files+=("$DASH_NGINX_CONF"); fi
    snapshot=$(mktemp -d /root/.xpro-nginx-sockets.XXXXXXXX) || return 1
    trap 'rm -rf -- "$snapshot"' EXIT
    for path in "${files[@]}"; do
        [[ ! -L "$path" ]] || return 1
        if [[ -e $path ]]; then
            [[ -f $path ]] && cp -a --parents -- "$path" "$snapshot" || return 1
        fi
    done
    systemctl is-active --quiet nginx && active=y
    # Invoked by the EXIT trap after the generated files have been snapshotted.
    # shellcheck disable=SC2329
    restore() {
        local file failed=n
        if [[ $active == n ]]; then systemctl stop nginx || failed=y; fi
        for file in "${files[@]}"; do
            if [[ -f "$snapshot$file" ]]; then
                cp -p -- "$snapshot$file" "$file" || failed=y
            else
                rm -f -- "$file" || failed=y
            fi
        done
        systemctl daemon-reload || failed=y
        if [[ $active == y ]]; then nginx -t && systemctl reload-or-restart nginx || failed=y; fi
        [[ $failed == n ]]
    }
    trap 'rc=$?; if (( rc == 0 )) || restore; then rm -rf -- "$snapshot"; else msg_wrn "Откат не завершён: $snapshot" "Rollback incomplete: $snapshot"; fi; exit "$rc"' EXIT
    trap 'exit 130' INT
    trap 'exit 129' HUP
    trap 'exit 143' TERM

    nginx_runtime || return 1
    if [[ $web == y ]]; then
        sed -i "s|listen unix:$old_web;|listen unix:$DASH_SOCKET;|" "$DASH_NGINX_CONF" &&
            sed -i "s|proxy_pass http://unix:$old_web:/;|proxy_pass http://unix:$DASH_SOCKET:/;|" "$site" || return 1
    fi
    if [[ $ssh == y ]]; then
        sed -i "s|listen unix:$old_ssh |listen unix:/run/xpro-nginx/ssh/admin.sock |" "$site" || return 1
    fi
    nginx -t || return 1
    if [[ $active == y ]]; then systemctl reload nginx || return 1
    else systemctl start nginx || return 1; fi
    for attempt in {1..20}; do
        if systemctl is-active --quiet nginx && ss -Hltnp "sport = :443" | grep -q '"nginx"' &&
           { [[ $web == n ]] || [[ $(http_code http://localhost/ --unix-socket "$DASH_SOCKET") == 200 ]]; } &&
           { [[ $ssh == n ]] || [[ -S /run/xpro-nginx/ssh/admin.sock ]]; }; then
            msg_ok "Unix-сокеты Nginx перенесены в /run." "Nginx Unix sockets migrated to /run."
            return 0
        fi
        sleep 0.25
    done
    return 1
)

# Применение конфигурации с возвратом прежнего дерева при ошибке.
apply_nginx() {
    ( nginx_transaction ) || die "Конфигурация Nginx не применена." "Nginx configuration was not applied."
}

nginx_transaction() {
    local routes backup active=n
    routes=$(inbound_routes) || return 1
    validate_route_paths "$routes" || return 1
    local path
    for path in /etc/nginx/nginx.conf /etc/nginx/stream-enabled/stream.conf /etc/nginx/sites-available/xpro.conf; do
        [[ "$(realpath -m -- "$path")" == /etc/nginx/* && ! -L "$path" ]] || return 1
    done
    backup=$(mktemp -d /etc/.xpro-nginx.XXXXXXXX) || return 1
    cp -a /etc/nginx "$backup/nginx" || return 1
    systemctl is-active --quiet nginx && active=y
    # Вложенный процесс изолирует die и обработку ошибок генератора.
    ( set -e; render_nginx )
    local rc=$?
    if (( rc != 0 )); then
        mv /etc/nginx "$backup/rejected" && mv "$backup/nginx" /etc/nginx ||
            die "Ошибка восстановления: $backup" "Recovery failed: $backup"
        if [[ $active == y ]]; then
            nginx -t && systemctl reload-or-restart nginx ||
                die "Проверьте Nginx: $backup" "Check Nginx: $backup"
        else
            systemctl stop nginx || return 1
        fi
        msg_wrn "Отклонённый конфиг: $backup/rejected" "Rejected configuration: $backup/rejected"
        return 1
    fi
    rm -rf -- "$backup"
}

render_nginx() {
    nginx_runtime || return 1
    msg_inf "Сборка конфигурации Nginx..." "Building Nginx configuration..."
    # Каждый раз проверяем основу (nginx.conf, модуль stream, хеши): это быстро и чинит
    # серверы, где nginx.conf успели заменить или он был нестандартным с самого начала
    setup_nginx_base || return 1

    # nginx >= 1.25.1: "http2 on;", старше (Debian 12) — "listen ... http2"
    local ngx_ver
    H2_LISTEN=""; H2_ON=""
    ngx_ver=$(nginx -v 2>&1 | grep -oP '[0-9]+\.[0-9]+\.[0-9]+' || echo 0)
    if [[ "$(printf '%s\n' 1.25.1 "$ngx_ver" | sort -V | head -1)" == "1.25.1" ]]; then
        H2_ON="http2 on;"
    else
        H2_LISTEN=" http2"
    fi

    # ── Разбор подключений из базы ──
    local kind port val map_lines="" upstreams="" h2_locations="" seen_sni=" " sni_domains=()
    while IFS=$'\t' read -r kind port val; do
        [[ -n "$kind" ]] || continue
        [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 )) || return 1
        case "$kind" in
            reality)
                if [[ ! "$val" =~ $DOMAIN_RE ]]; then
                    msg_wrn "Недопустимый маршрут: $kind $port $val" "Invalid route: $kind $port $val"; return 1; fi
                if [[ "$val" == "$MAIN_DOMAIN" || "$seen_sni" == *" $val "* ]]; then
                    msg_wrn "Недопустимый маршрут: $kind $port $val" "Invalid route: $kind $port $val"; return 1; fi

                seen_sni+="$val "
                map_lines+="    ${val}    inb_${port};"$'\n'
                if [[ "$upstreams" != *"upstream inb_${port} {"* ]]; then upstreams+="upstream inb_${port} { server 127.0.0.1:${port}; }"$'\n'; fi
                if [[ "$val" != "$REALITY_DOMAIN" && -f "/etc/letsencrypt/live/$val/fullchain.pem" ]]; then sni_domains+=("$val"); fi
                ;;
            grpc|xhttp)
                val="${val#/}"
                if [[ ! "$val" =~ ^[A-Za-z0-9/_-]+$ ]]; then
                    msg_wrn "Недопустимый маршрут: $kind $port $val" "Invalid route: $kind $port $val"; return 1; fi
                h2_locations+=$(h2_location "$val" "$port")$'\n'
                ;;
            ws)
                val="${val#/}"
                if [[ ! "$val" =~ ^[A-Za-z0-9/_-]+$ ]]; then
                    msg_wrn "Недопустимый маршрут: $kind $port $val" "Invalid route: $kind $port $val"; return 1; fi
                h2_locations+=$(ws_location "$val" "$port")$'\n'
                ;;
        esac
    done <<< "$routes"

    # ── stream: SNI-роутинг на 443 (только IPv4) ──
    cat > /etc/nginx/stream-enabled/stream.conf <<EOF || return 1
# Сгенерировано xpro.sh. Маршрутизация по SNI без расшифровки TLS.
map_hash_bucket_size 128;

map \$ssl_preread_server_name \$sni_backend {
    hostnames;
${map_lines}    default    www;    # основной домен, неизвестный SNI, сканеры → обычный сайт
}

upstream www { server 127.0.0.1:${WWW_PORT}; }
${upstreams}
server {
    listen 443;
    ssl_preread    on;
    proxy_protocol on;            # реальный IP клиента → Xray / nginx http
    proxy_connect_timeout 5s;
    proxy_pass     \$sni_backend;
}
EOF

    # ── http: vhost на каждый домен ──
    NGX_CONF=/etc/nginx/sites-available/xpro.conf
    echo "# Сгенерировано xpro.sh" > "$NGX_CONF" || return 1

    # Порт 80: в режиме «открыт» — переадресация на HTTPS; в режиме «закрыт» nginx его не слушает вовсе
    if [[ $PORT80_MODE != closed ]]; then
        cat >> "$NGX_CONF" <<EOF || return 1
server {
    listen 80 default_server;
    server_name _;
    return 301 https://\$host\$request_uri;
}
EOF
    fi

    # Fallback-порты для подключений TCP+TLS описаны прямо в server{} каждого домена (см. write_vhost):
    # так посторонний, пришедший на домен подключения, видит заглушку именно этого домена.

    # Основной домен: панель, подписка, JSON-подписка, gRPC/XHTTP-подключения
    # GeoIP-защита. ВАЖНО: проверка вставляется ТОЛЬКО внутрь location панели и дашборда.
    # Ни server{}, ни stream{}, ни подписки, ни gRPC/XHTTP-подключения её не получают —
    # VPN и подписки остаются доступны из любой страны.
    local geo_guard=""
    if [[ $GEOIP_ENABLED == y && ! -s "$GEOIP_CONF" ]]; then
        msg_wrn "Отсутствует конфигурация GeoIP." "Missing GeoIP configuration."; return 1
    fi
    if [[ $GEOIP_ENABLED == y && -f "$GEOIP_CONF" ]]; then
        geo_guard='if ($xpro_admin_allowed = 0) { return 444; }   # GeoIP: только разрешённая страна и whitelist'
    fi

    case "$ADMIN_MODE" in
        geo) [[ $GEOIP_ENABLED == y ]] || return 1 ;;
        whitelist)
            local trusted ip
            trusted=$(whitelist_list) && [[ -n "$trusted" ]] || return 1
            {
                echo 'geo $xpro_explicit {'
                echo '    default 0;'
                while read -r ip; do printf '    %s 1;\n' "$ip"; done <<<"$trusted"
                echo '}'
            } >> "$NGX_CONF" || return 1
            geo_guard='if ($xpro_explicit = 0) { return 444; }' ;;
        local)
            geo_guard='if ($remote_addr != "unix:") { return 444; }' ;;
        standard) [[ $GEOIP_ENABLED == n ]] || return 1 ;;
        *) return 1 ;;
    esac
    geo_guard="if (\$host != $MAIN_DOMAIN) { return 444; }
        if (\$ssl_server_name != $MAIN_DOMAIN) { return 444; }
        $geo_guard"
    local main_locations=""
    if [[ $PUBLISH_PANEL == y ]]; then
        main_locations+="
    # Панель 3x-ui (reverse proxy)
    location = /${PANEL_PATH} {
        access_log off;
        ${geo_guard}
        return 301 /${PANEL_PATH}/;
    }
    location /${PANEL_PATH}/ {
        access_log off;
        ${geo_guard}
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \"upgrade\";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$remote_addr;
        proxy_set_header X-Forwarded-Proto https;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        proxy_pass http://127.0.0.1:${PANEL_PORT};
    }
"
    fi
    local p
    for p in "$SUB_PATH" "$JSON_PATH"; do
        main_locations+="
    # Подписка 3x-ui
    location /${p}/ {
        access_log off;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$remote_addr;
        proxy_set_header X-Forwarded-Proto https;
        proxy_pass http://127.0.0.1:${SUB_PORT};
    }
"
    done
    # Дашборд Fail2ban: секретный путь → внутренний Unix-сокет.
    # Слэш в конце proxy_pass срезает префикс пути, сайт дашборда живёт в корне внутреннего сервера.
    if [[ -n "$F2B_PATH" && -f "$DASH_NGINX_CONF" ]]; then
        main_locations+="
    # Дашборд Fail2ban (reverse proxy)
    location = /${F2B_PATH} {
        access_log off;
        ${geo_guard}
        return 301 /${F2B_PATH}/;
    }
    location /${F2B_PATH}/ {
        ${geo_guard}
        access_log off;
        proxy_pass http://unix:${DASH_SOCKET}:/;
        proxy_http_version 1.1;
        proxy_set_header Host \$http_host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$remote_addr;
        proxy_set_header X-Forwarded-Proto https;
    }
"
    fi
    main_locations+="$h2_locations"

    # У каждого домена своя заглушка: новым доменам страница подбирается сама, ушедшие — убираются
    local d
    for d in "$REALITY_DOMAIN" "$MAIN_DOMAIN" "${sni_domains[@]}"; do
        ensure_site "$d" || return 1
        local suffix="" extra=""
        [[ "$d" == "$REALITY_DOMAIN" ]] && suffix=" default_server"
        [[ "$d" == "$MAIN_DOMAIN" ]] && extra="$main_locations"
        write_vhost "$d" "$suffix" "$extra" public || return 1
        write_vhost "$d" "$suffix" "" internal || return 1
    done

    ln -sf "$NGX_CONF" /etc/nginx/sites-enabled/xpro.conf || return 1

    nginx -t || return 1
    systemctl enable nginx >/dev/null 2>&1
    if systemctl is-active --quiet nginx; then
        systemctl reload nginx || return 1
    else
        systemctl start nginx || return 1
    fi

    # «Перезапущен» ещё не значит «работает как надо»: проверяем, что наши файлы загружены
    # и nginx действительно слушает нужные порты. Иначе сразу говорим, что именно не так.
    systemctl is-active --quiet nginx || return 1
    local dump p miss=""
    dump=$(nginx -T 2>/dev/null)
    grep -q '^# configuration file /etc/nginx/sites-enabled/xpro.conf:' <<<"$dump" \
        || miss+="$(L "конфиг сайтов не загружен" "the site config is not loaded"); "
    sleep 1
    for p in 443 "$WWW_PORT" "$TARGET_PORT" "$FB_H1_PORT" "$FB_H2_PORT"; do port_is_listening "$p" || miss+=" $p"; done
    if [[ -n "$F2B_PATH" && -f "$DASH_NGINX_CONF" && ! -S "$DASH_SOCKET" ]]; then miss+=" dashboard socket"; fi
    if [[ -n "$miss" ]]; then
        msg_wrn "Nginx запущен, но не всё заработало: ${miss}" "Nginx is running, but not everything works: ${miss}"
        say "  Что nginx сейчас слушает:" "  What nginx is listening on now:"
        ss -Hltnp 2>/dev/null | grep '"nginx"' | awk '{print "    " $4}' | sort -u
        say "  Последние ошибки:" "  Recent errors:"
        tail -n 5 /var/log/nginx/error.log 2>/dev/null | sed 's/^/    /'
        return 1
    else
        msg_ok "Конфигурация Nginx применена." "Nginx configuration applied."
    fi
}

# ─── Сайт-заглушка ───────────────────────────────────────────────────────────
# Десять встроенных страниц. Они лежат прямо в скрипте, поэтому заглушка ставится мгновенно
# и не зависит от доступности GitHub. __BRAND__ заменяется случайным названием сайта.
site_name() {
    case "$1" in
        1) echo "404 Not Found" ;;            2) echo "Under Construction" ;;
        3) echo "Blog" ;;                     4) echo "Index of /" ;;
        5) echo "403 Access Denied" ;;        6) echo "Coming Soon" ;;
        7) echo "Maintenance" ;;              8) echo "Personal page" ;;
        9) echo "Server default page" ;;     10) echo "Service status" ;;
        11) echo "Parked domain" ;;          12) echo "Photo portfolio" ;;
        13) echo "Documentation" ;;          14) echo "Cafe" ;;
        15) echo "Changelog" ;;              16) echo "Developer page" ;;
        17) echo "Event" ;;                  18) echo "Open-source project" ;;
        19) echo "Wiki article" ;;           20) echo "Product landing" ;;
        21) echo "Team" ;;                   22) echo "FAQ" ;;
        23) echo "File mirror" ;;            24) echo "Terminal" ;;
        25) echo "Thank you page" ;;
    esac
}

site_template() {
    case "$1" in
1) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>404 Not Found</title>
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;background:#f6f7f9;color:#1f2933;font-family:system-ui,-apple-system,"Segoe UI",sans-serif}
main{text-align:center;padding:2rem}h1{font-size:6rem;margin:0;font-weight:700;letter-spacing:-.04em;color:#3b82f6}
p{margin:.5rem 0;color:#52606d;font-size:1.1rem}small{color:#9aa5b1}</style></head>
<body><main><h1>404</h1><p>The page you are looking for could not be found.</p><small>__BRAND__</small></main></body></html>
EOF
;;
2) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>__BRAND__ — Under Construction</title>
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;background:#fffbea;color:#3a3226;font-family:Georgia,"Times New Roman",serif}
main{max-width:34rem;padding:2rem;text-align:center}.bar{height:14px;margin:0 auto 2rem;border-radius:7px;
background:repeating-linear-gradient(45deg,#f5b700 0 16px,#222 16px 32px)}h1{font-size:2.2rem;margin:0 0 .6rem}p{line-height:1.7;color:#6b5d4d}</style></head>
<body><main><div class="bar"></div><h1>Under Construction</h1><p>We are rebuilding this website from the ground up. Please check back soon.</p><p>&mdash; __BRAND__</p></main></body></html>
EOF
;;
3) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>__BRAND__ — Notes</title>
<style>body{margin:0;background:#fff;color:#222;font-family:Georgia,serif;line-height:1.7}header{border-bottom:1px solid #eee;padding:2.5rem 1rem;text-align:center}
header h1{margin:0;font-size:2rem}header p{margin:.3rem 0 0;color:#888;font-family:system-ui,sans-serif;font-size:.95rem}
main{max-width:40rem;margin:0 auto;padding:1rem}article{padding:1.6rem 0;border-bottom:1px solid #f0f0f0}
article h2{margin:0 0 .2rem;font-size:1.35rem}time{color:#999;font-family:system-ui,sans-serif;font-size:.85rem}
footer{text-align:center;color:#aaa;padding:2rem;font-family:system-ui,sans-serif;font-size:.85rem}</style></head>
<body><header><h1>__BRAND__</h1><p>Notes on work, tools and small experiments</p></header><main>
<article><h2>Keeping things simple</h2><time>March 14</time><p>Most projects do not fail because of a missing feature. They fail because nobody could explain what the thing was for.</p></article>
<article><h2>A week without notifications</h2><time>February 2</time><p>I turned everything off for seven days. The first two were uncomfortable, the rest were quietly productive.</p></article>
<article><h2>Notes from a slow winter</h2><time>January 9</time><p>Short days are good for long reading lists. A few books that were worth the time.</p></article>
</main><footer>&copy; __BRAND__</footer></body></html>
EOF
;;
4) cat <<'EOF'
<!doctype html><html><head><meta charset="utf-8"><title>Index of /</title>
<style>body{font-family:monospace;margin:1.5rem;color:#000;background:#fff}h1{font-size:1.4rem;font-weight:bold;margin:0 0 .6rem}
hr{border:0;border-top:1px solid #999}pre{margin:.4rem 0;line-height:1.5}a{color:#00e}</style></head>
<body><h1>Index of /</h1><hr><pre><a href="../">../</a>
</pre><hr></body></html>
EOF
;;
5) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>403 Forbidden</title>
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;background:#111827;color:#e5e7eb;font-family:system-ui,-apple-system,"Segoe UI",sans-serif}
main{max-width:30rem;padding:2rem;text-align:center}.lock{width:64px;height:64px;margin:0 auto 1.2rem;border:3px solid #ef4444;border-radius:50%;
display:grid;place-items:center;color:#ef4444;font-size:1.8rem;font-weight:700}h1{margin:0 0 .5rem;font-size:1.8rem}p{color:#9ca3af;line-height:1.6}code{color:#fca5a5}</style></head>
<body><main><div class="lock">!</div><h1>Access Denied</h1><p>You do not have permission to view this resource.</p><p><code>Error 403</code> &middot; __BRAND__</p></main></body></html>
EOF
;;
6) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>__BRAND__ — Coming Soon</title>
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;color:#fff;font-family:system-ui,-apple-system,"Segoe UI",sans-serif;
background:linear-gradient(135deg,#1e3a8a,#7c3aed 55%,#db2777)}main{text-align:center;padding:2rem}
h1{font-size:3rem;margin:0;letter-spacing:-.02em}p{font-size:1.15rem;opacity:.85;margin:.8rem 0 0}.tag{display:inline-block;margin-bottom:1.2rem;
padding:.3rem .9rem;border:1px solid rgba(255,255,255,.5);border-radius:999px;font-size:.8rem;letter-spacing:.12em;text-transform:uppercase}</style></head>
<body><main><span class="tag">Coming soon</span><h1>__BRAND__</h1><p>Something new is on the way. Stay tuned.</p></main></body></html>
EOF
;;
7) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Scheduled maintenance</title>
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;background:#f1f5f9;color:#0f172a;font-family:system-ui,-apple-system,"Segoe UI",sans-serif}
main{max-width:32rem;margin:1rem;padding:2.2rem;background:#fff;border-radius:14px;box-shadow:0 10px 30px rgba(15,23,42,.08)}
h1{margin:0 0 .6rem;font-size:1.6rem}p{color:#475569;line-height:1.65;margin:.4rem 0}.dot{display:inline-block;width:10px;height:10px;border-radius:50%;background:#f59e0b;margin-right:.5rem}</style></head>
<body><main><h1><span class="dot"></span>We&rsquo;ll be back shortly</h1><p>__BRAND__ is currently down for scheduled maintenance. We expect to be back online soon.</p><p>Thank you for your patience.</p></main></body></html>
EOF
;;
8) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>__BRAND__</title>
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;background:#fafaf9;color:#1c1917;font-family:system-ui,-apple-system,"Segoe UI",sans-serif}
main{max-width:30rem;padding:2rem}.av{width:72px;height:72px;border-radius:50%;background:linear-gradient(135deg,#0ea5e9,#22c55e);margin-bottom:1.2rem}
h1{margin:0;font-size:1.9rem}h2{margin:.2rem 0 1rem;font-size:1rem;font-weight:500;color:#78716c}p{line-height:1.7;color:#44403c}
ul{list-style:none;padding:0;margin:1.2rem 0 0;display:flex;gap:1rem;color:#0ea5e9;font-size:.95rem}</style></head>
<body><main><div class="av"></div><h1>__BRAND__</h1><h2>Design &amp; development studio</h2>
<p>We build small, fast websites and internal tools for teams that value clarity over complexity.</p>
<ul><li>Work</li><li>About</li><li>Contact</li></ul></main></body></html>
EOF
;;
9) cat <<'EOF'
<!doctype html><html><head><meta charset="utf-8"><title>Welcome</title>
<style>body{width:35em;margin:0 auto;padding-top:3em;font-family:Tahoma,Verdana,Arial,sans-serif;color:#222}h1{font-weight:normal}p{line-height:1.5}</style></head>
<body><h1>Welcome to this server</h1><p>If you see this page, the web server is successfully installed and working. Further configuration is required.</p>
<p><em>Thank you for using this server.</em></p></body></html>
EOF
;;
10) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>__BRAND__ Status</title>
<style>body{margin:0;background:#f8fafc;color:#0f172a;font-family:system-ui,-apple-system,"Segoe UI",sans-serif}main{max-width:38rem;margin:0 auto;padding:3rem 1rem}
h1{font-size:1.5rem;margin:0 0 1.5rem}.ok{background:#16a34a;color:#fff;padding:1rem 1.2rem;border-radius:10px;font-weight:600;margin-bottom:1.5rem}
ul{list-style:none;margin:0;padding:0;background:#fff;border:1px solid #e2e8f0;border-radius:10px}li{display:flex;justify-content:space-between;padding:.9rem 1.2rem;border-bottom:1px solid #f1f5f9}
li:last-child{border:0}li span{color:#16a34a;font-size:.9rem}footer{margin-top:1.5rem;color:#94a3b8;font-size:.85rem}</style></head>
<body><main><h1>__BRAND__ Status</h1><div class="ok">All systems operational</div>
<ul><li>Website <span>Operational</span></li><li>API <span>Operational</span></li><li>Dashboard <span>Operational</span></li><li>Notifications <span>Operational</span></li></ul>
<footer>No incidents reported in the last 30 days.</footer></main></body></html>
EOF
;;
11) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Domain parked</title>
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;background:#eef2f6;color:#334155;font-family:Arial,Helvetica,sans-serif}
main{text-align:center;padding:2rem}h1{font-size:1.7rem;margin:0 0 .6rem;color:#0f172a}p{margin:.3rem 0;line-height:1.6}hr{width:60px;border:0;border-top:3px solid #94a3b8;margin:1.4rem auto}</style></head>
<body><main><h1>This domain is parked</h1><hr><p>The owner has not published a website here yet.</p><p>Managed by __BRAND__.</p></main></body></html>
EOF
;;
12) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>__BRAND__ — Photography</title>
<style>body{margin:0;background:#0b0b0c;color:#f4f4f5;font-family:"Helvetica Neue",Arial,sans-serif}header{padding:3rem 1.5rem 1.5rem;text-align:center}
h1{font-weight:300;letter-spacing:.3em;text-transform:uppercase;font-size:1.3rem;margin:0}p{color:#a1a1aa;font-size:.9rem}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(180px,1fr));gap:8px;max-width:60rem;margin:0 auto;padding:1.5rem}
.grid div{aspect-ratio:4/3;border-radius:2px}.a{background:linear-gradient(135deg,#3f3f46,#18181b)}.b{background:linear-gradient(135deg,#52525b,#27272a)}
.c{background:linear-gradient(135deg,#71717a,#3f3f46)}footer{text-align:center;color:#52525b;padding:2rem;font-size:.8rem}</style></head>
<body><header><h1>__BRAND__</h1><p>Landscape and architecture photography</p></header>
<div class="grid"><div class="a"></div><div class="b"></div><div class="c"></div><div class="b"></div><div class="c"></div><div class="a"></div></div>
<footer>Portfolio is being updated.</footer></body></html>
EOF
;;
13) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>__BRAND__ Docs</title>
<style>body{margin:0;display:flex;min-height:100vh;color:#1e293b;font-family:system-ui,-apple-system,"Segoe UI",sans-serif}
nav{width:15rem;background:#f1f5f9;border-right:1px solid #e2e8f0;padding:1.5rem 1.2rem}nav b{display:block;margin-bottom:1rem}nav a{display:block;color:#475569;padding:.3rem 0;font-size:.95rem}
main{flex:1;max-width:44rem;padding:2.5rem 2rem}h1{margin:0 0 .5rem}p{line-height:1.7;color:#475569}code{background:#f1f5f9;padding:.15rem .4rem;border-radius:4px;font-size:.9em}
pre{background:#0f172a;color:#e2e8f0;padding:1rem;border-radius:8px;overflow:auto}@media(max-width:640px){nav{display:none}}</style></head>
<body><nav><b>__BRAND__ Docs</b><a>Getting started</a><a>Installation</a><a>Configuration</a><a>API reference</a><a>FAQ</a></nav>
<main><h1>Getting started</h1><p>This guide walks you through the first steps. You will need a recent version of the command line tools installed.</p>
<pre>$ tool init my-project
$ cd my-project
$ tool run</pre><p>Configuration lives in <code>config.yml</code> at the project root.</p></main></body></html>
EOF
;;
14) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>__BRAND__ — Coffee &amp; Bakery</title>
<style>body{margin:0;background:#fdf8f3;color:#3b2f2f;font-family:Georgia,"Times New Roman",serif}header{text-align:center;padding:4rem 1rem 2rem}
h1{font-size:2.6rem;margin:0;font-weight:400}header p{color:#8b6f5a;letter-spacing:.2em;text-transform:uppercase;font-size:.8rem;font-family:Arial,sans-serif}
main{max-width:34rem;margin:0 auto;padding:1rem 1.5rem 3rem}h2{font-weight:400;border-bottom:1px solid #e7d9cc;padding-bottom:.4rem}
li{display:flex;justify-content:space-between;padding:.45rem 0;list-style:none}ul{padding:0;margin:0}footer{text-align:center;color:#a08670;padding:2rem;font-family:Arial,sans-serif;font-size:.85rem}</style></head>
<body><header><h1>__BRAND__</h1><p>Coffee &amp; bakery</p></header><main><h2>Menu</h2><ul>
<li><span>Espresso</span><span>2.50</span></li><li><span>Flat white</span><span>3.80</span></li><li><span>Cinnamon bun</span><span>3.20</span></li><li><span>Sourdough toast</span><span>5.50</span></li></ul>
<h2>Hours</h2><p>Monday to Friday 7:30 &ndash; 18:00<br>Saturday 9:00 &ndash; 16:00</p></main><footer>See you soon.</footer></body></html>
EOF
;;
15) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>__BRAND__ — Changelog</title>
<style>body{margin:0;background:#fff;color:#111827;font-family:system-ui,-apple-system,"Segoe UI",sans-serif}main{max-width:40rem;margin:0 auto;padding:3rem 1.2rem}
h1{font-size:1.8rem;margin:0 0 2rem}section{border-left:2px solid #e5e7eb;padding:0 0 1.8rem 1.2rem;position:relative}
section:before{content:"";position:absolute;left:-7px;top:6px;width:12px;height:12px;border-radius:50%;background:#6366f1}
h2{margin:0;font-size:1.1rem}time{color:#6b7280;font-size:.85rem}ul{color:#374151;line-height:1.7;padding-left:1.1rem}</style></head>
<body><main><h1>__BRAND__ changelog</h1>
<section><h2>Version 2.4</h2><time>this month</time><ul><li>Faster startup on large projects</li><li>Fixed a crash when the config file is empty</li></ul></section>
<section><h2>Version 2.3</h2><time>last month</time><ul><li>New export format</li><li>Improved error messages</li></ul></section>
<section><h2>Version 2.2</h2><time>earlier</time><ul><li>Initial public release</li></ul></section></main></body></html>
EOF
;;
16) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>hello</title>
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;background:#fafafa;color:#222;font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace}
main{max-width:32rem;padding:2rem;line-height:1.8}h1{font-size:1.3rem;margin:0 0 1rem}a{color:#0969da}p{margin:.4rem 0;color:#555}</style></head>
<body><main><h1>hi, this is __BRAND__</h1><p>i write small tools and sometimes notes about them.</p><p>nothing much here yet &mdash; the site is a work in progress.</p><p>// last updated recently</p></main></body></html>
EOF
;;
17) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>__BRAND__ Meetup</title>
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;background:#0f172a;color:#f8fafc;font-family:system-ui,-apple-system,"Segoe UI",sans-serif}
main{text-align:center;padding:2rem;max-width:36rem}.d{display:inline-block;background:#f59e0b;color:#0f172a;font-weight:700;padding:.3rem .9rem;border-radius:6px;font-size:.85rem;letter-spacing:.08em}
h1{font-size:2.4rem;margin:1rem 0 .6rem}p{color:#cbd5e1;line-height:1.7}.row{display:flex;justify-content:center;gap:2rem;margin-top:1.5rem;color:#94a3b8;font-size:.9rem}</style></head>
<body><main><span class="d">ANNUAL MEETUP</span><h1>__BRAND__ Community Day</h1><p>Talks, workshops and an evening of conversations. Registration opens soon.</p>
<div class="row"><span>12 talks</span><span>3 workshops</span><span>1 day</span></div></main></body></html>
EOF
;;
18) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>__BRAND__ — open source</title>
<style>body{margin:0;background:#fff;color:#1f2328;font-family:-apple-system,"Segoe UI",Helvetica,Arial,sans-serif}main{max-width:46rem;margin:0 auto;padding:2.5rem 1.2rem}
h1{border-bottom:1px solid #d1d9e0;padding-bottom:.4rem}h2{border-bottom:1px solid #d1d9e0;padding-bottom:.3rem;font-size:1.3rem}
pre{background:#f6f8fa;padding:1rem;border-radius:6px;overflow:auto;font-size:.9rem}p,li{line-height:1.65}.b{display:inline-block;background:#1f883d;color:#fff;border-radius:999px;padding:.1rem .6rem;font-size:.75rem}</style></head>
<body><main><h1>__BRAND__ <span class="b">stable</span></h1><p>A small command line utility for keeping project files tidy.</p>
<h2>Install</h2><pre>curl -fsSL https://example.org/install.sh | sh</pre><h2>Features</h2><ul><li>Works without configuration</li><li>Single static binary</li><li>MIT licensed</li></ul></main></body></html>
EOF
;;
19) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Lighthouse — __BRAND__ wiki</title>
<style>body{margin:0;background:#f8f9fa;color:#202122;font-family:sans-serif}header{background:#fff;border-bottom:1px solid #a7d7f9;padding:.8rem 1.5rem;font-weight:bold}
main{max-width:52rem;margin:1.5rem auto;background:#fff;border:1px solid #a2a9b1;padding:1.5rem 2rem}h1{font-family:Georgia,serif;font-weight:normal;border-bottom:1px solid #a2a9b1;margin:0 0 .8rem}
p{line-height:1.6}h2{font-family:Georgia,serif;font-weight:normal;border-bottom:1px solid #a2a9b1}.toc{background:#f8f9fa;border:1px solid #a2a9b1;display:inline-block;padding:.6rem 1rem;font-size:.9rem}</style></head>
<body><header>__BRAND__ wiki</header><main><h1>Lighthouse</h1><p>A <b>lighthouse</b> is a tower designed to emit light and serve as a navigational aid for ships at sea.</p>
<div class="toc"><b>Contents</b><br>1 History<br>2 Construction<br>3 See also</div><h2>History</h2><p>Before the development of clearly defined ports, mariners were guided by fires built on hilltops.</p>
<h2>Construction</h2><p>Most towers are built of stone or brick and painted in distinctive patterns to be recognised by day.</p></main></body></html>
EOF
;;
20) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>__BRAND__ — simple team notes</title>
<style>body{margin:0;background:#fff;color:#0f172a;font-family:system-ui,-apple-system,"Segoe UI",sans-serif}header{display:flex;justify-content:space-between;padding:1.2rem 2rem;font-weight:700}
header span{color:#64748b;font-weight:400;font-size:.95rem}.hero{text-align:center;padding:5rem 1.5rem 3rem;max-width:42rem;margin:0 auto}
h1{font-size:2.6rem;line-height:1.15;margin:0 0 1rem}.hero p{color:#475569;font-size:1.15rem;line-height:1.6}.cta{display:inline-block;margin-top:1.5rem;background:#0f172a;color:#fff;padding:.8rem 1.6rem;border-radius:8px}
.f{display:grid;grid-template-columns:repeat(auto-fit,minmax(200px,1fr));gap:1.5rem;max-width:56rem;margin:0 auto;padding:2rem}.f div{border:1px solid #e2e8f0;border-radius:10px;padding:1.2rem}.f b{display:block;margin-bottom:.4rem}</style></head>
<body><header>__BRAND__<span>Pricing &middot; Docs &middot; Sign in</span></header><div class="hero"><h1>Notes your whole team can find</h1>
<p>One place for decisions, meeting notes and how-tos. No folders to maintain.</p><span class="cta">Start free trial</span></div>
<div class="f"><div><b>Fast search</b>Find any note in milliseconds.</div><div><b>Shared by default</b>Everyone sees the same page.</div><div><b>Works offline</b>Edits sync when you are back.</div></div></body></html>
EOF
;;
21) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>About — __BRAND__</title>
<style>body{margin:0;background:#f5f5f4;color:#1c1917;font-family:system-ui,-apple-system,"Segoe UI",sans-serif}main{max-width:50rem;margin:0 auto;padding:3rem 1.5rem}
h1{font-size:2rem;margin:0 0 .5rem}main>p{color:#57534e;line-height:1.7;max-width:36rem}.g{display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:1.2rem;margin-top:2rem}
.g div{background:#fff;border-radius:12px;padding:1.4rem;text-align:center}.g i{display:block;width:56px;height:56px;border-radius:50%;margin:0 auto .8rem}
.x{background:#fbbf24}.y{background:#34d399}.z{background:#60a5fa}.w{background:#f472b6}.g b{display:block}.g span{color:#78716c;font-size:.85rem}</style></head>
<body><main><h1>About __BRAND__</h1><p>We are a small remote team building tools for people who like their work to stay simple.</p>
<div class="g"><div><i class="x"></i><b>Alex</b><span>Engineering</span></div><div><i class="y"></i><b>Sam</b><span>Design</span></div><div><i class="z"></i><b>Robin</b><span>Support</span></div><div><i class="w"></i><b>Kim</b><span>Operations</span></div></div></main></body></html>
EOF
;;
22) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Help centre — __BRAND__</title>
<style>body{margin:0;background:#fff;color:#111827;font-family:system-ui,-apple-system,"Segoe UI",sans-serif}header{background:#f3f4f6;text-align:center;padding:3rem 1rem}
h1{margin:0;font-size:1.9rem}header p{color:#6b7280}main{max-width:42rem;margin:0 auto;padding:2rem 1.2rem}details{border-bottom:1px solid #e5e7eb;padding:1rem 0}
summary{cursor:pointer;font-weight:600}details p{color:#4b5563;line-height:1.65;margin:.7rem 0 0}</style></head>
<body><header><h1>Help centre</h1><p>Answers to common questions about __BRAND__</p></header><main>
<details open><summary>How do I reset my password?</summary><p>Open the sign-in page, choose &ldquo;Forgot password&rdquo; and follow the link we send to your email.</p></details>
<details><summary>Can I change my plan later?</summary><p>Yes. Plans can be changed at any time from the billing page.</p></details>
<details><summary>Where is my data stored?</summary><p>Data is stored in regional data centres and backed up daily.</p></details>
<details><summary>How do I contact support?</summary><p>Use the contact form in your account. We usually reply within one working day.</p></details></main></body></html>
EOF
;;
23) cat <<'EOF'
<!doctype html><html><head><meta charset="utf-8"><title>Index of /pub/</title>
<style>body{font-family:monospace;margin:1.5rem;color:#000;background:#fff}h1{font-size:1.4rem;margin:0 0 .6rem}hr{border:0;border-top:1px solid #999}pre{margin:.4rem 0;line-height:1.55}a{color:#00e}</style></head>
<body><h1>Index of /pub/</h1><hr><pre><a href="../">../</a>
<a>README.txt</a>                                         14-Mar-2025 09:12                 842
<a>SHA256SUMS</a>                                         14-Mar-2025 09:12                 312
<a>release-notes.txt</a>                                  14-Mar-2025 09:10                4521
<a>archive/</a>                                           02-Feb-2025 17:40                   -
</pre><hr></body></html>
EOF
;;
24) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>__BRAND__</title>
<style>body{margin:0;min-height:100vh;background:#0c0c0c;color:#33ff66;font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;padding:2rem;box-sizing:border-box}
p{margin:.25rem 0;line-height:1.6}.d{color:#1f9c40}.c{display:inline-block;width:.6em;height:1.1em;background:#33ff66;vertical-align:text-bottom;animation:b 1s steps(1) infinite}@keyframes b{50%{opacity:0}}</style></head>
<body><p class="d"># __BRAND__ node</p><p>$ uptime</p><p class="d">up 41 days, load average: 0.08, 0.05, 0.01</p><p>$ cat motd</p><p class="d">Nothing to see here. Have a nice day.</p><p>$ <span class="c"></span></p></body></html>
EOF
;;
25) cat <<'EOF'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Thank you — __BRAND__</title>
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;background:#ecfdf5;color:#064e3b;font-family:system-ui,-apple-system,"Segoe UI",sans-serif}
main{text-align:center;padding:2rem;max-width:30rem}.k{width:72px;height:72px;border-radius:50%;background:#10b981;color:#fff;display:grid;place-items:center;font-size:2.2rem;margin:0 auto 1.2rem}
h1{margin:0 0 .5rem;font-size:1.8rem}p{color:#047857;line-height:1.65}</style></head>
<body><main><div class="k">&#10003;</div><h1>Thank you</h1><p>Your request has been received. The __BRAND__ team will get back to you shortly.</p></main></body></html>
EOF
;;
    esac
}

# ─── Заглушки по доменам ─────────────────────────────────────────────────────
# У каждого домена сервера — своя страница: два домена одного сервера не должны выглядеть
# как один и тот же сайт. Какая страница на каком домене, записано в $SITES_MAP
# (файл лежит вне папок сайтов: его нельзя скачать по ссылке).

# site_dir ДОМЕН → папка сайта этого домена
site_dir() {
    local domain="$1" dir
    [[ "$domain" =~ $DOMAIN_RE && ${#domain} -le 253 ]] || return 1
    if [[ "$domain" == "${MAIN_DOMAIN:-}" ]]; then dir=/var/www/html
    else dir="$SITES_ROOT/$domain"; fi
    [[ ! -L "$dir" && "$(realpath -m -- "$dir")" == "$dir" && ! -L "$dir/index.html" ]] || return 1
    printf '%s\n' "$dir"
}

site_get() { awk -F'\t' -v d="$1" '$1 == d { print $2; exit }' "$SITES_MAP" 2>/dev/null; }

site_set() {      # ДОМЕН НОМЕР|custom
    local tmp
    mkdir -p "$STATE_DIR"
    tmp=$(mktemp)
    awk -F'\t' -v d="$1" '$1 != d' "$SITES_MAP" 2>/dev/null > "$tmp"
    printf '%s\t%s\n' "$1" "$2" >> "$tmp"
    mv -f "$tmp" "$SITES_MAP"
}

# Все домены сервера, у которых есть сайт: основной, резервный и домены подключений Reality / TCP+TLS
site_domains() {
    local routes kind port domain names
    routes=$(inbound_routes) || return 1
    names=$(printf '%s\n' "$MAIN_DOMAIN" "$REALITY_DOMAIN"
        while IFS=$'\t' read -r kind port domain; do
            [[ "$kind" != reality ]] || printf '%s\n' "$domain"
        done <<< "$routes")
    while IFS= read -r domain; do site_dir "$domain" >/dev/null || return 1; done <<< "$names"
    awk '!seen[$0]++' <<< "$names"
}

# install_fake_site [ДОМЕН] — случайная встроенная страница для домена (по умолчанию — основного).
# Берётся страница, которой нет ни на одном другом домене и которая отличается от текущей.
install_fake_site() {
    local dom="${1:-$MAIN_DOMAIN}" dir cur taken pool=() n brand
    local brands=("Northwind Studio" "Aurora Labs" "Bluepeak" "Vertex Digital" "Lumen Works"
                  "Nordic Cloud" "Stonebridge" "Pixelcraft" "Greyline Media" "Summit Systems"
                  "Harbor and Co" "Silverpine" "Atlas Creative" "Echo Valley" "Brightwave"
                  "Maple Systems" "Quiet Harbor" "Ironwood" "Paper Lantern" "Tidewater")
    dir=$(site_dir "$dom") || return 1
    cur=$(site_get "$dom")
    taken=" $(awk -F'\t' -v d="$dom" '$1 != d { print $2 }' "$SITES_MAP" 2>/dev/null | tr '\n' ' ')"

    for n in $(seq 1 "$SITE_COUNT"); do
        [[ "$n" != "$cur" && "$taken" != *" $n "* ]] && pool+=("$n")
    done
    if (( ${#pool[@]} == 0 )); then
        # Доменов больше, чем страниц: повтор неизбежен, но хотя бы не та же, что стоит сейчас
        for n in $(seq 1 "$SITE_COUNT"); do [[ "$n" != "$cur" ]] && pool+=("$n"); done
    fi
    n="${pool[RANDOM % ${#pool[@]}]}"
    brand="${brands[RANDOM % ${#brands[@]}]}"

    mkdir -p -- "$dir" && chown root:root "$dir" && chmod 755 "$dir" || return 1
    local page
    page=$(mktemp "$dir/.index.XXXXXXXX") || return 1
    if ! site_template "$n" | sed "s/__BRAND__/${brand}/g" > "$page" ||
       [[ ! -s "$page" ]] || ! chmod 644 "$page" || ! mv -fT -- "$page" "$dir/index.html"; then
        rm -f -- "$page"; return 1
    fi
    site_set "$dom" "$n" || return 1
    msg_ok "Заглушка для ${dom}: «$(site_name "$n")»" "Decoy site for ${dom}: «$(site_name "$n")»"
}

# ensure_site ДОМЕН — у домена должна быть страница; уже существующую не трогаем
ensure_site() {
    local dir old
    dir=$(site_dir "$1") || return 1
    if [[ -s "${dir}/index.html" ]]; then
        # Страница есть, но в списке не записана (установка прежней версии) — записываем как есть
        if [[ -z "$(site_get "$1")" ]]; then
            old=$(cat "${STATE_DIR}/site" 2>/dev/null)
            case "$old" in
                custom)    site_set "$1" custom ;;
                builtin-*) site_set "$1" "${old#builtin-}" ;;
                *)         site_set "$1" custom ;;
            esac
        fi
        return 0
    fi
    install_fake_site "$1" >/dev/null
}

# Убираем папки и записи доменов, которых на сервере больше нет
remove_domain_site() {
    local d="$1" dir tmp
    [[ "$d" != "$MAIN_DOMAIN" && "$d" != "$REALITY_DOMAIN" ]] || return 1
    dir=$(site_dir "$d") && [[ "$dir" == "$SITES_ROOT/$d" ]] || return 1
    rm -rf -- "$dir" || return 1
    [[ -f "$SITES_MAP" ]] || return 0
    tmp=$(mktemp "$STATE_DIR/.sites.XXXXXXXX") || return 1
    awk -F'\t' -v d="$d" '$1 != d' "$SITES_MAP" > "$tmp" && mv -fT "$tmp" "$SITES_MAP"
}

# site_pick_domain VAR [all] — выбор домена из списка; с «all» добавляется пункт «все сразу»
site_pick_domain() {
    local __v="$1" __all="${2:-}" __list=() __d __c __i=0 __cur
    # Конфигурация Nginx прежней версии отдавала один сайт на все домены — пересобираем её один раз
    grep -q "$SITES_ROOT" /etc/nginx/sites-available/xpro.conf 2>/dev/null || apply_nginx
    local names
    names=$(site_domains) || return 1
    while read -r __d; do
        __list+=("$__d"); __i=$((__i + 1))
        ensure_site "$__d"
        __cur=$(site_get "$__d")
        if [[ "$__cur" == custom ]]; then __cur=$(L "свой HTML" "custom HTML"); else __cur="«$(site_name "$__cur")»"; fi
        printf '  [%d] %-34s %s\n' "$__i" "$__d" "$__cur"
    done <<< "$names"
    [[ -n "$__all" ]] && say "  [a] Все домены сразу" "  [a] All domains at once"
    while true; do
        askl __c "  Домен (Enter — отмена)" "  Domain (Enter — cancel)"
        [[ -z "$__c" ]] && return 1
        if [[ -n "$__all" && "$__c" == [aAаА] ]]; then printf -v "$__v" '%s' "all"; return 0; fi
        __c=$(decimal_input "$__c")
        if [[ "$__c" =~ ^[0-9]{1,9}$ ]] && (( __c >= 1 && __c <= ${#__list[@]} )); then
            printf -v "$__v" '%s' "${__list[$((__c - 1))]}"; return 0
        fi
        msg_wrn "Введите номер из списка." "Enter a number from the list."
    done
}

# Смена заглушки из меню: свой HTML случайной страницей без спроса не затираем
action_site_random() {
    load_state 2>/dev/null || { msg_wrn "Установка не найдена." "Installation not found."; return; }
    local dom d
    section "Сменить сайт-заглушку" "Change the decoy site"
    site_pick_domain dom all || return
    if [[ "$dom" == all ]]; then
        local names
        names=$(site_domains) || return 1
        while read -r d; do
            [[ "$(site_get "$d")" == custom ]] && continue      # свои страницы массовая смена не трогает
            install_fake_site "$d"
        done <<< "$names"
        return
    fi
    if [[ "$(site_get "$dom")" == custom ]]; then
        confirml "На этом домене стоит ваш собственный HTML. Заменить его встроенной страницей?" \
                 "This domain has your own HTML. Replace it with a built-in page?" n || return
    fi
    install_fake_site "$dom"
}

# Свой HTML для заглушки: редактор, вставка текста или готовый файл
action_site_custom() {
    load_state 2>/dev/null || { msg_wrn "Установка не найдена." "Installation not found."; return; }
    local c tmp src dom dst
    section "Свой HTML для заглушки" "Custom HTML for the decoy site"
    site_pick_domain dom || return
    dst=$(site_dir "$dom") || return 1
    dst="$dst/index.html"
    say "  [1] Изменить текущую страницу в nano" "  [1] Edit the current page in nano"
    say "  [2] Удалить старый HTML и вставить новый в nano (пустой файл)" "  [2] Delete the old HTML and paste a new one in nano (empty file)"
    say "  [3] Взять готовый файл с сервера" "  [3] Use a file that is already on the server"
    say "  [0] Назад" "  [0] Back"
    read -rp "$(L "  Выберите пункт: " "  Choose an item: ")" c || return
    c="${c//[[:space:]]/}"
    tmp=$(mktemp)
    case "$c" in
        1|2)
            if ! command -v nano >/dev/null 2>&1; then
                msg_inf "Установка редактора nano..." "Installing the nano editor..."
                apt-get install -y nano >/dev/null 2>&1
            fi
            # [1] — правка прежней страницы; [2] — пустой файл, куда вставляется новый код целиком.
            # Старая страница при этом не удаляется сразу: она заменится только после сохранения,
            # а её копия останется в ${STATE_DIR}/site-prev.html.
            [[ "$c" == 1 && -f "$dst" ]] && cp -f "$dst" "$tmp"
            if [[ "$c" == 2 ]]; then
                say "  Вставка кода: в nano нажмите правую кнопку мыши или Shift+Insert." \
                    "  Pasting: in nano press the right mouse button or Shift+Insert."
            fi
            say "  Сохранить: Ctrl+O, затем Enter. Выйти: Ctrl+X. Выйти без сохранения — страница останется прежней." \
                "  Save: Ctrl+O, then Enter. Exit: Ctrl+X. Exit without saving — the page stays as it was."
            read -rp "$(L "  Нажмите Enter, чтобы открыть редактор..." "  Press Enter to open the editor...")" _ || { rm -f "$tmp"; return; }
            if command -v nano >/dev/null 2>&1; then nano "$tmp" 9>&-; else "${EDITOR:-vi}" "$tmp" 9>&-; fi ;;
        3)  askl src "Путь к HTML-файлу" "Path to the HTML file"
            if [[ ! -f "$src" ]]; then
                rm -f "$tmp"; msg_wrn "Файл не найден: ${src}" "File not found: ${src}"; return
            fi
            cp -f "$src" "$tmp" ;;
        *)  rm -f "$tmp"; return ;;
    esac

    # Защита от пустой страницы и от случайной вставки не того текста
    if [[ ! -s "$tmp" ]]; then
        rm -f "$tmp"; msg_wrn "Страница пустая — заглушка не изменена." "The page is empty — the decoy site was not changed."; return
    fi
    if [[ -f "$dst" ]] && cmp -s "$tmp" "$dst"; then
        rm -f "$tmp"; msg_inf "Изменений нет — заглушка осталась прежней." "No changes — the decoy site stays the same."; return
    fi
    if ! grep -qiE '<(!doctype|html|body|head)' "$tmp"; then
        if ! confirml "В тексте не найдено HTML-тегов. Всё равно поставить его как страницу?" \
                      "No HTML tags were found in the text. Install it as the page anyway?" n; then
            rm -f "$tmp"; return
        fi
    fi

    mkdir -p "$STATE_DIR" "$(dirname "$dst")" && chown root:root "$(dirname "$dst")" &&
        chmod 755 "$(dirname "$dst")" || { rm -f "$tmp"; return 1; }
    site_dir "$dom" >/dev/null || { rm -f "$tmp"; return 1; }
    [[ -f "$dst" ]] && cp -f "$dst" "${STATE_DIR}/site-prev.html"     # прежняя страница — на случай ошибки
    local page
    page=$(mktemp "$(dirname "$dst")/.index.XXXXXXXX") || { rm -f "$tmp"; return 1; }
    if ! install -m 644 "$tmp" "$page" || ! mv -fT -- "$page" "$dst"; then
        rm -f -- "$tmp" "$page"; return 1
    fi
    rm -f -- "$tmp"
    site_set "$dom" custom
    msg_ok "Своя страница установлена: https://${dom}/" "Your page is installed: https://${dom}/"
    say "  Прежняя страница сохранена в ${STATE_DIR}/site-prev.html. Картинки и стили кладите рядом, в $(dirname "$dst")/." \
        "  The previous page is saved in ${STATE_DIR}/site-prev.html. Put images and styles next to it, in $(dirname "$dst")/."
}

###############################################################################
# GEOIP И WHITELIST (только для панели 3x-ui и дашборда)
###############################################################################
IP_RE='^([0-9]{1,3}\.){3}[0-9]{1,3}(/[0-9]{1,2})?$'

server_ips() { ip -o -4 addr show scope global 2>/dev/null | awk '{split($4,a,"/"); print a[1]}'; }

# IP текущей SSH-сессии администратора. sudo обычно вычищает SSH_CLIENT из окружения,
# поэтому есть запасной способ — вывод `who -m`.
admin_ip() {
    local ip="${SSH_CLIENT:-${SSH_CONNECTION:-}}"
    ip="${ip%% *}"
    [[ -z "$ip" ]] && ip=$(who -m 2>/dev/null | sed -nE 's/.*\(([0-9.]+)\).*/\1/p')
    [[ "$ip" =~ $IP_RE ]] && echo "$ip"
    return 0
}

canonical_ip() {
    python3 - "$1" <<'PY'
import ipaddress, sys
try:
    text = sys.argv[1]
    addr = ipaddress.IPv4Network(text, strict=False) if '/' in text else ipaddress.IPv4Address(text)
    print(addr)
except ValueError:
    sys.exit(1)
PY
}

whitelist_list() {
    local ip
    [[ -f "$WHITELIST_FILE" ]] || return 0
    while IFS= read -r ip || [[ -n "$ip" ]]; do
        [[ -z "$ip" ]] || canonical_ip "$ip" || return 1
    done < "$WHITELIST_FILE"
}

whitelist_add() { change_whitelist add "$1"; }

change_whitelist() (
    local op="$1" ip jail="/etc/fail2ban/jail.d/99-xpro-ignore.local"
    ip=$(canonical_ip "$2") || { msg_wrn "Недопустимый IPv4/CIDR." "Invalid IPv4/CIDR."; return 1; }
    mkdir -p "$STATE_DIR" || return 1
    local work
    work=$(mktemp -d "$STATE_DIR/.whitelist.XXXXXXXX") || return 1
    trap 'rm -rf -- "$work"' EXIT
    umask 077
    whitelist_list > "$work/old" || return 1
    if [[ $op == add ]]; then
        { cat "$work/old"; printf '%s\n' "$ip"; } | sort -u > "$work/new" || return 1
    else
        grep -Fxq -- "$ip" "$work/old" || return 1
        awk -v ip="$ip" '$0 != ip' "$work/old" > "$work/new" || return 1
    fi
    if [[ -f "$jail" ]]; then cp -p "$jail" "$work/jail" || return 1; fi
    install -m 600 "$work/new" "$work/publish" && mv -fT "$work/publish" "$WHITELIST_FILE" || return 1
    if sync_ignoreip "$jail" "$work/old" && geoip_reload; then
        logger -t xpro_security -- "whitelist=$op" || :
        msg_ok "Whitelist обновлён." "Whitelist updated."; return 0
    fi
    mv -fT "$work/old" "$WHITELIST_FILE" || return 1
    if [[ -f "$work/jail" ]]; then cp -p "$work/jail" "$jail" || return 1
    else rm -f -- "$jail" || return 1; fi
    if systemctl is-active --quiet fail2ban; then fail2ban-client reload || return 1; fi
    return 1
)

sync_ignoreip() {
    local jail="$1" ips tmp
    [[ -f "$F2B_JAIL_LOCAL" ]] || return 0
    local previous="$2" base_src="$F2B_JAIL_LOCAL" baseline
    [[ -f "$jail" ]] && base_src="$jail"
    baseline=$(awk '/^ignoreip[[:space:]]*=/ {sub(/^[^=]*=/,""); for(i=1;i<=NF;i++) print $i}' "$base_src") || return 1
    ips=$( { printf '%s\n' '127.0.0.0/8' '::1'; server_ips; admin_ip; whitelist_list
        awk 'FILENAME==ARGV[1] {old[$0]=1;next} !($0 in old)' "$previous" - <<< "$baseline"
    } |
        awk 'NF && !seen[$0]++' | paste -sd' ') || return 1
    tmp=$(mktemp "${jail}.XXXXXXXX") || return 1
    printf '[DEFAULT]\nignoreip = %s\n' "$ips" > "$tmp" && chmod 644 "$tmp" &&
        mv -fT "$tmp" "$jail" && fail2ban-client -t || return 1
    if systemctl is-active --quiet fail2ban; then fail2ban-client reload; fi
}

# Интерактивный ввод whitelist: текущий IP администратора + адреса зарубежных серверов
whitelist_ask() {
    local cip ip
    cip=$(admin_ip)
    if [[ "$cip" =~ $IP_RE ]]; then
        confirml "Добавить в whitelist ваш текущий IP (${cip}), чтобы не потерять доступ к панели?" "Add your current IP (${cip}) to the whitelist so you do not lose access to the panel?" y \
            && whitelist_add "$cip"
    fi
    say "IP-адреса или подсети зарубежных серверов для whitelist (по одному, Enter — закончить):" "IP addresses or subnets of foreign servers for the whitelist (one per line, Enter — finish):"
    while true; do
        ask ip "  IP"
        [[ -z "$ip" ]] && break
        whitelist_add "$ip"
    done
}

# Бесплатная база DB-IP Country Lite (CC BY 4.0), выпускается раз в месяц
geoip_download_db() (
    local ym tmp dir
    dir=$(dirname "$GEOIP_DB")
    mkdir -p "$dir" || return 1
    if ! /usr/bin/python3 -c 'import maxminddb' 2>/dev/null; then
        apt-get install -y python3-maxminddb || return 1
    fi
    tmp=$(mktemp -d "$dir/.mmdb.XXXXXXXX") || return 1
    trap 'rm -rf -- "$tmp"' EXIT
    for ym in "$(date +%Y-%m)" "$(date -d "$(date +%Y-%m-15) -1 month" +%Y-%m)"; do
        wget --https-only -q -T 60 -O "$tmp/db.gz" "https://download.db-ip.com/free/dbip-country-lite-${ym}.mmdb.gz" &&
            gzip -dc "$tmp/db.gz" > "$tmp/db" || continue
        /usr/bin/python3 - "$tmp/db" <<'PY' || continue
import ipaddress, sys
import maxminddb
with maxminddb.open_database(sys.argv[1]) as db:
    if 'country' not in db.metadata().database_type.lower():
        sys.exit('Expected country database')
    # Decode each network through the public API, including empty ranges.
    address = ipaddress.IPv6Address if db.metadata().ip_version == 6 else ipaddress.IPv4Address
    bits = 128 if address is ipaddress.IPv6Address else 32
    pos = hits = 0
    while pos < 1 << bits:
        data, prefix = db.get_with_prefix_len(address(pos))
        if not 0 <= prefix <= bits:
            sys.exit('Invalid network prefix')
        if data is not None:
            code = data['country']['iso_code']
            if not isinstance(code, str) or len(code) != 2:
                sys.exit('Invalid country record')
            hits += 1
        pos += 1 << (bits - prefix)
    if not hits:
        sys.exit('Empty country database')
PY
        chmod 644 "$tmp/db" && mv -fT -- "$tmp/db" "$GEOIP_DB" || return 1
        return 0
    done
    return 1
)

# Переменные nginx (контекст http). Сами по себе ничего не блокируют:
# блокировка включается только строкой "if" внутри location панели и дашборда.
geoip_write_conf() {
    local ip trusted
    trusted=$(whitelist_list) || return 1
    {
        echo "# Сгенерировано xpro.sh — GeoIP для админ-панелей."
        echo "# Используется ТОЛЬКО в location панели 3x-ui и дашборда Fail2ban."
        echo "geoip2 ${GEOIP_DB} {"
        echo "    auto_reload 60m;"
        echo '    $xpro_geo_country default=XX country iso_code;'
        echo "}"
        echo
        echo "# Whitelist: localhost, адреса самого сервера и доверенные IP"
        echo 'geo $xpro_whitelisted {'
        echo "    default 0;"
        echo "    127.0.0.1 1;"
        { server_ips; printf '%s\n' "$trusted"; } | sort -u | while read -r ip; do
            [[ -n "$ip" ]] && echo "    ${ip} 1;"
        done
        echo "}"
        echo
        echo "# Доступ разрешён, если IP в whitelist ИЛИ страна — ${GEOIP_ALLOW_COUNTRY}"
        echo 'map "$xpro_whitelisted:$xpro_geo_country" $xpro_admin_allowed {'
        echo "    default 0;"
        echo '    "~^1:" 1;'
        echo "    \"0:${GEOIP_ALLOW_COUNTRY}\" 1;"
        echo "}"
    } > "$GEOIP_CONF"
}

# Подготовка GeoIP: модуль, база, переменные, автообновление. nginx применяет apply_nginx.
write_geoip_updater() {
    local tmp
    tmp=$(mktemp "${GEOIP_UPDATER}.XXXXXXXX") || return 1
    {
        printf '#!/bin/bash\nset -uo pipefail\nGEOIP_DB=%q\n' "$GEOIP_DB"
        declare -f geoip_download_db
        printf 'geoip_download_db\n'
    } > "$tmp" || return 1
    chmod 755 "$tmp" && mv -fT -- "$tmp" "$GEOIP_UPDATER"
}

geoip_enable() {
    msg_inf "Настройка GeoIP-защиты админ-панелей..." "Setting up GeoIP protection for the admin panels..."
    export DEBIAN_FRONTEND=noninteractive
    if ! apt-get install -y libnginx-mod-http-geoip2 python3-maxminddb >/dev/null 2>&1; then
        msg_wrn "Не удалось установить libnginx-mod-http-geoip2 — GeoIP не включён." "Failed to install libnginx-mod-http-geoip2 — GeoIP is not enabled."; return 1
    fi
    if [[ ! -s "$GEOIP_DB" ]] && ! geoip_download_db; then
        msg_wrn "Не удалось скачать базу DB-IP — GeoIP не включён." "Failed to download the DB-IP database — GeoIP is not enabled."; return 1
    fi

    geoip_write_conf || return 1
    if ! nginx -t >/dev/null 2>&1; then
        nginx -t
        rm -f "$GEOIP_CONF"
        msg_wrn "Nginx не принял конфигурацию GeoIP — защита не включена." "Nginx rejected the GeoIP configuration — protection is not enabled."; return 1
    fi

    # Ежемесячное обновление базы (nginx перечитывает её сам: auto_reload)
    write_geoip_updater || return 1
    printf 'SHELL=/bin/bash\nPATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\n17 4 3 * * root %s >/dev/null 2>&1\n' \
        "$GEOIP_UPDATER" > "$GEOIP_CRON"
    chmod 644 "$GEOIP_CRON"

    GEOIP_ENABLED="y"; ADMIN_MODE=geo
    msg_ok "GeoIP готов: панель и дашборд доступны только из ${GEOIP_ALLOW_COUNTRY} и с адресов whitelist." "GeoIP is ready: the panel and dashboard are reachable only from ${GEOIP_ALLOW_COUNTRY} and whitelisted addresses."
}

admin_mode_name() {
    case "$ADMIN_MODE" in
        standard) L "Стандартный" "Standard" ;;
        geo) L "GeoIP и белый список" "GeoIP + whitelist" ;;
        whitelist) L "Только белый список" "Whitelist only" ;;
        local) L "Только локальный доступ через SSH" "Local only via SSH" ;;
    esac
}

admin_mode() {
    local previous="$ADMIN_MODE" was="$GEOIP_ENABLED" trusted
    case "$1" in
        standard|local) ;;
        whitelist)
            trusted=$(whitelist_list) && [[ -n "$trusted" ]] ||
                { msg_wrn "Сначала добавьте IP." "Add a trusted IP first."; return 1; } ;;
        *) return 1 ;;
    esac
    ADMIN_MODE="$1"; GEOIP_ENABLED=n
    if nginx_transaction && save_state; then
        logger -t xpro_security -- "admin_mode=$ADMIN_MODE" || :
        msg_ok "Режим: $(admin_mode_name)" "Mode: $(admin_mode_name)"
        return 0
    fi
    ADMIN_MODE="$previous"; GEOIP_ENABLED="$was"
    nginx_transaction || return 1
    return 1
}

# Применить изменения whitelist к работающему nginx
geoip_reload() {
    if [[ $ADMIN_MODE == whitelist ]]; then nginx_transaction; return; fi
    [[ $GEOIP_ENABLED == y ]] || return 0
    local old
    old=$(mktemp) || return 1
    cp -p "$GEOIP_CONF" "$old" || { rm -f "$old"; return 1; }
    if geoip_write_conf && nginx -t && systemctl reload nginx; then
        rm -f "$old"; msg_ok "Whitelist применён." "Whitelist applied."
    else
        cp -p "$old" "$GEOIP_CONF" && rm -f "$old" || return 1
        nginx -t && systemctl reload nginx || return 1
        msg_wrn "Новый whitelist отклонён." "New whitelist rejected."; return 1
    fi
}

geoip_status() {
    echo "  $(L "Доступ администратора" "Admin access"): $(admin_mode_name)"
    if [[ $GEOIP_ENABLED == y ]]; then
        say "  GeoIP-защита: ${ESC}[1;32mвключена${ESC}[0m (разрешена страна ${GEOIP_ALLOW_COUNTRY} + whitelist)" "  GeoIP protection: ${ESC}[1;32menabled${ESC}[0m (allowed country ${GEOIP_ALLOW_COUNTRY} + whitelist)"
        [[ -f "$GEOIP_DB" ]] && say "  База: ${GEOIP_DB} от $(date -r "$GEOIP_DB" '+%d.%m.%Y')" \
                                    "  Database: ${GEOIP_DB}, dated $(date -r "$GEOIP_DB" '+%d.%m.%Y')"
    else
        say "  GeoIP-защита: ${ESC}[1;33mвыключена${ESC}[0m" "  GeoIP protection: ${ESC}[1;33mdisabled${ESC}[0m"
    fi
    say "  Белый список:" "  Whitelist:"
    local list
    list=$(whitelist_list)
    if [[ -n "$list" ]]; then sed 's/^/    /' <<<"$list"; else say "    (пусто)" "    (empty)"; fi
}

action_geoip() {
    # Без установленной панели доступен только whitelist: защищать GeoIP пока нечего
    if [[ $INSTALLED == y ]]; then require_install || return; fi
    local c ip
    while true; do
        echo
        say "${ESC}[1;32m── GeoIP и Whitelist (панель 3x-ui и дашборд) ──${ESC}[0m" "${ESC}[1;32m── GeoIP and Whitelist (3x-ui panel and dashboard) ──${ESC}[0m"
        geoip_status
        echo
        say "  [1] Включить GeoIP-защиту" "  [1] Enable GeoIP protection"
        say "  [2] Стандартный — без фильтра по IP" "  [2] Standard — no IP filter"
        say "  [3] Только белый список" "  [3] Whitelist only"
        say "  [4] Только локальный доступ через SSH" "  [4] Local only via SSH"
        say "  [5] Добавить IP в whitelist" "  [5] Add an IP to the whitelist"
        say "  [6] Удалить IP из whitelist" "  [6] Remove an IP from the whitelist"
        say "  [7] Обновить базу GeoIP" "  [7] Update the GeoIP database"
        say "  [0] Назад" "  [0] Back"
        read -rp "$(L "  Выберите пункт: " "  Choose an item: ")" c || input_closed
        c="${c//[[:space:]]/}"
        if [[ $INSTALLED == n && "$c" =~ ^[12347]$ ]]; then
            msg_wrn "GeoIP защищает панель и дашборд — сначала установите 3x-ui (пункт [1] главного меню)." "GeoIP protects the panel and dashboard — install 3x-ui first (item [1] of the main menu)."
            msg_inf "Whitelist можно заполнить уже сейчас (пункты [5] и [6])." "You can edit the whitelist now (items [5] and [6])."
            continue
        fi
        case "$c" in
            1)  msg_wrn "Если вы сами не в ${GEOIP_ALLOW_COUNTRY} и вашего IP нет в whitelist — панель перестанет открываться." "If you are not in ${GEOIP_ALLOW_COUNTRY} yourself and your IP is not whitelisted, the panel will stop opening."
                msg_wrn "Вернуть доступ можно будет по SSH: это меню, пункт [2]." "Access can be restored over SSH: this menu, item [2]."
                whitelist_ask
                if geoip_enable; then apply_nginx && save_state && logger -t xpro_security -- admin_mode=geo; fi ;;
            2)  admin_mode standard ;;
            3)  admin_mode whitelist ;;
            4)  say "SSH: используйте /run/xpro-nginx/ssh/admin.sock (см. SERVER_TEST.md)" "SSH target: /run/xpro-nginx/ssh/admin.sock (see SERVER_TEST.md)"
                admin_mode local ;;
            5)  askl ip "IP или подсеть" "IP or subnet"
                [[ -n "$ip" ]] && whitelist_add "$ip" ;;
            6)  askl ip "IP или подсеть для удаления" "IP or subnet to remove"
                [[ -z "$ip" ]] || change_whitelist del "$ip" || msg_wrn "Whitelist не изменён." "Whitelist unchanged." ;;
            7)  geoip_download_db || msg_wrn "Не удалось скачать базу." "Failed to download the database." ;;
            0)  return ;;
            "") ;;
            *)  msg_wrn "Нет такого пункта." "No such item." ;;
        esac
    done
}

###############################################################################
# FAIL2BAN
###############################################################################
# Принципы: логи Xray/3x-ui не подключаются; баны точечные (multiport);
# порт 443 (VPN) не банится никогда; вместо recidive — bantime.increment.
f2b_install() {
    msg_inf "Установка и настройка Fail2ban..." "Installing and configuring Fail2ban..."
    export DEBIAN_FRONTEND=noninteractive
    # python3-systemd нужен для чтения журнала systemd (Debian 12+ без auth.log)
    if ! apt-get install -y fail2ban python3-systemd >/dev/null 2>&1; then
        msg_wrn "Не удалось установить fail2ban." "Failed to install fail2ban."; return 1
    fi

    local ssh_ports banaction ssh_backend ssh_logpath="" ignoreip cip
    # Порты SSH из действующей конфигурации sshd. 443 и 80 отсеиваются принудительно:
    # 443 — VPN-порт, на нём не должно быть ни одного бана.
    ssh_ports=$(sshd -T 2>/dev/null | awk '$1=="port" && $2!=443 && $2!=80 {print $2}' | paste -sd,)
    ssh_ports="${ssh_ports:-22}"

    if command -v nft >/dev/null 2>&1 && [[ -f /etc/fail2ban/action.d/nftables-multiport.conf ]]; then
        banaction="nftables-multiport"
    else
        banaction="iptables-multiport"
    fi

    # Откуда читать события SSH: auth.log (если пишется rsyslog) или журнал systemd
    if [[ -s /var/log/auth.log ]] && systemctl is-active --quiet rsyslog 2>/dev/null; then
        ssh_backend="auto"; ssh_logpath="logpath  = /var/log/auth.log"
    else
        # Debian 12+/Ubuntu без rsyslog: auth.log нет, события лежат в journald.
        # journalmatch задан явно: юнит в Debian называется ssh.service (не sshd.service),
        # а OpenSSH 9.8+ пишет логи от процесса sshd-session. "+" здесь означает ИЛИ.
        ssh_backend="systemd"
        ssh_logpath="journalmatch = _SYSTEMD_UNIT=ssh.service + _SYSTEMD_UNIT=sshd.service + _COMM=sshd + _COMM=sshd-session"
    fi

    # Никогда не банить: localhost, сам сервер, текущий администратор, whitelist
    cip=$(admin_ip)
    ignoreip=$( { echo "127.0.0.0/8"; echo "::1"; server_ips; [[ "$cip" =~ $IP_RE ]] && echo "$cip"; whitelist_list; } \
                | awk 'NF && !seen[$0]++' | paste -sd' ')

    # Сканеры: обращения к путям, которых на сайте-заглушке быть не может
    cat > /etc/fail2ban/filter.d/nginx-scanners.conf <<'EOF'
# Managed by xpro.sh
# Сканеры уязвимостей и боты: запросы к типичным «чужим» путям. Формат лога nginx "combined".
[Definition]
_bad = (?i:\.env|\.git/|\.svn/|\.hg/|\.aws/|\.ssh/|\.ds_store|\.htaccess|\.htpasswd|wp-login\.php|wp-admin|wp-content|wp-includes|xmlrpc\.php|phpmyadmin|/pma/|myadmin|adminer|\.php\d?(?=[?/\s])|\.aspx?(?=[?/\s])|\.jsp(?=[?/\s])|/cgi-bin/|boaform|hnap1|gponform|/actuator|vendor/phpunit|eval-stdin|/shell|\.(?:bak|old|sql|sqlite|tar|tgz|gz|zip|rar|7z)(?=[?\s])|server-status|/owa/|autodiscover|/solr/|/jenkins|/manager/html|setup\.cgi|/druid/|/telescope)
failregex = ^<HOST> \S+ \S+ \[[^\]]*\] "[A-Z]{3,10} \S*%(_bad)s\S* HTTP/[\d.]+"
ignoreregex =
EOF

    # Флуд ошибками 4xx от одного IP
    cat > /etc/fail2ban/filter.d/nginx-4xx-flood.conf <<'EOF'
# Managed by xpro.sh
# Массовые ошибки 4xx от одного IP (перебор путей, мусорные запросы).
[Definition]
failregex = ^<HOST> \S+ \S+ \[[^\]]*\] "[^"]*" (?:400|401|403|404|405|444)\s
ignoreregex = "(?:GET|HEAD) /(?:favicon\.ico|robots\.txt|sitemap\.xml|apple-touch-icon\S*|\.well-known/)\S* HTTP/
EOF

    [[ -f "$F2B_JAIL_LOCAL" ]] && cp -a "$F2B_JAIL_LOCAL" "${F2B_JAIL_LOCAL}.bak"
    # Nginx-джейлы добавляем, только если nginx установлен: без его лога Fail2ban не запустится
    local with_nginx=n
    if command -v nginx >/dev/null 2>&1 && [[ -d /var/log/nginx ]]; then
        with_nginx=y
        [[ -f /var/log/nginx/access.log ]] || touch /var/log/nginx/access.log
    fi
    cat > "$F2B_JAIL_LOCAL" <<EOF
# Сгенерировано xpro.sh
# ВАЖНО: логи Xray / 3x-ui здесь намеренно НЕ подключены, порт 443 (VPN) не банится.

[DEFAULT]
ignoreip   = ${ignoreip}
ignoreself = true
# Точечный бан: блокируются только порты конкретного джейла, а не весь трафик
banaction  = ${banaction}
backend    = auto
usedns     = no
allowipv6  = auto
bantime    = 1h
findtime   = 10m
maxretry   = 5
# Повторные нарушители получают всё более длинный бан (вместо recidive, который банит все порты)
bantime.increment = true
bantime.maxtime   = 1w

[sshd]
enabled  = true
filter   = sshd
mode     = aggressive
port     = ${ssh_ports}
backend  = ${ssh_backend}
${ssh_logpath}
maxretry = 4
findtime = 10m
bantime  = 2h
EOF

    [[ $with_nginx == y ]] && cat >> "$F2B_JAIL_LOCAL" <<EOF

# Nginx: читается access.log сайта, бан — только на порту 80 (443 защищён от банов)
[nginx-scanners]
enabled  = true
filter   = nginx-scanners
port     = 80
logpath  = /var/log/nginx/access.log
backend  = auto
maxretry = 2
findtime = 10m
bantime  = 1d

[nginx-4xx-flood]
enabled  = true
filter   = nginx-4xx-flood
port     = 80
logpath  = /var/log/nginx/access.log
backend  = auto
maxretry = 30
findtime = 2m
bantime  = 1h
EOF

    # Страховка: ни в одном джейле не должно быть порта 443
    if grep -Eq '^port[[:space:]]*=.*\b443\b' "$F2B_JAIL_LOCAL"; then
        if [[ -f "${F2B_JAIL_LOCAL}.bak" ]]; then mv -f "${F2B_JAIL_LOCAL}.bak" "$F2B_JAIL_LOCAL"; else rm -f "$F2B_JAIL_LOCAL"; fi
        msg_wrn "В джейлах оказался порт 443 (VPN) — конфигурация Fail2ban отменена." "Port 443 (VPN) ended up in the jails — Fail2ban configuration cancelled."; return 1
    fi

    if ! fail2ban-client -t >/dev/null 2>&1; then
        fail2ban-client -t
        if [[ -f "${F2B_JAIL_LOCAL}.bak" ]]; then mv -f "${F2B_JAIL_LOCAL}.bak" "$F2B_JAIL_LOCAL"; else rm -f "$F2B_JAIL_LOCAL"; fi
        msg_wrn "Конфигурация Fail2ban не прошла проверку — изменения отменены." "Fail2ban configuration failed validation — changes reverted."; return 1
    fi

    systemctl enable fail2ban >/dev/null 2>&1
    if ! systemctl restart fail2ban; then
        msg_wrn "Fail2ban не запустился: journalctl -u fail2ban -n 30" "Fail2ban did not start: journalctl -u fail2ban -n 30"; return 1
    fi
    local i
    for i in 1 2 3 4 5 6 7 8 9 10; do
        fail2ban-client ping >/dev/null 2>&1 && {
            msg_ok "Fail2ban запущен." "Fail2ban is running."
            say "      SSH:       порт ${ssh_ports}, источник логов: ${ssh_backend}" "      SSH:       port ${ssh_ports}, log source: ${ssh_backend}"
            if [[ $with_nginx == y ]]; then
                say "      Nginx:     джейлы банят только порт 80" "      Nginx:     jails ban port 80 only"
            else
                say "      Nginx:     не установлен — джейлы Nginx добавятся после установки 3x-ui" "      Nginx:     not installed — Nginx jails are added after 3x-ui is installed"
            fi
            say "      Порт 443:  не банится никогда (VPN)" "      Port 443:  never banned (VPN)"
            echo "      ignoreip:  ${ignoreip}"
            return 0
        }
        sleep 1
    done
    msg_wrn "Fail2ban не ответил за 10 секунд: journalctl -u fail2ban -n 30" "Fail2ban did not respond within 10 seconds: journalctl -u fail2ban -n 30"; return 1
}

###############################################################################
# ДАШБОРД FAIL2BAN (Unix socket, наружу — https://домен/секретный-путь/)
###############################################################################
DASH_USER=""; DASH_PASS=""

dash_ask_credentials() {
    while true; do
        askl DASH_USER "Логин дашборда Fail2ban" "Fail2ban dashboard login"
        [[ "$DASH_USER" =~ ^[A-Za-z0-9._-]{1,32}$ ]] && break
        msg_wrn "Допустимы латинские буквы, цифры и символы . _ - (до 32 символов)." "Latin letters, digits and . _ - are allowed (up to 32 characters)."
    done
    local again
    while true; do
        read -rsp "$(L "Пароль дашборда (не короче 10 символов, Enter = сгенерировать): " "Dashboard password (at least 10 characters, Enter = generate): ")" DASH_PASS || input_closed; echo
        if [[ -z "$DASH_PASS" ]]; then
            DASH_PASS=$(gen_random_string 20); break
        fi
        if (( $(LC_ALL=C printf %s "$DASH_PASS" | wc -c) > 72 )); then msg_wrn "Максимум 72 байта для bcrypt." "bcrypt accepts at most 72 bytes."; continue; fi
        if (( ${#DASH_PASS} < 10 )); then msg_wrn "Пароль слишком короткий." "The password is too short."; continue; fi
        read -rsp "$(L "Повторите пароль: " "Repeat the password: ")" again || input_closed; echo
        [[ "$DASH_PASS" == "$again" ]] && break
        msg_wrn "Пароли не совпадают." "Passwords do not match."
    done
}

# Atomic replacement also invalidates sessions tied to the previous inode.
dash_write_htpasswd() (
    umask 077
    local tmp
    tmp=$(mktemp "$DASH_HTPASSWD.XXXXXX") || return 1
    trap 'rm -f -- "$tmp"' EXIT
    printf '%s\n' "$DASH_PASS" | htpasswd -i -B -C 10 -c "$tmp" "$DASH_USER" >/dev/null 2>&1 &&
        chown root:www-data "$tmp" && chmod 640 "$tmp" && mv -f -- "$tmp" "$DASH_HTPASSWD"
)

# Location на основном домене добавляет apply_nginx (по F2B_PATH).
dash_install() {
    msg_inf "Установка дашборда Fail2ban..." "Installing the Fail2ban dashboard..."
    export DEBIAN_FRONTEND=noninteractive
    if ! apt-get install -y apache2-utils cron curl >/dev/null 2>&1; then
        msg_wrn "Не удалось установить apache2-utils/cron." "Failed to install apache2-utils/cron."; return 1
    fi
    systemctl enable --now cron >/dev/null 2>&1

    dash_upgrade install || return 1
    [[ "$F2B_PATH" =~ ^[A-Za-z0-9]{8,}$ ]] || F2B_PATH=$(gen_random_string 12)
}

dash_scrub_summary() {
    [[ -f "$SUMMARY_FILE" && ! -L "$SUMMARY_FILE" ]] || return 0
    python3 - "$SUMMARY_FILE" <<'SCRUB'
from pathlib import Path
import os, re, sys, tempfile
file = Path(sys.argv[1])
lines = file.read_bytes().decode('utf-8', 'surrogateescape').splitlines(True)
for i in range(3, len(lines)):
    if (re.match(r'^(?:├─ Дашборд Fail2ban|├─ Fail2ban dashboard|Дашборд Fail2ban — обновлено |Fail2ban dashboard — updated )',lines[i-3])
        and re.match(r'^[│ ]+\s*(Ссылка|Link):\s+https://',lines[i-2])
        and re.match(r'^[│ ]+\s*(Логин|Login):',lines[i-1])
        and re.match(r'^[│ ]+\s*(Пароль|Password):',lines[i])):
        lines[i] = ''
data = ''.join(lines).encode('utf-8','surrogateescape')
if data != file.read_bytes():
    with tempfile.NamedTemporaryFile(dir=file.parent, delete=False) as out:
        out.write(data)
    os.replace(out.name,file)
SCRUB
}

dash_restore() {
    local path failed=n
    systemctl stop xpro-dashboard.service 2>/dev/null || :
    if [[ "$enabled" != y ]]; then systemctl disable xpro-dashboard.service 2>/dev/null || :; fi
    for path in "${files[@]}"; do
        if [[ -f "$snapshot$path" ]]; then
            cp -p -- "$snapshot$path" "$path" || failed=y
        elif [[ -f "$path" ]]; then
            rm -f -- "$path" || failed=y
        fi
    done
    systemctl daemon-reload || failed=y
    if [[ "$enabled" == y ]]; then systemctl enable xpro-dashboard.service || failed=y; fi
    if [[ "$running" == y ]]; then systemctl restart xpro-dashboard.service || failed=y; fi
    if systemctl is-active --quiet nginx; then nginx -t && systemctl reload nginx || failed=y; fi
    [[ "$failed" == n ]]
}

dash_upgrade() (
    local snapshot path running=n enabled=n site=/etc/nginx/sites-available/xpro.conf
    local files=("$DASH_HTPASSWD" "$DASH_NGINX_CONF" "$site" "$DASH_GEN" "$DASH_CRON"
        "$DASH_ROOT/index.html" "$DASH_ROOT/api/data.html" "$DASH_ROOT/assets/"{style.css,app.js,echarts-5.6.0.min.js}
        /usr/local/lib/xpro-dashboard/{api.py,key.env,revision} /etc/systemd/system/xpro-dashboard.service)
    snapshot=$(mktemp -d /root/.xpro-dashboard.XXXXXXXX) || return 1
    trap 'rm -rf -- "$snapshot"' EXIT
    for path in "${files[@]}"; do
        [[ ! -L "$path" ]] || return 1
        if [[ -e "$path" ]]; then
            [[ -f "$path" ]] && cp -a --parents -- "$path" "$snapshot" || return 1
        fi
    done
    systemctl is-active --quiet xpro-dashboard && running=y
    systemctl is-enabled --quiet xpro-dashboard && enabled=y
    trap 'rc=$?; if (( rc == 0 )) || dash_restore; then rm -rf -- "$snapshot"; else echo "Recovery required: $snapshot" >&2; fi; exit "$rc"' EXIT
    trap 'exit 130' INT TERM HUP
    if [[ ${1:-} == install ]]; then dash_write_htpasswd || return 1; fi
    dash_publish "$site" || return 1
    if systemctl is-active --quiet nginx; then
        local ok=n
        for _ in {1..20}; do
            if [[ $(http_code http://localhost/ --unix-socket "$DASH_SOCKET") == 200 &&
                  $(http_code http://localhost/api/summary --unix-socket "$DASH_SOCKET") == 403 ]]; then ok=y; break; fi
            sleep 0.25
        done
        [[ $ok == y ]] || return 1
        if [[ ${1:-} == install ]]; then dash_selftest || return 1; fi
    fi
    dash_scrub_summary || return 1
    logger -t xpro_security -- dashboard_upgrade || :
    return 0
)

dash_password_change() (
    local old
    old=$(mktemp /etc/nginx/.xpro-password.XXXXXXXX) || return 1
    trap 'rm -f -- "$old"' EXIT
    cp -p "$DASH_HTPASSWD" "$old" || return 1
    dash_write_htpasswd || return 1
    if ! dash_selftest || ! systemctl restart xpro-dashboard.service; then
        mv -fT "$old" "$DASH_HTPASSWD" || return 1
        systemctl restart xpro-dashboard.service || return 1
        return 1
    fi
    logger -t xpro_security -- password_changed || :
)

dash_publish() (
    local site="$1"
    local digest=bf4a223524e40b77c304bec67e1222cf551f14880cf42c69dc046558e11c07b1
    local asset="$DASH_ROOT/assets/echarts-5.6.0.min.js" tmp key
    mkdir -p "$DASH_ROOT/assets" || return 1
    tmp=$(mktemp -d) || return 1
    trap 'rm -rf -- "$tmp"' EXIT
    if ! printf '%s  %s\n' "$digest" "$asset" | sha256sum --status -c -; then
        curl --proto '=https' --proto-redir '=https' -fsSL --max-time 120 \
            https://raw.githubusercontent.com/apache/echarts/5.6.0/dist/echarts.min.js -o "$tmp/echarts" &&
            printf '%s  %s\n' "$digest" "$tmp/echarts" | sha256sum --status -c - &&
            install -m 644 "$tmp/echarts" "$asset" || return 1
    fi
    dash_backend || return 1
    key=$(sed -n 's/^XPRO_KEY=//p' /usr/local/lib/xpro-dashboard/key.env)
    [[ "$key" =~ ^[a-f0-9]{64}$ ]] || return 1
    local ready=n
    for _ in {1..20}; do
        if [[ "$(curl -q --noproxy '*' -s -o /dev/null -w '%{http_code}' --max-time 1 --unix-socket /run/xpro-dashboard/api.sock http://localhost/api/summary)" == 403 ]] &&
           systemctl is-active --quiet xpro-dashboard; then ready=y; break; fi
        sleep 0.25
    done
    [[ "$ready" == y ]] || return 1
    if [[ -f "$DASH_NGINX_CONF" ]]; then cp -p "$DASH_NGINX_CONF" "$tmp/old" || return 1; fi
    local dash_hash='map_hash_bucket_size 128;' conf rc
    for conf in /etc/nginx/nginx.conf /etc/nginx/conf.d/*.conf; do
        [[ -f "$conf" && ! "$conf" -ef "$DASH_NGINX_CONF" ]] || continue
        if grep -qw -- map_hash_bucket_size "$conf"; then
            # nginx.conf can contain both http and stream; conf.d is included inside http.
            if python3 - "$conf" <<'NGINX_HTTP_HASH'
import re
import sys
from pathlib import Path

path = Path(sys.argv[1])
context = [] if path == Path('/etc/nginx/nginx.conf') else ['http']
tokens = re.compile(r"""\#[^\n]*|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\$\{[^}]*\}|\\.|[{};]|[^\s{};\#"'\\]+""")
directive = None
for match in tokens.finditer(path.read_text(encoding='utf-8', errors='surrogateescape')):
    token = match.group()
    if token.startswith('#'):
        continue
    if token == '{':
        context.append(directive)
        directive = None
    elif token == '}':
        if context:
            context.pop()
        directive = None
    elif token == ';':
        if context == ['http'] and directive == 'map_hash_bucket_size':
            sys.exit(0)
        directive = None
    elif directive is None:
        directive = token
sys.exit(3)
NGINX_HTTP_HASH
            then
                dash_hash=''
                break
            else
                rc=$?
                [[ "$rc" == 3 ]] || return 1
            fi
        else
            rc=$?
            [[ "$rc" == 1 ]] || return 1
        fi
    done
    nginx_runtime || return 1
    # Внутренний HTTP-сервер Nginx на Unix-сокете
    cat > "$tmp/nginx" <<EOF
# Дашборд Fail2ban — создано xpro.sh.
# HTTP только через Unix-сокет. Снаружи: https://<основной домен>/<секретный путь>/
limit_req_zone \$binary_remote_addr zone=f2b_dash:1m rate=30r/m;
limit_req_zone \$binary_remote_addr zone=xpro_login:1m rate=5r/m;
limit_req_zone \$server_name zone=xpro_login_total:1m rate=30r/m;
$dash_hash
log_format xpro_login_event 'dashboard_login status=\$status';
upstream xpro_dashboard_api {
    server unix:/run/xpro-dashboard/api.sock;
}
map \$uri \$xpro_dash_cache {
    default "no-store";
    ~*^/assets/echarts[.]5[.]6[.]0[.]min[.]js$ "public, max-age=31536000, immutable";
    ~^/api/ "no-store";
}

server {
    listen unix:${DASH_SOCKET};
    server_name _;

    # Реальный IP клиента передаёт основной nginx в заголовке X-Real-IP
    set_real_ip_from unix:;
    real_ip_header   X-Real-IP;
    absolute_redirect off;

    root  ${DASH_ROOT};
    index index.html;

    # Log only login status via syslog, without IP, credentials or request targets.
    access_log off;
    add_header Permissions-Policy "camera=(), microphone=(), geolocation=(), payment=()" always;
    error_log  /var/log/nginx/f2b-dash.error.log crit;

    server_tokens off;
    add_header X-Frame-Options         "DENY" always;
    add_header X-Content-Type-Options  "nosniff" always;
    add_header Referrer-Policy         "no-referrer" always;
    add_header X-Robots-Tag            "noindex, nofollow" always;
    add_header Cache-Control           \$xpro_dash_cache always;
    add_header Content-Security-Policy "default-src 'none'; script-src 'self'; style-src 'self'; object-src 'none'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'" always;

    location = / { try_files /index.html =404; }
    location ~ ^/assets/(style[.]css|app[.]js|echarts-5[.]6[.]0[.]min[.]js)\$ {
        try_files \$uri =404;
    }
    location / { return 404; }

    proxy_set_header Host \$http_host;
    proxy_set_header X-Real-IP \$remote_addr;
    # An older API must reject this proxy during a partial rollback.
    proxy_set_header X-Xpro-Key "";
    proxy_set_header X-Xpro-Gateway "$key";
    proxy_set_header X-Xpro-User \$remote_user;
    proxy_set_header X-Forwarded-For \$remote_addr;
    proxy_set_header Forwarded "";
    proxy_set_header Expect "";
    proxy_set_header Authorization "";
    proxy_set_header Cookie "";
    proxy_http_version 1.1;
    proxy_set_header Connection close;
    client_max_body_size 1k;
    limit_req_status 429;
    location = /api/login {
        access_log syslog:server=unix:/dev/log,tag=xpro_security,nohostname xpro_login_event;
        limit_req zone=xpro_login burst=4 nodelay;
        limit_req zone=xpro_login_total burst=8 nodelay;
        auth_basic "f2b-dash";
        auth_basic_user_file ${DASH_HTPASSWD};
        error_page 401 =403 @f2b_dash_denied;
        proxy_pass http://xpro_dashboard_api/api/login;
    }
    location ~ ^/api/(summary|unban|logout)\$ {
        limit_req zone=f2b_dash burst=10 nodelay;
        proxy_pass http://xpro_dashboard_api;
    }
    location @f2b_dash_denied {
        access_log syslog:server=unix:/dev/log,tag=xpro_security,nohostname xpro_login_event;
        default_type application/json;
        return 403 '{"error":"unauthorized"}';
    }
    location ~ /\. { deny all; }
}
EOF

    if [[ -f "$site" ]] && grep -Fq "proxy_pass http://127.0.0.1:${DASH_PORT}/;" "$site"; then
        sed -i "s|proxy_pass http://127[.]0[.]0[.]1:${DASH_PORT}/;|proxy_pass http://unix:${DASH_SOCKET}:/;|" "$site" || return 1
    fi
    if [[ -f "$tmp/old" && -f "$site" ]]; then
        grep -Fq "proxy_pass http://unix:${DASH_SOCKET}:/;" "$site" || return 1
    fi
    install -m 600 "$tmp/nginx" "$DASH_NGINX_CONF" || return 1
    if ! nginx -t || { systemctl is-active --quiet nginx && ! systemctl reload nginx; }; then
        if [[ -f "$tmp/old" ]]; then cp -p "$tmp/old" "$DASH_NGINX_CONF"; else rm -f "$DASH_NGINX_CONF"; fi
        return 1
    fi
    dash_write_web_files || return 1
    rm -f "$DASH_CRON" "$DASH_GEN" "$DASH_ROOT/api/data.html" || return 1
    dash_revision > /usr/local/lib/xpro-dashboard/revision
)

dash_revision() {
    declare -f dash_upgrade dash_publish dash_backend dash_write_web_files dash_localize | sha256sum | cut -d' ' -f1
}

# Verify credentials via the same restricted login endpoint as the browser.
dash_selftest() {
    local code cfg u="${DASH_USER//\\/\\\\}" p="${DASH_PASS//\\/\\\\}"
    cfg="user = \"${u//\"/\\\"}:${p//\"/\\\"}\""
    code=$(curl -q --noproxy '*' -s -o /dev/null -w '%{http_code}' --max-time 6 -K - \
        -H 'X-Requested-With: XMLHttpRequest' -d '' --unix-socket "$DASH_SOCKET" http://localhost/api/login <<<"$cfg")
    if [[ "$code" == "200" ]]; then
        msg_ok "Дашборд отвечает, вход с логином и паролем работает." "The dashboard responds, login with the username and password works."
    else
        msg_wrn "Дашборд вернул код '${code}' (ожидался 200): см. /var/log/nginx/f2b-dash.error.log" "The dashboard returned code '${code}' (expected 200): see /var/log/nginx/f2b-dash.error.log"
    fi
    [[ "$code" == 200 ]]
}

# Перевод дашборда на английский. Файлы дашборда пишутся на русском, а при английском
# интерфейсе фразы заменяются по списку "русский|английский" (длинные фразы — раньше коротких).
dash_remove_service() {
    systemctl disable --now xpro-dashboard.service 2>/dev/null || true
    rm -f /etc/systemd/system/xpro-dashboard.service
    rm -rf /usr/local/lib/xpro-dashboard
    systemctl daemon-reload
}

dash_remove_files() {
    dash_remove_service
    rm -f "$DASH_NGINX_CONF" "$DASH_HTPASSWD" "$DASH_GEN" "$DASH_CRON" /run/f2b-dash.lock \
          /var/log/nginx/f2b-dash.access.log* /var/log/nginx/f2b-dash.error.log*
    rm -rf "$DASH_ROOT"
    F2B_PATH=""
}

dash_write_web_files() {
    cat > "$DASH_ROOT/index.html" <<'DASH_HTML' || return 1
<!doctype html><html lang="ru"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Fail2ban</title><link rel="stylesheet" href="./assets/style.css"><main><header id='head' hidden><div><h1 id="title"></h1><p id="status"></p></div><div id="actions" hidden><button id="lang">RU / EN</button> <button id="logout"></button> <label><input id="auto" type="checkbox" checked> Auto · 60s</label> <button id="refresh"></button></div></header>
<div id="sky" aria-hidden="true"></div><form id="login" method="post"><span class="brand">✦ &nbsp; xpro</span><h1 id="loginTitle"></h1><p id="subtitle"></p><input id="user" autocomplete="username" required><input id="pass" type="password" autocomplete="current-password" required><p id="loginError" class="bad" role="alert" hidden></p><button id="enter"></button></form>
<section id="view" hidden><div id="kpis"></div><div class="charts"><article><div class="bar"><h2 id="activity"></h2><select id="period"></select></div><div class="chart" id="bars"></div></article><article><h2 id="distribution"></h2><div class="chart donut" id="pie"></div><table id="jails"></table></article></div><article><div class="bar"><h2 id="blocked"></h2><time id="stamp"></time></div><div class="filters"><input id="search"><select id="filter"></select><span id="found" role="status"></span></div><div class="scroll" tabindex="0"><table id="rows"></table></div><div id="pager" class="bar" hidden><button id="prev"></button><span id="page"></span><button id="next"></button></div></article></section>
<dialog id="modal" aria-labelledby="confirmTitle"><h2 id="confirmTitle"></h2><dl id="detail"></dl><p id="warning"></p><button id="cancel"></button> <button id="confirm"></button></dialog><div id="toast" role="status" hidden></div></main><script src="./assets/app.js"></script></html>
DASH_HTML
    cat > "$DASH_ROOT/assets/style.css" <<'DASH_CSS' || return 1
*{box-sizing:border-box}body{margin:0;background:#000;color:#ededf0;font:15px Inter,system-ui,sans-serif;font-variant-numeric:tabular-nums}main{max-width:1800px;margin:auto;padding:clamp(16px,4vw,64px)}header,.bar,.filters{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap}header{margin-bottom:28px}h1{font-size:clamp(32px,4vw,56px);letter-spacing:-.05em;margin:0}p,time,dt,th{color:#9999a5}h2{font-size:18px}button,input,select{background:#121216;color:inherit;border:1px solid #33333b;border-radius:7px;padding:9px;font:inherit;max-width:100%}button,select{cursor:pointer}article,#login,dialog{background:#09090b;border:1px solid #1e1e24;border-radius:12px;padding:18px;min-width:0}article:hover{border-color:#2e2e38}article,button{transition:all .22s cubic-bezier(.22,1,.36,1)}#login{display:grid;max-width:360px;gap:12px}[hidden]{display:none!important}#kpis,.charts{display:grid;gap:12px;margin-bottom:12px}#kpis{grid-template-columns:repeat(5,minmax(0,1fr))}.charts{grid-template-columns:1.6fr 1fr}.chart{height:250px}.donut{height:150px}b,time,td,dd{font-family:"JetBrains Mono",ui-monospace,monospace}b{display:block;font-size:26px;margin-top:12px}.ok{color:#52d69c}.bad{color:#ff737f}.scroll{overflow:auto}table{width:100%;border-collapse:collapse;font-size:13px}th,td{text-align:left;padding:9px 5px;border-bottom:1px solid #1e1e24}.filters{justify-content:flex-start;margin:14px 0}dialog{color:inherit;max-width:min(420px,90vw)}dialog::backdrop{background:#000b}dd{margin:4px 0 12px}#confirm{background:#244fa9}#toast{position:fixed;bottom:20px;right:20px;background:#102019;border:1px solid #36624c;padding:14px;border-radius:8px}.busy:before{content:"";display:inline-block;width:12px;height:12px;border:2px solid #888;border-top-color:transparent;border-radius:50%;animation:spin .7s linear infinite;margin-right:6px}.loading b{background:#202027;color:transparent;animation:pulse 1s alternate infinite}@keyframes pulse{to{opacity:.35}}@keyframes spin{to{transform:rotate(360deg)}}@media(max-width:800px){#kpis{grid-template-columns:repeat(2,minmax(0,1fr))}.charts{grid-template-columns:1fr}#kpis article:first-child{grid-column:span 2}}@media(prefers-reduced-motion:reduce){*{animation:none!important;transition:none!important}}
main:has(#login:not([hidden])){min-height:100vh;display:flex;align-items:center;justify-content:center;background:#000}
#login{width:100%;max-width:380px;background:#0a0a0a;border:1px solid #1c1c1c;border-radius:16px;padding:32px;box-shadow:0 20px 50px rgba(0,0,0,.8)}
h1{font-size:30px}#login p,#status{margin:0 0 8px}input:focus-visible{outline:2px solid #3b82f6;outline-offset:2px}#enter{background:#eee;color:#111;font-weight:650}
#kpis{grid-template-columns:repeat(4,minmax(0,1fr))}article{background:#0a0a0a;border:1px solid #1a1a1a;border-radius:14px}#kpis b{color:#fff}
#status:before,.badge:before{content:"";display:inline-block;width:8px;height:8px;border-radius:50%;background:currentColor;margin-right:7px}.badge{border-radius:16px}.missing,#found{color:#999}#rows td:last-child button:hover,#confirm:hover{background:#641e29;border-color:#e35e70}
@media(max-width:800px){#kpis{grid-template-columns:repeat(2,minmax(0,1fr))}#kpis article:first-child{grid-column:auto}}
:root{color-scheme:dark}
main{max-width:1500px;padding:clamp(16px,4vw,54px)}
#sky{position:fixed;inset:0;overflow:hidden;pointer-events:none}
#sky:before,#sky:after{content:"";position:absolute;inset:-100px;background-image:radial-gradient(circle,#ffffffa8 .8px,transparent 1.4px),radial-gradient(circle,#ffffff55 .6px,transparent 1px);background-position:11px 39px,84px 127px;background-size:173px 197px,137px 113px;animation:drift 48s linear infinite alternate}
#sky:after{opacity:.55;background-size:239px 139px,109px 223px;animation-duration:72s;animation-direction:alternate-reverse}
@keyframes drift{to{transform:translate3d(38px,-92px,0)}}
main:has(#login[hidden]) #sky{display:none}
main:has(#login:not([hidden])){min-height:100svh}
#login{position:relative;max-width:400px;padding:clamp(22px,5vw,38px);gap:14px;background:linear-gradient(155deg,#131313,#070707 65%);border-color:#292929;border-radius:22px;box-shadow:0 30px 80px #0009}
.brand{font-weight:650;letter-spacing:.06em;color:#ddd;margin-bottom:14px}
#loginTitle{font-size:clamp(25px,6vw,32px);line-height:1.1}
#login input,#enter{width:100%;min-height:48px;border-radius:11px;padding:12px 15px}
#login input{background:#060606;border-color:#323232}
input::placeholder{color:#aaa}
#enter{margin-top:6px;background:#fafafa}
button,select{min-height:40px}
button:hover:not(:disabled){border-color:#aaa;filter:brightness(1.14)}
button:active:not(:disabled){transform:translateY(1px)}
button:disabled{opacity:.55;cursor:wait}
:focus-visible,input:focus-visible{outline:2px solid white;outline-offset:3px}
article{padding:clamp(14px,2vw,24px);overflow-wrap:anywhere}
#kpis,.charts{gap:16px;margin-bottom:16px}
#kpis article{color:#bdbdbd;font-size:14px}
#kpis b{font-size:clamp(23px,3vw,34px);letter-spacing:-.04em}
h2{letter-spacing:-.025em;margin:6px 0 14px}
th,td{padding:12px 7px}#rows td{white-space:nowrap}
tr:hover td{background:#121212}
#actions{display:flex;gap:10px;align-items:center;flex-wrap:wrap}
#toast{max-width:calc(100vw - 40px)}
@media(max-width:600px){input,select{font-size:16px}.filters>*{width:100%}#kpis,.charts{gap:10px}.chart{height:220px}.donut{height:160px}#jails{table-layout:fixed}#jails button{overflow-wrap:anywhere}}
@media(prefers-reduced-motion:reduce){#sky:before,#sky:after{animation:none}}
@media(max-width:600px){
 #actions{display:grid;grid-template-columns:1fr 1fr;width:100%}
 #kpis article{display:flex;flex-direction:column;justify-content:space-between}
 #rows,#rows tbody,#rows tr{display:block}
 #rows tr:first-child{position:absolute;clip-path:inset(50%);width:1px;height:1px;overflow:hidden}
 #rows tr+tr{border-top:1px solid #292929;padding:10px 0}
 #rows td{display:flex;align-items:center;justify-content:space-between;gap:8px;padding:6px 0;border:0;white-space:normal;text-align:right}
 #rows td:before{content:attr(data-label);font:13px system-ui;color:#aaa;text-align:left}
 #rows td:last-child button{background:#eee;color:#111;font-weight:600}
}
DASH_CSS
    cat > "$DASH_ROOT/assets/app.js" <<'DASH_JS' || return 1
'use strict';
const $=id=>document.getElementById(id), t=(ru,en)=>document.documentElement.lang==='en'?en:ru;
const palette=['#60a5fa','#2dd4bf','#a78bfa','#fbbf24','#fb7185','#93c5fd'];
let labels,cols;
function localize(){
labels=[t('Активные баны','Active bans'),t('Заблокировано за 24ч','Bans in 24h'),t('Сумма счётчиков','Total jail counters'),t('Активных джейлов','Active jails')];
cols=['IP',t('Джейл','Jail'),t('Бан','Banned at'),t('Попытки','Attempts'),t('Действие','Action')];
const texts={loginTitle:t("Безопасность","Security"),logout:t("Выйти","Sign out"),title:t('Безопасность','Security'),subtitle:t('Fail2ban • Панель управления','Fail2ban • Control panel'),refresh:t('Обновить','Refresh'),enter:t('Войти','Sign in'),activity:t('Активность банов','Ban activity'),distribution:t('Распределение по джейлам','Bans by jail'),blocked:t('Заблокированные IP','Blocked IPs'),confirmTitle:t('Разбанить IP?','Unban IP?'),warning:t('Доступ с этого IP в выбранном джейле будет немедленно восстановлен.','This jail will immediately restore access for this IP.'),cancel:t('Отмена','Cancel'),confirm:t('Да, разбанить','Yes, unban')};
for(const [id,value] of Object.entries(texts))$(id).textContent=value;
$('user').placeholder=t('Логин','Username');$('pass').placeholder=t('Пароль','Password');$('search').placeholder=t('Поиск по IP','Search IP');
for(const id of ['user','pass','search'])$(id).setAttribute('aria-label',$(id).placeholder);
$('period').setAttribute('aria-label',t('Период','Period'));
$('filter').setAttribute('aria-label',cols[1]);
const period=$('period').value||'24';$('period').replaceChildren(option(t('24 часа','24 hours'),24),option(t('7 дней','7 days'),168),option(t('30 дней','30 days'),720));$('period').value=period;
}
function node(tag,text){const n=document.createElement(tag);n.textContent=text;return n}
function button(text,click){const b=node('button',text);b.onclick=click;return b}
function option(name,value){return new Option(name,value)}
localize();
let expiry,auth='',data=null,charts,chosen,busy=false,timer;
const date=s=>s==null?t('нет данных','no data'):new Date(s*1000).toLocaleString(document.documentElement.lang);
function notify(message,error=false){const n=$('toast');clearTimeout(timer);n.textContent=message;n.className=error?'bad':'ok';n.hidden=false;timer=setTimeout(()=>n.hidden=true,4500)}
async function request(path,body,basic){
 const headers={'X-Requested-With':'XMLHttpRequest'};
 if(basic)headers.Authorization='Basic '+basic;
 else headers['X-Xpro-Session']=auth;
 if(body)headers['Content-Type']='application/json';
 const controller=new AbortController(),timeout=setTimeout(()=>controller.abort(),25000);
 let r;try{r=await fetch('./api/'+path,{signal:controller.signal,method:path==='summary'?'GET':'POST',headers,body:body&&JSON.stringify(body),cache:'no-store',credentials:'omit',redirect:'error'})}finally{clearTimeout(timeout)}
 if(r.status===403&&!basic){auth='';location.reload();throw Error('HTTP 403')}
 if(r.status===429)throw Error(t('Слишком много запросов. Повторите позже.','Too many requests. Try again later.'));
 if(!r.ok)throw Error('HTTP '+r.status);
 return r.json()
}
function row(table,items,tag='td'){const tr=table.insertRow();for(const item of items){const cell=document.createElement(tag);if(item instanceof Node)cell.append(item);else cell.textContent=item;tr.append(cell)}return tr}
let page=0;
const pageSize=50;
$('prev').onclick=()=>{page--;table()};
$('next').onclick=()=>{page++;table()};
function filter(j){page=0;$('filter').value=j;table()}
function table(){const out=$('rows');out.replaceChildren();row(out,cols,'th');const query=$('search').value.trim(), jail=$('filter').value;
 const filtered=data.bans.filter(([ip,j])=>ip.includes(query)&&(!jail||jail===j));
 const matches=filtered.length,pages=Math.max(1,Math.ceil(matches/pageSize));
 page=Math.max(0,Math.min(page,pages-1));
 $('pager').hidden=pages===1;
 $('page').textContent=(page+1)+' / '+pages;
 $('prev').disabled=page===0;$('next').disabled=page+1===pages;
 $('prev').textContent=t('Назад','Previous');$('next').textContent=t('Далее','Next');
 for(const ban of filtered.slice(page*pageSize,(page+1)*pageSize)){const [ip,j,stamp,n]=ban;row(out,[button(ip,()=>navigator.clipboard.writeText(ip).then(()=>notify(t('IP скопирован','IP copied')))),j,date(stamp),n??t('нет данных','no data'),button(t('Разбанить','Unban'),()=>{chosen=ban;$('detail').replaceChildren();[ip,j,date(stamp),n??t('нет данных','no data')].forEach((v,i)=>$('detail').append(node('dt',cols[i]),node('dd',v)));$('modal').showModal()})]);const cells=out.rows[out.rows.length-1].cells;cols.forEach((name,i)=>cells[i].dataset.label=name);if(stamp==null)cells[2].className='missing';if(n==null)cells[3].className='missing'}$('found').textContent=(matches?t('Найдено: ','Matches: ')+matches:t('Нет записей','No records'))+
 (data.truncated?t(' · Показаны первые 10 000 адресов',' · Limited to the first 10,000 addresses'):'')}
function graph(){if(!data)return;const n=Number($('period').value),step=n===24?1:24,values=[],names=[];if(data.hours){const h=data.hours.slice(-n);for(let i=0;i<n;i+=step){values.push(h.slice(i,i+step).reduce((a,b)=>a+b,0));const d=new Date((Math.floor(data.now/3600)-n+1+i)*3600000),pad=v=>String(v).padStart(2,'0');names.push(n===24?pad(d.getHours())+':00':pad(d.getDate())+'.'+pad(d.getMonth()+1))}}
const tip={trigger:'axis',renderMode:'richText',backgroundColor:'#17171c',textStyle:{color:'#eee'},axisPointer:{type:'cross'}};
charts[0].setOption({tooltip:tip,grid:{left:40,right:18,bottom:40},xAxis:{type:'category',data:names,axisLabel:{hideOverlap:true}},yAxis:{type:'value',minInterval:1,splitLine:{lineStyle:{color:'#141414'}}},series:[{type:'bar',data:values,itemStyle:{borderRadius:[6,6,0,0],color:new echarts.graphic.LinearGradient(0,0,0,1,[{offset:0,color:'#3b82f6'},{offset:1,color:'#1d4ed8'}])}}]});
const totalBans=data.jails.reduce((v,j)=>v+j.current,0);
const slices=totalBans?data.jails.map(j=>({name:j.name,value:j.current})):[{value:1,itemStyle:{color:'#29292c'}}];
charts[1].setOption({color:palette,title:{text:data.online?String(totalBans):'—',subtext:totalBans?t('сейчас','now'):'',left:'center',top:'center',textStyle:{color:'#fff',fontSize:24},subtextStyle:{color:'#aaa'},itemGap:2},tooltip:{show:!!totalBans,renderMode:'richText'},series:[{type:'pie',silent:!totalBans,radius:['64%','80%'],label:{show:false},data:slices}]},true)}
function skeleton(){const k=$('kpis');k.replaceChildren();for(const l of labels){const a=node('article',l);a.append(node('b','—'));k.append(a)}}
async function loadCharts(){
 if(window.echarts)return;
 await new Promise((resolve,reject)=>{
  const script=document.createElement('script');
  script.src='./assets/echarts-5.6.0.min.js';
  script.onload=resolve;
  script.onerror=()=>reject(Error(t('Графики недоступны','Charts unavailable')));
  document.head.append(script)
 })
}
async function refresh(){if(busy)return;busy=true;$('refresh').disabled=true;$('view').setAttribute('aria-busy','true');$('refresh').classList.add('busy');try{await loadCharts();data=await request('summary');$('login').hidden=true;$('head').hidden=false;$('view').hidden=false;$('actions').hidden=false;render()}catch(e){handleError(e)}finally{busy=false;$('refresh').disabled=false;$('view').setAttribute('aria-busy','false');$('view').classList.remove('loading');$('refresh').classList.remove('busy')}}
function render(){if(!charts){charts=['bars','pie'].map(id=>echarts.init($(id)));charts[1].on('click',e=>filter(e.name));window.addEventListener('resize',()=>charts.forEach(c=>c.resize()))}
const js=data.jails,total=key=>js.reduce((n,j)=>n+j[key],0);const vals=[total('current'),data.count??t('нет данных','no data'),total('total'),js.length];$('kpis').querySelectorAll('b').forEach((b,i)=>b.textContent=vals[i]);
$('status').textContent='Fail2ban: '+(data.online?t('активен','active'):t('недоступен','unavailable'));$('status').className=data.online?'ok':'bad';
const sel=$('filter'),old=sel.value;sel.replaceChildren(option(t('Все джейлы','All jails'),''));const jt=$('jails');jt.replaceChildren();row(jt,[cols[1],t('Сейчас','Current'),t('Счётчик службы','Service total')],'th');for(const j of js){sel.add(option(j.name,j.name));const badge=button(j.name,()=>filter(j.name));badge.className='badge';badge.style.color=palette[(sel.options.length-2)%palette.length];row(jt,[badge,j.current,j.total])}sel.value=js.some(j=>j.name===old)?old:'';$('stamp').textContent=date(data.now);graph();table()
}
function handleError(e){if(!$('login').hidden){$('loginError').hidden=false;$('loginError').textContent=e.message==='HTTP 403'?t('Неверный логин или пароль','Invalid username or password'):e.message}else notify(e.message,true)}
$('login').onsubmit=async e=>{
 e.preventDefault();
 if($('enter').disabled)return;
 $('enter').disabled=true;$('enter').classList.add('busy');$('loginError').hidden=true;
 try{
  const pending=request('login',null,btoa(Array.from(new TextEncoder().encode($('user').value+':'+$('pass').value),b=>String.fromCharCode(b)).join('')));
  $('pass').value='';
  auth=(await pending).token;
  clearTimeout(expiry);expiry=setTimeout(()=>location.reload(),1800000);
  skeleton();$('view').classList.add('loading');await refresh();
  if(data)$('refresh').focus()
 }catch(err){handleError(err)}finally{$('enter').disabled=false;$('enter').classList.remove('busy')}
};
$('period').onchange=graph;$('filter').onchange=$('search').oninput=()=>{page=0;table()};$('refresh').onclick=refresh;setInterval(()=>{if(data&&$('auto').checked&&!document.hidden)refresh()},60000);
$('cancel').onclick=()=>$('modal').close();$('modal').onclick=e=>{if(e.target===$('modal')&&!$('confirm').disabled)$('modal').close()};$('modal').oncancel=e=>{if($('confirm').disabled)e.preventDefault()};
$('confirm').onclick=async()=>{const [ip,jail]=chosen;const b=$('confirm');b.disabled=true;$('cancel').disabled=true;b.classList.add('busy');try{await request('unban',{ip,jail});$('modal').close();notify(t('IP '+ip+' разбанен в '+jail,'Unbanned '+ip+' in '+jail));while(busy)await new Promise(r=>setTimeout(r,50));await refresh()}catch(e){notify(e.message,true)}finally{b.disabled=false;$('cancel').disabled=false;b.classList.remove('busy')}};
$('lang').onclick=()=>{document.documentElement.lang=document.documentElement.lang==='ru'?'en':'ru';localize();skeleton();if(data)render()};$('logout').onclick=async()=>{
 $('logout').disabled=true;
 try{await request('logout');auth='';location.reload()}
 catch(e){notify(t('Выход не подтверждён. Повторите попытку.','Sign-out failed. Try again.'),true);$('logout').disabled=false}
};
document.addEventListener('visibilitychange',()=>{
 for(const animation of $('sky').getAnimations({subtree:true})){
  if(document.hidden)animation.pause();else animation.play()
 }
});
window.addEventListener('pageshow',e=>{if(e.persisted)location.reload()});
DASH_JS
    chmod 644 "$DASH_ROOT/index.html" "$DASH_ROOT/assets/"{style.css,app.js} || return 1
    dash_localize
}

dash_backend() {
    local dir=/usr/local/lib/xpro-dashboard
    install -d -m 755 "$dir" || return 1
    if ! getent passwd xpro-dash >/dev/null; then
        useradd --system --user-group --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin xpro-dash || return 1
    fi
    [[ "$(id -u xpro-dash)" != 0 && "$(id -gn xpro-dash)" == xpro-dash &&
       "$(getent passwd xpro-dash | cut -d: -f6-7)" == /nonexistent:/usr/sbin/nologin ]] || return 1
    cat > "$dir/api.py" <<'DASH_PY' || return 1
import collections
import socket
import socketserver
import secrets
import hmac
import ipaddress
import json
import logging
import os
import re
import sqlite3
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

DATABASE = 'file:/var/lib/fail2ban/fail2ban.sqlite3?mode=ro'
LIMIT = threading.Lock()
REQUESTS = collections.deque()

def client(*args):
    return subprocess.run(['/usr/bin/fail2ban-client', *args], shell=False, capture_output=True,
                          env={'PATH':'/usr/sbin:/usr/bin:/sbin:/bin','LC_ALL':'C.UTF-8'},
                          text=True, timeout=5, check=True).stdout

def field(output, name):
    match = re.search(re.escape(name) + r':[ \t]*(.*)$', output, re.M)
    return match.group(1).strip() if match else ''

def jails():
    return [j for j in map(str.strip, field(client('status'), 'Jail list').split(','))
            if re.fullmatch(r'[A-Za-z0-9_][A-Za-z0-9_.-]*', j)]

def history(now, active, database=DATABASE):
    hours = [0] * 720
    details = {}
    try:
        db = sqlite3.connect(database, uri=True, timeout=1)
        try:
            start = (now // 3600 - 719) * 3600
            deadline = time.monotonic() + 2
            db.set_progress_handler(lambda: int(time.monotonic() > deadline), 10000)
            count = 0
            for bucket, total, recent in db.execute(
                    'SELECT CAST((timeofban-?)/3600 AS INTEGER),count(*),sum(timeofban>?) '
                    'FROM bans WHERE timeofban BETWEEN ? AND ? GROUP BY 1',
                    (start, now-86400, start, now)):
                hours[bucket] = total
                count += recent
            # Bounded parameter batches, no database query per IP.
            for offset in range(0, len(active), 300):
                batch = active[offset:offset+300]
                query = ('WITH wanted(jail,ip) AS (VALUES '+','.join(['(?,?)']*len(batch))+') '
                         'SELECT b.jail,b.ip,max(b.timeofban),substr(b.data,1,16384) '
                         'FROM bans b JOIN wanted w ON w.jail=b.jail AND w.ip=b.ip GROUP BY b.jail,b.ip')
                for jail, ip, stamp, data in db.execute(query, [x for pair in batch for x in pair]):
                    try:
                        attempts = json.loads(data).get('failures')
                    except (ValueError, TypeError, AttributeError, RecursionError):
                        attempts = None
                    details[jail, ip] = (stamp, attempts if type(attempts) is int else None)
        finally:
            db.close()
    except (sqlite3.Error, TypeError, IndexError):
        return None, None, {}
    return hours, count, details

def summary():
    now = int(time.time())
    online = True
    stats, active = [], []
    try:
        deadline = time.monotonic() + 10
        for jail in jails():
            if time.monotonic() >= deadline:
                raise OSError()
            output = client('status', jail)
            ips = field(output, 'Banned IP list').split()
            active.extend((jail, ip) for ip in ips if ipaddress.ip_address(ip).version == 4)
            stats.append(dict(name=jail, current=int(field(output,'Currently banned')), total=int(field(output,'Total banned'))))
    except (OSError, ValueError, subprocess.SubprocessError):
        online, stats, active = False, [], []
    truncated = len(active) > 10000
    active = active[:10000]
    hours, count, details = history(now, active)
    return dict(now=now, online=online, truncated=truncated, jails=stats, hours=hours, count=count,
                bans=[(ip,j,*details.get((j,ip),(None,None))) for j,ip in active])

def target(body, names):
    if not isinstance(body, dict) or set(body) != {'ip','jail'} or not isinstance(body['ip'],str):
        raise ValueError()
    ip = ipaddress.IPv4Address(body['ip'])
    if body['jail'] not in names:
        raise ValueError()
    return body['jail'], str(ip)

def allowed(now):
    with LIMIT:
        while REQUESTS and REQUESTS[0] <= now-60:
            REQUESTS.popleft()
        if len(REQUESTS) >= 20:
            return False
        REQUESTS.append(now)
        return True

SESSIONS = {}

def session(token=None, revoke=False):
    # Only nginx's exact, Basic-authenticated login location can mint a token.
    st = os.stat('/etc/nginx/.htpasswd-f2b')
    generation = (st.st_ino, st.st_mtime_ns)
    with LIMIT:
        now = time.monotonic()
        for key, (expires, version) in list(SESSIONS.items()):
            if expires <= now or version != generation:
                del SESSIONS[key]
        if token is None:
            if len(SESSIONS) >= 32:
                del SESSIONS[next(iter(SESSIONS))]
            token = secrets.token_urlsafe(32)
            SESSIONS[token] = (now + 1800, generation)
            return token
        if token not in SESSIONS:
            return False
        if revoke:
            del SESSIONS[token]
        return True

CHANNEL = None
RPC_LOCK = threading.Lock()
CACHE = None

def operation(action, body=None):
    global CACHE
    if action == 'summary':
        if CACHE is None or time.monotonic() >= CACHE[0]:
            data = summary()
            CACHE = (time.monotonic()+5, data)
        return CACHE[1]
    if action != 'unban':
        raise ValueError()
    jail, ip = target(body, jails())
    CACHE = None
    return 200 if client('set', jail, 'unbanip', ip).strip() == '1' else 409

def dispatch(action, body=None):
    with RPC_LOCK:
        if CHANNEL is None:  # in-process test harness
            return operation(action, body)
        CHANNEL.write(json.dumps([action,body]).encode()+b'\n')
        CHANNEL.flush()
        response = CHANNEL.readline(4194305)
        if not response.endswith(b'\n'):
            raise OSError()
        result = json.loads(response)
        if result is None:
            raise OSError()
        return result

def broker(stream, send):
    # Only this process retains access to the Fail2ban socket and database.
    while True:
        line = stream.readline(8193)
        if not line or not line.endswith(b'\n'):
            return
        try:
            action, body = json.loads(line)
            if action == 'unban' and not allowed(time.monotonic()):
                result = 429
            else:
                result = operation(action,body)
        except (ValueError, TypeError, RecursionError):
            result = 400
        except (OSError, subprocess.SubprocessError):
            result = None
        send(json.dumps(result).encode()+b'\n')

class BoundedWorkers(socketserver.ThreadingMixIn):
    daemon_threads = True
    slots = threading.BoundedSemaphore(6)

    def process_request(self, request, address):
        if not self.slots.acquire(False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request,address)
        except Exception:
            self.slots.release()
            raise

    def process_request_thread(self, request, address):
        try:
            super().process_request_thread(request,address)
        finally:
            self.slots.release()

class API(BaseHTTPRequestHandler):
    def handle_expect_100(self):
        self.send_error(417)
        return False

    def parse_request(self):
        if not super().parse_request():
            return False
        critical = ('Content-Length','Host','Origin','Referer','Content-Type','X-Xpro-Gateway',
                    'X-Xpro-User','X-Xpro-Session','X-Requested-With')
        size = self.headers.get('Content-Length','0')
        if ('Transfer-Encoding' in self.headers or 'Expect' in self.headers or
                not self.headers.get('Host') or self.headers.defects or
                any(len(self.headers.get_all(k,[]))>1 for k in critical) or
                not re.fullmatch(r'0|[1-9][0-9]{0,3}',size) or int(size)>1024 or
                (self.path != '/api/unban' and size != '0') or
                any('\n' in v or '\r' in v for v in self.headers.values())):
            self.send_error(400)
            return False
        return True

    def version_string(self):
        return 'HTTP'

    def send_error(self, code, message=None, explain=None):
        self.close_connection = True
        self.send_response_only(code)
        self.send_header('Cache-Control','no-store')
        self.send_header('Content-Length','0')
        self.send_header('Connection','close')
        self.end_headers()

    def log_message(self, *args):
        pass  # never record raw request targets

    protocol_version = "HTTP/1.1"

    def setup(self):
        super().setup()
        self.connection.settimeout(8)

    def reply(self, status, value):
        data = json.dumps(value).encode()
        self.send_response(status)
        self.close_connection = True
        self.send_header("Connection", "close")
        self.send_header('Content-Type','application/json')
        self.send_header('Cache-Control','no-store')
        self.send_header('Content-Length',str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def trusted(self):
        return hmac.compare_digest(self.headers.get('X-Xpro-Gateway','').encode(), os.environ['XPRO_KEY'].encode())

    def do_GET(self):
        if not self.trusted():
            return self.reply(403,{})
        if self.path != '/api/summary':
            return self.reply(404,{})
        try:
            if not session(self.headers.get('X-Xpro-Session', '')):
                return self.reply(403,{})
            self.reply(200,dispatch('summary'))
        except OSError:
            self.reply(503,{})

    def do_POST(self):
        status, ip, jail, result = 403, None, None, None
        try:
            if not self.trusted():
                return
            if self.path not in ('/api/login','/api/logout','/api/unban'):
                status = 404
                return
            if self.headers.get('X-Requested-With') != 'XMLHttpRequest' or 'Transfer-Encoding' in self.headers:
                return
            for name in ('Origin','Referer'):
                if name in self.headers:
                    url = urlsplit(self.headers[name])
                    if url.scheme != 'https' or url.netloc != self.headers.get('Host'):
                        return
            if self.path == '/api/login':
                if not self.headers.get('X-Xpro-User') or self.headers.get('Content-Length','0') != '0':
                    return
                status = 200
                result = {'token': session()}
                return
            if not session(self.headers.get('X-Xpro-Session',''), self.path == '/api/logout'):
                return
            if self.path == '/api/logout':
                self.close_connection = True
                status = 200
                return
            if self.headers.get_content_type() != 'application/json':
                return
            if CHANNEL is None and not allowed(time.monotonic()):
                status = 429
                return
            size = int(self.headers.get('Content-Length','0'))
            if not 0 < size <= 1024:
                status = 400
                return
            raw = self.rfile.read(size)
            if len(raw) != size:
                raise ValueError()
            status = dispatch('unban',json.loads(raw))
        except (ValueError, TypeError, RecursionError):
            status = 400
        except (OSError,subprocess.SubprocessError):
            status = 503
        finally:
            if self.path in ('/api/unban','/api/logout'):
                logging.warning('%s status=%d',self.path[5:],status)
            self.reply(status, result or {'ok':status==200})

if __name__ == '__main__':
    import pwd, grp
    account = pwd.getpwnam('xpro-dash')
    if account.pw_uid == 0 or account.pw_gid == 0:
        raise SystemExit(1)
    path = '/run/xpro-dashboard/api.sock'
    class BoundedServer(BoundedWorkers, socketserver.UnixStreamServer):
        pass
    server = BoundedServer(path,API)
    os.chown(path,0,grp.getgrnam('www-data').gr_gid)
    os.chmod(path,0o660)
    left, right = socket.socketpair()
    if os.fork():
        server.server_close()
        right.close()
        broker(left.makefile('rb'),left.sendall)
        raise SystemExit(1)
    left.close()
    os.setgroups([])
    os.setgid(account.pw_gid)
    os.setuid(account.pw_uid)
    if os.geteuid() != account.pw_uid or os.getegid() != account.pw_gid or os.getgroups():
        raise SystemExit(1)
    CHANNEL = right.makefile('rwb')
    server.serve_forever()
DASH_PY
    if [[ ! -s "$dir/key.env" ]]; then
        local secret
        secret=$(openssl rand -hex 32) || return 1
        (umask 077; printf 'XPRO_KEY=%s\n' "$secret" > "$dir/key.env") || return 1
    fi
    chown root:root "$dir/key.env" && chmod 600 "$dir/key.env" || return 1
    cat > /etc/systemd/system/xpro-dashboard.service <<'UNIT' || return 1
[Unit]
Description=xpro Fail2ban dashboard API
After=network.target fail2ban.service

[Service]
ExecStart=/usr/bin/python3 -IB /usr/local/lib/xpro-dashboard/api.py
EnvironmentFile=/usr/local/lib/xpro-dashboard/key.env
Restart=on-failure
RestartSec=2
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
RuntimeDirectory=xpro-dashboard
RuntimeDirectoryMode=0755
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictSUIDSGID=yes
RestrictAddressFamilies=AF_UNIX
CapabilityBoundingSet=CAP_CHOWN CAP_SETUID CAP_SETGID
TasksMax=24
SyslogIdentifier=xpro_security
UMask=0077

[Install]
WantedBy=multi-user.target
UNIT
    systemctl daemon-reload && systemctl enable xpro-dashboard.service &&
        systemctl restart xpro-dashboard.service || return 1
}

dash_localize() {
    sed -i -E "s/<html lang=\"(ru|en)\">/<html lang=\"$XLANG\">/" "$DASH_ROOT/index.html"
}

f2b_status() {
    if command -v fail2ban-client >/dev/null 2>&1 && fail2ban-client ping >/dev/null 2>&1; then
        say "  Fail2ban: ${ESC}[1;32mработает${ESC}[0m ($(fail2ban-client status 2>/dev/null | sed -nE 's/.*Jail list:[[:space:]]*//p'))" "  Fail2ban: ${ESC}[1;32mrunning${ESC}[0m ($(fail2ban-client status 2>/dev/null | sed -nE 's/.*Jail list:[[:space:]]*//p'))"
    elif command -v fail2ban-client >/dev/null 2>&1; then
        say "  Fail2ban: ${ESC}[1;33mустановлен, не запущен${ESC}[0m" "  Fail2ban: ${ESC}[1;33minstalled, not running${ESC}[0m"
    else
        say "  Fail2ban: ${ESC}[1;33mне установлен${ESC}[0m" "  Fail2ban: ${ESC}[1;33mnot installed${ESC}[0m"
    fi
    if [[ -n "$F2B_PATH" ]]; then
        local dash_login
        dash_login=$(cut -d: -f1 "$DASH_HTPASSWD" 2>/dev/null | head -1)
        say "  Дашборд:  ${ESC}[1;34mhttps://${MAIN_DOMAIN}/${F2B_PATH}/${ESC}[0m (логин: ${dash_login})" \
            "  Dashboard: ${ESC}[1;34mhttps://${MAIN_DOMAIN}/${F2B_PATH}/${ESC}[0m (login: ${dash_login})"
    else
        say "  Дашборд:  ${ESC}[1;33mне установлен${ESC}[0m" "  Dashboard: ${ESC}[1;33mnot installed${ESC}[0m"
    fi
}

# Дописывает актуальные доступы дашборда в файл сводки (его читает пункт меню [7])
summary_append_dash() {
    safe_summary || return 1
    {
        echo
        say "Дашборд Fail2ban — обновлено $(date '+%d.%m.%Y %H:%M')" "Fail2ban dashboard — updated $(date '+%d.%m.%Y %H:%M')"
        say "  Ссылка:  https://${MAIN_DOMAIN}/${F2B_PATH}/" "  Link:      https://${MAIN_DOMAIN}/${F2B_PATH}/"
        say "  Логин:   ${DASH_USER}" "  Login:     ${DASH_USER}"
    } | (umask 077; cat >> "$SUMMARY_FILE") || return 1
    chmod 600 "$SUMMARY_FILE"
}

f2b_dash_setup() {
    dash_ask_credentials
    f2b_install || msg_wrn "Fail2ban не настроен — дашборд будет без данных." "Fail2ban is not configured — the dashboard will have no data."
    if dash_install; then
        apply_nginx && save_state || return 1
        dash_selftest
        summary_append_dash
        echo
        say "  Дашборд: https://${MAIN_DOMAIN}/${F2B_PATH}/" "  Dashboard: https://${MAIN_DOMAIN}/${F2B_PATH}/"
        say "  Логин:   ${DASH_USER}" "  Login:     ${DASH_USER}"
        echo "$(L "  Пароль (сохраните сейчас): " "  Password (save it now): ")${DASH_PASS}"      # без echo -e: в пароле могут быть обратные слэши
    fi
    DASH_PASS=""
}

action_f2b() {
    # Без установленной панели доступен только сам Fail2ban (защита SSH);
    # дашборду нужен основной домен и Nginx от установки 3x-ui.
    if [[ $INSTALLED == y ]]; then require_install || return; fi
    local c
    while true; do
        echo
        say "${ESC}[1;32m── Fail2ban и дашборд ──${ESC}[0m" "${ESC}[1;32m── Fail2ban and dashboard ──${ESC}[0m"
        f2b_status
        echo
        say "  [1] Установить / обновить Fail2ban и дашборд" "  [1] Install / update Fail2ban and the dashboard"
        say "  [2] Сменить логин и пароль дашборда" "  [2] Change the dashboard login and password"
        say "  [3] Удалить дашборд (Fail2ban остаётся)" "  [3] Remove the dashboard (Fail2ban stays)"
        say "  [4] Удалить Fail2ban и дашборд" "  [4] Remove Fail2ban and the dashboard"
        say "  [5] Установить / обновить только Fail2ban (без дашборда)" "  [5] Install / update Fail2ban only (no dashboard)"
        say "  [0] Назад" "  [0] Back"
        read -rp "$(L "  Выберите пункт: " "  Choose an item: ")" c || input_closed
        if [[ $INSTALLED == n && "$c" =~ ^[123]$ ]]; then
            msg_wrn "Дашборду нужна установленная 3x-ui (пункт [1] главного меню)." "The dashboard requires an installed 3x-ui (item [1] of the main menu)."
            msg_inf "Сам Fail2ban можно поставить уже сейчас — пункт [5]." "Fail2ban itself can be installed right now — item [5]."
            continue
        fi
        case "$c" in
            1)  f2b_dash_setup ;;
            5)  f2b_install ;;
            2)  if [[ -z "$F2B_PATH" ]]; then msg_wrn "Дашборд не установлен." "The dashboard is not installed."; continue; fi
                dash_ask_credentials
                if dash_password_change; then
                    summary_append_dash
                    echo "$(L "  Логин: " "  Login: ")${DASH_USER}   $(L "Пароль (сохраните сейчас): " "Password (save it now): ")${DASH_PASS}"
                else
                    msg_wrn "Не удалось обновить файл паролей." "Failed to update the password file."
                fi
                DASH_PASS="" ;;
            3)  confirml "Удалить дашборд Fail2ban?" "Remove the Fail2ban dashboard?" n || continue
                dash_remove_files; apply_nginx && save_state
                msg_ok "Дашборд удалён." "Dashboard removed." ;;
            4)  confirml "Удалить Fail2ban вместе с дашбордом?" "Remove Fail2ban together with the dashboard?" n || continue
                if [[ $INSTALLED == y ]]; then dash_remove_files; apply_nginx && save_state; fi
                systemctl stop fail2ban 2>/dev/null
                apt-get purge -y fail2ban >/dev/null 2>&1
                rm -rf /etc/fail2ban
                msg_ok "Fail2ban и дашборд удалены." "Fail2ban and the dashboard removed." ;;
            0)  return ;;
            *)  msg_wrn "Нет такого пункта." "No such item." ;;
        esac
    done
}

###############################################################################
# [1] УСТАНОВКА С НУЛЯ
###############################################################################
check_os() {
    local id ver
    id=$(. /etc/os-release 2>/dev/null; echo "${ID:-}")
    ver=$(. /etc/os-release 2>/dev/null; echo "${VERSION_ID:-}")
    # Поддерживаются системы с apt и свежей glibc (её требует бинарник 3x-ui)
    case "${id}:${ver}" in
        debian:12|debian:13)                      return 0 ;;
        ubuntu:22.04|ubuntu:24.04|ubuntu:26.04)   return 0 ;;
    esac
    msg_wrn "Скрипт рассчитан на Debian 12/13 и Ubuntu 22.04/24.04/26.04, обнаружено: ${id} ${ver}." "The script is designed for Debian 12/13 and Ubuntu 22.04/24.04/26.04, detected: ${id} ${ver}."
    confirml "Продолжить на свой риск?" "Continue at your own risk?" n || return 1
}

collect_install_settings() {
    echo; msg_inf "── Проект ──" "── Project ──"
    # Необязательно: пустое значение оставляет имя подписки по умолчанию
    askl PROJECT_NAME "Название вашего VPN-проекта, видно клиентам в приложении (Enter — пропустить)" "Name of your VPN project, shown to clients in the app (Enter — skip)"

    echo; msg_inf "── Панель 3x-ui ──" "── 3x-ui panel ──"
    while true; do
        askl PANEL_USER "Логин панели" "Panel login"
        [[ "$PANEL_USER" =~ ^[A-Za-z0-9_.-]{3,}$ ]] && break
        msg_wrn "Логин: минимум 3 символа, латиница/цифры/._-" "Login: at least 3 characters, Latin letters/digits/._-"
    done
    while true; do
        read -rsp "$(L "Пароль панели (Enter = сгенерировать): " "Panel password (Enter = generate): ")" PANEL_PASS || input_closed; echo
        if [[ -z "$PANEL_PASS" ]]; then
            PANEL_PASS=$(gen_random_string 20); break
        fi
        local again
        read -rsp "$(L "Повторите пароль: " "Repeat the password: ")" again || input_closed; echo
        [[ "$PANEL_PASS" == "$again" ]] && break
        msg_wrn "Пароли не совпадают." "Passwords do not match."
    done

    echo; msg_inf "── Домены (A-записи должны указывать на этот сервер) ──" "── Domains (A records must point to this server) ──"
    ask_domain MAIN_DOMAIN "$(L "Основной домен (панель, подписка, сайт-заглушка)" "Main domain (panel, subscription, decoy site)")"
    while true; do
        ask_domain REALITY_DOMAIN "$(L "Резервный домен (SNI/target для Reality)" "Reserve domain (SNI/target for Reality)")"
        [[ "$REALITY_DOMAIN" != "$MAIN_DOMAIN" ]] && break
        msg_wrn "Домены должны различаться." "The domains must be different."
    done

    # Внутренние порты и секретные пути: наружу видны только https://домен/путь/
    # Старая база (если есть) будет удалена, поэтому её порты и SNI занятыми не считаем
    USED_PORTS=(22 80 443 "$WWW_PORT" "$TARGET_PORT" "$DASH_PORT" 63035 "$FB_H1_PORT" "$FB_H2_PORT"); USED_SNI=()
    PORT80_MODE="open"
    F2B_PATH=""; GEOIP_ENABLED="n"; ADMIN_MODE=standard
    PANEL_PORT=$(gen_free_port); USED_PORTS+=("$PANEL_PORT")
    SUB_PORT=$(gen_free_port);   USED_PORTS+=("$SUB_PORT")
    PANEL_PATH=$(gen_random_string 14)
    SUB_PATH=$(gen_random_string 12)
    JSON_PATH=$(gen_random_string 12)

    echo; msg_inf "── Подключения (inbounds) ──" "── Connections (inbounds) ──"
    collect_inbounds_loop

    echo; msg_inf "── Защита ──" "── Protection ──"
    ask_port80_mode
    # Fail2ban можно поставить с дашбордом, без него или не ставить вовсе
    local f2b_choice
    INSTALL_F2B=n; INSTALL_DASH=n
    echo "  Fail2ban:"
    say "    1) Установить Fail2ban и веб-дашборд статистики" "    1) Install Fail2ban and the statistics web dashboard"
    say "    2) Установить только Fail2ban (без дашборда)" "    2) Install Fail2ban only (no dashboard)"
    say "    3) Не устанавливать" "    3) Do not install"
    while true; do
        askl f2b_choice "  Выбор" "  Choice" "1"
        [[ "$f2b_choice" =~ ^[123]$ ]] && break
        msg_wrn "Введите 1, 2 или 3." "Enter 1, 2 or 3."
    done
    case "$f2b_choice" in
        1) INSTALL_F2B=y; INSTALL_DASH=y; dash_ask_credentials ;;
        2) INSTALL_F2B=y ;;
    esac

    INSTALL_GEOIP=n
    if confirml "Включить защиту GeoIP для админ-панелей?" "Enable GeoIP protection for the admin panels?" n; then
        INSTALL_GEOIP=y
        msg_wrn "Панель и дашборд будут открываться только из ${GEOIP_ALLOW_COUNTRY} и с адресов whitelist." "The panel and dashboard will open only from ${GEOIP_ALLOW_COUNTRY} and whitelisted addresses."
        msg_wrn "VPN-подключения и подписки это не затрагивает — они доступны из любой страны." "VPN connections and subscriptions are not affected — they are reachable from any country."
        whitelist_ask
    fi
}

install_packages() {
    msg_inf "Установка пакетов..." "Installing packages..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y || die "apt-get update не выполнен" "apt-get update failed"
    apt-get install -y curl wget tar jq sqlite3 openssl ca-certificates tzdata ufw \
        nginx-full libnginx-mod-stream certbot psmisc iproute2 \
        || die "Не удалось установить пакеты" "Failed to install packages"
}

get_server_ip() {
    IP4=$(ip route get 8.8.8.8 2>/dev/null | grep -Po 'src \K\S+')
    [[ "$IP4" =~ ^[0-9.]+$ ]] || IP4=$(curl -4fsS --max-time 10 https://ipv4.icanhazip.com | tr -d '[:space:]')
}

check_dns() {
    local d a bad=n
    for d in "$@"; do
        a=$(getent ahostsv4 "$d" 2>/dev/null | awk 'NR==1{print $1}')
        if [[ "$a" != "$IP4" ]]; then
            msg_wrn "$d → ${a:-не резолвится}, ожидался $IP4" "$d → ${a:-does not resolve}, expected $IP4"
            bad=y
        fi
    done
    if [[ $bad == y ]]; then
        confirml "DNS не совпадает с IP сервера (за NAT это нормально). Продолжить?" "DNS does not match the server IP (this is normal behind NAT). Continue?" n || die "Отменено." "Cancelled."
    fi
}

# UFW: только SSH, 80, 443. Панель, подписка и inbounds — на loopback за nginx.
# Старые правила сбрасываются (ufw сам делает их бэкап в /etc/ufw).
ssh_access_ports() {
    local listeners sessions ports address port extra configured
    listeners=$(ss -H -ltnp) || return 1
    sessions=$(ss -H -tnp state established) || return 1
    # ss -ltnp: state, queues, local. С фильтром state столбца state нет.
    ports=$(awk '/"sshd(-session|-auth)?"/ {p=$4; sub(/^.*:/,"",p); print p}' <<< "$listeners"
        awk '/"sshd(-session|-auth)?"/ {p=($1 ~ /^[0-9]+$/ ? $3 : $4); sub(/^.*:/,"",p); print p}' <<< "$sessions")
    if [[ -n ${SSH_CONNECTION:-} ]]; then
        read -r _ _ address port extra <<< "$SSH_CONNECTION"
        [[ -z "$extra" && "$port" =~ ^[1-9][0-9]{0,4}$ ]] && (( port <= 65535 )) || return 1
        # Этот установщик ниже отключает IPv6 на хосте.
        [[ "$address" != *:* || "$address" == ::ffff:*.* ]] || return 1
        ports+=$'\n'"$port"
    fi
    local unit_sockets
    unit_sockets=$(systemctl show -p Listen --value ssh.socket sshd.socket 2>/dev/null) || :
    configured=$(sshd -T 2>/dev/null | awk '$1=="port"{print $2}') || :
    # Для socket activation важен реальный слушатель, включая сокеты PID 1.
    while read -r port; do
        [[ "$port" =~ ^[1-9][0-9]{0,4}$ ]] || continue
        if awk -v p="$port" '$4 ~ (":" p "$"){ok=1} END{exit !ok}' <<< "$listeners"; then ports+=$'\n'"$port"; fi
    done < <(sed -nE 's/^.*:([0-9]+) \(Stream\)$/\1/p' <<< "$unit_sockets")
    [[ "$ports" =~ [0-9] ]] || return 1
    printf '%s\n' "$ports" "$configured" | awk '/^[1-9][0-9]*$/ && $1<=65535 && !seen[$1]++'
}

setup_firewall() {
    msg_inf "Настройка UFW..." "Configuring UFW..."
    local ssh_ports p
    ssh_ports=$(ssh_access_ports) || die "Порт SSH не подтверждён. UFW не изменён." "Cannot confirm SSH port. UFW unchanged."

    # Только IPv4: ufw не создаёт правила (v6) и блокирует весь входящий IPv6
    sed -i -E 's/^IPV6=.*/IPV6=no/' /etc/default/ufw

    ufw --force reset >/dev/null
    ufw default deny incoming  >/dev/null
    ufw default allow outgoing >/dev/null
    for p in $ssh_ports; do
        ufw allow "${p}/tcp" >/dev/null || die "UFW: ошибка разрешения SSH $p." "UFW failed to allow SSH $p."
        [[ "$p" != "22" ]] && msg_wrn "SSH слушает нестандартный порт ${p} — он оставлен открытым." "SSH listens on a non-standard port ${p} — it is left open."
    done
    [[ $PORT80_MODE != closed ]] && ufw allow 80/tcp >/dev/null
    ufw allow 443/tcp >/dev/null
    ufw --force enable >/dev/null || die "Не удалось включить UFW." "Failed to enable UFW."
    if [[ $PORT80_MODE == closed ]]; then
        msg_ok "UFW: добавлены правила для SSH(${ssh_ports//$'\n'/,}) и 443; порт 80 закрыт." "UFW: added rules for SSH(${ssh_ports//$'\n'/,}) and 443; port 80 is closed."
    else
        msg_ok "UFW: добавлены правила для SSH(${ssh_ports//$'\n'/,}), 80, 443." "UFW: added rules for SSH(${ssh_ports//$'\n'/,}), 80 and 443."
    fi
}

_arch() {
    case "$(uname -m)" in
        x86_64|x64|amd64)        echo 'amd64' ;;
        i*86|x86)                echo '386'   ;;
        armv8*|arm64|aarch64)    echo 'arm64' ;;
        armv7*|arm)              echo 'armv7' ;;
        armv6*)                  echo 'armv6' ;;
        armv5*)                  echo 'armv5' ;;
        s390x)                   echo 's390x' ;;
        *) die "Неподдерживаемая архитектура CPU: $(uname -m)" "Unsupported CPU architecture: $(uname -m)" ;;
    esac
}

# ─── Загрузка архива 3x-ui ───────────────────────────────────────────────────
# Прямая загрузка с GitHub у части хостингов идёт со скоростью в десятки КБ/с. Поэтому:
#   1) сначала GitHub; если скорость 20 секунд подряд ниже порога — попытка прерывается;
#   2) затем зеркала. Файл с зеркала принимается ТОЛЬКО если его SHA-256 совпал с суммой,
#      которую отдал сам GitHub (api.github.com): зеркало не может подсунуть другой архив;
#   3) в конце — снова GitHub, уже без порога скорости (медленно, но надёжно).
# Недокачанный файл не выбрасывается: следующая попытка продолжает с того же места.
XPRO_MIRRORS="${XPRO_MIRRORS:-}"
XPRO_MIN_SPEED="${XPRO_MIN_SPEED:-153600}"      # байт/с; ниже этого источник считается слишком медленным

# fetch_progress URL ФАЙЛ [МИН_СКОРОСТЬ] — загрузка с докачкой и шкалой (проценты видны всё время)
fetch_progress() {
    local url="$1" out="$2" speed="$3" rc status
    local args=(--proto '=https' --proto-redir '=https' -fL --connect-timeout 10 --max-time 300 --progress-bar)
    (( speed == 0 )) || args+=(--speed-limit "$speed" --speed-time 20)
    if [[ -s "$out" ]]; then
        rc=0
        status=$(curl "${args[@]}" -C - -w '%{http_code}' -o "$out" "$url") || rc=$?
        if [[ "$status" == 206 ]]; then return "$rc"; fi
        if [[ "$status" != 200 && "$status" != 416 && $rc != 33 ]]; then return 1; fi
        : > "$out" || return 1
    fi
    curl "${args[@]}" -o "$out" "$url"
}

# xui_archive_ok ФАЙЛ SHA256 — целый ли архив (по контрольной сумме, а без неё — по структуре)
xui_archive_ok() {
    local sum
    [[ "$2" =~ ^[0-9a-f]{64}$ && -f "$1" && ! -L "$1" ]] || return 1
    sum=$(sha256sum -- "$1") && [[ "${sum%% *}" == "$2" ]]
}

# download_xui ТЕГ АРХИТЕКТУРА ФАЙЛ SHA256 РАЗМЕР
download_xui() (
    local tag="$1" arch="$2" out="$3" sha="$4" size="$5" part src speed
    local url="https://github.com/MHSanaei/3x-ui/releases/download/$tag/x-ui-linux-$arch.tar.gz"
    [[ "$sha" =~ ^[0-9a-f]{64}$ && "$size" =~ ^[1-9][0-9]*$ ]] || return 1
    [[ "$XPRO_MIN_SPEED" =~ ^(0|[1-9][0-9]{0,8})$ ]] || return 1
    umask 077
    local work
    work=$(mktemp -d -- "$(dirname "$out")/.download.XXXXXXXX") || return 1
    trap 'rm -rf -- "$work"' EXIT
    part="$work/archive.part"
    local sources=("$url") mirrors=()
    read -r -a mirrors <<< "$XPRO_MIRRORS"
    for src in "${mirrors[@]}"; do
        [[ "$src" == https://* ]] && sources+=("${src%/}/$url")
    done
    sources+=("$url")
    local i have resumed
    for i in "${!sources[@]}"; do
        speed="$XPRO_MIN_SPEED"
        (( i + 1 == ${#sources[@]} )) && speed=0
        msg_inf "Источник $((i+1))/${#sources[@]}." "Source $((i+1))/${#sources[@]}."
        resumed=n; [[ -s "$part" ]] && resumed=y
        fetch_progress "${sources[i]}" "$part" "$speed" || :
        have=$(stat -c %s -- "$part" 2>/dev/null) || continue
        if [[ "$have" == "$size" ]] && xui_archive_ok "$part" "$sha"; then
            mv -fT -- "$part" "$out" || return 1
            return 0
        fi
        if (( have >= size )); then
            rm -f -- "$part" || return 1
            if [[ "$resumed" == y ]]; then
                fetch_progress "${sources[i]}" "$part" "$speed" || :
                if xui_archive_ok "$part" "$sha"; then mv -fT -- "$part" "$out"; return $?; fi
                rm -f -- "$part" || return 1
            fi
        fi
    done
    msg_wrn "Проверенный архив 3x-ui не получен." "No verified 3x-ui archive received."
    return 1
)

# Загружаем в приватный каталог до остановки рабочей панели.
prepare_panel() {
    local stage="$1" arch tag meta digest size asset
    arch=$(_arch) || return 1
    if [[ -n ${XPRO_3XUI_TAG:-} || -n ${XPRO_3XUI_SHA256:-} || -n ${XPRO_3XUI_SIZE:-} ]]; then
        tag=${XPRO_3XUI_TAG:-}; digest="sha256:${XPRO_3XUI_SHA256:-}"; size=${XPRO_3XUI_SIZE:-}
        [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ && "$size" =~ ^[1-9][0-9]{0,11}$ ]] || return 1
    else
        meta=$(curl --proto '=https' --proto-redir '=https' -fsSL --connect-timeout 8 --max-time 30 \
            https://api.github.com/repos/MHSanaei/3x-ui/releases/latest) || return 1
        tag=$(jq -er '.tag_name' <<< "$meta") || return 1
        asset=$(jq -ce --arg name "x-ui-linux-$arch.tar.gz" \
            '[.assets[] | select(.name == $name)] | select(length == 1) | .[0]' <<< "$meta") || return 1
        digest=$(jq -er '.digest | select(type=="string" and test("^sha256:[0-9a-f]{64}$"))' <<< "$asset") ||
            { msg_wrn "GitHub не вернул SHA-256." "GitHub did not return SHA-256."; return 1; }
        size=$(jq -er '.size | select(type=="number" and . > 0 and . == floor)' <<< "$asset") || return 1
    fi
    [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9.-]+)?$ ]] || return 1
    download_xui "$tag" "$arch" "$stage/archive" "${digest#sha256:}" "$size" || return 1
    python3 - "$stage/archive" <<'ARCHIVE' || return 1
import sys, tarfile
from pathlib import PurePosixPath
with tarfile.open(sys.argv[1], 'r:gz') as archive:
    for entry in archive:
        parts = PurePosixPath(entry.name).parts
        if not parts or parts[0] != 'x-ui' or '..' in parts or not (entry.isdir() or entry.isfile()):
            raise SystemExit('Unexpected 3x-ui archive member')
ARCHIVE
    tar --no-same-owner --no-same-permissions -xzf "$stage/archive" -C "$stage" || return 1
    rm -f -- "$stage/archive"
    local tree="$stage/x-ui" unit=x-ui.service
    [[ -f "$tree/x-ui.service.debian" ]] && unit=x-ui.service.debian
    [[ -s "$tree/$unit" && -f "$tree/x-ui" ]] || return 1
    chmod +x "$tree/x-ui" "$tree"/bin/xray-linux-* || return 1
    if [[ "$arch" =~ ^armv[567]$ && -f "$tree/bin/xray-linux-$arch" ]]; then
        mv "$tree/bin/xray-linux-$arch" "$tree/bin/xray-linux-arm" || return 1
    fi
    "$tree/x-ui" -v >/dev/null || return 1
    cp "$tree/$unit" "$stage/unit" || return 1
    if ! curl --proto '=https' --proto-redir '=https' -fsSL --max-time 30 -o "$stage/menu" \
        "https://raw.githubusercontent.com/MHSanaei/3x-ui/$tag/x-ui.sh" || ! bash -n "$stage/menu"; then
        rm -f "$stage/menu"
        msg_wrn "Штатное меню не обновлено." "Stock menu was not updated."
    fi
}

install_panel() {
    local stage="$1"
    if [[ -e "$XUI_DIR" ]]; then
        if [[ ${keep_panel_files:-n} == y ]]; then
            cp -an -- "$XUI_DIR/." "$stage/x-ui/" || return 1
        fi
        mv -T "$XUI_DIR" "$stage/previous" || return 1
    fi
    mv -T "$stage/x-ui" "$XUI_DIR" || return 1
    install -m 644 "$stage/unit" /etc/systemd/system/x-ui.service || return 1
    if [[ -s "$stage/menu" ]]; then
        local staged_menu
        staged_menu=$(mktemp /usr/bin/.x-ui.XXXXXXXX) || return 1
        install -m 755 "$stage/menu" "$staged_menu" && mv -fT "$staged_menu" /usr/bin/x-ui ||
            { rm -f "$staged_menu"; return 1; }
    fi
    systemctl daemon-reload && systemctl enable x-ui
}

backup_db() {
    local dest="$1"
    local tmp
    tmp=$(mktemp "${dest}.XXXXXXXX") || return 1
    # A backup can inherit WAL mode. Normalize the private copy before checking
    # or moving it so it is self-contained and leaves no WAL/SHM sidecars.
    if sqlite3 -readonly -bail -cmd '.timeout 10000' "$XUIDB" ".backup '$tmp'" &&
       [[ "$(sqlite3 -bail "$tmp" 'PRAGMA journal_mode=DELETE; PRAGMA integrity_check;')" == $'delete\nok' ]] &&
       mv -fT -- "$tmp" "$dest"; then return 0; fi
    rm -f -- "$tmp" "$tmp-wal" "$tmp-shm" "$tmp-journal"
    return 1
}

# Вызывается в подоболочке. Снимок хранится до подтверждения операции.
begin_change() {
    local mode="$1" path
    change_dir=$(mktemp -d /root/xpro-change.XXXXXXXX) || return 1
    # Until the snapshot is complete no configuration has been changed.
    trap 'rm -rf -- "$change_dir"; if [[ -n ${release_stage:-} ]]; then rm -rf -- "$release_stage"; fi' EXIT
    chmod 700 "$change_dir" || return 1
    change_paths=(/etc/nginx "$STATE_DIR" "$NGINX_RUNTIME_UNIT")
    if [[ "$mode" == release ]]; then
        change_paths+=(/etc/systemd/system/x-ui.service /usr/bin/x-ui)

    fi
    was_panel=n; was_nginx=n; was_enabled=n
    systemctl is-active --quiet x-ui && was_panel=y
    systemctl is-enabled --quiet x-ui 2>/dev/null && was_enabled=y
    systemctl is-active --quiet nginx && was_nginx=y
    if [[ ! -d /etc/x-ui ]]; then touch "$change_dir/no-data" || return 1; fi
    mkdir "$change_dir/files" || return 1
    for path in "${change_paths[@]}"; do
        if [[ -e "$path" || -L "$path" ]]; then
            mkdir -p -- "$change_dir/files$(dirname "$path")" &&
                cp -a -- "$path" "$change_dir/files$path" || return 1
        fi
    done
    if [[ -f "$XUIDB" ]]; then backup_db "$change_dir/db" || return 1; fi
    msg_inf "Создан временный снимок конфигурации для отката: $change_dir (не образ VPS)." \
            "Temporary configuration snapshot for rollback: $change_dir (not a VPS image)."
    trap 'finish_change $?' EXIT
    trap 'exit 130' INT
    trap 'exit 129' HUP
    trap 'exit 143' TERM
}

finish_change() {
    local rc="$1" path
    trap - EXIT
    if (( rc != 0 )); then
        trap '' INT TERM HUP
        trap 'msg_wrn "Откат не завершён. Сохранены файлы: $change_dir ${release_stage:-}" "Rollback incomplete. Files retained: $change_dir ${release_stage:-}"' EXIT
        msg_wrn "Восстановление из $change_dir" "Restoring from $change_dir"
        if systemctl is-active --quiet x-ui; then systemctl stop x-ui || exit 1; fi
        if [[ -n "${release_stage:-}" && -d "$release_stage/previous" ]]; then
            if [[ -e "$XUI_DIR" ]]; then mv "$XUI_DIR" "$release_stage/rejected" || exit 1; fi
            mv "$release_stage/previous" "$XUI_DIR" || exit 1
        elif [[ -n "${release_stage:-}" && ! -d "$release_stage/x-ui" && -d "$XUI_DIR" ]]; then
            mv "$XUI_DIR" "$release_stage/rejected" || exit 1
        fi
        mkdir "$change_dir/rejected" || exit 1
        for path in "${change_paths[@]}"; do
            if [[ -e "$path" || -L "$path" ]]; then
                mkdir -p "$change_dir/rejected$(dirname "$path")" || exit 1
                mv -- "$path" "$change_dir/rejected$path" || exit 1
            fi
            if [[ -e "$change_dir/files$path" || -L "$change_dir/files$path" ]]; then
                cp -a -- "$change_dir/files$path" "$path" || exit 1
            fi
        done
        if [[ -d "$change_dir/old-data" ]]; then
            if [[ -d /etc/x-ui ]]; then mv /etc/x-ui "$change_dir/new-data" || exit 1; fi
            mv "$change_dir/old-data" /etc/x-ui || exit 1
        elif [[ -f "$change_dir/no-data" && -d /etc/x-ui ]]; then
            mv /etc/x-ui "$change_dir/new-data" || exit 1
        fi
        if [[ -f "$change_dir/db" ]]; then
            sqlite3 -bail "$XUIDB" ".restore '$change_dir/db'" || exit 1
        fi
        systemctl daemon-reload || exit 1
        if [[ -n "${release_stage:-}" ]]; then
            if [[ $was_enabled == y ]]; then systemctl enable x-ui || exit 1
            elif systemctl is-enabled --quiet x-ui 2>/dev/null; then systemctl disable x-ui || exit 1; fi
        fi
        if [[ $was_nginx == y ]]; then nginx -t && systemctl reload-or-restart nginx || exit 1
        elif systemctl is-active --quiet nginx; then systemctl stop nginx || exit 1; fi
        if [[ $was_panel == y ]]; then systemctl start x-ui || exit 1; fi
        trap - EXIT
        msg_inf "Откат конфигурации завершён." "Configuration rollback completed."
        if [[ -n ${release_stage:-} ]]; then rm -rf -- "$release_stage"; fi
        rm -rf -- "$change_dir"
        exit "$rc"
    fi
    if [[ ${hc_failed:-0} != 0 ]]; then
        msg_wrn "Проверка не завершена успешно. Сохранены: $change_dir ${release_stage:-}" \
                "Health checks failed. Retained: $change_dir ${release_stage:-}"
        exit 0
    fi
    if [[ -n ${release_stage:-} ]]; then rm -rf -- "$release_stage"; fi
    if ! cleanup_change_snapshot; then
        msg_wrn "Временный снимок сохранён: $change_dir. Проверьте содержимое и права." \
                "Temporary snapshot retained: $change_dir. Check its contents and permissions."
    fi
    exit 0
}

cleanup_change_snapshot() (
    local prefix=/root/xpro-change. suffix entry
    suffix=${change_dir#"$prefix"}
    [[ $change_dir == "$prefix"* && $suffix =~ ^[[:alnum:]]{8}$ &&
       -d $change_dir && ! -L $change_dir &&
       "$(realpath -e -- "$change_dir")" == "$change_dir" &&
       "$(stat -c '%u:%a' -- "$change_dir")" == 0:700 ]] || return 1

    shopt -s dotglob nullglob
    for entry in "$change_dir"/*; do
        [[ ! -L $entry ]] || return 1
        case ${entry##*/} in
            files|old-data) [[ -d $entry ]] || return 1 ;;
            db|no-data) [[ -f $entry ]] || return 1 ;;
            *) return 1 ;;
        esac
    done

    if [[ ! -d $change_dir/old-data && -f $change_dir/db ]]; then
        retain_change_db "$change_dir/db" || return 1
    fi
    rm -rf --one-file-system -- "$change_dir/files" &&
        rm -f -- "$change_dir/no-data" || return 1
    if [[ -d $change_dir/old-data ]]; then
        msg_inf "Данные прежней установки сохранены: $change_dir" "Previous installation data retained: $change_dir"
    else
        rmdir -- "$change_dir"
    fi
)

retain_change_db() {
    local dest=/root/.xpro-rollback
    if [[ ! -e "$dest" ]]; then
        mkdir -m 700 "$dest" && touch "$dest/.managed-by-xpro" || return 1
    fi
    [[ -d "$dest" && ! -L "$dest" && -f "$dest/.managed-by-xpro" &&
       ! -L "$dest/last.sqlite" && "$(stat -c '%u:%a' "$dest")" == 0:700 ]] || return 1
    chmod 600 "$1" && mv -fT -- "$1" "$dest/last.sqlite"
}

stage_release() {
    release_stage=$(mktemp -d /usr/local/.xpro-release.XXXXXXXX) || return 1
    trap 'rm -rf -- "$release_stage"' EXIT
    if ! prepare_panel "$release_stage"; then
        rm -rf -- "$release_stage"
        msg_wrn "Подготовка релиза не удалась." "Release preparation failed."
        return 1
    fi
}

# set_setting KEY VALUE — запись в таблицу settings (key/value)
set_setting() {
    local sql="" key value
    while (( $# >= 2 )); do
        key=$(sq "$1"); value=$(sq "$2"); shift 2
        sql+="DELETE FROM settings WHERE key='$key'; INSERT INTO settings (key,value) VALUES ('$key','$value');"
    done
    (( $# == 0 )) && db_tx "$sql" || die "Ошибка записи настроек." "Failed to write settings."
}

configure_panel() {
    msg_inf "Настройка панели..." "Configuring the panel..."
    # Логин/пароль/порт/путь пишем штатным CLI: он создаёт БД и хеширует пароль так,
    # как этого ждёт текущая версия панели. Прямой INSERT пароля в users сломал бы вход.
    "$XUI_DIR/x-ui" setting -username "$PANEL_USER" -password "$PANEL_PASS" \
        -port "$PANEL_PORT" -webBasePath "$PANEL_PATH" >/dev/null \
        || die "x-ui setting завершился с ошибкой" "x-ui setting failed"
    "$XUI_DIR/x-ui" migrate || die "Ошибка миграции БД" "Database migration failed"
    [[ -f "$XUIDB" ]] || die "База $XUIDB не создана." "Database $XUIDB was not created."

    # Панель — только loopback, без собственного TLS: HTTPS и чистый URL даёт nginx
    set_setting webListen "127.0.0.1" webDomain "" webCertFile "" webKeyFile "" \
        subEnable true subListen "127.0.0.1" subPort "$SUB_PORT" subDomain "" subCertFile "" subKeyFile "" \
        subPath "/$SUB_PATH/" subURI "https://$MAIN_DOMAIN/$SUB_PATH/" subJsonEnable true \
        subJsonPath "/$JSON_PATH/" subJsonURI "https://$MAIN_DOMAIN/$JSON_PATH/" \
        subTitle "$PROJECT_NAME" remarkTemplate '{{INBOUND}}'
}

tune_system() {
    cat > /etc/sysctl.d/99-xpro.conf <<'EOF'
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr

# Сервер работает только по IPv4: IPv6 полностью отключён на уровне ядра
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
net.ipv6.conf.lo.disable_ipv6 = 1
EOF
    sysctl --system >/dev/null 2>&1 || true
}

restart_xui() {
    systemctl restart x-ui || die "x-ui не запустился: journalctl -u x-ui -n 50" "x-ui did not start: journalctl -u x-ui -n 50"
    # «active» в systemd появляется раньше, чем панель начинает принимать соединения.
    # Ждём, пока она реально откроет свой порт (до 30 с), иначе Nginx первые секунды отвечает 502.
    local i port="${PANEL_PORT:-}"
    for i in $(seq 1 30); do
        if systemctl is-active --quiet x-ui && { [[ -z "$port" ]] || port_is_listening "$port"; }; then
            msg_ok "x-ui перезапущен." "x-ui restarted."; return 0
        fi
        sleep 1
    done
    die "Панель не готова: journalctl -u x-ui -n 50" "Panel not ready: journalctl -u x-ui -n 50"
}

# ─── Проверка доступности (healthcheck) ──────────────────────────────────────
# Проверяется вся цепочка, а не только «служба запущена»: сначала сама панель на 127.0.0.1,
# затем тот же адрес через Nginx на 443 — так видно, на каком звене обрыв.
# Запросы идут с самого сервера, поэтому фаервол хостинга и DNS у клиента проверяются отдельно.
HC_CODE=""

# http_code URL [аргументы curl] → код ответа; 000 — соединения нет
http_code() {
    local u="$1" c; shift
    c=$(curl -q --noproxy '*' -s -o /dev/null -w '%{http_code}' --max-time 6 "$@" "$u" 2>/dev/null)
    echo "${c:-000}"
}

# wait_http URL СЕКУНДЫ ШАБЛОН_КОДОВ [аргументы curl] — ждёт нужный код ответа; последний код в HC_CODE
wait_http() {
    local url="$1" t="$2" re="$3" i; shift 3
    for (( i = 0; i < t; i += 2 )); do
        HC_CODE=$(http_code "$url" "$@")
        [[ "$HC_CODE" =~ $re ]] && return 0
        sleep 2
    done
    return 1
}

hc_ok()   { printf '%s\n' "  ${ESC}[1;32m✔${ESC}[0m $(L "$@")"; }
hc_fail() { printf '%s\n' "  ${ESC}[1;31m✘${ESC}[0m $(L "$@")"; }

healthcheck() {
    local bad=0 ok_re='^(200|30[1278])$' front=(-k --resolve "${MAIN_DOMAIN}:443:127.0.0.1") a ip
    local admin_front=("${front[@]}")
    if [[ "$ADMIN_MODE" == local ]]; then admin_front=(--unix-socket /run/xpro-nginx/ssh/admin.sock); fi
    section "Проверка доступности" "Availability check"

    # 1. Панель: сама по себе, затем через Nginx
    if wait_http "http://127.0.0.1:${PANEL_PORT}/${PANEL_PATH}/" 60 "$ok_re"; then
        hc_ok "Панель 3x-ui отвечает (127.0.0.1:${PANEL_PORT})" "The 3x-ui panel responds (127.0.0.1:${PANEL_PORT})"
        if [[ "$ADMIN_MODE" == whitelist ]]; then
            msg_inf "Whitelist: проверьте панель с доверенного адреса." "Whitelist: verify panel from a trusted address."
        elif wait_http "https://${MAIN_DOMAIN}/${PANEL_PATH}/" 20 "$ok_re" "${admin_front[@]}"; then
            hc_ok "Панель открывается через Nginx" "The panel opens through Nginx"
        else
            bad=1
            hc_fail "Панель работает, но через Nginx не открывается (код ${HC_CODE})" \
                    "The panel works but does not open through Nginx (code ${HC_CODE})"
            case "$HC_CODE" in
                000) say "      Nginx не принимает соединения на 443: systemctl status nginx" \
                         "      Nginx does not accept connections on 443: systemctl status nginx" ;;
                404) say "      В конфиге Nginx нет адреса панели — пересоберите его: Настройки → Сменить секретные пути" \
                         "      The panel path is missing in the Nginx config — rebuild it: Settings → Change secret paths" ;;
                *)   say "      Подробности: tail -n 20 /var/log/nginx/error.log" "      Details: tail -n 20 /var/log/nginx/error.log" ;;
            esac
        fi
    else
        bad=1
        hc_fail "Панель 3x-ui не отвечает на 127.0.0.1:${PANEL_PORT} (код ${HC_CODE})" \
                "The 3x-ui panel does not respond on 127.0.0.1:${PANEL_PORT} (code ${HC_CODE})"
        say "      Проверьте журнал панели локально: sudo journalctl -u x-ui -n 8 --no-pager" \
            "      Inspect the panel journal locally: sudo journalctl -u x-ui -n 8 --no-pager"
    fi

    # 2. Дашборд Fail2ban
    if [[ -n "$F2B_PATH" ]]; then
        if [[ "$ADMIN_MODE" == whitelist ]]; then
            msg_inf "Whitelist: проверьте дашборд с доверенного IP." "Whitelist: verify dashboard from a trusted IP."
        elif wait_http "https://${MAIN_DOMAIN}/${F2B_PATH}/" 20 '^200$' "${admin_front[@]}"; then
            hc_ok "Дашборд Fail2ban открывается через Nginx" "The Fail2ban dashboard opens through Nginx"
        else
            bad=1
            hc_fail "Дашборд Fail2ban не открывается (код ${HC_CODE})" "The Fail2ban dashboard does not open (code ${HC_CODE})"
            if [[ "$(http_code http://localhost/ --unix-socket "$DASH_SOCKET")" == 200 ]]; then
                say "      Сам дашборд работает — дело в Nginx: tail -n 20 /var/log/nginx/error.log" \
                    "      The dashboard itself works — the problem is in Nginx: tail -n 20 /var/log/nginx/error.log"
            else
                say "      Внутренний сервер дашборда не отвечает: nginx -t; ls ${DASH_NGINX_CONF}" \
                    "      The dashboard's internal server does not respond: nginx -t; ls ${DASH_NGINX_CONF}"
            fi
        fi
    fi

    # 3. Подписка: без id клиента она отвечает ошибкой 4xx — важно, что отвечает вообще
    if wait_http "https://${MAIN_DOMAIN}/${SUB_PATH}/" 10 '^[234][0-9][0-9]$' "${front[@]}"; then
        hc_ok "Сервис подписки отвечает" "The subscription service responds"
    else
        bad=1
        hc_fail "Сервис подписки не отвечает (код ${HC_CODE})" "The subscription service does not respond (code ${HC_CODE})"
    fi

    # 4. То, что с сервера проверить нельзя, но что чаще всего и мешает открыть ссылку снаружи
    a=$(getent ahostsv4 "$MAIN_DOMAIN" 2>/dev/null | awk 'NR==1{print $1}')
    if [[ -z "$a" ]]; then
        bad=1; hc_fail "Домен ${MAIN_DOMAIN} не резолвится — ссылки снаружи не откроются" \
                       "Domain ${MAIN_DOMAIN} does not resolve — the links will not open from outside"
    elif ! server_ips | grep -qxF "$a"; then
        say "  ${ESC}[1;33m!${ESC}[0m ${MAIN_DOMAIN} указывает на ${a}, а не на адрес этого сервера (за NAT это нормально)" \
            "  ${ESC}[1;33m!${ESC}[0m ${MAIN_DOMAIN} points to ${a}, not to this server's address (normal behind NAT)"
    fi
    if [[ $GEOIP_ENABLED == y ]]; then
        ip=$(admin_ip)
        if [[ -n "$ip" ]] && ! whitelist_list | grep -qxF "$ip"; then
            say "  ${ESC}[1;33m!${ESC}[0m GeoIP включён, а вашего IP (${ip}) нет в whitelist: панель и дашборд откроются только из ${GEOIP_ALLOW_COUNTRY}" \
                "  ${ESC}[1;33m!${ESC}[0m GeoIP is on and your IP (${ip}) is not whitelisted: the panel and dashboard open only from ${GEOIP_ALLOW_COUNTRY}"
        fi
    fi

    if (( bad )); then
        msg_wrn "Часть проверок не пройдена — ссылки выше могут не открыться, пока причина не устранена." \
                "Some checks failed — the links above may not open until the cause is fixed."
        return 1
    fi
    if [[ "$ADMIN_MODE" == whitelist ]]; then
        msg_inf "Публичный доступ администраторов не проверен." "Public admin access was not tested."
        return 0
    fi
    msg_ok "Все адреса отвечают. Если ссылка не открывается у вас в браузере — проверьте фаервол хостинга (порт 443) и DNS." \
           "All endpoints respond. If a link does not open in your browser, check the hosting firewall (port 443) and DNS."
}

show_results() {
    safe_summary || return 1
    {
        say "══════════════════════════ Установка завершена ══════════════════════════" "══════════════════════════ Installation complete ══════════════════════════"
        [[ -n "$PROJECT_NAME" ]] && say "Проект: ${PROJECT_NAME}" "Project: ${PROJECT_NAME}"
        echo
        say "┌─ Панель 3x-ui" "┌─ 3x-ui panel"
        say "│  Ссылка:  https://${MAIN_DOMAIN}/${PANEL_PATH}/" "│  Link:      https://${MAIN_DOMAIN}/${PANEL_PATH}/"
        say "│  Логин:   ${PANEL_USER}" "│  Login:     ${PANEL_USER}"
        echo "$(L "│  Пароль:  " "│  Password:  ")${PANEL_PASS}"   # без echo -e: в пароле могут быть обратные слэши
        if [[ -n "$F2B_PATH" ]]; then
            say "├─ Дашборд Fail2ban" "├─ Fail2ban dashboard"
            say "│  Ссылка:  https://${MAIN_DOMAIN}/${F2B_PATH}/" "│  Link:      https://${MAIN_DOMAIN}/${F2B_PATH}/"
            say "│  Логин:   ${DASH_USER}" "│  Login:     ${DASH_USER}"
            say "│  Пароль дашборда в файл не записан." "│  Dashboard password is not saved to disk."
        fi
        say "├─ Подписка" "├─ Subscription"
        say "│  Ссылка:  https://${MAIN_DOMAIN}/${SUB_PATH}/<subId>" "│  Link:      https://${MAIN_DOMAIN}/${SUB_PATH}/<subId>"
        echo "│  JSON:    https://${MAIN_DOMAIN}/${JSON_PATH}/<subId>"
        say "└─ Защита" "└─ Protection"
        if [[ $GEOIP_ENABLED == y ]]; then
            say "   GeoIP:    включён — панель и дашборд только из ${GEOIP_ALLOW_COUNTRY} и whitelist" "   GeoIP:    enabled — panel and dashboard only from ${GEOIP_ALLOW_COUNTRY} and the whitelist"
        else
            say "   GeoIP:    выключен" "   GeoIP:    disabled"
        fi
        if command -v fail2ban-client >/dev/null 2>&1 && fail2ban-client ping >/dev/null 2>&1; then
            say "   Fail2ban: работает" "   Fail2ban: running"
        else
            say "   Fail2ban: не установлен" "   Fail2ban: not installed"
        fi
        if [[ $PORT80_MODE == closed ]]; then
            say "   VPN и подписки доступны из любой страны, в UFW добавлены правила для SSH и 443 (порт 80 закрыт)." "   VPN and subscriptions are reachable from any country; UFW rules added for SSH and 443 (port 80 is closed)."
        else
            say "   VPN и подписки доступны из любой страны, в UFW добавлены правила для SSH, 80 и 443." "   VPN and subscriptions are reachable from any country; UFW rules added for SSH, 80 and 443."
        fi
        echo
        say "Подключения:" "Connections:"
        list_inbounds
        echo
        say "Клиентов добавьте в панели (для VLESS TCP+Reality выберите flow xtls-rprx-vision)." "Add clients in the panel (for VLESS TCP+Reality choose flow xtls-rprx-vision)."
        echo "══════════════════════════════════════════════════════════════════"
    } | (umask 077; tee "$SUMMARY_FILE")
    if [[ -n "$F2B_PATH" ]]; then
        echo "$(L "Пароль дашборда (сохраните сейчас): " "Dashboard password (save it now): ")${DASH_PASS}"
    fi
    chmod 600 "$SUMMARY_FILE"
    msg_ok "Сводка сохранена в ${SUMMARY_FILE}" "Summary saved to ${SUMMARY_FILE}"
}

action_install() (
    check_os || return

    if [[ -f "$XUIDB" || -d "$XUI_DIR" ]]; then
        msg_wrn "Обнаружена существующая установка 3x-ui." "An existing 3x-ui installation was detected."
        confirm_danger "Она будет УДАЛЕНА вместе с базой: все подключения и клиенты пропадут, затем начнётся установка с нуля." \
                       "It will be DELETED together with the database: all connections and clients are lost, then a clean install starts." || return
        # Останавливаем сразу, чтобы порты старых подключений можно было выбрать снова
        : # Рабочая панель остаётся доступной до проверки релиза.
    fi

    collect_install_settings

    # Домены, которым нужен сертификат: резервный, основной и SNI всех Reality-подключений
    local domains=("$REALITY_DOMAIN" "$MAIN_DOMAIN") s i
    for s in "${P_SNI[@]}"; do
        [[ -n "$s" && "$s" != "$REALITY_DOMAIN" ]] && domains+=("$s")
    done

    echo
    if ! confirml "Начать установку? (доменов: ${#domains[@]}, подключений: ${#P_PORT[@]})" "Start the installation? (domains: ${#domains[@]}, connections: ${#P_PORT[@]})" y; then
        # Отмена: возвращаем к работе прежнюю установку, если она была
        :
        return
    fi

    install_packages
    get_server_ip
    check_dns "${domains[@]}"
    stage_release || return 1
    begin_change release || return 1
    setup_firewall

    msg_inf "Выпуск сертификатов Let's Encrypt..." "Issuing Let's Encrypt certificates..."
    for s in "${domains[@]}"; do
        issue_cert "$s" || die "Не удалось выпустить сертификат для $s (проверьте DNS и порт 80)." "Failed to issue a certificate for $s (check DNS and port 80)."
    done
    setup_renewal_hooks || return 1

    # Удаление прежней установки (подтверждено выше), база сохраняется в /root
    if systemctl is-active --quiet x-ui; then systemctl stop x-ui || return 1; fi
    if [[ -f "$XUIDB" ]]; then backup_db "$change_dir/db" || return 1; fi
    if [[ -d /etc/x-ui ]]; then mv /etc/x-ui "$change_dir/old-data" || return 1; fi
    install_panel "$release_stage" || return 1
    validate_route_paths "" || return 1
    configure_panel
    detect_schema
    find_xray

    for i in "${!P_PORT[@]}"; do
        db_add_inbound "${P_REMARK[$i]}" "${P_PORT[$i]}" "${P_PROTO[$i]}" "${P_NET[$i]}" \
            "${P_SEC[$i]}" "${P_SNI[$i]}" "${P_FP[$i]}" "${P_XHTTP_MODE[$i]}" || return 1
    done

    setup_nginx_base || return 1
    install_fake_site

    # Защита: готовим файлы до сборки конфигурации nginx, чтобы apply_nginx
    # сразу добавил location дашборда и GeoIP-проверку в панель и дашборд.
    if [[ $INSTALL_GEOIP == y ]]; then geoip_enable || return 1; fi
    if [[ $INSTALL_F2B == y ]]; then
        f2b_install || msg_wrn "Fail2ban не настроен." "Fail2ban is not configured."
        if [[ $INSTALL_DASH == y ]]; then dash_install || return 1; fi
    fi
    apply_nginx
    if [[ -n "$F2B_PATH" ]]; then dash_selftest || return 1; fi
    tune_system
    restart_xui
    save_state || return 1

    # Ссылки выдаём только после того, как убедились, что по ним действительно отвечают
    local hc_failed=0
    healthcheck || hc_failed=1
    echo
    show_results || return 1
    if (( hc_failed )); then
        msg_wrn "Установка завершена, но проверка доступности нашла проблемы (см. выше). Повторить проверку: меню → Статус служб." \
                "Installation finished, but the availability check found problems (see above). To re-run it: menu → Service status."
    fi
    DASH_PASS=""
    if (( ! hc_failed )); then llmnr_offer || msg_wrn "Проверьте настройки DNS." "Check DNS settings."; fi
    return 0
)

###############################################################################
# [2] ДОБАВИТЬ ПОДКЛЮЧЕНИЕ
###############################################################################
action_add() (
    require_install || return
    find_xray

    say "Текущие подключения:" "Current connections:"; list_inbounds; echo
    P_REMARK=(); P_PORT=(); P_PROTO=(); P_NET=(); P_SEC=(); P_SNI=(); P_FP=(); P_XHTTP_MODE=()
    collect_one_inbound || return 0

    local sni="${P_SNI[0]}"
    begin_change inbound || return 1
    if [[ -n "$sni" ]]; then
        msg_inf "Выпуск сертификата для ${sni} через HTTP-01..." "Issuing a certificate for ${sni} using HTTP-01..."
        if ! issue_cert "$sni"; then
            msg_wrn "Не удалось выпустить сертификат для ${sni} (проверьте DNS и порт 80). Подключение не добавлено." "Failed to issue a certificate for ${sni} (check DNS and port 80). The connection was not added."
            return 1
        fi
    fi
    systemctl stop x-ui || return 1
    backup_db "$change_dir/db" || return 1
    db_add_inbound "${P_REMARK[0]}" "${P_PORT[0]}" "${P_PROTO[0]}" "${P_NET[0]}" "${P_SEC[0]}" "$sni" \
        "${P_FP[0]}" "${P_XHTTP_MODE[0]}" || return 1
    apply_nginx
    restart_xui
    msg_ok "Готово. Добавьте клиентов в панели: https://${MAIN_DOMAIN}/${PANEL_PATH}/" "Done. Add clients in the panel: https://${MAIN_DOMAIN}/${PANEL_PATH}/"
)

###############################################################################
# УДАЛИТЬ ПОДКЛЮЧЕНИЕ
###############################################################################
# Сначала удаление идёт через штатный API панели: она сама чистит все связанные таблицы
# и конфигурацию Xray, как бы ни была устроена база в её версии. Прямое удаление из базы —
# запасной путь на случай, если API недоступен.
action_delete() (
    require_install || return

    local total id row remark port proto listen clients=0 bak old_sni
    total=$(sqlite3 "$XUIDB" "SELECT COUNT(*) FROM inbounds;" 2>/dev/null)
    if [[ ! "$total" =~ ^[1-9][0-9]*$ ]]; then
        msg_inf "Подключений нет — удалять нечего." "There are no connections — nothing to delete."
        return
    fi

    say "Подключения:" "Connections:"; list_inbounds; echo
    pick_inbound id "Номер подключения для удаления (Enter — отмена)" "Number of the connection to delete (Enter — cancel)" || return
    row=$(all_inbounds_json | jq -c --argjson id "$id" '.[] | select(.id == $id)')
    [[ -n "$row" ]] || { msg_wrn "Подключение не найдено." "Connection not found."; return; }
    remark=$(jq -r '.remark' <<<"$row"); port=$(jq -r '.port' <<<"$row")
    proto=$(jq -r '.protocol' <<<"$row"); listen=$(jq -r '.listen' <<<"$row")
    # Домен подключения: после удаления он может остаться ничьим — тогда предложим убрать и его
    old_sni=$(jq -er '.stream_settings' <<< "$row") || return 1

    # Сколько клиентов привязано: в новых версиях панели — отдельная таблица, в старых — список в настройках
    if has_table client_inbounds; then
        clients=$(sqlite3 "$XUIDB" "SELECT COUNT(*) FROM client_inbounds WHERE inbound_id=${id};" 2>/dev/null)
    else
        clients=$(sqlite3 "$XUIDB" "SELECT settings FROM inbounds WHERE id=${id};" 2>/dev/null | jq '(.clients // []) | length' 2>/dev/null)
    fi
    [[ "$clients" =~ ^[0-9]+$ ]] || clients=0

    echo
    say "  Будет удалено: «${remark}» — ${proto}, ${listen:-*}:${port}, клиентов: ${clients}" \
        "  To be deleted: «${remark}» — ${proto}, ${listen:-*}:${port}, clients: ${clients}"
    (( total == 1 )) && say "  Это последнее подключение: после удаления VPN работать не будет." \
                            "  This is the last connection: VPN will not work after it is deleted."
    confirm_danger "Подключение «${remark}» будет удалено без возможности восстановления; у его клиентов этот сервер пропадёт." \
                   "Connection «${remark}» will be deleted permanently; this server will disappear for its clients." || return

    begin_change inbound || return 1

    # Панель использует отдельное соединение SQLite. Связанные строки
    # удаляются в транзакции DELETE панели и при прямом SQL-удалении.
    local cleanup="" trigger="xpro_delete_${id}_${BASHPID}"
    has_table hosts && cleanup+="DELETE FROM hosts WHERE inbound_id=OLD.id;"
    has_table inbound_fallbacks && cleanup+="DELETE FROM inbound_fallbacks WHERE master_id=OLD.id OR child_id=OLD.id;"
    if [[ -n "$cleanup" ]]; then
        db_tx "CREATE TRIGGER $trigger BEFORE DELETE ON inbounds WHEN OLD.id=$id BEGIN $cleanup END;" || return 1
    fi
    if api_call POST "inbounds/del/${id}" && api_ok; then
        msg_ok "Панель удалила подключение #${id}." "The panel deleted connection #${id}."
    else
        msg_wrn "API панели недоступен — удаляю подключение напрямую из базы." \
                "The panel API is unavailable — deleting the connection directly from the database."
        systemctl stop x-ui || return 1
        local sql=""
        if has_table client_inbounds; then
            # Новая схема: клиент может быть привязан к нескольким подключениям. Убираем привязку,
            # а статистику трафика — только у тех, кто после этого не остался ни на одном подключении.
            sql+="DELETE FROM client_inbounds WHERE inbound_id=${id};"
            sql+="DELETE FROM client_traffics WHERE inbound_id=${id} AND email NOT IN
                  (SELECT c.email FROM clients c JOIN client_inbounds ci ON ci.client_id = c.id);"
        else
            sql+="DELETE FROM client_traffics WHERE inbound_id=${id};"
        fi
        sql+="DELETE FROM inbounds WHERE id=${id};"
        if ! db_tx "$sql"; then
            msg_wrn "Транзакция удаления прервана." "Deletion transaction failed."
            return 1
        fi
        msg_ok "Подключение #${id} удалено из базы." "Connection #${id} was deleted from the database."
    fi

    db_tx "DROP TRIGGER IF EXISTS $trigger;" || return 1
    apply_nginx
    restart_xui
    msg_ok "Готово: «${remark}» удалено, Nginx пересобран, 3x-ui перезапущена." \
           "Done: «${remark}» deleted, Nginx rebuilt, 3x-ui restarted."
    say "  Клиенты увидят изменение после обновления подписки." "  Clients see the change after the subscription refreshes."

    offer_old_sites "$old_sni"
    return 0
)

###############################################################################
# ДОМЕНЫ И СЕРТИФИКАТЫ
###############################################################################
# Домены, на которые на сервере есть сертификаты Let's Encrypt
cert_domains() {
    local d
    for d in /etc/letsencrypt/live/*/; do
        [[ -f "${d}fullchain.pem" ]] && basename "$d"
    done
    return 0
}

# domain_role ДОМЕН → для чего домен используется (пусто — ни для чего)
offer_old_sites() {
    local stream="$1" names d role
    local domains=()
    names=$(jq -r '[.realitySettings.serverNames[]?, .tlsSettings.serverName // empty] | unique[]' <<< "$stream") || return 1
    mapfile -t domains <<< "$names"
    for d in "${domains[@]}"; do
        [[ -n "$d" ]] || continue
        role=$(domain_role "$d") || return 1
        [[ -z "$role" ]] || continue
        if confirml "Удалить сертификат и сайт $d?" "Delete certificate and site for $d?" n; then
            domain_delete "$d" || return 1
        fi
    done
}

domain_role() {
    local d="${1,,}" r
    if [[ "$d" == "${MAIN_DOMAIN:-}" ]]; then L "основной домен: панель, подписка, дашборд" "main domain: panel, subscription, dashboard"; return; fi
    if [[ "$d" == "${REALITY_DOMAIN:-}" ]]; then L "резервный домен (Reality)" "reserve domain (Reality)"; return; fi
    [[ -f "$XUIDB" ]] || return 0
    r=$(all_inbounds_json | jq -r --arg d "$d" '[.[] | (.stream_settings | fromjson) as $s
        | select(any(($s.realitySettings.serverNames // [])[]; ascii_downcase == ($d|ascii_downcase)) or (($s.tlsSettings.serverName // "")|ascii_downcase) == ($d|ascii_downcase))
        | .id] | first // empty') || { L "ошибка чтения базы" "database read error"; return 1; }
    [[ -z "$r" ]] || printf '%s #%s' "$(L "подключение" "connection")" "$r"
    return 0
}

# domain_delete ДОМЕН — сертификат, настройки его продления и папка сайта-заглушки
domain_delete() {
    local d="$1"
    site_dir "$d" >/dev/null || { msg_wrn "Недопустимый домен." "Invalid domain."; return 1; }
    local role
    role=$(domain_role "$d") && [[ -z "$role" ]] || return 1
    if certbot delete --cert-name "$d" --non-interactive >/dev/null 2>&1; then
        msg_ok "Сертификат ${d} удалён." "Certificate ${d} deleted."
    else
        rm -rf "/etc/letsencrypt/live/${d}" "/etc/letsencrypt/archive/${d}" "/etc/letsencrypt/renewal/${d}.conf"
        msg_ok "Сертификат ${d} удалён вручную." "Certificate ${d} deleted manually."
    fi
    remove_domain_site "$d"
}

# domain_dns ДОМЕН → «ok», «нет» или IP, на который домен указывает вместо этого сервера
domain_dns() {
    local a
    a=$(timeout 5 getent ahostsv4 "$1" 2>/dev/null | awk 'NR==1{print $1}')
    if [[ -z "$a" ]]; then echo "none"
    elif server_ips | grep -qxF "$a"; then echo "ok"
    else echo "$a"; fi
}

action_domains() {
    require_install || return
    local c d role dns end info doms=() unused=() i
    while true; do
        section "Домены и сертификаты" "Domains and certificates"
        say "  Проверка доменов (DNS и срок сертификата)..." "  Checking domains (DNS and certificate expiry)..."
        doms=(); unused=(); i=0
        while read -r d; do
            [[ -n "$d" ]] || continue
            i=$((i + 1)); doms+=("$d")
            role=$(domain_role "$d")
            end=$(openssl x509 -in "/etc/letsencrypt/live/${d}/fullchain.pem" -noout -enddate 2>/dev/null | cut -d= -f2)
            end=$(date -d "$end" '+%d.%m.%Y' 2>/dev/null || echo "?")
            dns=$(domain_dns "$d")
            case "$dns" in
                ok)   dns="${ESC}[1;32mDNS ok${ESC}[0m" ;;
                none) dns="${ESC}[1;31m$(L "DNS: не резолвится" "DNS: does not resolve")${ESC}[0m" ;;
                *)    dns="${ESC}[1;33mDNS → ${dns}${ESC}[0m" ;;
            esac
            if [[ -n "$role" ]]; then
                info="${role}"
            else
                info="${ESC}[1;33m$(L "не используется" "not used")${ESC}[0m"
                unused+=("$d")
            fi
            say "  [${i}] $(padr "$d" 34)${info}" "  [${i}] $(padr "$d" 34)${info}"
            say "      $(L "сертификат до" "certificate until") ${end} · ${dns}" "      $(L "сертификат до" "certificate until") ${end} · ${dns}"
        done < <(cert_domains)
        (( i == 0 )) && say "  Сертификатов на сервере нет." "  There are no certificates on the server."
        echo
        if (( ${#unused[@]} > 0 )); then
            say "  Неиспользуемых доменов: ${#unused[@]}. Введите номер домена, чтобы удалить его." \
                "  Unused domains: ${#unused[@]}. Enter a domain number to delete it."
            say "  [a] Удалить все неиспользуемые" "  [a] Delete all unused"
        else
            say "  Все домены используются — удалять нечего." "  All domains are in use — nothing to delete."
        fi
        say "  [0] Назад" "  [0] Back"
        read -rp "$(L "  Выберите пункт: " "  Choose an item: ")" c || return
        c="${c//[[:space:]]/}"
        case "$c" in
            0|"") return ;;
            a|A|а|А)
                (( ${#unused[@]} > 0 )) || { msg_inf "Неиспользуемых доменов нет." "There are no unused domains."; continue; }
                confirm_danger "Будут удалены сертификаты: ${unused[*]}" "Certificates to be deleted: ${unused[*]}" || continue
                for d in "${unused[@]}"; do domain_delete "$d"; done ;;
            *)
                c=$(decimal_input "$c")
                if [[ ! "$c" =~ ^[0-9]{1,9}$ ]] || (( c < 1 || c > ${#doms[@]} )); then
                    msg_wrn "Нет пункта «${c}». Введите номер из списка." "There is no item «${c}». Enter a number from the list."; continue
                fi
                d="${doms[$((c - 1))]}"
                role=$(domain_role "$d")
                if [[ -n "$role" ]]; then
                    msg_wrn "Домен ${d} используется (${role}) — его удалять нельзя. Сначала удалите подключение." \
                            "Domain ${d} is in use (${role}) — it cannot be deleted. Delete the connection first."
                    continue
                fi
                confirm_danger "Сертификат ${d} будет удалён. Вернуть домен можно, добавив подключение с ним заново." \
                               "Certificate ${d} will be deleted. The domain can be brought back by adding a connection with it again." || continue
                domain_delete "$d" ;;
        esac
    done
}

###############################################################################
# [3] ИЗМЕНИТЬ ПОДКЛЮЧЕНИЕ (протокол / транспорт)
###############################################################################
action_modify() (
    require_install || return
    find_xray

    say "Подключения:" "Connections:"; list_inbounds; echo
    local id row old_proto old_stream old_sni old_reality settings sni=""
    pick_inbound id "Номер подключения для изменения (Enter — отмена)" "Number of the connection to change (Enter — cancel)" || return
    row=$(inbounds_json | jq -c --argjson id "$id" '.[] | select(.id == $id)')
    [[ -n "$row" ]] || { msg_wrn "Это подключение создано в панели не на 127.0.0.1 — xpro его не меняет." \
                                 "This connection was created in the panel not on 127.0.0.1 — xpro does not change it."; return; }

    old_proto=$(jq -r '.protocol' <<<"$row")
    old_stream=$(jq -r '.stream_settings' <<<"$row")
    old_sni=$(jq -r '.realitySettings.serverNames[0] // .tlsSettings.serverName // empty' <<<"$old_stream" 2>/dev/null)
    old_reality=$(jq -c '.realitySettings // empty' <<<"$old_stream" 2>/dev/null)

    choose_variant "$old_stream" || return 0

    # Смена протокола делает прежних клиентов недействительными (UUID ≠ пароль Trojan/SS)
    if [[ "$V_PROTO" != "$old_proto" ]]; then
        msg_wrn "Протокол меняется (${old_proto} → ${V_PROTO}): клиенты этого подключения будут удалены." "The protocol changes (${old_proto} → ${V_PROTO}): the clients of this connection will be removed."
        confirml "Продолжить?" "Continue?" n || return
        settings=$(build_settings "$V_PROTO")
    else
        settings=$(jq -r '.settings' <<<"$row")
    fi
    local old_sec
    old_sec=$(jq -r '.security // "none"' <<<"$old_stream" 2>/dev/null)

    begin_change inbound || return 1
    if needs_sni "$V_SEC"; then
        if [[ -n "$old_sni" ]]; then
            sni="$old_sni"                      # домен (и ключи Reality, если они были) остаются прежними
        else
            ask_sni sni
            old_reality=""
            msg_inf "Выпуск сертификата для ${sni} через HTTP-01..." "Issuing a certificate for ${sni} using HTTP-01..."
            if ! issue_cert "$sni"; then
                msg_wrn "Не удалось выпустить сертификат для ${sni}. Подключение не изменено." "Failed to issue a certificate for ${sni}. The connection was not changed."
                return 1
            fi
        fi
    else
        old_reality=""
    fi

    local keep_stream=n
    if jq -e --arg net "$V_NET" --arg sec "$V_SEC" '
        (if .network=="raw" then "tcp" else .network end) == $net
        and ((.security // "none") == (if $sec == "nginx" then "none" else $sec end))
        ' <<<"$old_stream" >/dev/null; then
        # Preserve panel-specific transport settings and host overrides on in-place edits.
        keep_stream=y
        STREAM_JSON="$old_stream"
        if [[ -n "$V_FP" ]]; then
            STREAM_JSON=$(jq -ce --arg sec "$V_SEC" --arg fp "$V_FP" \
                '.[$sec + "Settings"].settings.fingerprint=$fp' <<<"$old_stream") || return 1
        fi
        if [[ -n "$V_XHTTP_MODE" ]]; then
            STREAM_JSON=$(jq -ce --arg mode "$V_XHTTP_MODE" '.xhttpSettings.mode=$mode' <<<"$STREAM_JSON") || return 1
        fi
    else
        build_stream "$V_NET" "$V_SEC" "$sni" "$old_reality" "$V_FP" "$V_XHTTP_MODE" || return 1
        STREAM_JSON=$(jq -ce --argjson old "$old_stream" '
            if .network != $old.network then .
            elif .network == "ws" then .wsSettings.path = $old.wsSettings.path
            elif .network == "xhttp" then .xhttpSettings.path = $old.xhttpSettings.path
            elif .network == "grpc" then .grpcSettings.serviceName = $old.grpcSettings.serviceName
            else . end' <<< "$STREAM_JSON") || return 1
        add_external_proxy "$V_SEC" "$sni"
    fi
    validate_candidate "$id" || return 1
    systemctl stop x-ui || return 1
    backup_db "$change_dir/db" || return 1
    local hosts fallbacks traffic=""
    hosts=""
    if [[ "$keep_stream" != y ]]; then
        hosts=$(set_host "$id" "$V_SEC" "$sni" "$V_NET") || return 1
    fi
    fallbacks=""
    if [[ "$keep_stream" != y || "$V_PROTO" != "$old_proto" ]]; then
        settings=$(settings_with_fallbacks "$settings" "$V_SEC" "$old_sec") || return 1
        fallbacks=$(set_fallback_rows "$id" "$V_SEC" "$old_sec") || return 1
    fi
    [[ "$V_PROTO" == "$old_proto" ]] || traffic="DELETE FROM client_traffics WHERE inbound_id=$id;"
    db_tx "UPDATE inbounds SET protocol='$V_PROTO', settings='$(sq "$settings")',
        stream_settings='$(sq "$STREAM_JSON")' WHERE id=$id; $traffic $hosts $fallbacks" || return 1

    apply_nginx
    restart_xui
    offer_old_sites "$old_stream" || return 1
    msg_ok "Подключение #${id} изменено: ${V_PROTO}, ${V_NET}, ${V_SEC}. Клиентам нужно обновить подписку." "Connection #${id} changed: ${V_PROTO}, ${V_NET}, ${V_SEC}. Clients need to refresh the subscription."
)

###############################################################################
# [4] ПОЛНОЕ УДАЛЕНИЕ
###############################################################################
action_uninstall() {
    msg_wrn "Будут удалены: 3x-ui с базой (все подключения и клиенты), nginx со всеми конфигами," "Will be removed: 3x-ui with its database (all connections and clients), nginx with all configs,"
    msg_wrn "сайт-заглушка, Fail2ban с дашбордом и GeoIP-защита." "the decoy site, Fail2ban with the dashboard and GeoIP protection."
    confirm_danger "Удаление необратимо: восстановить клиентов и настройки будет нельзя." \
                   "The removal cannot be undone: clients and settings cannot be restored." || return

    systemctl stop x-ui 2>/dev/null || true
    systemctl disable x-ui 2>/dev/null || true
    rm -rf "$XUI_DIR" /etc/x-ui /usr/bin/x-ui /etc/systemd/system/x-ui.service
    systemctl daemon-reload

    systemctl stop nginx 2>/dev/null || true
    apt-get purge -y 'nginx*' 'libnginx-mod-*' >/dev/null 2>&1 || true
    rm -f -- "$NGINX_RUNTIME_UNIT"
    systemctl daemon-reload
    rm -rf /etc/nginx /var/www/html "$SITES_ROOT"

    # Fail2ban, дашборд, GeoIP (конфиги nginx уже удалены вместе с /etc/nginx)
    systemctl stop fail2ban 2>/dev/null || true
    apt-get purge -y fail2ban >/dev/null 2>&1 || true
    rm -rf /etc/fail2ban "$DASH_ROOT"
    dash_remove_service
    rm -f "$DASH_GEN" "$DASH_CRON" "$GEOIP_UPDATER" "$GEOIP_CRON" "$GEOIP_DB" /run/f2b-dash.lock

    # Шифрованный DNS: возвращаем прежние настройки, пока копия resolv.conf ещё лежит в папке состояния
    llmnr_restore || msg_wrn "Проверьте настройки LLMNR и DNS." "Check LLMNR and DNS settings."
    [[ -f "$DOT_CONF" ]] && dot_disable

    rm -rf "$STATE_DIR"
    rm -f /usr/local/libexec/xpro-acme /etc/letsencrypt/renewal-hooks/deploy/xpro-reload-nginx
    rm -f /etc/letsencrypt/renewal-hooks/pre/stop-nginx.sh \
          /etc/letsencrypt/renewal-hooks/post/start-nginx.sh \
          /etc/sysctl.d/99-xpro.conf "$SUMMARY_FILE"
    sysctl --system >/dev/null 2>&1 || true
    # Возвращаем IPv6, отключённый при установке (без этого он остался бы выключенным до перезагрузки)
    sysctl -qw net.ipv6.conf.all.disable_ipv6=0 net.ipv6.conf.default.disable_ipv6=0 \
               net.ipv6.conf.lo.disable_ipv6=0 2>/dev/null || true

    # У Let's Encrypt лимит выпусков на домен, поэтому сертификаты по умолчанию остаются
    if confirml "Удалить также certbot и все сертификаты Let's Encrypt (/etc/letsencrypt)?" "Also remove certbot and all Let's Encrypt certificates (/etc/letsencrypt)?" n; then
        apt-get purge -y certbot >/dev/null 2>&1 || true
        rm -rf /etc/letsencrypt /var/lib/letsencrypt /var/log/letsencrypt
    fi
    if confirml "Сбросить и выключить UFW (сервер останется без фаервола)?" "Reset and disable UFW (the server will be left without a firewall)?" n; then
        ufw --force reset >/dev/null 2>&1 || true
        ufw disable >/dev/null 2>&1 || true
    fi
    apt-get autoremove -y >/dev/null 2>&1 || true
    msg_ok "3x-ui и nginx удалены." "3x-ui and nginx removed."

    if confirml "Удалить и сам скрипт ($0) вместе с командой xpro?" "Remove the script itself ($0) together with the xpro command?" n; then
        rm -f -- "$0" "$XPRO_BIN" "${XPRO_BIN}.bak" "$LANG_FILE"
        msg_ok "Скрипт удалён." "Script removed."
        exit 0
    fi
}

###############################################################################
# ГЛАВНОЕ МЕНЮ
###############################################################################
# ─── Заголовок раздела ───────────────────────────────────────────────────────
section() { echo; printf '%s\n' "${ESC}[1;32m── $(L "$@") ──${ESC}[0m"; }

# ─── [1] Показать доступы ────────────────────────────────────────────────────
# Всё читается из базы панели в момент вызова, поэтому видны и подключения,
# и клиенты, созданные позже через веб-панель 3x-ui.

# Строки: email<US>sub_id<US>enable. Новые версии 3x-ui держат клиентов в таблице clients,
# старые — внутри JSON настроек каждого подключения.
clients_rows() {
    if [[ -n "$(sqlite3 "$XUIDB" "SELECT name FROM sqlite_master WHERE type='table' AND name='clients';" 2>/dev/null)" ]]; then
        sqlite3 -separator $'\x1f' "$XUIDB" "SELECT email, sub_id, enable FROM clients ORDER BY id;" 2>/dev/null
    else
        sqlite3 -json "$XUIDB" "SELECT settings FROM inbounds;" 2>/dev/null \
            | jq -r '[.[] | (.settings | fromjson?) | .clients[]?] | unique_by(.email) | .[]
                     | [.email, (.subId // ""), (if .enable == false then 0 else 1 end)] | join("\u001f")'
    fi
}

list_clients() {
    local email sub en n=0 mark
    while IFS=$'\x1f' read -r email sub en; do
        [[ -n "$email" ]] || continue
        n=$((n + 1))
        if [[ "$en" == 0 ]]; then mark="${ESC}[1;31m●${ESC}[0m"; else mark="${ESC}[1;32m●${ESC}[0m"; fi
        printf '%s\n' "  ${mark} ${ESC}[1m${email}${ESC}[0m"
        [[ -n "$sub" ]] && echo "      https://${MAIN_DOMAIN}/${SUB_PATH}/${sub}"
    done < <(clients_rows)
    if (( n == 0 )); then
        say "  (клиентов пока нет — добавьте их в пункте «Управление пользователями»)" \
            "  (no clients yet — add them under «Manage users»)"
    else
        say "  Зелёная точка — клиент включён, красная — отключён. Всего: ${n}" \
            "  Green dot — client enabled, red — disabled. Total: ${n}"
    fi
}

action_access() {
    load_state 2>/dev/null || { msg_wrn "Установка не найдена." "Installation not found."; return; }

    section "Ссылки" "Links"
    say "  Панель 3x-ui:      ${ESC}[1;34mhttps://${MAIN_DOMAIN}/${PANEL_PATH}/${ESC}[0m" \
        "  3x-ui panel:       ${ESC}[1;34mhttps://${MAIN_DOMAIN}/${PANEL_PATH}/${ESC}[0m"
    [[ -n "$F2B_PATH" ]] && say "  Дашборд Fail2ban:  ${ESC}[1;34mhttps://${MAIN_DOMAIN}/${F2B_PATH}/${ESC}[0m" \
                                "  Fail2ban dashboard: ${ESC}[1;34mhttps://${MAIN_DOMAIN}/${F2B_PATH}/${ESC}[0m"

    section "Подключения (сейчас в базе панели)" "Connections (currently in the panel database)"
    list_inbounds

    # Список клиентов здесь не выводится: он читается из базы и показывается только
    # в разделе «Управление пользователями», чтобы этот экран открывался мгновенно.
    say "  Клиенты и их ссылки-подписки: главное меню → [2] Управление пользователями" \
        "  Clients and their subscription links: main menu → [2] Manage users"

    if [[ -n "$F2B_PATH" ]]; then
        section "Дашборд Fail2ban" "Fail2ban dashboard"
        local login
        login=$(cut -d: -f1 "$DASH_HTPASSWD" 2>/dev/null | head -1)
        [[ "$login" =~ ^[A-Za-z0-9._-]{1,32}$ ]] || login="—"
        say "  Логин: $login" "  Login: $login"
        say "  Пароль: не хранится в открытом виде." "  Password: not stored in plain text."
        say "  Смена или сброс: [3] Настройки сервера → [10] Fail2ban и дашборд → [2] Сменить логин и пароль дашборда" \
            "  Change or reset: [3] Server settings → [10] Fail2ban and the dashboard → [2] Change the dashboard login and password"
    fi
    section "Панель 3x-ui · сохранённые данные" "3x-ui panel · saved credentials"
    if ! safe_summary || [[ ! -s "$SUMMARY_FILE" ]]; then
        say "  Сводка недоступна. Сменить пароль панели можно в настройках сервера." \
            "  Summary unavailable. Change the panel password in Server settings."
        return 0
    fi
    panel_credentials masked
    say "  Смена пароля в самой панели не обновляет сводку." "  Changes made in the panel do not update the summary."
    if confirml "Показать сохранённые пароли 3x-ui?" "Reveal saved 3x-ui passwords?" n; then
        panel_credentials reveal
    fi
}

safe_summary() {
    [[ ! -L "$SUMMARY_FILE" ]] || return 1
    [[ -e "$SUMMARY_FILE" ]] || return 0
    [[ -f "$SUMMARY_FILE" && "$(stat -c '%u:%h' "$SUMMARY_FILE")" == 0:1 ]] && chmod 600 "$SUMMARY_FILE"
}

panel_credentials() {
    # Restrict matches to the four-line panel blocks written by xpro.
    awk -v mode="$1" '
        /^(┌─ Панель 3x-ui|┌─ 3x-ui panel|Панель 3x-ui — обновлено |3x-ui panel — updated )/ {start=NR; next}
        start && NR==start+2 && /^[│ ]*(Логин|Login):/ {print; valid=NR; next}
        valid && NR==valid+1 && /^[│ ]*(Пароль|Password):/ {
            if(mode!="reveal") sub(/:.*/,": ********")
            print
        }' "$SUMMARY_FILE"
}

# ─── API панели 3x-ui ────────────────────────────────────────────────────────
# Клиентов добавляем и удаляем только через штатный API панели: она сама обновляет все
# связанные таблицы и конфигурацию Xray. Прямая запись в базу здесь была бы ненадёжной.
API_TOKEN_FILE="${STATE_DIR}/api-token"
API_BODY=""; API_CODE=""

api_new_token() {
    local out tok
    out=$("$XUI_DIR/x-ui" setting -getApiToken -tokenName xpro 2>&1)
    tok=$(sed -nE 's/^apiToken:[[:space:]]*//p' <<<"$out" | tail -1)
    [[ -n "$tok" && "$tok" != *[[:cntrl:]]* ]] || return 1
    mkdir -p "$STATE_DIR" || return 1
    local tmp
    tmp=$(mktemp "$STATE_DIR/.api-token.XXXXXXXX") || return 1
    if ! printf '%s\n' "$tok" > "$tmp" || ! mv -fT -- "$tmp" "$API_TOKEN_FILE"; then
        rm -f -- "$tmp"; return 1
    fi
}

# api_call МЕТОД ПУТЬ [JSON] → ответ в API_BODY, код HTTP в API_CODE
api_call() {
    local method="$1" path="$2" data="${3:-}" tok raw attempt
    local url="http://127.0.0.1:${PANEL_PORT}/${PANEL_PATH}/panel/api/${path}"
    for attempt in 1 2; do
        if [[ ! -s "$API_TOKEN_FILE" ]]; then api_new_token || return 1; fi
        tok=$(cat "$API_TOKEN_FILE")
        [[ -n "$tok" && "$tok" != *[[:cntrl:]]* ]] || return 1
        local args=(-q --noproxy '*' -s --max-time 20 -w '\n%{http_code}' -X "$method" -H @-)
        [[ -n "$data" ]] && args+=(-H 'Content-Type: application/json' --data-binary @/dev/fd/3)
        raw=$(curl "${args[@]}" "$url" <<<"Authorization: Bearer $tok" 3<<<"$data" 2>/dev/null) || return 1
        API_CODE="${raw##*$'\n'}"
        API_BODY="${raw%$'\n'*}"
        [[ "$API_CODE" == 401 || "$API_CODE" == 403 ]] || return 0
        # Токен не принят: выпускаем новый и один раз перезапускаем панель, чтобы она его увидела
        rm -f "$API_TOKEN_FILE"
        if (( attempt == 1 )); then
            api_new_token || return 1
            systemctl restart x-ui 2>/dev/null
            sleep 4
        fi
    done
    return 1
}

api_ok() { jq -e '.success == true' <<<"$API_BODY" >/dev/null 2>&1; }

api_error() {
    local m
    m=$(jq -r '.msg // empty' <<<"$API_BODY" 2>/dev/null)
    msg_wrn "Панель отклонила запрос (код ${API_CODE:-нет ответа}): ${m:-без пояснения}" \
            "The panel rejected the request (code ${API_CODE:-no response}): ${m:-no details}"
    say "  Это же действие можно выполнить в веб-панели: https://${MAIN_DOMAIN}/${PANEL_PATH}/" \
        "  The same action can be done in the web panel: https://${MAIN_DOMAIN}/${PANEL_PATH}/"
}

# ─── [2] Управление пользователями ───────────────────────────────────────────
user_add() {
    local email ids days gb all_ids payload sub exp=0 total=0
    while true; do
        askl email "Имя клиента (латиница, цифры, . _ -)" "Client name (Latin letters, digits, . _ -)"
        [[ "$email" =~ ^[A-Za-z0-9._-]{1,40}$ ]] && break
        msg_wrn "Допустимы латинские буквы, цифры и . _ - (до 40 символов)." "Latin letters, digits and . _ - are allowed (up to 40 characters)."
    done

    section "Подключения" "Connections"
    list_inbounds ids
    all_ids=$(all_inbounds_json | jq -r '[.[].id] | join(",")')
    [[ -n "$all_ids" ]] || { msg_wrn "Сначала создайте хотя бы одно подключение." "Create at least one connection first."; return; }
    while true; do
        askl ids "ID подключений через запятую (Enter — все)" "Connection IDs, comma-separated (Enter — all)" "$all_ids"
        ids="${ids// /}"
        [[ "$ids" =~ ^[0-9]+(,[0-9]+)*$ ]] && break
        msg_wrn "Пример: 1,3" "Example: 1,3"
    done
    while true; do
        askl days "Срок действия в днях (0 — бессрочно)" "Validity in days (0 — unlimited)" "0"
        days=$(decimal_input "$days")
        [[ "$days" =~ ^[0-9]{1,7}$ ]] && break
        msg_wrn "Число вне диапазона (до 7 цифр)." "Value out of range (up to 7 digits)."
    done
    while true; do
        askl gb "Лимит трафика в ГБ (0 — без лимита)" "Traffic limit in GB (0 — unlimited)" "0"
        gb=$(decimal_input "$gb")
        [[ "$gb" =~ ^[0-9]{1,9}$ ]] && break
        msg_wrn "Число вне диапазона (до 9 цифр)." "Value out of range (up to 9 digits)."
    done
    (( days > 0 )) && exp=$(( ( $(date +%s) + days * 86400 ) * 1000 ))
    (( gb > 0 ))   && total=$(( gb * 1073741824 ))
    sub=$(gen_random_string 16 | tr 'A-Z' 'a-z')

    payload=$(jq -cn --arg id "$(cat /proc/sys/kernel/random/uuid)" --arg email "$email" --arg sub "$sub" \
        --arg pw "$(openssl rand -base64 32)" --arg ids "$ids" --argjson exp "$exp" --argjson total "$total" '{
            client: {id:$id, email:$email, enable:true, subId:$sub, password:$pw, security:"auto", flow:"",
                     limitIp:0, totalGB:$total, expiryTime:$exp, tgId:0, comment:"", reset:0},
            inboundIds: [$ids | split(",")[] | tonumber]}')

    msg_inf "Добавляю клиента..." "Adding the client..."
    if api_call POST "clients/add" "$payload" && api_ok; then
        msg_ok "Клиент ${email} добавлен." "Client ${email} added."
        say "  Ссылка-подписка: ${ESC}[1;34mhttps://${MAIN_DOMAIN}/${SUB_PATH}/${sub}${ESC}[0m" \
            "  Subscription link: ${ESC}[1;34mhttps://${MAIN_DOMAIN}/${SUB_PATH}/${sub}${ESC}[0m"
        say "  Для VLESS TCP+Reality при желании включите flow xtls-rprx-vision в панели." \
            "  For VLESS TCP+Reality you may enable flow xtls-rprx-vision in the panel."
    else
        api_error
    fi
}

user_del() {
    local email
    askl email "Имя клиента для удаления" "Name of the client to remove"
    [[ "$email" =~ ^[A-Za-z0-9._@-]{1,64}$ ]] || { msg_wrn "Некорректное имя." "Invalid name."; return; }
    if ! clients_rows | cut -d$'\x1f' -f1 | grep -Fx -- "$email" >/dev/null; then
        msg_wrn "Клиента ${email} нет в базе." "Client ${email} is not in the database."; return
    fi
    confirml "Удалить клиента ${email}? Его ссылка-подписка перестанет работать." \
             "Remove client ${email}? Their subscription link will stop working." n || return
    if api_call POST "clients/del/${email}" && api_ok; then
        msg_ok "Клиент ${email} удалён." "Client ${email} removed."
    else
        api_error
    fi
}

action_users() {
    load_state 2>/dev/null || return
    local c
    while true; do
        section "Пользователи" "Users"
        list_clients
        echo
        say "  [1] Добавить клиента" "  [1] Add a client"
        say "  [2] Удалить клиента"  "  [2] Remove a client"
        say "  [0] Назад" "  [0] Back"
        read -rp "$(L "  Выберите пункт: " "  Choose an item: ")" c || return
        case "${c//[[:space:]]/}" in
            1) user_add ;;
            2) user_del ;;
            0) return ;;
            "") ;;
            *) msg_wrn "Нет пункта «${c}». Введите номер из списка." "There is no item «${c}». Enter a number from the list." ;;
        esac
    done
}

# ─── [3] Настройки сервера ───────────────────────────────────────────────────
# Смена секретных путей. Внутренние порты не меняются: они слушают только 127.0.0.1
# и снаружи не видны, поэтому менять их незачем.
rotate_paths() (
    local which="$1" routes old_panel="$PANEL_PATH" old_dash="$F2B_PATH" old_sub="$SUB_PATH" old_json="$JSON_PATH"
    case "$which" in
        1) PANEL_PATH=$(gen_random_string 14);;
        2) F2B_PATH=$(gen_random_string 12);;
        3) SUB_PATH=$(gen_random_string 12); JSON_PATH=$(gen_random_string 12);;
    esac
    routes=$(inbound_routes) && validate_route_paths "$routes" || return 1
    begin_change inbound || return 1
    case "$which" in
        1) "$XUI_DIR/x-ui" setting -webBasePath "$PANEL_PATH" || return 1
           rm -f "$API_TOKEN_FILE" || return 1 ;;
        3) set_setting subPath "/$SUB_PATH/" subURI "https://$MAIN_DOMAIN/$SUB_PATH/" \
                       subJsonPath "/$JSON_PATH/" subJsonURI "https://$MAIN_DOMAIN/$JSON_PATH/" ;;
    esac
    apply_nginx
    [[ "$which" == 2 ]] || restart_xui
    save_state || return 1
    local tmp
    tmp=$(mktemp "${SUMMARY_FILE}.XXXXXXXX") || return 1
    python3 - "$SUMMARY_FILE" "$tmp" "$MAIN_DOMAIN" "$old_panel" "$PANEL_PATH" "$old_dash" "$F2B_PATH" \
        "$old_sub" "$SUB_PATH" "$old_json" "$JSON_PATH" <<'PY' || return 1
from pathlib import Path
import sys
src, dst = map(Path, sys.argv[1:3])
base = 'https://' + sys.argv[3] + '/'
text = src.read_text() if src.exists() else ''
for old, new in zip(sys.argv[4::2], sys.argv[5::2]):
    if new:
        url = base + new + '/'
        if old:
            text = text.replace(base + old + '/', url)
        if url not in text:
            text += '\n' + url + '\n'
dst.write_text(text)
PY
    mv -fT "$tmp" "$SUMMARY_FILE" || return 1
    msg_ok "Адреса обновлены: $SUMMARY_FILE" "Updated URLs: $SUMMARY_FILE"
)

action_paths() {
    local c
    while true; do
        section "Секретные пути" "Secret paths"
        say "  Панель:   /${PANEL_PATH}/" "  Panel:        /${PANEL_PATH}/"
        [[ -n "$F2B_PATH" ]] && say "  Дашборд:  /${F2B_PATH}/" "  Dashboard:    /${F2B_PATH}/"
        say "  Подписка: /${SUB_PATH}/" "  Subscription: /${SUB_PATH}/"
        echo
        say "  JSON:       /${JSON_PATH}/" "  JSON:         /${JSON_PATH}/"
        say "  [1] Сменить путь панели" "  [1] Change the panel path"
        say "  [2] Сменить путь дашборда" "  [2] Change the dashboard path"
        say "  [3] Сменить путь подписки (ссылки ВСЕХ клиентов изменятся)" \
            "  [3] Change the subscription path (links of ALL clients will change)"
        say "  [0] Назад" "  [0] Back"
        read -rp "$(L "  Выберите пункт: " "  Choose an item: ")" c || input_closed
        case "$c" in
            1|2|3)
                if [[ $c == 2 && -z "$F2B_PATH" ]]; then msg_wrn "Дашборд не установлен." "Dashboard not installed."; continue; fi
                if [[ $c == 3 ]]; then
                    confirml "Сменить обе ссылки подписки у всех клиентов?" "Rotate both subscription URLs for all clients?" n || continue
                fi
                rotate_paths "$c" && load_state || return 1
                ;;
            0)  return ;;
            *)  msg_wrn "Нет такого пункта." "No such item." ;;
        esac
    done
}

# ─── Шифрованный DNS (DNS over TLS) ──────────────────────────────────────────
# Обычные DNS-запросы идут открытым текстом: хостинг видит, какие сайты запрашивает сервер
# (в том числе для VPN-клиентов). DoT шифрует их. Работает через systemd-resolved.
# Мера необязательная и выключена по умолчанию. Если после включения имена перестают
# резолвиться (хостинг режет порт 853), настройка сама откатывается.
dot_resolves() { timeout 10 getent ahostsv4 github.com >/dev/null 2>&1; }

llmnr_content() { printf '# xpro managed LLMNR\n[Resolve]\nLLMNR=no\n'; }

llmnr_dns_ok() {
    local i
    for i in 1 2 3; do
        dot_resolves && return 0
        sleep 1
    done
    return 1
}

llmnr_restore() {
    [[ -e "$LLMNR_CONF" || -L "$LLMNR_CONF" ]] || return 0
    if [[ -L "$LLMNR_CONF" || ! -f "$LLMNR_CONF" ]] || ! llmnr_content | cmp -s - "$LLMNR_CONF"; then
        msg_wrn "Изменённый файл LLMNR сохранён." "Modified LLMNR configuration retained."
        return 0
    fi
    rm -f -- "$LLMNR_CONF" || return 1
    if [[ ${1:-} == rollback ]] || systemctl is-active --quiet systemd-resolved; then
        systemctl restart systemd-resolved && llmnr_dns_ok || return 1
    fi
    return 0
}

llmnr_offer() (
    local config tmp
    systemctl is-active --quiet systemd-resolved 2>/dev/null || return 0
    [[ ! -e "$LLMNR_CONF" && ! -L "$LLMNR_CONF" ]] || return 0
    config=$(systemd-analyze cat-config systemd/resolved.conf 2>/dev/null) || return 0
    [[ -n "$config" ]] || return 0
    if grep -Eiq '^[[:space:]]*LLMNR[[:space:]]*=' <<<"$config"; then
        msg_inf "LLMNR уже настроен. Настройки сохранены." "Existing LLMNR configuration retained."
        return 0
    fi
    confirml "Отключить LLMNR (5355)? Не отключайте, если сеть использует локальные имена LLMNR." \
             "Disable LLMNR (5355)? Keep it enabled if your network relies on LLMNR names." n || return 0
    dot_resolves || return 1
    mkdir -p "$(dirname "$LLMNR_CONF")" || return 1
    tmp=$(mktemp "${LLMNR_CONF}.XXXXXXXX") || return 1
    trap 'rm -f -- "$tmp"' EXIT
    llmnr_content > "$tmp" && chmod 644 "$tmp" && ln "$tmp" "$LLMNR_CONF" || return 1
    trap 'rm -f -- "$tmp"; llmnr_restore rollback' EXIT
    trap 'exit 1' HUP TERM INT
    if systemctl restart systemd-resolved && llmnr_dns_ok; then
        trap - EXIT
        rm -f -- "$tmp"
        msg_ok "LLMNR отключён. DNS отвечает." "LLMNR disabled. DNS resolution succeeded."
    else
        msg_wrn "Ошибка проверки DNS. Возвращаю настройки LLMNR." "DNS check failed. Restoring LLMNR settings."
        return 1
    fi
)

dot_enabled() { [[ -f "$DOT_CONF" ]] && systemctl is-active --quiet systemd-resolved 2>/dev/null; }

dot_disable() {
    rm -f "$DOT_CONF"
    # Возвращаем прежний resolv.conf, если заменяли его при включении
    if [[ -f "${STATE_DIR}/resolv.conf.bak" ]]; then
        rm -f /etc/resolv.conf
        cp -f "${STATE_DIR}/resolv.conf.bak" /etc/resolv.conf
        rm -f "${STATE_DIR}/resolv.conf.bak"
    fi
    systemctl restart systemd-resolved 2>/dev/null || true
}

dot_enable() {
    local c dns name
    say "  Чей DNS использовать:" "  Which DNS to use:"
    say "    [1] Cloudflare (1.1.1.1)"
    say "    [2] Quad9 (9.9.9.9)"
    say "    [3] Google (8.8.8.8)"
    say "    [0] Назад" "    [0] Back"
    while true; do
        askl c "  Выбор (Enter — отмена)" "  Choice (Enter — cancel)"
        [[ -z "$c" || "$c" == 0 ]] && return 2
        [[ "$c" =~ ^[123]$ ]] && break
        msg_wrn "Введите 1, 2 или 3." "Enter 1, 2 or 3."
    done
    case "$c" in
        1) name="Cloudflare"; dns="1.1.1.1#cloudflare-dns.com 1.0.0.1#cloudflare-dns.com" ;;
        2) name="Quad9";      dns="9.9.9.9#dns.quad9.net 149.112.112.112#dns.quad9.net" ;;
        3) name="Google";     dns="8.8.8.8#dns.google 8.8.4.4#dns.google" ;;
    esac

    if [[ -z "$(systemctl list-unit-files systemd-resolved.service --no-legend 2>/dev/null)" ]]; then
        msg_inf "Установка systemd-resolved..." "Installing systemd-resolved..."
        export DEBIAN_FRONTEND=noninteractive
        # Копию resolv.conf снимаем ДО установки пакета: он заменяет этот файл своим
        mkdir -p "$STATE_DIR"
        [[ -f "${STATE_DIR}/resolv.conf.bak" ]] || cp -fL /etc/resolv.conf "${STATE_DIR}/resolv.conf.bak" 2>/dev/null
        if ! apt-get install -y systemd-resolved >/dev/null 2>&1; then
            msg_wrn "Не удалось установить systemd-resolved — шифрованный DNS не включён." \
                    "Failed to install systemd-resolved — encrypted DNS was not enabled."
            dot_disable; return 1
        fi
    fi

    mkdir -p "$STATE_DIR" "$(dirname "$DOT_CONF")"
    # Система должна спрашивать имена у systemd-resolved, а не напрямую у DNS хостинга
    if [[ "$(readlink -f /etc/resolv.conf 2>/dev/null)" != /run/systemd/resolve/* ]]; then
        [[ -f "${STATE_DIR}/resolv.conf.bak" ]] || cp -fL /etc/resolv.conf "${STATE_DIR}/resolv.conf.bak" 2>/dev/null
        ln -sf /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf
    fi
    cat > "$DOT_CONF" <<EOF
# Создано xpro.sh: шифрованный DNS (DNS over TLS), провайдер ${name}
[Resolve]
DNS=${dns}
FallbackDNS=
Domains=~.
DNSOverTLS=yes
EOF
    systemctl enable systemd-resolved >/dev/null 2>&1
    systemctl restart systemd-resolved 2>/dev/null
    sleep 3

    if dot_resolves; then
        msg_ok "Шифрованный DNS включён (${name}). Запросы сервера идут через DNS over TLS." \
               "Encrypted DNS is on (${name}). The server's lookups now go over DNS over TLS."
    else
        dot_disable
        msg_wrn "С шифрованным DNS имена перестали резолвиться (скорее всего, хостинг закрыл порт 853) — настройка отменена, DNS работает как раньше." \
                "Names stopped resolving with encrypted DNS (the host most likely blocks port 853) — the change was reverted, DNS works as before."
        dot_resolves || msg_wrn "Внимание: DNS не отвечает и после отката. Проверьте /etc/resolv.conf." \
                                "Warning: DNS does not respond even after the rollback. Check /etc/resolv.conf."
        return 1
    fi
}

action_dot() {
    local rc
    while true; do
        rc=0
        dot_menu || rc=$?
        case "$rc" in
            2) continue ;;
            0) return 0 ;;
            *) pause; return ;;
        esac
    done
}

dot_menu() {
    local c rc=0
    section "Шифрованный DNS (DNS over TLS)" "Encrypted DNS (DNS over TLS)"
    if dot_enabled; then
        say "  Сейчас: ${ESC}[1;32mвключён${ESC}[0m ($(sed -n 's/^DNS=//p' "$DOT_CONF"))" \
            "  Now: ${ESC}[1;32mon${ESC}[0m ($(sed -n 's/^DNS=//p' "$DOT_CONF"))"
    else
        say "  Сейчас: ${ESC}[1;33mвыключен${ESC}[0m — DNS-запросы сервера видны хостингу" \
            "  Now: ${ESC}[1;33moff${ESC}[0m — the server's DNS lookups are visible to the hosting provider"
    fi
    say "  Это мера приватности, а не защита от взлома: на панель и подключения она не влияет." \
        "  This is a privacy measure, not attack protection: the panel and connections are not affected."
    echo
    say "  [1] Включить или сменить DNS-провайдера" "  [1] Turn on or change the DNS provider"
    say "  [2] Выключить" "  [2] Turn off"
    say "  [0] Назад" "  [0] Back"
    read -rp "$(L "  Выберите пункт: " "  Choose an item: ")" c || return
    case "${c//[[:space:]]/}" in
        1) dot_enable || rc=$?
           [[ "$rc" == 2 ]] && return 2 ;;
        2) if dot_enabled || [[ -f "$DOT_CONF" ]]; then
               dot_disable
               msg_ok "Шифрованный DNS выключен, прежние настройки DNS возвращены." "Encrypted DNS is off, the previous DNS settings are restored."
           else
               msg_inf "Он и так выключен." "It is already off."
           fi ;;
        0) return 0 ;;
        "") return 2 ;;
        *) msg_wrn "Выберите номер из списка." "Choose a number from the list."; return 2 ;;
    esac
    return 1
}

# Смена логина и пароля веб-панели 3x-ui штатной командой панели:
# она сама хеширует пароль так, как этого ждёт её версия.
action_panel_auth() {
    load_state 2>/dev/null || { msg_wrn "Установка не найдена." "Installation not found."; return; }
    [[ -x "$XUI_DIR/x-ui" ]] || { msg_wrn "3x-ui не установлена." "3x-ui is not installed."; return; }

    local user pass again
    section "Логин и пароль панели 3x-ui" "3x-ui panel login and password"
    while true; do
        askl user "Новый логин панели (Enter — отмена)" "New panel login (Enter — cancel)"
        [[ -z "$user" ]] && { msg_inf "Отменено." "Cancelled."; return; }
        [[ "$user" =~ ^[A-Za-z0-9_.-]{3,}$ ]] && break
        msg_wrn "Логин: минимум 3 символа, латиница/цифры/._-" "Login: at least 3 characters, Latin letters/digits/._-"
    done
    while true; do
        read -rsp "$(L "Новый пароль (не короче 8 символов, Enter — сгенерировать): " "New password (at least 8 characters, Enter — generate): ")" pass || { echo; return; }
        echo
        if [[ -z "$pass" ]]; then pass=$(gen_random_string 20); break; fi
        if (( ${#pass} < 8 )); then msg_wrn "Пароль слишком короткий." "The password is too short."; continue; fi
        read -rsp "$(L "Повторите пароль: " "Repeat the password: ")" again || { echo; return; }
        echo
        [[ "$pass" == "$again" ]] && break
        msg_wrn "Пароли не совпадают." "Passwords do not match."
    done

    if ! "$XUI_DIR/x-ui" setting -username "$user" -password "$pass" >/dev/null 2>&1; then
        msg_wrn "Панель не приняла новые данные — логин и пароль остались прежними." \
                "The panel rejected the new credentials — login and password are unchanged."
        return
    fi
    restart_xui

    safe_summary || { msg_wrn "Сводка недоступна." "Summary unavailable."; return 1; }
    # Дописываем в сводку: её показывает пункт «Показать доступы»
    {
        echo
        say "Панель 3x-ui — обновлено $(date '+%d.%m.%Y %H:%M')" "3x-ui panel — updated $(date '+%d.%m.%Y %H:%M')"
        say "  Ссылка:  https://${MAIN_DOMAIN}/${PANEL_PATH}/" "  Link:      https://${MAIN_DOMAIN}/${PANEL_PATH}/"
        say "  Логин:   ${user}" "  Login:     ${user}"
        echo "$(L "  Пароль:  " "  Password:  ")${pass}"
    } | (umask 077; cat >> "$SUMMARY_FILE") || return 1
    chmod 600 "$SUMMARY_FILE"

    msg_ok "Логин и пароль панели изменены." "The panel login and password were changed."
    say "  Логин:  ${user}" "  Login:    ${user}"
    echo "$(L "  Пароль: " "  Password: ")${pass}"
    say "  Двухфакторная авторизация, если она включена, осталась как была. Открытые сессии панели попросят войти заново." \
        "  Two-factor authentication, if enabled, is unchanged. Open panel sessions will ask to sign in again."
}

action_settings() {
    local c unavailable=""
    [[ $INSTALLED == y ]] && { load_state 2>/dev/null; }
    if [[ $INSTALLED == n ]]; then
        unavailable=$(L " (после установки)" " (after installation)")
    fi
    while true; do
        section "Настройки сервера" "Server settings"
        say "  ── Подключения${unavailable} ──" "  ── Connections${unavailable} ──"
        say "  [1] Добавить подключение (inbound)" "  [1] Add a connection (inbound)"
        say "  [2] Изменить подключение (протокол / транспорт)" "  [2] Change a connection (protocol / transport)"
        say "  [3] Удалить подключение" "  [3] Delete a connection"
        say "  [4] Домены и сертификаты (проверить, удалить ненужные)" "  [4] Domains and certificates (check, remove unused)"
        say "  ── Сервер${unavailable} ──" "  ── Server${unavailable} ──"
        say "  [5] Сменить сайт-заглушку (по доменам)" "  [5] Change the decoy site (per domain)"
        say "  [6] Установить свой HTML для заглушки" "  [6] Install your own HTML for the decoy site"
        say "  [7] Сменить секретные пути (панель, дашборд, подписка)" "  [7] Change secret paths (panel, dashboard, subscription)"
        say "  [8] Сменить логин и пароль от панели 3x-ui" "  [8] Change the 3x-ui panel login and password"
        say "  ── Защита ──" "  ── Protection ──"
        say "  [9] Порт 80: держать открытым или закрытым${unavailable}" "  [9] Port 80: keep it open or closed${unavailable}"
        say "  [10] Fail2ban и дашборд" "  [10] Fail2ban and the dashboard"
        say "  [11] GeoIP и whitelist" "  [11] GeoIP and whitelist"
        say "  [12] Шифрованный DNS (DNS over TLS)" "  [12] Encrypted DNS (DNS over TLS)"
        say "  [13] Язык / Language"
        say "  ── Опасная зона ──" "  ── Danger zone ──"
        if [[ $INSTALLED == y ]]; then
            say "  ${ESC}[1;31m[14]${ESC}[0m Переустановить 3x-ui с нуля (база будет удалена)" "  ${ESC}[1;31m[14]${ESC}[0m Reinstall 3x-ui from scratch (the database will be deleted)"
        else
            say "  ${ESC}[2m[14] Переустановить 3x-ui${unavailable}${ESC}[0m" "  ${ESC}[2m[14] Reinstall 3x-ui${unavailable}${ESC}[0m"
        fi
        say "  ${ESC}[1;31m[15]${ESC}[0m Полное удаление всего" "  ${ESC}[1;31m[15]${ESC}[0m Full removal of everything"
        say "  [0] Назад" "  [0] Back"
        read -rp "$(L "  Выберите пункт: " "  Choose an item: ")" c || return
        c="${c//[[:space:]]/}"
        if [[ $INSTALLED == n && "$c" =~ ^([1-9]|14)$ ]]; then
            msg_wrn "Сначала установите 3x-ui (пункт [1] главного меню)." "Install 3x-ui first (item [1] of the main menu)."
            continue
        fi
        case "$c" in
            1)  action_add;    pause ;;
            2)  action_modify; pause ;;
            3)  action_delete; pause ;;
            4)  action_domains ;;
            5)  action_site_random; pause ;;
            6)  action_site_custom; pause ;;
            7)  action_paths ;;
            8)  action_panel_auth; pause ;;
            9)  if action_port80 || [[ $? != 2 ]]; then pause; fi ;;
            10) action_f2b ;;
            11) action_geoip ;;
            12) action_dot ;;
            13) choose_lang back ;;
            14) action_install; pause; return ;;
            15) action_uninstall; pause; return ;;
            0)  return ;;
            "") ;;                                  # пустой Enter — просто показать меню снова
            *)  msg_wrn "Нет пункта «${c}». Введите номер из списка." "There is no item «${c}». Enter a number from the list." ;;
        esac
    done
}

# ─── [4] Статус служб ────────────────────────────────────────────────────────
svc_line() {      # ИМЯ_СЛУЖБЫ ПОДПИСЬ
    local st
    # Без конвейера с grep -q: при включённом pipefail он обрывал systemctl и давал ложное «не установлена»
    if [[ -z "$(systemctl list-unit-files "$1.service" --no-legend 2>/dev/null)" ]]; then
        st="${ESC}[1;33m$(L "не установлена" "not installed")${ESC}[0m"
    elif systemctl is-active --quiet "$1"; then
        st="${ESC}[1;32m$(L "работает" "running")${ESC}[0m"
    else
        st="${ESC}[1;31m$(L "остановлена" "stopped")${ESC}[0m"
    fi
    printf '%s\n' "  $(printf '%-10s' "$2") ${st}"
}

xray_diagnostics() {
    local mode="$1" export_report=n
    local -a runner=(python3)
    if [[ $mode == record ]]; then runner=(exec python3); fi
    if [[ $mode == snapshot ]] && confirml "Сохранить обезличенный JSON в /root?" "Save anonymized JSON in /root?" n; then
        export_report=y
    fi
    "${runner[@]}" - "$export_report" "$mode" "$XLANG" 9>&- <<'XRAY_DIAG'
import collections, json, math, os, re, shutil, subprocess, sys, tempfile, time
from pathlib import Path

PROC = Path('/proc')
BASE = Path('/usr/local/x-ui/bin')
STATES = 'UNKNOWN ESTABLISHED SYN_SENT SYN_RECV FIN_WAIT1 FIN_WAIT2 TIME_WAIT CLOSE CLOSE_WAIT LAST_ACK LISTEN CLOSING NEW_SYN_RECV'.split()

def fields(path, keys):
    try:
        rows = dict(re.findall(r'^(\w+):\s*(\d+)', path.read_text(), re.M))
    except OSError:
        rows = {}
    return {k: int(rows[k]) if k in rows else None for k in keys.split()}

def sockets(proc, fds):
    ids = set()
    for fd in fds:
        try:
            link = os.readlink(fd)
            if link.startswith('socket:['):
                ids.add(link[8:-1])
        except OSError:
            continue
    counts = collections.Counter()
    missing = []
    for table in ('tcp','tcp6','udp','udp6'):
        try:
            with (proc/'net'/table).open() as rows:
                next(rows, None)
                for row in rows:
                    parts = row.split()
                    if len(parts) > 9 and parts[9] in ids:
                        state = int(parts[3],16)
                        counts['UDP' if table.startswith('udp') else
                               STATES[state] if state < len(STATES) else 'UNKNOWN'] += 1
        except OSError:
            missing.append(table)
    udp = counts.pop('UDP',0)
    return dict(TCP=None if any(k.startswith('tcp') for k in missing) else sum(counts.values()),
                UDP=None if any(k.startswith('udp') for k in missing) else udp,
                tcp_states=dict(counts), unavailable=missing)

def command(*args):
    try:
        return subprocess.check_output(args, stderr=subprocess.DEVNULL, timeout=6).decode(errors='replace')
    except (OSError, subprocess.SubprocessError):
        return None

def config():
    try:
        obj = json.loads((BASE/'config.json').read_text())
        ins = obj['inbounds']
        level = obj.get('policy',{}).get('levels',{}).get('0',{})
        routing = obj.get('routing',{})
        drop = {o.get('tag') for o in obj.get('outbounds',[]) if o.get('protocol')=='blackhole' and o.get('tag')}
        rules = routing.get('rules',[])
        private = [i for i,r in enumerate(rules) if r.get('outboundTag') in drop
                   and 'geoip:private' in (r.get('ip') or [])]
        freedom = [o for o in obj.get('outbounds',[]) if o.get('protocol')=='freedom']
        def private_first(outbound):
            finals = (outbound.get('settings') or {}).get('finalRules') or []
            return bool(finals and finals[0].get('action')=='block'
                        and 'geoip:private' in (finals[0].get('ip') or []))
        return dict(json_valid=True, inbounds=len(ins),
                    freedom_count=len(freedom),
                    freedom_private_first=sum(private_first(o) for o in freedom),
                    private_blackhole_rules=len(private),
                    first_private_rule_index=private[0] if private else None,
                    routing_resolves_domains=routing.get('domainStrategy') in ('IPOnDemand','IPIfNonMatch'),
                    xhttp_nonempty_flow=sum(bool(c.get('flow')) for i in ins
                        if i.get('streamSettings',{}).get('network')=='xhttp'
                        for c in i.get('settings',{}).get('clients',[])),
                    sniffing=sum(bool(i.get('sniffing',{}).get('enabled')) for i in ins),
                    xhttp=sum(i.get('streamSettings',{}).get('network')=='xhttp' for i in ins),
                    sections={k: k in obj for k in ('dns','stats','api','log')},
                    level0={k:level.get(k) if type(level.get(k)) is int else None
                            for k in ('handshake','connIdle','uplinkOnly','downlinkOnly','bufferSize')})
    except OSError:
        return dict(json_valid=None)
    except (ValueError, KeyError, TypeError, AttributeError):
        return dict(json_valid=False)

def snapshot(light=False):
    report = dict(timestamp=int(time.time()), system_kB=fields(PROC/'meminfo','MemTotal MemFree MemAvailable Cached SReclaimable SwapTotal SwapFree'),
                  config=config(), processes=[])
    uptime = float((PROC/'uptime').read_text().split()[0])
    if light:
        # Numeric counters and file metadata only. Avoid storing boot IDs or config contents.
        report['boot_time'] = counter(PROC/'stat', 'btime')
        report['oom_kills'] = counter(PROC/'vmstat', 'oom_kill')
        try:
            config_stat = (BASE/'config.json').stat()
            report['config_generation'] = config_stat.st_mtime_ns
        except OSError:
            report['config_generation'] = None
    for proc in PROC.glob('[0-9]*'):
        try:
            name = (proc/'comm').read_text().strip()
            kind = next((n for n in ('xray','x-ui','nginx','fail2ban-server') if name==n or name.startswith(n+'-')),None)
            if not kind and name.startswith('python'):
                if any(line.endswith('/xpro-dashboard.service') for line in (proc/'cgroup').read_text().splitlines()):
                    kind='dashboard'
            if not kind:
                continue
            start = int((proc/'stat').read_text().rsplit(')',1)[1].split()[19])
            record = dict(service=kind, pid=int(proc.name), uptime_s=int(uptime-start/os.sysconf('SC_CLK_TCK')))
            record.update(fields(proc/'status','VmRSS RssAnon VmSwap Threads'))
            record.update(fields(proc/'smaps_rollup','Pss Anonymous'))
            try:
                fds = list((proc/'fd').iterdir())
            except OSError:
                fds = None
            record['fd'] = len(fds) if fds is not None else None
            if kind == 'xray':
                if light:
                    record['start_ticks'] = start
                    try:
                        binary = (proc/'exe').stat()
                        record['binary_generation'] = binary.st_mtime_ns
                    except OSError:
                        record['binary_generation'] = None
                if fds is not None:
                    record.update(sockets(proc,fds))
                try:
                    exe = Path(os.readlink(proc/'exe'))
                except OSError:
                    exe = Path()
                if not light and exe.parent == BASE and re.fullmatch(r'xray-linux-[a-zA-Z0-9_-]+',exe.name):
                    version = re.match(r'Xray\s+([0-9.]{3,24})\b',command(str(exe),'version') or '')
                    record['version'] = version.group(1) if version else None
            if int((proc/'stat').read_text().rsplit(')',1)[1].split()[19]) == start:
                report['processes'].append(record)
        except (OSError, ValueError, IndexError):
            continue
    if light:
        return report
    for key, args, pattern in (
        ('oom_lines', ['-k'], r'out of memory|oom-kill|killed process'),
        ('xray_error_lines', ['-u','x-ui.service'], r'xray.*(?:error|failed|panic|fatal)')):
        log = command('journalctl','-b','-n','1000','--no-pager','-o','cat',*args)
        report[key] = None if log is None else sum(bool(re.search(pattern,l,re.I)) for l in log.splitlines())
        if key == 'xray_error_lines':
            groups = ('timeout','refused','too many open files','out of memory','panic','failed')
            report['recent_xray_errors'] = None if log is None else [
                next((label for label in groups if label in line.lower()),'other')
                for line in log.splitlines() if re.search(pattern,line,re.I)][-5:]
    return report

def counter(path, key):
    try:
        with path.open() as stream:
            for line in stream:
                name, _, value = line.partition(' ')
                if name == key:
                    return int(value)
    except (OSError, ValueError):
        pass
    return None

LANG = 'ru'
HISTORY = '/root/xpro-memory.jsonl'

def tr(ru,en):
    return en if LANG=='en' else ru

def number(n):
    return str(n) if type(n) is int and n>=0 else '—'

def memory(kib):
    if number(kib)=='—':
        return '—'
    for scale,unit in ((1048576,tr('ГиБ','GiB')),(1024,tr('МиБ','MiB'))):
        if kib>=scale:
            return f'{kib/scale:.3f} {unit}'
    return f"{kib} {tr('КиБ','KiB')}"

def duration(seconds):
    if number(seconds)=='—':
        return '—'
    days,seconds=divmod(seconds,86400)
    hours,seconds=divmod(seconds,3600)
    minutes,seconds=divmod(seconds,60)
    return (f"{days} {tr('д','d')} " if days else '')+f'{hours:02}:{minutes:02}:{seconds:02}'

def total(rows,key):
    values=[row.get(key) for row in rows]
    if values and all(number(v)!='—' for v in values):
        return sum(values)

def render(report):
    def title(name):
        print(f'\n\033[1;32m── {name} ──\033[0m')
    def item(label,value):
        print(f'  {label:<23} {value}')
    mem=report['system_kB']
    rows=report['processes']
    cores=[p for p in rows if p['service']=='xray']
    title(tr('Система','System'))
    item(tr('Оперативная память','Total RAM'),memory(mem.get('MemTotal')))
    item(tr('Доступно','Available'),memory(mem.get('MemAvailable')))
    item(tr('Swap свободно / всего','Swap free / total'),memory(mem.get('SwapFree'))+' / '+memory(mem.get('SwapTotal')))
    item(tr('Строки OOM в выборке','Sampled OOM lines'),number(report.get('oom_lines')))
    if not cores:
        title('Xray')
        print(tr('  Процесс не обнаружен.','  No process detected.'))
    for p in cores:
        title('Xray')
        item(tr('Состояние','Status'),tr('процесс обнаружен','process detected'))
        item(tr('Версия','Version'),p.get('version') or '—')
        item('PID',number(p['pid']))
        item(tr('Время работы','Uptime'),duration(p['uptime_s']))
        for label,key in [('RSS','VmRSS'),('PSS','Pss'),(tr('Анонимная память','Anonymous memory'),'Anonymous'),('Swap','VmSwap')]:
            item(label,memory(p.get(key)))
        item(tr('Потоки','Threads'),number(p.get('Threads')))
        item(tr('Дескрипторы','File descriptors'),number(p.get('fd')))
        title(tr('Сеть · PID ','Network · PID ')+number(p['pid']))
        for proto in ('TCP','UDP'):
            item(proto+tr('-сокеты',' sockets'),number(p.get(proto)))
        states=p.get('tcp_states',{})
        for state in dict.fromkeys(['ESTABLISHED','LISTEN','CLOSE_WAIT',*states]):
            item(state,number(states.get(state,0) if p.get('TCP') is not None else None))
    title(tr('Память служб','Service memory'))
    print(tr('  Служба             PID (шт.)         Σ RSS          Σ PSS','  Service           Processes         Σ RSS          Σ PSS'))
    for key,name in [('xray','Xray'),('x-ui','3x-ui'),('nginx','Nginx'),('fail2ban-server','Fail2ban'),('dashboard',tr('Дашборд','Dashboard'))]:
        group=[p for p in rows if p['service']==key]
        count=number(len(group)) if group else '—'
        print(f"  {name:<18}{count:>8}{memory(total(group,'VmRSS')):>15}{memory(total(group,'Pss')):>15}")
    print(tr('  RSS повторно учитывает общие страницы. Для сравнения используйте PSS.',
             '  RSS counts shared pages repeatedly. Compare PSS across services.'))
    title(tr('Безопасность маршрутизации','Routing security'))
    cfg=report['config']
    if not cfg.get('json_valid'):
        print(tr('  Конфигурация недоступна или некорректна.','  Configuration unavailable or invalid.'))
    else:
        item('private → blackhole',number(cfg.get('private_blackhole_rules')))
        item('freedom.finalRules',number(cfg.get('freedom_private_first'))+' / '+number(cfg.get('freedom_count')))
        item(tr('XHTTP с заданным flow','XHTTP with flow'),number(cfg.get('xhttp_nonempty_flow')))
        if not cfg.get('private_blackhole_rules') or cfg.get('freedom_private_first',0)<cfg.get('freedom_count',0):
            print(tr('  Проверьте ограничения для частных сетей и metadata после DNS.',
                     '  Review private network and metadata restrictions after DNS resolution.'))
        print(tr('  Структура правил не подтверждает сетевую изоляцию.','  Rule structure alone cannot confirm network isolation.'))
    title(tr('Ошибки','Errors'))
    item(tr('Строки ошибок Xray','Xray error lines'),number(report.get('xray_error_lines')))
    labels={'timeout':'тайм-аут','refused':'отказ','too many open files':'лимит файлов','out of memory':'нехватка памяти','panic':'panic','failed':'сбой','other':'прочее'}
    recent=report.get('recent_xray_errors') or []
    item(tr('Последние категории','Recent categories'),', '.join(tr(labels[k],k) for k in recent if k in labels) or '—')
    if mem.get('MemTotal') and mem.get('MemAvailable') is not None and mem['MemAvailable']*10<mem['MemTotal']:
        print(tr('  Доступно менее 10% памяти. Проверьте swap и OOM.','  Less than 10% RAM available. Check swap and OOM.'))
    print(tr('  Один снимок не доказывает утечку. Сравните PSS, TCP и дескрипторы после простоя.',
             '  A single sample cannot establish a leak. Compare PSS, TCP and descriptors after idle.'))

def history_series(path):
    series = []
    last = None
    with open(path,'rb') as stream:
        for line in stream:
            try:
                row = json.loads(line)
                stamp = row['timestamp']
                time.localtime(stamp)
                cores = sorted((p for p in row['processes'] if p['service']=='xray'),key=lambda p:p['pid'])
                system = row.get('system_kB',{})
                environment = (row.get('boot_time'),row.get('config_generation'),
                               system.get('MemTotal'),system.get('SwapTotal'))
                identity = [(p['pid'],p.get('start_ticks'),p.get('binary_generation')) for p in cores]
                # Older history has only wall time and uptime. Allow for integer rounding.
                starts = [stamp-p['uptime_s'] for p in cores if p.get('start_ticks') is None]
                data = {key:total(cores,key) for key in ('VmRSS','Pss','Anonymous','VmSwap','fd','TCP','UDP')}
                data.update(timestamp=stamp, boot_time=environment[0], swap_free=system.get('SwapFree'),
                            oom_kills=row.get('oom_kills'))
            except (AttributeError, ValueError, KeyError, TypeError, OverflowError, OSError):
                last = None
                continue
            signature = (environment,identity)
            if (not series or last is None or signature != last[0] or stamp < last[1]
                or stamp-last[1] > 600 or len(starts) != len(last[2])
                or any(abs(a-b)>2 for a,b in zip(starts,last[2]))):
                series.append((identity,[]))
            series[-1][1].append(data)
            last = (signature,stamp,starts)
    return series

def history_stamp(seconds):
    return time.strftime('%Y-%m-%d %H:%M',time.localtime(seconds))

def history_delta(first,last,key,unit='',scale=1,percent=False):
    before, after = first.get(key), last.get(key)
    if any(number(n)=='—' for n in (before,after)):
        return '—'
    diff = after-before
    text = f'{diff/scale:+.2f} {unit}' if unit else f'{diff:+d}'
    if percent and before:
        text += f' ({diff/before:+.1%})'
    return text

def history_chart(rows):
    width = max(1,min(100,shutil.get_terminal_size((80,24)).columns-11))
    count = min(width,len(rows))
    points = [rows[i*(len(rows)-1)//max(count-1,1)] for i in range(count)] if count>1 else rows[-1:]
    keys = ('VmRSS','Pss')
    values = [row[key] for row in points for key in keys if number(row[key])!='—']
    if not values:
        return
    low, high = min(values), max(values)
    print(tr('  Общая шкала','  Shared scale'),f'{memory(low)} … {memory(high)}')
    green = '\033[32m' if sys.stdout.isatty() and os.environ.get('TERM')!='dumb' else ''
    reset = '\033[0m' if green else ''
    for label,key in zip(('RSS','PSS'),keys):
        chart = ''.join('·' if number(row[key])=='—' else
                        '▁▂▃▄▅▆▇█'[(row[key]-low)*7//max(1,high-low)] for row in points)
        print(f'  {label} {green}{chart}{reset}')

def view_history(path):
    series = history_series(path)
    if not series:
        print(tr('Нет записей.','No samples.'))
        return
    total_samples = sum(len(rows) for _,rows in series)
    print(tr('Замеров / серий','Samples / series'),f'{total_samples} / {len(series)}')
    first_stamp,last_stamp = series[0][1][0]['timestamp'],series[-1][1][-1]['timestamp']
    print(tr('Весь период','Full observation window'),history_stamp(first_stamp),'→',history_stamp(last_stamp),
          '·',duration(int(last_stamp-first_stamp)))
    previous_identity, previous_sample = None, None
    for identity,rows in series:
        first,last = rows[0],rows[-1]
        print()
        pids = ', '.join(str(item[0]) for item in identity) or '—'
        print(f"  PID {pids} · {len(rows)} · {duration(int(last['timestamp']-first['timestamp']))}")
        print(f"  {history_stamp(first['timestamp'])} → {history_stamp(last['timestamp'])}")
        print(tr('  Минимум / максимум / среднее · изменение','  Minimum / maximum / mean · change'))
        for label,key in (('RSS','VmRSS'),('PSS','Pss')):
            values = [row[key] for row in rows if number(row[key])!='—']
            summary = ' / '.join(map(memory,(min(values),max(values),round(sum(values)/len(values))))) if values else '—'
            print(f"  {label} {summary} · {history_delta(first,last,key,'MiB',1024,True)}")
        for label,key in ((tr('Анонимная память','Anonymous memory'),'Anonymous'),
                          (tr('Swap Xray','Xray swap'),'VmSwap'),(tr('Свободный swap','Free swap'),'swap_free')):
            print(f"  {label} {history_delta(first,last,key,'MiB',1024)}")
        for label,key in (('FD','fd'),('TCP','TCP'),('UDP','UDP'),(tr('OOM ядра (система)','Kernel OOM kills (system)'),'oom_kills')):
            print(f"  {label} {history_delta(first,last,key)}")
        if previous_sample is not None:
            if identity != previous_identity:
                print(tr('  Набор или состояние процессов Xray изменились.',
                         '  The Xray process set or state changed.'))
            if first['boot_time'] is not None and first['boot_time'] == previous_sample['boot_time']:
                jump = history_delta(previous_sample,first,'oom_kills')
                if jump not in ('—','+0'):
                    print(tr('  OOM ядра между сериями','  Kernel OOM kills between series'),jump)
        previous_identity,previous_sample = identity,last
    history_chart(series[-1][1])
    print(tr('Последние замеры Xray','Recent Xray samples'))
    print(f"{tr('Время','Time'):<16} {'Σ RSS':>14} {'Σ PSS':>14} {'FD':>7}")
    recent = collections.deque((row for _,rows in series for row in rows),maxlen=12)
    for row in recent:
        stamp = history_stamp(row['timestamp'])
        rss,pss,fd = memory(row['VmRSS']),memory(row['Pss']),number(row['fd'])
        print(f'{stamp} {rss:>14} {pss:>14} {fd:>7}')

def history_progress(count, started, next_sample, live):
    now=time.monotonic()
    elapsed=duration(int(now-started))
    text=f"{tr('Замеров','Samples')}: {count} · {tr('Прошло','Elapsed')}: {elapsed}"
    if next_sample is not None:
        minutes, seconds=divmod(max(0,math.ceil(next_sample-now)),60)
        text+=f" · {tr('Следующий замер','Next sample')}: {minutes:02d}:{seconds:02d}"
    if live:
        width=os.get_terminal_size(sys.stdout.fileno()).columns
        print('\r\x1b[2K'+text[:max(0,width-1)],end='',flush=True)
    else:
        print(text,flush=True)

def record_history(path, limit=4*1024*1024, samples=288, interval=300):
    import fcntl,stat
    fd=os.open(path,os.O_WRONLY|os.O_APPEND|os.O_CREAT|os.O_NOFOLLOW|os.O_NONBLOCK,0o600)
    with os.fdopen(fd,'ab',buffering=0) as out:
        st=os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_nlink!=1 or st.st_uid!=os.geteuid():
            raise ValueError()
        fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
        os.fchmod(fd,0o600)
        record_samples(out,path,limit,samples,interval)

def record_samples(out, path, limit, samples, interval):
    started=time.monotonic()
    deadline=started+samples*interval
    live=sys.stdout.isatty() and os.environ.get('TERM')!='dumb'
    print(tr('Запись запущена','Recording started'),path,flush=True)
    progress_visible=False
    try:
        for index in range(samples):
            sample_started=time.monotonic()
            if interval and index and sample_started>=deadline:
                break
            line=json.dumps(snapshot(light=True),separators=(',',':')).encode()+b'\n'
            if os.fstat(out.fileno()).st_size+len(line)>limit:
                if progress_visible:
                    print()
                    progress_visible=False
                print(tr('Достигнут лимит файла истории.','History file limit reached.'))
                break
            if out.write(line)!=len(line):
                raise OSError()
            next_sample=sample_started+interval
            if index+1>=samples or (interval and next_sample>=deadline):
                next_sample=None
            progress_visible=live
            history_progress(index+1,started,next_sample,live)
            if next_sample is None:
                break
            while (remaining:=next_sample-time.monotonic())>0:
                time.sleep(min(1,remaining) if live else remaining)
                if live:
                    history_progress(index+1,started,next_sample,live)
    finally:
        if progress_visible:
            print(flush=True)

def run():
    if sys.argv[2]=='view':
        view_history(HISTORY)
        return
    if sys.argv[2]=='record':
        import signal
        def stop(*args):
            raise KeyboardInterrupt
        signal.signal(signal.SIGHUP,stop)
        signal.signal(signal.SIGTERM,stop)
        try:
            record_history(HISTORY)
        except KeyboardInterrupt:
            pass
        finally:
            print(tr('Запись остановлена.','Recording stopped.'))
        return
    report=snapshot()
    render(report)
    if sys.argv[1]=='y':
        with tempfile.NamedTemporaryFile(mode='w',dir='/root',prefix='xpro-',suffix='.json',delete=False) as out:
            json.dump(report,out,indent=2)
            print(tr('Отчёт сохранён:','Report saved:'),out.name)

if __name__ == '__main__':
    LANG=sys.argv[3]
    try:
        run()
    except FileNotFoundError:
        sys.exit(tr('Файл не найден.','File not found.'))
    except BlockingIOError:
        sys.exit(tr('Запись уже запущена.','Recording is already running.'))
    except (OSError,ValueError):
        sys.exit(tr('Не удалось прочитать или записать данные диагностики.','Unable to read or write diagnostics.'))
XRAY_DIAG
}

network_status() {
    section "Слушающие сетевые порты" "Listening network ports"
    say "  TCP и UDP · IPv4 и IPv6 · включая loopback и все интерфейсы (*)." \
        "  TCP and UDP · IPv4 and IPv6 · including loopback and wildcard binds (*)."
    ss -lntup || msg_wrn "Не удалось получить список сокетов." "Socket list unavailable."
    say "  Unix-сокеты локальны и не имеют сетевого порта. Список: ss -lx" \
        "  Unix sockets are local and have no network port. List them with ss -lx."
    section "Локальный файрвол · правила UFW" "Local firewall · UFW rules"
    if command -v ufw >/dev/null 2>&1; then
        ufw status verbose || msg_wrn "Не удалось прочитать UFW." "Unable to read UFW."
    else
        say "  UFW не установлен." "  UFW is not installed."
    fi
    say "  Доступ из интернета не проверялся. Учитывайте другие правила ядра и фильтры провайдера." \
        "  Internet reachability was not tested. Other kernel rules and provider filters may apply."
}

action_status() {
    section "Службы" "Services"
    svc_line nginx    "Nginx"
    svc_line x-ui     "3x-ui"
    svc_line fail2ban "Fail2ban"
    svc_line xpro-dashboard "Dashboard"

    section "Версии" "Versions"
    echo "  xpro:   ${XPRO_DISPLAY_VERSION}"
    [[ -x "$XUI_DIR/x-ui" ]] && echo "  3x-ui:  $("$XUI_DIR/x-ui" -v 2>/dev/null | head -1)"
    command -v nginx >/dev/null 2>&1 && echo "  nginx:  $(nginx -v 2>&1 | sed 's/^nginx version: //')"

    network_status

    section "Сертификаты" "Certificates"
    local d end
    for d in /etc/letsencrypt/live/*/; do
        [[ -f "${d}fullchain.pem" ]] || continue
        end=$(openssl x509 -in "${d}fullchain.pem" -noout -enddate 2>/dev/null | cut -d= -f2)
        echo "  $(basename "$d") — $(L "до" "until") ${end}"
    done

    if command -v fail2ban-client >/dev/null 2>&1 && fail2ban-client ping >/dev/null 2>&1; then
        section "Fail2ban: забанено сейчас" "Fail2ban: currently banned"
        local j
        for j in $(fail2ban-client status 2>/dev/null | sed -nE 's/.*Jail list:[[:space:]]*//p' | tr -d ' ' | tr ',' ' '); do
            echo "  ${j}: $(fail2ban-client status "$j" 2>/dev/null | sed -nE 's/.*Currently banned:[[:space:]]*//p')"
        done
    fi

    # Отвечают ли на самом деле панель, дашборд и подписка
    if [[ -f "$STATE_FILE" && -f "$XUIDB" ]] && load_state 2>/dev/null; then
        healthcheck || true
    fi
}

status_menu_heading() {
    clear 2>/dev/null || true
    box_border "╔" "╗"
    box_line "xpro v${XPRO_DISPLAY_VERSION} — Secure VPN Deploy" "1;37"
    box_border "╚" "╝"
    section "$@"
}

status_menu_item() {
    say "  ${ESC}[1;32m[$1]${ESC}[0m $2" "  ${ESC}[1;32m[$1]${ESC}[0m $3"
}

action_xray_menu() {
    local choice
    while true; do
        status_menu_heading "Диагностика Xray и памяти" "Xray and memory diagnostics"
        status_menu_item 1 "🔎 Текущая диагностика Xray" "🔎 Current Xray diagnostics"
        status_menu_item 2 "⏺  Запустить запись истории памяти" "⏺  Start recording memory history"
        status_menu_item 3 "📈 Просмотреть историю" "📈 View history"
        status_menu_item 4 "🗑  Удалить историю" "🗑  Delete history"
        status_menu_item 0 "↩  Назад" "↩  Back"
        read -rp "$(L "  Выберите пункт: " "  Choose an item: ")" choice || return 0
        case "${choice//[[:space:]]/}" in
            1) xray_diagnostics snapshot; pause || return 0 ;;
            2)
                say "  Каждые 5 минут · до 24 ч · до 4 МиБ. Ctrl+C останавливает запись." \
                    "  Every 5 minutes · up to 24h · up to 4 MiB. Press Ctrl+C to stop recording."
                record_memory_history
                pause || return 0
                ;;
            3) xray_diagnostics view; pause || return 0 ;;
            4)
                if confirml "Удалить /root/xpro-memory.jsonl?" "Delete /root/xpro-memory.jsonl?" n; then
                    if rm -f -- /root/xpro-memory.jsonl; then
                        msg_ok "История очищена." "History cleared."
                    else
                        msg_wrn "Не удалось удалить историю." "Unable to delete history."
                    fi
                    pause || return 0
                fi
                ;;
            0) return 0 ;;
            "") ;;
            *) msg_wrn "Выберите номер из списка." "Choose a number from the list."; pause || return 0 ;;
        esac
    done
}

connection_diagnostics() {
    load_state && [[ -f "$XUIDB" ]] || {
        msg_wrn "Установка xpro не найдена." "xpro installation not found."
        return 0
    }
    local id port proto rows
    rows=$(sqlite3 -readonly -bail -cmd '.timeout 4000' -separator $'\t' "$XUIDB" "
        SELECT id, port, CASE WHEN protocol IN ('vless','trojan','shadowsocks','vmess') THEN protocol ELSE '—' END
        FROM inbounds WHERE typeof(id)='integer' AND typeof(port)='integer' AND port BETWEEN 1 AND 65535
        ORDER BY id;" 2>/dev/null) || {
        msg_wrn "Не удалось прочитать список подключений." "Unable to read the inbound list."
        return 0
    }
    INB_IDS=()
    while IFS=$'\t' read -r id port proto; do
        [[ "$id" =~ ^[0-9]+$ && "$port" =~ ^[0-9]{1,5}$ ]] || continue
        INB_IDS+=("$id")
        printf '  [%s] %s · TCP %s\n' "${#INB_IDS[@]}" "$proto" "$port"
    done <<< "$rows"
    (( ${#INB_IDS[@]} )) || return 0
    pick_inbound id "Номер подключения (Enter — отмена)" "Connection number (Enter — cancel)" || return 0
    python3 - "$XUIDB" "$XUI_DIR/bin/config.json" "$MAIN_DOMAIN" "$id" "$XLANG" 9>&- <<'CONNECTION_DIAG'
import json, re, socket, sqlite3, ssl, subprocess, sys
from contextlib import closing
from pathlib import Path

lang = 'en'

def tr(ru, en):
    return en if lang == 'en' else ru

def check(ru, en, result):
    status = {True: tr('OK','OK'), False: tr('Сбой','Failed'), None: tr('Недоступно','Unavailable')}
    print(f"  {tr(ru,en):<45} {status[result]}")

def command(*args, timeout=5):
    try:
        return subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True,
                              text=True, errors='replace', timeout=timeout)
    except (OSError, subprocess.SubprocessError):
        return None

def net_name(name):
    return 'tcp' if name == 'raw' else name

def route(stream, main):
    net, sec = net_name(stream.get('network','tcp')), stream.get('security','none')
    if sec == 'reality':
        names = stream['realitySettings']['serverNames']
        if not isinstance(names,list) or not names:
            raise ValueError()
        return net, sec, tuple(sorted({name.lower() for name in names})), ''
    if sec == 'tls':
        return net, sec, (stream['tlsSettings']['serverName'].lower(),), ''
    if sec != 'none' or net not in ('ws','grpc','xhttp'):
        raise ValueError()
    key = 'serviceName' if net == 'grpc' else 'path'
    path = stream[net+'Settings'][key]
    return net, sec, (main.lower(),), '/'+path.lstrip('/')

def disk_route(net, sec, names, path, port):
    try:
        if sec in ('tls','reality'):
            nginx = Path('/etc/nginx/stream-enabled/stream.conf').read_text()
            upstream = rf'^\s*upstream inb_{port} \{{\s*server\s+127\.0\.0\.1:{port};\s*\}}'
            return bool(re.search(upstream,nginx,re.M)) and all(
                re.search(rf'^\s*{re.escape(name)}\s+inb_{port};',nginx,re.M) for name in names)
        nginx = Path('/etc/nginx/sites-available/xpro.conf').read_text()
        rule = 'proxy_pass http://' if net == 'ws' else 'grpc_pass grpc://'
        return bool(re.search(rf'^\s*location {re.escape(path)} \{{[^}}]*{rule}127\.0\.0\.1:{port};',
                              nginx,re.M))
    except (OSError, ValueError):
        return None

def tls_probe(net, domain):
    dns = command('getent','ahostsv4',domain)
    check('DNS A через резолвер VPS','DNS A through the VPS resolver',
          dns.returncode == 0 and bool(dns.stdout.strip()) if dns else None)
    expected = 'http/1.1' if net == 'ws' else 'h2' if net in ('grpc','xhttp') else None
    ctx = ssl.create_default_context()
    ctx.set_alpn_protocols([expected] if expected else ['h2','http/1.1'])
    try:
        with socket.create_connection(('127.0.0.1',443),timeout=4) as connection:
            with ctx.wrap_socket(connection,server_hostname=domain) as tls:
                validity = tls.getpeercert().get('notAfter')
                alpn = tls.selected_alpn_protocol()
                check('TLS / имя / цепочка / срок','TLS / hostname / chain / validity',True)
                print('  '+tr('Срок сертификата','Certificate expiry')+' (UTC) · '+(validity or '—'))
                if expected:
                    check('Ожидаемый ALPN','Expected ALPN',alpn == expected)
                print('  ALPN · '+(alpn if alpn in ('h2','http/1.1') else '—'))
    except (OSError, ValueError):
        check('TLS / имя / цепочка / срок','TLS / hostname / chain / validity',False)

def run(database, config, main_domain, inbound_id):
    try:
        with closing(sqlite3.connect(Path(database).resolve().as_uri()+'?mode=ro',uri=True,timeout=4)) as db:
            row = db.execute('SELECT tag,listen,port,protocol,enable,stream_settings FROM inbounds WHERE id=?',
                             (int(inbound_id),)).fetchone()
    except (sqlite3.Error, OSError, ValueError):
        check('Чтение SQLite','SQLite read',False)
        return
    check('Подключение в SQLite','Inbound present in SQLite',bool(row))
    if not row:
        return
    tag, bind, port, proto, enabled, stream = row
    check('Подключение включено','Inbound enabled',bool(enabled))
    check('Привязка SQLite · IPv4 loopback','SQLite bind · IPv4 loopback',bind == '127.0.0.1')
    try:
        net, sec, names, path = route(json.loads(stream),main_domain)
        if type(port) is not int or not 1 <= port <= 65535:
            raise ValueError()
        if len(names)>16 or any(len(name)>253 or not re.fullmatch(
            r'(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}',name) for name in names):
            raise ValueError()
        if path and not re.fullmatch(r'/[A-Za-z0-9/_-]+',path):
            raise ValueError()
    except (AttributeError, KeyError, TypeError, ValueError):
        check('Маршрут в SQLite','Route in SQLite',False)
        return

    for service, ru, en in (('nginx','Nginx запущен','Nginx active'),('x-ui','3x-ui запущен','3x-ui active')):
        status = command('systemctl','is-active','--quiet',service)
        check(ru,en,status.returncode==0 if status else None)
    listener = command('ss','-Hltnp','sport','=',':'+str(port))
    check('Xray слушает локальный TCP-порт','Xray listens on the local TCP port',
          any(f'127.0.0.1:{port}' in line.split() and '"xray' in line for line in listener.stdout.splitlines())
          if listener and listener.returncode==0 else None)
    nginx = command('nginx','-t','-q')
    check('Синтаксис Nginx','Nginx syntax',nginx.returncode==0 if nginx else None)
    check('Маршрут в файле Nginx','Route in Nginx file',disk_route(net,sec,names,path,port))

    try:
        data = json.loads(Path(config).read_text())
        runtime = next((item for item in data['inbounds'] if item.get('tag') == tag),None)
        match = bool(runtime and runtime.get('listen')==bind and runtime.get('port')==port
                     and runtime.get('protocol')==proto
                     and route(runtime.get('streamSettings',{}),main_domain)==(net,sec,names,path))
        if not enabled:
            match = runtime is None
    except (AttributeError, KeyError, OSError, TypeError, ValueError):
        match = None
    check('Согласованность маршрута SQLite и Xray','SQLite and Xray route consistency',match)

    if enabled and bind == '127.0.0.1':
        if sec == 'reality':
            print(tr('  Обычный TLS проверяет сайт REALITY target.',
                     '  A regular TLS probe checks the REALITY target site.'))
        # Bound local probes even if an inbound has many SNI aliases.
        tls_probe(net,names[0])
        if len(names)>1:
            print(tr('  Проверено одно SNI из списка.','  Probed one SNI from the list.'))
    log = command('journalctl','-b','-u','x-ui.service','-n','300','--no-pager','-o','cat')
    for transport in ('REALITY','XHTTP'):
        matches = None if not log or log.returncode else sum(
            bool(re.search(rf'{transport}|'+('splithttp' if transport=='XHTTP' else 'reality'),
                           line,re.I) and re.search(r'error|failed|timeout|fatal|panic',line,re.I))
            for line in log.stdout.splitlines())
        print(f"  {tr('Совпадения в журнале всей службы','Journal matches for the whole service')} · {transport} · " +
              ('—' if matches is None else str(matches)))
    print(tr('  Для проверки внешнего маршрута, авторизации и передачи данных нужен клиент.',
             '  External routing, authentication and data transfer require a client test.'))

if __name__ == '__main__':
    database, config, main_domain, inbound_id, lang = sys.argv[1:]
    run(database, config, main_domain, inbound_id)
CONNECTION_DIAG
}

action_status_menu() {
    local choice
    while true; do
        status_menu_heading "Статус служб" "Service status"
        status_menu_item 1 "📋 Общая проверка служб" "📋 General service check"
        status_menu_item 2 "📊 Диагностика Xray и памяти" "📊 Xray and memory diagnostics"
        status_menu_item 3 "🔌 Диагностика подключений" "🔌 Connection diagnostics"
        status_menu_item 0 "↩  Назад" "↩  Back"
        read -rp "$(L "  Выберите пункт: " "  Choose an item: ")" choice || return 0
        case "${choice//[[:space:]]/}" in
            1) action_status; pause || return 0 ;;
            2) action_xray_menu ;;
            3) connection_diagnostics; pause || return 0 ;;
            0) return 0 ;;
            "") ;;
            *) msg_wrn "Выберите номер из списка." "Choose a number from the list."; pause || return 0 ;;
        esac
    done
}

# ─── [5] Обновления ──────────────────────────────────────────────────────────
# Ни одно из обновлений не трогает базу /etc/x-ui/x-ui.db, конфигурацию Nginx,
# настройки Fail2ban и сертификаты: меняются только программы.

update_system() {
    confirml "Обновить пакеты системы (apt upgrade)? Настроенные конфиги сохраняются." \
             "Upgrade system packages (apt upgrade)? Existing config files are kept." y || return
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y || { msg_wrn "apt-get update не выполнен." "apt-get update failed."; return; }
    # --force-confold: при обновлении пакета остаётся наш конфиг (nginx.conf, jail.local и т.д.)
    if apt-get -y -o Dpkg::Options::=--force-confold -o Dpkg::Options::=--force-confdef upgrade; then
        msg_ok "Пакеты системы обновлены." "System packages upgraded."
        [[ -f /var/run/reboot-required ]] && msg_wrn "Для завершения обновления нужна перезагрузка сервера." "A server reboot is required to finish the upgrade."
    else
        msg_wrn "Обновление пакетов завершилось с ошибкой." "Package upgrade failed."
    fi
}

# Обновление самой панели: заменяются только программы в /usr/local/x-ui, база остаётся на месте
update_panel() (
    [[ -f "$XUIDB" ]] || { msg_wrn "3x-ui не установлена." "3x-ui is not installed."; return; }
    say "  Сейчас: $("$XUI_DIR/x-ui" -v 2>/dev/null | head -1)" "  Current: $("$XUI_DIR/x-ui" -v 2>/dev/null | head -1)"
    confirml "Обновить 3x-ui до последней версии? VPN прервётся примерно на минуту, клиенты и настройки сохраняются." \
             "Update 3x-ui to the latest version? VPN will be interrupted for about a minute; clients and settings are kept." n || return

    if [[ -f "$STATE_FILE" ]]; then load_state || return 1; fi
    stage_release || return 1
    begin_change release || return 1
    systemctl stop x-ui || return 1
    backup_db "$change_dir/db" || return 1
    local keep_panel_files=y
    install_panel "$release_stage" || return 1
    "$XUI_DIR/x-ui" migrate || return 1
    [[ "$(sqlite3 -readonly "$XUIDB" 'PRAGMA integrity_check;')" == ok ]] || return 1
    restart_xui
    local expected port ready attempt
    expected=$(sqlite3 -readonly -bail "$XUIDB" "SELECT port FROM inbounds WHERE enable=1 AND listen='127.0.0.1';") || return 1
    for attempt in {1..15}; do
        ready=y
        while read -r port; do
            [[ -z "$port" ]] && continue
            if ! ss -Hltnp "sport = :$port" | awk -v addr="127.0.0.1:$port" '$4==addr && /xray/ {ok=1} END{exit !ok}'; then
                ready=n; break
            fi
        done <<< "$expected"
        [[ $ready == y ]] && break
        sleep 1
    done
    [[ $ready == y ]] || { msg_wrn "Xray не готов." "Xray is not ready."; return 1; }
    msg_ok "3x-ui обновлена." "3x-ui updated."
)

action_updates() {
    local c
    while true; do
        section "Обновления" "Updates"
        say "  Данные не затрагиваются: база 3x-ui, конфиги Nginx и Fail2ban, сертификаты остаются как есть." \
            "  Your data is not touched: the 3x-ui database, Nginx and Fail2ban configs and certificates stay as they are."
        echo
        if [[ $UPDATE_KIND == patch ]]; then
            say "  ${ESC}[1;33m[1]${ESC}[0m Установить исправление скрипта xpro (версия ${XPRO_VERSION})" \
                "  ${ESC}[1;33m[1]${ESC}[0m Install a fix for the xpro script (version ${XPRO_VERSION})"
        elif [[ -n "$UPDATE_VERSION" ]]; then
            say "  ${ESC}[1;33m[1]${ESC}[0m Обновить скрипт xpro до ${UPDATE_VERSION} (сейчас ${XPRO_VERSION})" \
                "  ${ESC}[1;33m[1]${ESC}[0m Update the xpro script to ${UPDATE_VERSION} (current ${XPRO_VERSION})"
        else
            say "  [1] Проверить обновление скрипта xpro (сейчас ${XPRO_VERSION})" "  [1] Check for an xpro script update (current ${XPRO_VERSION})"
        fi
        say "  [2] Обновить пакеты системы" "  [2] Upgrade system packages"
        say "  [3] Обновить панель 3x-ui" "  [3] Update the 3x-ui panel"
        say "  [4] Обновить базу GeoIP" "  [4] Update the GeoIP database"
        say "  [0] Назад" "  [0] Back"
        read -rp "$(L "  Выберите пункт: " "  Choose an item: ")" c || input_closed
        case "$c" in
            1) action_update ;;
            2) update_system ;;
            3) update_panel ;;
            4) geoip_download_db || msg_wrn "Не удалось скачать базу." "Failed to download the database." ;;
            0) return ;;
            *) msg_wrn "Нет такого пункта." "No such item." ;;
        esac
    done
}

# ─── Рамка шапки меню ────────────────────────────────────────────────────────
# Ширина считается программно (в символах, локаль UTF-8), поэтому рамка всегда ровная.
BOX_W=64
HEAD_C='1;32'          # цвет шапки: зелёный, как номера пунктов меню (рамка)
HEAD_SUB='1;32'        # он же для подзаголовка

box_border() {    # $1 — левый угол, $2 — правый угол
    local line
    printf -v line '%*s' "$BOX_W" ''
    printf '%s\n' "${ESC}[${HEAD_C}m${1}${line// /═}${2}${ESC}[0m"
}

box_line() {      # $1 — текст (по центру), $2 — ANSI-стиль текста
    local t="$1" l r
    l=$(( (BOX_W - ${#t}) / 2 ))
    r=$(( BOX_W - ${#t} - l ))
    printf '\e[%sm║\e[0m%*s\e[%sm%s\e[0m%*s\e[%sm║\e[0m\n' "$HEAD_C" "$l" '' "${2:-0}" "$t" "$r" '' "$HEAD_C"
}

show_menu() {
    local status
    if systemctl is-active --quiet x-ui 2>/dev/null; then
        status=$(L "работает" "running")
    elif [[ -f "$XUIDB" ]]; then
        status=$(L "установлен, остановлен" "installed, stopped")
    else
        status=$(L "не установлен" "not installed")
    fi

    clear 2>/dev/null || true
    box_border "╔" "╗"
    box_line ""
    box_line "xpro v${XPRO_DISPLAY_VERSION} — Secure VPN Deploy" "1;37"
    box_line "3x-ui · Nginx SNI · Reality · Fail2ban · GeoIP · 443" "$HEAD_SUB"
    box_line ""
    box_border "╚" "╝"
    # Сообщение об установке команды xpro показываем один раз (clear стирает вывод до меню)
    if [[ -n "$XPRO_NOTE" ]]; then
        printf '%s\n' "  ${ESC}[1;32m${XPRO_NOTE}${ESC}[0m"
        XPRO_NOTE=""
    fi
    say "  Состояние 3x-ui: ${ESC}[1;33m${status}${ESC}[0m" "  3x-ui status: ${ESC}[1;33m${status}${ESC}[0m"
    if load_state 2>/dev/null; then
        # Ссылок на панель и дашборд в шапке нет: секретные пути не должны светиться на экране
        # при каждом запуске (скриншоты, чужие глаза). Они показываются только в пункте [1].
        echo "  $(L "Доступ администратора" "Admin access"): $(admin_mode_name)"
        [[ $GEOIP_ENABLED == y ]] && say "  GeoIP:   ${ESC}[1;32mвключён${ESC}[0m (панель и дашборд — только ${GEOIP_ALLOW_COUNTRY} и whitelist)" "  GeoIP:     ${ESC}[1;32menabled${ESC}[0m (panel and dashboard — only ${GEOIP_ALLOW_COUNTRY} and the whitelist)"
    fi
    echo
    # Keep the same item numbers before and after installation.
    INSTALLED=n
    [[ -f "$STATE_FILE" && -f "$XUIDB" ]] && INSTALLED=y

    if [[ $INSTALLED == y ]]; then
        say "  ${ESC}[1;32m[1]${ESC}[0m 🔐 Показать доступы (ссылки, подключения, клиенты)" \
            "  ${ESC}[1;32m[1]${ESC}[0m 🔐 Show access details (links, connections, clients)"
        say "  ${ESC}[1;32m[2]${ESC}[0m 👥 Управление пользователями (добавить / удалить клиента)" \
            "  ${ESC}[1;32m[2]${ESC}[0m 👥 Manage users (add / remove a client)"
    else
        say "  ${ESC}[1;32m[1]${ESC}[0m 🚀 Установить 3x-ui с нуля (Nginx, SSL, UFW, БД)" \
            "  ${ESC}[1;32m[1]${ESC}[0m 🚀 Install 3x-ui from scratch (Nginx, SSL, UFW, DB)"
        say "  ${ESC}[2m[2] 👥 Управление пользователями (после установки)${ESC}[0m" \
            "  ${ESC}[2m[2] 👥 Manage users (after installation)${ESC}[0m"
    fi
    say "  ${ESC}[1;32m[3]${ESC}[0m 🛠  Настройки сервера (подключения, заглушка, пути, защита, язык / language)" \
        "  ${ESC}[1;32m[3]${ESC}[0m 🛠  Server settings (connections, decoy site, paths, protection, language / язык)"
    say "  ${ESC}[1;32m[4]${ESC}[0m 📊 Статус служб (Nginx, 3x-ui, Fail2ban)" \
        "  ${ESC}[1;32m[4]${ESC}[0m 📊 Service status (Nginx, 3x-ui, Fail2ban)"
    if [[ $UPDATE_KIND == patch ]]; then
        say "  ${ESC}[1;33m[5]${ESC}[0m 🔄 Обновить систему и скрипт — ${ESC}[1;33mдоступно исправление${ESC}[0m" \
            "  ${ESC}[1;33m[5]${ESC}[0m 🔄 Update the system and script — ${ESC}[1;33ma fix is available${ESC}[0m"
    elif [[ -n "$UPDATE_VERSION" ]]; then
        say "  ${ESC}[1;33m[5]${ESC}[0m 🔄 Обновить систему и скрипт — доступна версия ${ESC}[1;33m${UPDATE_VERSION}${ESC}[0m" \
            "  ${ESC}[1;33m[5]${ESC}[0m 🔄 Update the system and script — version ${ESC}[1;33m${UPDATE_VERSION}${ESC}[0m is available"
    else
        say "  ${ESC}[1;32m[5]${ESC}[0m 🔄 Обновить систему и скрипт" "  ${ESC}[1;32m[5]${ESC}[0m 🔄 Update the system and script"
    fi
    say "  ${ESC}[1;37m[0]${ESC}[0m 🚪 Выход" "  ${ESC}[1;37m[0]${ESC}[0m 🚪 Exit"
    echo
}

# Глобальная команда xpro: скрипт копирует себя в /usr/local/bin/xpro при первом запуске
# и при каждом запуске более новой (изменённой) версии файла.
XPRO_BIN="/usr/local/bin/xpro"
XPRO_NOTE=""

install_xpro() {
    local self
    self=$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null)
    # Запуск не из файла (например, bash <(curl ...)) — копировать нечего
    [[ -n "$self" && -f "$self" ]] || return 0
    [[ "$self" == "$XPRO_BIN" ]] && return 0
    cmp -s "$self" "$XPRO_BIN" 2>/dev/null && return 0

    # Не откатываем: если команда xpro уже новее запущенного файла (обновилась через меню), оставляем её
    local binver
    binver=$(grep -m1 -oP '^XPRO_VERSION="\K[0-9]+\.[0-9]+\.[0-9]+' "$XPRO_BIN" 2>/dev/null)
    if [[ -n "$binver" && "$binver" != "$XPRO_VERSION" \
          && "$(printf '%s\n' "$XPRO_VERSION" "$binver" | sort -V | tail -1)" == "$binver" ]]; then
        return 0
    fi

    local what
    what=$(L "установлена" "installed")
    [[ -f "$XPRO_BIN" ]] && what=$(L "обновлена" "updated")
    if [[ "$binver" == "$XPRO_VERSION" ]]; then
        confirml "Локальный файл той же версии отличается. Заменить установленную команду?" \
                 "Local file differs at the same version. Replace the installed command?" n || return 0
    fi
    if ( local tmp
        tmp=$(mktemp -- "$(dirname "$XPRO_BIN")/.xpro-local.XXXXXXXX") || exit 1
        trap 'rm -f -- "$tmp"' EXIT
        install -m 755 -- "$self" "$tmp" && bash -n "$tmp" && mv -fT -- "$tmp" "$XPRO_BIN"
    ); then
        XPRO_NOTE=$(L "Команда xpro ${what}: теперь меню можно вызывать из любого места — sudo xpro" \
                      "The xpro command is ${what}: the menu can now be opened from anywhere — sudo xpro")
        msg_ok "$XPRO_NOTE"
    else
        msg_wrn "Не удалось скопировать скрипт в ${XPRO_BIN}." "Failed to copy the script to ${XPRO_BIN}."
    fi
}

# ─── Обновление скрипта ──────────────────────────────────────────────────────
# Проверка сравнивает установленный скрипт с файлом в репозитории (ветка main):
#   • номер версии там больше — «доступна новая версия»;
#   • номер тот же, но файл отличается — «доступно исправление»: так приходят мелкие правки,
#     ради которых не хочется выпускать отдельную версию;
#   • файл совпадает — обновлять нечего.
# Сама замена файла — только по пункту меню и после подтверждения.
XPRO_UPDATE_URL="https://api.github.com/repos/sheijuro/xpro-deploy/contents/xpro.sh?ref=main"
UPDATE_VERSION=""          # номер версии в репозитории, если есть что ставить
UPDATE_KIND=""             # version — новая версия, patch — исправление той же версии

# Один ответ GitHub Contents API содержит файл и идентификатор его Git blob.
xpro_fetch() {
    local out="$1" t="$2" meta="$1.json"
    if command -v curl >/dev/null 2>&1; then
        curl --proto '=https' --proto-redir '=https' -fsSL --connect-timeout 8 --max-time "$t" \
            -H 'Cache-Control: no-cache' -o "$meta" "$XPRO_UPDATE_URL" || return 1
    else
        timeout "$t" wget --https-only -q -T 10 -t 1 -O "$meta" "$XPRO_UPDATE_URL" || return 1
    fi
    python3 - "$meta" "$out" <<'PY'
import base64, hashlib, json, pathlib, sys
entry = json.loads(pathlib.Path(sys.argv[1]).read_bytes())
if (entry.get('path'), entry.get('type'), entry.get('encoding')) != ('xpro.sh', 'file', 'base64'):
    sys.exit(1)
data = base64.b64decode(''.join(entry['content'].split()), validate=True)
blob = b'blob ' + str(len(data)).encode() + b'\0' + data
if len(data) != entry['size'] or hashlib.sha1(blob).hexdigest() != entry['sha']:
    sys.exit(1)
pathlib.Path(sys.argv[2]).write_bytes(data)
PY
}

# Файл, который сейчас работает (установленная команда xpro или запущенный xpro.sh)
xpro_self() { readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "$XPRO_BIN"; }

# check_update КАНДИДАТ — проверить и оставить ровно тот файл, который будет установлен.
# Скачивается весь файл (около 250 КБ): по нему видно и номер версии, и любые мелкие правки.
check_update() {
    local tmp="$1" remote self
    UPDATE_VERSION=""; UPDATE_KIND=""
    xpro_fetch "$tmp" 60 || return 1
    [[ "$(head -n1 "$tmp")" == '#!/bin/bash' ]] && bash -n "$tmp" || return 1
    remote=$(sed -nE 's/^XPRO_VERSION="([0-9]+\.[0-9]+\.[0-9]+)"([[:space:]]*(#.*)?)$/\1/p' "$tmp")
    [[ "$remote" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
    self=$(xpro_self)
    if [[ "$remote" == "$XPRO_VERSION" ]]; then
        if ! cmp -s "$tmp" "$self"; then UPDATE_KIND="patch"; UPDATE_VERSION="$remote"; fi
    elif [[ "$(printf '%s\n' "$remote" "$XPRO_VERSION" | sort -V | tail -1)" == "$remote" ]]; then
        UPDATE_KIND=version; UPDATE_VERSION="$remote"
    fi
    return 0
}

action_update() {
    install_xpro_update
    case $? in
        10) exec "$XPRO_BIN" 9>&- ;;
        0) return 0 ;;
        *) msg_wrn "Обновление не применено." "Update was not applied."; return 1 ;;
    esac
}

install_xpro_update() (
    local dir candidate
    dir=$(mktemp -d -- "$(dirname "$XPRO_BIN")/.xpro-update.XXXXXXXX") || return 1
    trap 'rm -rf -- "$dir"' EXIT
    candidate="$dir/xpro"
    check_update "$candidate" || return 1
    if [[ -z "$UPDATE_KIND" ]]; then
        msg_inf "Обновлений нет." "No updates available."; return 0
    fi
    msg_inf "Кандидат $UPDATE_VERSION, SHA-256: $(sha256sum "$candidate" | cut -d' ' -f1)" \
            "Candidate $UPDATE_VERSION, SHA-256: $(sha256sum "$candidate" | cut -d' ' -f1)"
    confirml "Заменить скрипт версией из репозитория (локальные исправления могут отличаться)?" \
             "Replace the script with the repository version (local fixes may differ)?" n || return 0
    if [[ -f "$XPRO_BIN" ]]; then
        cp -p -- "$XPRO_BIN" "$dir/previous" && mv -fT -- "$dir/previous" "${XPRO_BIN}.bak" || return 1
    fi
    chmod 755 "$candidate" && mv -fT -- "$candidate" "$XPRO_BIN" || return 1
    return 10
)

main_menu() {
    local choice
    while true; do
        show_menu
        # Ввод закрыт (обрыв SSH, Ctrl+D) — выходим, а не крутим меню вхолостую
        read -rp "$(L "  Выберите пункт: " "  Choose an item: ")" choice || { echo; exit 0; }
        choice="${choice//[[:space:]]/}"
        echo
        case "$choice" in
            1) if [[ $INSTALLED == y ]]; then action_access; else action_install; fi; pause ;;
            2) if [[ $INSTALLED == y ]]; then action_users; else msg_wrn "Этот пункт доступен после установки 3x-ui (пункт [1])." "This item is available after installing 3x-ui (item [1])."; sleep 2; fi ;;
            3) action_settings ;;
            4) action_status_menu ;;
            5) action_updates ;;
            0|q|Q) exit 0 ;;
            "") ;;                                  # пустой Enter — просто показать меню снова
            *) msg_wrn "Нет пункта «${choice}». Введите номер из списка." "There is no item «${choice}». Enter a number from the list."; sleep 2 ;;
        esac
    done
}

# ─── Защита от неправильного запуска ─────────────────────────────────────────
LOCK_FILE="/run/xpro.lock"
xray_recorder_pid=""

lock_start_ticks() {
    local pid="$1" line
    local -a fields
    [[ $pid =~ ^[1-9][0-9]{0,9}$ ]] || return 1
    IFS= read -r line 2>/dev/null < "/proc/$pid/stat" || return 1
    read -r -a fields <<< "${line##*) }"
    [[ ${fields[0]:-} != Z && ${fields[19]:-} =~ ^[0-9]+$ ]] || return 1
    printf '%s\n' "${fields[19]}"
}

report_busy_lock() {
    local pid ticks started
    if read -r pid ticks started < "$LOCK_FILE" &&
        [[ $pid =~ ^[1-9][0-9]{0,9}$ && $ticks =~ ^[0-9]+$ &&
           $started =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] &&
        [[ "/proc/$pid/fd/9" -ef "$LOCK_FILE" && "$(lock_start_ticks "$pid")" == "$ticks" ]]; then
        msg_inf "Владелец: PID $pid · запуск $started. Проверка: sudo ps -p $pid -o pid,ppid,tty,stat,lstart,comm" \
                "Owner: PID $pid · started $started. Inspect: sudo ps -p $pid -o pid,ppid,tty,stat,lstart,comm" >&2
    else
        msg_inf "PID владельца не подтверждён. Найдите процессы с открытым файлом: sudo fuser -v $LOCK_FILE" \
                "Owner PID could not be verified. Find processes with the file open: sudo fuser -v $LOCK_FILE" >&2
    fi
    msg_inf "Дождитесь завершения операции или отката. Файл блокировки удалять не нужно." \
            "Wait for the operation or rollback to finish. Leave the lock file in place." >&2
}

acquire_lock() {
    local pid="$BASHPID" ticks started rc=0
    # Keep one inode for both existing and upgraded xpro sessions.
    if [[ -L "$LOCK_FILE" || ( -e "$LOCK_FILE" && ! -f "$LOCK_FILE" ) ]] ||
        ! (umask 077; : >>"$LOCK_FILE") || [[ ! -O "$LOCK_FILE" ]] ||
        ! exec 9>>"$LOCK_FILE"; then
        die "Не удалось открыть файл блокировки." "Unable to open the lock file."
    fi
    flock -n -E 75 9 || rc=$?
    if (( rc == 75 )); then
        report_busy_lock
        die "Другой экземпляр xpro уже запущен." "Another xpro session is running."
    elif (( rc != 0 )); then
        die "Не удалось получить блокировку xpro." "Unable to acquire the xpro lock."
    fi
    chmod 600 -- "$LOCK_FILE" || die "Не удалось защитить файл блокировки." "Unable to secure the lock file."
    if ticks=$(lock_start_ticks "$pid") && started=$(date -u '+%Y-%m-%dT%H:%M:%SZ'); then
        printf '%s %s %s\n' "$pid" "$ticks" "$started" > "$LOCK_FILE"
    fi
}

record_memory_history() {
    # This worker holds the separate history lock. The session keeps fd 9.
    xray_diagnostics record 9>&- &
    xray_recorder_pid=$!
    wait "$xray_recorder_pid" || :
    xray_recorder_pid=""
}

session_signal() {
    local status="$1"
    if [[ -n "$xray_recorder_pid" ]]; then
        kill -TERM "$xray_recorder_pid" 2>/dev/null || :
        wait "$xray_recorder_pid" 2>/dev/null || :
        xray_recorder_pid=""
        (( status == 130 )) && return 0
    fi
    # Transactions and their rollback subprocesses keep fd 9 until they exit.
    exit "$status"
}

session_signals() {
    trap 'session_signal 129' HUP
    trap 'session_signal 143' TERM
    trap 'session_signal 130' INT
}

# Меню интерактивное: без терминала (curl ... | bash, cron) оно читало бы пустой ввод бесконечно.
if [[ ! -t 0 ]]; then
    echo "xpro: нужен интерактивный терминал. Скачайте скрипт в файл и запустите: sudo bash xpro.sh"
    echo "xpro: an interactive terminal is required. Save the script to a file and run: sudo bash xpro.sh"
    exit 1
fi
load_lang || :
acquire_lock
session_signals

# Обновляем созданные предыдущими версиями cron-скрипты при первом запуске волны.
if [[ -f "$GEOIP_UPDATER" ]] && ! grep -Fq 'get_with_prefix_len' "$GEOIP_UPDATER"; then
    write_geoip_updater || die "Ошибка обновления GeoIP cron." "Failed to update GeoIP cron."
fi
load_lang || choose_lang       # язык спрашивается один раз, при первом запуске
nginx_socket_migrate || die "Не удалось перенести Unix-сокеты Nginx. Проверьте журнал nginx." \
                           "Nginx Unix socket migration failed. Check the nginx journal."
if [[ -f "$DASH_NGINX_CONF" && -f "$DASH_HTPASSWD" && "$(cat /usr/local/lib/xpro-dashboard/revision 2>/dev/null)" != "$(dash_revision)" ]]; then
    dash_upgrade || msg_wrn "Ошибка обновления дашборда. Проверьте восстановление." "Dashboard upgrade failed. Verify recovery."
fi
install_xpro
if [[ -f "$STATE_FILE" && ! -f "$STATE_DIR/acme-wave2-ready" ]]; then
    ( load_state && setup_renewal_hooks ) ||
        msg_wrn "Миграция ACME не завершена. Проверьте конфигурацию Certbot." "ACME migration incomplete. Check Certbot configuration."
fi
# Проверки обновлений при запуске нет: сетевой запрос задерживал появление меню.
# Она выполняется по запросу — главное меню → «Обновить систему и скрипт».
main_menu
