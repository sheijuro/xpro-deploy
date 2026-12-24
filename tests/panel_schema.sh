#!/bin/bash
set -eu
src=$(realpath "${2:-xpro.sh}")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
XUIDB="$work/test.db"
sqlite3 -readonly "$1" ".backup '$XUIDB'"
FINGERPRINT=chrome
MAIN_DOMAIN=panel.example
FB_H1_PORT=8181 FB_H2_PORT=8182
source <(sed -n '/^sq() /p;/^gen_group_id()/p;/^gen_random_string()/p;/^has_table()/p;/^needs_sni()/p;/^build_settings() {$/,/^}$/p;/^build_stream() {$/,/^}$/p;/^detect_schema() {$/,/^}$/p;/^add_external_proxy() {/,/^}$/p;/^set_host() /,/^}$/p;/^settings_with_fallbacks() {$/,/^}$/p;/^set_fallback_rows() {$/,/^}$/p;/^db_tx() {$/,/^}$/p;/^db_add_inbound() {$/,/^}$/p;/^set_setting() {$/,/^}$/p' "$src")
die(){ echo "$1"; exit 1; }
msg_ok(){ :; }
validate_candidate(){ :; }
detect_schema
for t in settings hosts inbounds inbound_fallbacks users; do has_table "$t"; done
set_setting webListen 127.0.0.1
db_add_inbound "a'b" 12750 vless ws nginx ""
db_add_inbound second 12751 vless tcp tls demo.example
sqlite3 "$XUIDB" 'SELECT count(*) FROM hosts;SELECT count(*) FROM inbound_fallbacks; PRAGMA integrity_check;'
[[ $(sqlite3 "$XUIDB" 'select count(*) from hosts where port=443') == 2 ]]
[[ $(sqlite3 "$XUIDB" 'select count(*) from inbound_fallbacks') == 2 ]]
db_tx "INSERT INTO hosts(inbound_id,remark,address,port) VALUES(1,'custom','cdn.example',8443);"
db_tx "$(set_host 1 nginx '' grpc)"
[[ $(sqlite3 "$XUIDB" "select count(*) from hosts where address='cdn.example' and port=8443") == 1 ]]
[[ $(sqlite3 "$XUIDB" 'PRAGMA integrity_check') == ok ]]
echo SQL-OK
