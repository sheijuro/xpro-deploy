#!/bin/bash
# Test generated JSON with the supplied Xray binary, without opening listeners.
set -eu
umask 077
XRAY_BIN=$(realpath "$1")
src=$(realpath "${2:-xpro.sh}")
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
FINGERPRINT=firefox
TARGET_PORT=9443
MAIN_DOMAIN=panel.example
die(){ printf '%s\n' "$2" >&2; exit 1; }
source <(sed -n '/^gen_random_string()/p;/^build_settings() {$/,/^}$/p;/^gen_reality() {$/,/^}$/p;/^build_stream() {$/,/^}$/p' "$src")
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=demo.example -keyout key.pem -out cert.pem 2>cert.log || { cat cert.log; exit 1; }
for proto in vless trojan shadowsocks; do
    for pair in ws:nginx grpc:nginx xhttp:nginx tcp:tls tcp:reality grpc:reality xhttp:reality; do
        net=${pair%:*}; sec=${pair#*:}
        if [[ $proto == shadowsocks && $sec != nginx ]]; then continue; fi
        build_stream "$net" "$sec" demo.example
        jq -cn --arg dir "$PWD" --argjson stream "$STREAM_JSON" --arg proto "$proto" --argjson settings "$(build_settings "$proto")" '
          {inbounds:[{listen:"127.0.0.1",port:18765,protocol:$proto,settings:$settings,
            streamSettings:($stream | if .security=="tls" then
              .tlsSettings.certificates[0] += {certificateFile:($dir+"/cert.pem"),keyFile:($dir+"/key.pem")} else . end)}],
           outbounds:[{protocol:"freedom"}]}' > test.json
        "$XRAY_BIN" run -test -config test.json > result 2>&1 || { echo "Rejected $proto $pair"; exit 1; }
        echo "OK $proto $pair"
    done
done
