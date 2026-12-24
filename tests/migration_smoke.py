"""Exercise Bash migration logic in a private tree with stubbed services."""
from pathlib import Path
import os
import subprocess
import tempfile

src=(Path(__file__).resolve().parents[1]/'xpro.sh').read_text(encoding='utf8')
def fragment(start,end):
    return src.split(start,1)[1].split(end,1)[0]

txn='dash_restore() {'+fragment('dash_restore() {','dash_password_change() (')
for prefix in ('/root/','/usr/local/lib/','/etc/'):
    txn=txn.replace(prefix,'$root'+prefix)
socket_txn='nginx_socket_migrate() ('+fragment('nginx_socket_migrate() (','# Применение конфигурации')
for prefix in ('/root/','/etc/nginx/'):
    socket_txn=socket_txn.replace(prefix,'$root'+prefix)
policy="country_codes() {"+fragment('country_codes() {','\n}')+"\n}\n"
if os.name=='nt':
    policy=policy.replace('python3 - ', 'python - ')
policy+='load_state() {'+fragment('load_state() {','# Пункты меню 2')
policy=policy.replace("stat -c '%u:%a' -- \"$STATE_FILE\"","echo 0:600")
guard='    case "$ADMIN_MODE" in'+fragment('    case "$ADMIN_MODE" in','    local main_locations=""')
migrate='    if [[ -f "$site" ]] && grep'+fragment('    if [[ -f "$site" ]] && grep','    install -m 600 "$tmp/nginx"')
test=r'''
set -uo pipefail
root=$PWD
mkdir -p root etc/nginx/sites-available etc/systemd/system usr/local/lib/xpro-dashboard web/assets
DASH_ROOT=$root/web
DASH_NGINX_CONF=$root/inner
DASH_HTPASSWD=$root/auth
DASH_CRON=$root/cron
DASH_GEN=$root/gen
STATE_FILE=$root/state.env
NGX_CONF=$root/guard
MAIN_DOMAIN=main.example
DASH_SOCKET=/run/xpro-nginx/gateway/http.sock
DASH_PORT=63034
systemctl() { case $1 in is-active) return 3;; is-enabled) [[ -f "$root/etc/systemd/system/xpro-dashboard.service" ]] || { echo missing >> unexpected; return 4; }; echo disabled; return 1;; *) return 0;; esac; }
logger() { :; }
dash_scrub_summary() { :; }
whitelist_list() { echo 192.0.2.10; }
for geo in n y; do
  echo "GEOIP_ENABLED=$geo" > "$STATE_FILE"
  ADMIN_MODE=local
  load_state || exit 10
  [[ $geo:$ADMIN_MODE == n:standard || $geo:$ADMIN_MODE == y:geo ]] || exit 11
done
for mode in standard geo whitelist local; do
  printf "GEOIP_ENABLED=n\nADMIN_MODE=%s\n" "$mode" > "$STATE_FILE"
  if [[ $mode == geo ]]; then echo GEOIP_ENABLED=y >> "$STATE_FILE"; fi
  load_state && [[ $ADMIN_MODE == "$mode" ]] || exit 12
  geo_guard=""
  if [[ $mode == geo ]]; then geo_guard='if ($xpro_admin_allowed = 0) { return 444; }'; fi
  guard || exit 13
  case "$mode" in
    whitelist) grep -q '192.0.2.10 1;' "$NGX_CONF" && [[ $geo_guard == *xpro_explicit* ]] || exit 14 ;;
    local) [[ $geo_guard == *unix:* ]] || exit 15 ;;
    geo) [[ $geo_guard == *xpro_admin_allowed* ]] || exit 16 ;;
    standard) [[ $geo_guard != *xpro_* ]] || exit 17 ;;
  esac
done
sitepath=$root/etc/nginx/sites-available/xpro.conf
echo 'proxy_pass http://127.0.0.1:63034/;' > "$sitepath"
echo 'old' > "$root/old"
for path in "$DASH_HTPASSWD" "$DASH_NGINX_CONF" "$DASH_ROOT/index.html" "$root/usr/local/lib/xpro-dashboard/api.py" "$root/etc/systemd/system/xpro-dashboard.service"; do
    echo old > "$path"
done
dash_publish() (
    local site="$1" tmp="$root"
    migrate || return 1
    for path in "$DASH_HTPASSWD" "$DASH_NGINX_CONF" "$DASH_ROOT/index.html" "$root/usr/local/lib/xpro-dashboard/api.py" "$root/etc/systemd/system/xpro-dashboard.service" "$DASH_ROOT/assets/app.js"; do
        echo changed > "$path"
    done
    [[ "$simulate" == success ]]
)
simulate=failure
if dash_upgrade; then exit 20; fi
for path in "$DASH_HTPASSWD" "$DASH_NGINX_CONF" "$DASH_ROOT/index.html" "$root/usr/local/lib/xpro-dashboard/api.py" "$root/etc/systemd/system/xpro-dashboard.service"; do
    grep -qx old "$path" || exit 21
done
[[ ! -e "$DASH_ROOT/assets/app.js" ]] && grep -q '127.0.0.1:63034' "$sitepath" || exit 22
simulate=success
dash_upgrade && grep -q 'unix:/run/xpro-nginx/gateway/http.sock:/' "$sitepath" || exit 23
rm -f -- "$root/etc/systemd/system/xpro-dashboard.service"
dash_upgrade && [[ ! -e unexpected ]] || exit 28
NGINX_RUNTIME_UNIT=$root/etc/systemd/system/runtime.conf
legacy=/var/lib/xpro-gateway/http.sock
printf 'listen unix:%s;\n' "$legacy" > "$DASH_NGINX_CONF"
printf 'proxy_pass http://unix:%s:/;\n' "$legacy" > "$sitepath"
state=failed
systemctl() {
    case $1 in
        is-active) [[ $state == running ]] ;;
        reload) [[ $state == running ]] ;;
        start) [[ $simulate == success ]] && state=running ;;
        stop) state=stopped ;;
        *) return 0 ;;
    esac
}
nginx() { [[ $1 == -t ]]; }
nginx_runtime() { echo unit > "$NGINX_RUNTIME_UNIT"; }
ss() { printf 'LISTEN 0 511 0.0.0.0:443 users:(("nginx",pid=1,fd=1))\n'; }
http_code() { echo 200; }
msg_ok() { :; }
msg_wrn() { :; }
simulate=failure
if nginx_socket_migrate; then exit 24; fi
grep -Fq "unix:$legacy" "$DASH_NGINX_CONF" &&
    grep -Fq "unix:$legacy" "$sitepath" && [[ ! -e $NGINX_RUNTIME_UNIT ]] || exit 25
simulate=success
nginx_socket_migrate && nginx_socket_migrate || exit 26
grep -Fxq "listen unix:$DASH_SOCKET;" "$DASH_NGINX_CONF" &&
    grep -Fxq "proxy_pass http://unix:$DASH_SOCKET:/;" "$sitepath" || exit 27
echo 'Legacy modes, ACLs, Dashboard migration and Nginx socket migration/rollback OK'
'''
with tempfile.TemporaryDirectory() as work:
    bash=os.environ.get('BASH_EXE','bash')
    subprocess.run([bash,'--noprofile','--norc','-s'],cwd=work,
        input=(txn+socket_txn+policy+'\nguard() {\n'+guard+'\n}\nmigrate() {\n'+migrate+'\n}\n'+test).encode(),check=True)
