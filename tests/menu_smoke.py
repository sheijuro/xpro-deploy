"""Verify numbered CLI screens and GeoIP dispatch without changing host state."""
import os
from pathlib import Path
import re
import subprocess
import tempfile


SOURCE = (Path(__file__).resolve().parents[1] / 'xpro.sh').read_text(encoding='utf8')
FUNCTIONS = ('say', 'choose_lang', 'choose_variant', 'choose_profile_settings',
             'choose_advanced_variant', 'choose_advanced_transport', 'action_geoip',
             'action_f2b', 'action_users', 'action_paths',
             'ask_port80_mode', 'dot_enable', 'action_dot', 'dot_menu', 'action_settings',
             'status_menu_heading', 'status_menu_item', 'action_status_menu', 'action_xray_menu',
             'action_updates', 'show_menu')


def function(name):
    match = re.search(rf'^{name}\(\) \{{[^\n]*\n.*?^\}}$',SOURCE,re.M|re.S)
    if not match:
        raise ValueError(f'Cannot extract {name}')
    return match[0] + '\n'


DRIVER = r'''
set -uo pipefail
ESC=$'\e'
LANG_FILE=lang
STATE_FILE=state
XUIDB=db
XPRO_DISPLAY_VERSION=1.8.0-rc.1 XPRO_VERSION=1.8.0
UPDATE_KIND='' UPDATE_VERSION='' XPRO_NOTE='' HEAD_SUB='' F2B_PATH=dash
DASH_NGINX_CONF=none DASH_ROOT=none DOT_CONF=none
PANEL_PATH=panel SUB_PATH=sub JSON_PATH=json PORT80_MODE=open GEOIP_ALLOW_COUNTRY=FI
L(){ if [[ $XLANG == en && -n ${2:-} ]]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }
section(){ L "$@"; echo; }
msg_wrn(){ L "$@"; echo; }
msg_inf(){ L "$@"; echo; }
load_state(){ [[ -e "$STATE_FILE" ]]; }
admin_mode_name(){ printf 'standard'; }
GEOIP_ENABLED=n
require_install(){ :; }
systemctl(){ return 1; }
clear(){ :; }
pause(){ printf '@PAUSE\n'; }
box_border(){ :; }
box_line(){ :; }
users_status(){ :; }
list_clients(){ :; }
f2b_status(){ :; }
geoip_status(){ :; }
dot_enabled(){ return 1; }
input_closed(){ exit 98; }
askl(){ local answer; read -r answer || input_closed; printf -v "$1" '%s' "${answer:-${4:-}}"; }
admin_mode(){ printf '@ACTION %s\n' "$1"; }
whitelist_add(){ printf '@ACTION add %s\n' "$1"; }
change_whitelist(){ printf '@ACTION %s %s\n' "$@"; }
whitelist_ask(){ :; }
geoip_enable(){ echo '@ACTION geo'; }
apply_nginx(){ :; }
save_state(){ :; }
logger(){ :; }
geoip_download_db(){ echo '@ACTION update'; }
needs_sni(){ [[ $1 != nginx ]]; }
for XLANG in ru en; do
    INSTALLED=n
    for installed in n y; do
        if [[ $installed == y ]]; then touch state db; fi
        echo "@SCREEN $XLANG main-$installed"
        show_menu
        echo "@SCREEN $XLANG settings-$installed"
        action_settings <<<0 || exit 81
        echo "@SCREEN $XLANG geo-$installed"
        action_geoip <<<0 || exit 82
    done
    for menu in action_f2b action_users action_paths action_status_menu action_xray_menu action_updates; do
        echo "@SCREEN $XLANG $menu"
        "$menu" <<<0 || exit 83
    done
    echo "@SCREEN $XLANG language"
    choose_lang back <<<0 || exit 84
    [[ ! -e $LANG_FILE ]] || exit 85
    echo "@SCREEN $XLANG dot"
    action_dot <<<0 || exit 86
    echo "@SCREEN $XLANG dot-back"
    action_dot <<<$'1\n0\n0' || exit 87
    echo "@SCREEN $XLANG port80"
    if ask_port80_mode back <<<0; then exit 88; fi
    [[ $PORT80_MODE == open ]] || exit 89
    echo "@SCREEN $XLANG profiles"
    if choose_variant <<<0; then exit 90; fi

    echo "@SCREEN $XLANG geo-dispatch"
    action_geoip <<<$'1\n2\n3\n4\n5\n192.0.2.9\n6\n192.0.2.9\n7\n0'
    echo "@SCREEN $XLANG geo-before-install"
    INSTALLED=n
    action_geoip <<<$'1\n2\n3\n4\n7\n5\n192.0.2.9\n6\n192.0.2.9\n0'
    rm -f state db
done
'''


def run():
    with tempfile.TemporaryDirectory() as folder:
        result = subprocess.run([os.environ.get('BASH_EXE','bash'),'--noprofile','--norc','-s'],
                                cwd=folder,input=(''.join(map(function,FUNCTIONS))+DRIVER).encode(),
                                capture_output=True,timeout=30)
    output = result.stdout.decode('utf8').replace('\r','')
    if result.returncode:
        raise RuntimeError(output + result.stderr.decode('utf8'))
    blocks = re.split(r'^@SCREEN (\S+) (\S+)\n',output,flags=re.M)
    screens = {(blocks[i],blocks[i+1]):blocks[i+2] for i in range(1,len(blocks),3)}
    lengths = {'main-n':5,'main-y':5,'settings-n':15,'settings-y':15,'geo-n':7,'geo-y':7,
               'action_f2b':5,'action_users':2,'action_paths':3,'action_status_menu':3,
               'action_xray_menu':4,'action_updates':4,'language':2,'dot':2,'port80':2,'profiles':4}
    for lang in ('ru','en'):
        for name, length in lengths.items():
            lines = re.sub(r'\x1b\[[0-9;]*m','',screens[lang,name])
            numbers = [int(a or b) for a,b in re.findall(r'^\s*(?:\[(\d+)\]|(\d+)\)) ',lines,re.M)]
            assert numbers == [*range(1,length+1),0], (lang,name,numbers)
        assert '@PAUSE' not in screens[lang,'dot-back']
        assert re.findall(r'^@ACTION (.+)$',screens[lang,'geo-dispatch'],re.M) == [
            'geo','standard','whitelist','local','add 192.0.2.9','del 192.0.2.9','update']
        assert re.findall(r'^@ACTION (.+)$',screens[lang,'geo-before-install'],re.M) == [
            'add 192.0.2.9','del 192.0.2.9']
    assert 'Только локальный доступ через SSH' in screens['ru','geo-y']
    assert 'Local only via SSH' in screens['en','geo-y']
    print('16 numbered screens in both languages, GeoIP dispatch and back navigation OK')


if __name__ == '__main__':
    run()
