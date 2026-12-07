"""Run extracted CLI functions only, inside a disposable directory."""
from pathlib import Path
import os
import subprocess
import tempfile

source=(Path(__file__).resolve().parents[1]/'xpro.sh').read_text(encoding='utf8')
def region(a,b):
    return source[source.index(a):source.index(b,source.index(a))]

functions=(region('llmnr_content()','dot_enabled()')+region('admin_mode_name()', 'admin_mode()')+
           region('action_access()','\n# ─── API панели')+region('network_status()','action_status()')+
           region('needs_sni()','\n# build_settings')+
           region('hc_ok()','show_results()')+
           region('status_menu_heading()', '# ─── [5]')+region('begin_change()','stage_release()'))
for prefix in ('/root/','/etc/nginx','/etc/x-ui','/usr/bin/x-ui','/etc/systemd/'):
    functions=functions.replace(prefix,'$root'+prefix)
functions=functions.replace("stat -c '%u:%h'","mock_stat").replace("stat -c '%u:%a'","mock_mode")
if os.name=='nt':  # Git Bash on NTFS cannot set Unix modes with mkdir -m.
    functions=functions.replace('mkdir -m 700','mkdir')
test=r'''
set -uo pipefail
(
    FINGERPRINT=firefox
    askl() { local value; IFS= read -r value || exit 80; printf -v "$1" '%s' "${value:-${4:-}}"; }
    L(){ printf '%s' "$1"; }
    say(){ :; }
    section(){ :; }
    msg_wrn(){ :; }
    for spec in '1 1 tcp reality' '1 2 tcp tls' '2 1 grpc reality' '2 2 grpc nginx' \
                '3 1 xhttp reality' '3 2 xhttp nginx'; do
        read -r profile protection net sec <<<"$spec"
        choose_variant <<<"$profile"$'\n'"$protection"$'\n1' || exit 81
        [[ "$V_PROTO:$V_NET:$V_SEC:$V_FP" == "vless:$net:$sec:" ]] || exit 82
    done
    for proto_number in 1 2 3; do
        case "$proto_number" in
            1) proto=vless ;;
            2) proto=trojan ;;
            3) proto=shadowsocks ;;
        esac
        variants=(tcp:reality grpc:reality xhttp:reality tcp:tls ws:nginx grpc:nginx xhttp:nginx)
        if [[ $proto_number == 3 ]]; then variants=(ws:nginx grpc:nginx xhttp:nginx); fi
        for i in "${!variants[@]}"; do
            choose_variant <<<$'4\n'"$proto_number"$'\n'"$((i+1))"$'\n1' || exit 83
            [[ "$V_PROTO:$V_NET:$V_SEC" == "$proto:${variants[i]}" ]] || exit 84
        done
    done
    choose_variant <<<$'1\n1\n2\nios\nchrome' && [[ $V_FP == chrome ]] || exit 85
    choose_variant <<<$'1\n2\n2\nios' && [[ $V_FP == ios ]] || exit 86
    choose_variant <<<$'1\n2\n2\ndefault' && [[ $V_FP == firefox ]] || exit 87
    choose_variant <<<$'3\n1\n2\n\ninvalid\nstream-one' && [[ $V_FP == '' && $V_XHTTP_MODE == stream-one ]] || exit 89
    ! valid_xhttp_mode stream-one xhttp nginx || exit 89
    ! valid_xhttp_mode 'auto;id' xhttp reality || exit 89
    choose_variant <<<$'2\n0\n1\n2\n0\n0\n0' && exit 88
    choose_variant <<<$'4\n2\n0\n3\n2' && [[ "$V_PROTO:$V_NET:$V_SEC" == shadowsocks:grpc:nginx ]] || exit 90
    choose_variant <<<$'4\n2\n1\n0\n4\n1' && [[ "$V_PROTO:$V_NET:$V_SEC" == trojan:tcp:tls ]] || exit 91
    choose_variant <<<$'3\n1\n2\nchrome\n0\n1' && [[ -z "$V_FP$V_XHTTP_MODE" ]] || exit 92
    ! valid_fingerprint 'firefox;id' tls || exit 89
) || exit $?
root=$PWD
mkdir -p root etc/nginx etc/x-ui state
XUIDB=$root/etc/x-ui/db
STATE_DIR=$root/state
NGINX_RUNTIME_UNIT=$root/etc/systemd/system/nginx.service.d/60-xpro-runtime.conf
DASH_HTPASSWD=$root/auth
SUMMARY_FILE=$root/summary
LLMNR_CONF=$root/etc/resolved.conf.d/99-xpro-llmnr.conf
XLANG=ru
ESC=''
MAIN_DOMAIN=example.test
PANEL_PATH=panel
F2B_PATH=dash
SUB_PATH=NEVER_SHOW
load_state(){ :; }
list_inbounds(){ :; }
mock_stat(){ echo 0:1; }
mock_mode(){ echo 0:700; }
L(){ if [[ $XLANG == ru ]]; then echo "$1"; else echo "$2"; fi; }
say(){ L "$@"; }
section(){ L "$@"; }
msg_wrn(){ L "$@"; }
msg_inf(){ L "$@"; }
msg_ok(){ L "$@"; }
confirml(){ return 0; }
ss(){ echo 'udp *:5355 systemd-resolved'; }
ufw(){ echo '443/tcp ALLOW'; }
systemctl(){
  if [[ $1 == daemon-reload ]]; then return 0; fi
  if [[ $1 == is-active && $3 == systemd-resolved ]]; then return 0; fi
  if [[ $1 == restart ]]; then echo restart >> restarts; return 0; fi
  return 1
}
systemd-analyze(){ echo "$fixture_config"; }
dot_resolves(){ [[ ! -f "$LLMNR_CONF" || $dns == ok ]]; }
sleep(){ :; }
backup_db(){ cp "$XUIDB" "$1"; }
sqlite3(){ cp "$change_dir/db" "$XUIDB"; }
echo 'current:hash' > auth
cat >summary <<'DATA'
┌─ Панель 3x-ui
│  Ссылка:  https://example/
│  Логин:   panel
│  Пароль:  panel-secret
├─ Дашборд Fail2ban
│  Ссылка:  https://example/
│  Логин:   stale
│  Пароль:  stale-secret
DATA
for XLANG in ru en; do
    output=$(action_access)
    [[ "$output" == *current* && "$output" == *panel-secret* && "$output" == *'********'* &&
       "$output" != *stale* && "$output" != *NEVER_SHOW* && "$output" == *'[10]'* ]] || exit 10
    output=$(network_status)
    [[ "$output" == *5355* && "$output" == *'443/tcp ALLOW'* ]] || exit 11
    for ADMIN_MODE in standard local geo whitelist; do
        [[ -n "$(admin_mode_name)" ]] || exit 12
    done
done
fixture_config='LLMNR=yes'
dns=ok
llmnr_offer || exit 13
[[ ! -e "$LLMNR_CONF" ]] || exit 14
fixture_config='[Resolve]'
dns=fail
if llmnr_offer; then exit 15; fi
[[ ! -e "$LLMNR_CONF" && $(wc -l < restarts) -eq 2 ]] || exit 16
dns=ok
llmnr_offer && llmnr_offer || exit 17
[[ -f "$LLMNR_CONF" && $(wc -l < restarts) -eq 3 ]] || exit 18
llmnr_restore || exit 19
[[ ! -e "$LLMNR_CONF" ]] || exit 20
echo user > "$LLMNR_CONF"
llmnr_restore && grep -qx user "$LLMNR_CONF" || exit 21
echo initial > "$XUIDB"
echo original > etc/nginx/config
echo keep > root/user-backup
if (begin_change inbound || exit 1; echo damaged > etc/nginx/config; echo changed > "$XUIDB"; exit 7); then exit 22; fi
grep -qx original etc/nginx/config && grep -qx initial "$XUIDB" || exit 23
for i in 1 2; do
    (begin_change inbound || exit 1; echo "$i" > "$XUIDB"; exit 0) || exit 24
done
grep -qx 1 root/.xpro-rollback/last.sqlite && grep -qx keep root/user-backup || exit 25
if compgen -G 'root/xpro-change.*' >/dev/null; then exit 26; fi
# Exercise actual menu functions with simulated service and diagnostics commands.
XPRO_VERSION=1.7.0
XPRO_DISPLAY_VERSION=$XPRO_VERSION
clear(){ :; }
box_border(){ printf '%s═%s\n' "$1" "$2"; }
box_line(){ echo "$1"; }
pause(){ read -r ignored; }
action_status(){ echo 'SERVICE CHECK'; }
xray_diagnostics(){ echo "DIAGNOSTICS $1"; }
record_memory_history(){ xray_diagnostics record; }
for XLANG in ru en; do
    echo sample > root/xpro-memory.jsonl
    menu=$(action_status_menu <<'MENU'
1

2
1

2

3

4

0
0
MENU
) || exit 27
    if [[ $XLANG == ru ]]; then
        [[ $menu == *"Общая проверка служб"* && $menu == *"Диагностика Xray и памяти"* ]] || exit 28
    else
        [[ $menu == *"General service check"* && $menu == *"Xray and memory diagnostics"* ]] || exit 29
    fi
    [[ $menu == *'SERVICE CHECK'*'DIAGNOSTICS snapshot'*'DIAGNOSTICS record'*'DIAGNOSTICS view'* ]] || exit 30
    [[ $menu == *'╔═╗'* && ! -e root/xpro-memory.jsonl ]] || exit 31
done
# Closing input from inside either submenu must return without another selection.
action_status_menu </dev/null >/dev/null || exit 32
action_xray_menu </dev/null >/dev/null || exit 33
ADMIN_MODE=standard PANEL_PORT=2053 GEOIP_ENABLED=n
PANEL_PATH=CANARY_PANEL F2B_PATH=CANARY_DASH SUB_PATH=CANARY_SUB
wait_http(){ HC_CODE=503; [[ $1 != http://127.0.0.1:* || $health == ok ]]; }
getent(){ echo '192.0.2.1 STREAM example.test'; }
server_ips(){ echo 192.0.2.1; }
journalctl(){ echo CANARY_JOURNAL; }
health=ok
output=$(healthcheck) || exit 34
[[ $output != *CANARY_* ]] || exit 35
health=fail
if output=$(healthcheck); then exit 36; fi
[[ $output != *CANARY_* && $output == *'sudo journalctl -u x-ui'* ]] || exit 37
echo 'CLI, bilingual status navigation, redacted health checks, LLMNR rollback and snapshot rotation OK'
'''
with tempfile.TemporaryDirectory() as folder:
    subprocess.run([os.environ.get('BASH_EXE','bash'),'--noprofile','--norc','-s'],
                   cwd=folder,input=(functions+test).encode(),check=True)
