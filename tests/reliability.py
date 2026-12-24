"""Run unchanged shell functions with temporary paths and stubbed services."""
from pathlib import Path
import tempfile, os, subprocess

src = (Path(__file__).resolve().parents[1]/'xpro.sh').read_text(encoding='utf8')
def part(a, b):
    return src[src.index(a):src.index(b, src.index(a))]

script = part('canonical_ip() {', 'geoip_status() {')
script += part('nginx_transaction() (','render_nginx() {').replace('/etc/', '$root/etc/')
script += part('setup_firewall() {','_arch() {')
script += r'''
set -uo pipefail
root=$PWD
msg_ok() { :; }
msg_wrn() { :; }
msg_inf() { :; }
die() { exit 91; }
server_ips() { echo 192.0.2.1; }
admin_ip() { echo 192.0.2.4; }
confirml() { return 1; }
STATE_DIR=$root/state
STATE_FILE=$STATE_DIR/state.env
WHITELIST_FILE=$STATE_DIR/whitelist.txt
mkdir -p state etc/nginx
GEOIP_CONF=$root/etc/nginx/geo.conf
GEOIP_DB=$root/db
GEOIP_UPDATER=$root/updater
GEOIP_CRON=$root/cron
GEOIP_ENABLED=n
ADMIN_MODE=standard
[[ $(country_codes 'ru, KZ ru') == 'RU KZ' ]] || exit 1
for bad in '' ZZ 'RU;include' ABC; do country_codes "$bad" && exit 2; done
for bad in 300.1.1.1 1.2.3.4/33 ::1 1.2.3.4/255.0.0.0; do canonical_ip "$bad" && exit 3; done
whitelist_add 192.0.2.4/24 && grep -Fxq 192.0.2.0/24 "$WHITELIST_FILE" || exit 4
GEOIP_ALLOW_COUNTRY='RU KZ'
geoip_write_conf && grep -q '"0:RU" 1;' "$GEOIP_CONF" && grep -q '"0:KZ" 1;' "$GEOIP_CONF" || exit 5
ADMIN_MODE=whitelist
change_whitelist del 192.0.2.0/24 && exit 6
check_admin_access "$WHITELIST_FILE" || exit 7
inbound_routes() { :; }
validate_route_paths() { :; }
systemctl() { [[ $1 != reload || $fail != reload ]]; }
nginx() { [[ $fail != syntax || $(cat etc/nginx/site) == old ]]; }
render_nginx() { echo changed > etc/nginx/site; nginx -t && systemctl reload nginx; }
save_state() { [[ $fail != state ]] && echo "$ADMIN_MODE" > "$STATE_FILE"; }
for f in "$GEOIP_CONF" "$GEOIP_DB" "$GEOIP_UPDATER" "$GEOIP_CRON" "$STATE_FILE" etc/nginx/site; do echo old > "$f"; done
for fail in syntax reload state; do
    admin_commit local && exit 8
    for f in "$GEOIP_CONF" "$GEOIP_DB" "$GEOIP_UPDATER" "$GEOIP_CRON" "$STATE_FILE" etc/nginx/site; do
        [[ $(cat "$f") == old ]] || exit 9
    done
done
fail=none
admin_commit local && [[ $(cat "$STATE_FILE") == local ]] || exit 10
validate_mmdb() { grep -q '^valid' "$1"; }
wget() { while [[ $1 != -O ]]; do shift; done; echo "$payload" | gzip > "$2"; }
echo valid-old > "$GEOIP_DB"
payload=bad
geoip_download_db && exit 11
grep -q ERROR db.status && grep -q valid-old db || exit 12
payload=valid-new
geoip_download_db && grep -q valid-new db && grep -q valid-old db.bak && grep -q OK db.status || exit 13
write_geoip_updater && bash -n "$GEOIP_UPDATER" && grep -q 'geoip_download_db 9>&-' "$GEOIP_UPDATER" || exit 18
ssh_access_ports() { echo 2222; }
ufw() { echo "$*" >> calls; if [[ $1 == status ]]; then echo "Status: $status_text"; fi; }
PORT80_MODE=closed
status_text=inactive
setup_firewall
grep -qx 'allow 2222/tcp' calls && grep -qx 'allow 443/tcp' calls || exit 14
grep -Eq 'reset|80/tcp|disable' calls && exit 15
status_text=active
: > calls
setup_firewall
grep -qx 'allow 443/tcp' calls || exit 16
grep -Eq 'reset|2222|enable|disable' calls && exit 17
echo "GeoIP, rollback, access and UFW fixtures OK"
'''
script = script.replace("/usr/bin/python3 -c 'import maxminddb'", 'true')
if os.name == 'nt':
    script = script.replace('python3 - ', 'python - ')
with tempfile.TemporaryDirectory() as work:
    subprocess.run([os.environ.get('BASH_EXE','bash'), '--noprofile','--norc','-s'],
                   input=script.encode(), cwd=work, check=True)
